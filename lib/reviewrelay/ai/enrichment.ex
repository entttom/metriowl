defmodule ReviewRelay.AI.Enrichment do
  @moduledoc """
  Review enrichment (port of `src/lib/review-enrichment.ts`): spam/language detection, stored German translations of
  foreign-language reviews, draft backtranslations for human reviewers and a Jaccard duplicate check (≥ 0.92 against
  the 200 newest reviews of the app, no AI call).
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.AI.{Candidates, Drafts, OpenAI, Privacy, ReviewTranslation, Text}
  alias ReviewRelay.Reviews.{Review, ReviewDraft}
  alias ReviewRelay.{Tenancy, UserError}

  @states ~w(clean spam nonsense abusive wrong_app)
  @duplicate_threshold 0.92

  @enrichment_instructions ~s(Analyze an app-store review. Return ONLY JSON {"language":"BCP-47-or-short-code","state":"clean|spam|nonsense|abusive|wrong_app","score":0..1,"reason":"short factual reason"}. Mark abusive only for primarily abusive content, not ordinary criticism. Mark wrong_app only when the text clearly discusses another product.)

  @doc """
  Enriches one review: duplicate check first (marks `duplicate` without an AI call), otherwise AI spam/language
  detection. Returns `{:ok, %{language, state, score}}` or `{:error, %UserError{}}`.
  """
  def enrich_review(tenant_id, review_id) do
    opts = Tenancy.system_opts(tenant_id)

    with {:ok, review, app} <- Drafts.review_context(tenant_id, review_id) do
      raw_text = String.trim("#{review.title || ""}\n#{review.body || ""}")

      case likely_duplicate(review, raw_text, opts) do
        %{id: dup_id, score: score} ->
          update_review(
            review,
            %{spam_state: "duplicate", spam_score: score, spam_reason: "Sehr ähnlich zu Review #{dup_id}"},
            opts
          )

          {:ok, %{language: nil, state: "duplicate", score: score}}

        nil ->
          ai_enrich(tenant_id, review, app, raw_text, opts)
      end
    end
  end

  defp ai_enrich(tenant_id, review, app, raw_text, opts) do
    safe = Privacy.redact_text(tenant_id, raw_text)

    input =
      "App: #{app.name}\nRating: #{review.rating}/5\nReview:\n#{if safe in [nil, ""], do: "(no written text)", else: safe}"

    with {:ok, %{text: text}} <-
           OpenAI.respond(
             tenant_id,
             "review_enrichment",
             %{
               model: Drafts.model_for(app),
               instructions: @enrichment_instructions,
               input: input,
               max_output_tokens: 300
             },
             app_id: app.id,
             review_id: review.id
           ),
         {:ok, %{} = parsed} <- parse_object(tenant_id, review.id, text) do
      state = if parsed["state"] in @states, do: parsed["state"], else: "clean"
      score = parsed["score"] |> to_number() |> max(0.0) |> min(1.0)
      language = parsed["language"] |> stringify() |> String.slice(0, 30) |> nil_if_empty()
      reason = parsed["reason"] |> stringify() |> String.slice(0, 800) |> nil_if_empty()

      update_review(
        review,
        %{spam_state: state, spam_score: score, spam_reason: reason, detected_language: language},
        opts
      )

      ReviewRelay.Audit.log(tenant_id, "review.ai_enriched",
        entity_type: "review",
        entity_id: review.id,
        actor: "worker",
        detail: Jason.encode!(Jason.OrderedObject.new(state: state, score: score, language: language))
      )

      {:ok, %{language: language, state: state, score: score}}
    end
  end

  # The AI was called (and billed) but its answer is unusable: the attempt is audited, so the queue gives up on the
  # review after `Candidates.max_enrichment_failures/0` attempts instead of paying for it every minute forever.
  defp parse_object(tenant_id, review_id, text) do
    case Text.lenient_json(text, "{", "}") do
      {:ok, %{} = map} ->
        {:ok, map}

      _ ->
        ReviewRelay.Audit.log(tenant_id, "review.ai_enrichment_failed",
          entity_type: "review",
          entity_id: review_id,
          actor: "worker",
          detail: Jason.encode!(%{error: "Invalid AI enrichment JSON."})
        )

        {:error, UserError.new("Ungültiges JSON der KI-Anreicherung.", "Invalid AI enrichment JSON.")}
    end
  end

  defp to_number(value) when is_number(value), do: value * 1.0

  defp to_number(value) when is_binary(value) do
    case Float.parse(value) do
      {n, ""} -> n
      _ -> 0.0
    end
  end

  defp to_number(_), do: 0.0

  defp stringify(nil), do: ""
  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: to_string(value)

  defp nil_if_empty(""), do: nil
  defp nil_if_empty(value), do: value

  defp update_review(review, attrs, opts) do
    review |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
  end

  @doc "Most similar other review of the app (Jaccard ≥ 0.92 over the 200 newest), or `nil`."
  def likely_duplicate(review, text, opts) do
    tokens = Text.enrichment_tokens(text)

    if MapSet.size(tokens) < 4 do
      nil
    else
      Review
      |> Ash.Query.filter(app_id == ^review.app_id and id != ^review.id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(200)
      |> Ash.Query.select([:id, :title, :body])
      |> Ash.read!(opts)
      |> Enum.reduce(nil, fn row, best ->
        score = Text.jaccard(tokens, Text.enrichment_tokens("#{row.title || ""} #{row.body || ""}"))
        if best == nil or score > best.score, do: %{id: row.id, score: score}, else: best
      end)
      |> case do
        %{score: score} = best when score >= @duplicate_threshold -> best
        _ -> nil
      end
    end
  end

  @doc """
  Stored translation of a review into `target_language` ("German"/"English"); reuses an existing one
  (`review_translation`). Returns `{:ok, %ReviewTranslation{}}`.
  """
  def translate_review_to(tenant_id, review_id, target_language \\ "German") do
    opts = Tenancy.system_opts(tenant_id)

    existing =
      ReviewTranslation
      |> Ash.Query.filter(
        review_id == ^review_id and is_nil(draft_id) and kind == "review_translation" and
          target_language == ^target_language
      )
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(opts)

    if existing do
      {:ok, existing}
    else
      with {:ok, review, app} <- Drafts.review_context(tenant_id, review_id) do
        safe =
          Privacy.redact_text(
            tenant_id,
            [review.title, review.body] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("\n")
          )

        instructions =
          "Translate the supplied app review faithfully into #{target_language}. Preserve tone and meaning. Do not answer it. Return only the translation."

        with {:ok, %{text: body, model: model} = result} <-
               OpenAI.respond(
                 tenant_id,
                 "review_translation",
                 %{
                   model: Drafts.model_for(app),
                   instructions: instructions,
                   input: if(safe in [nil, ""], do: "(no written text)", else: safe),
                   max_output_tokens: 1400
                 },
                 app_id: app.id,
                 review_id: review.id
               ),
             :ok <- OpenAI.complete(result),
             :ok <- OpenAI.non_empty(body, "Leere Übersetzung.", "Empty translation.") do
          create_translation(opts, %{
            review_id: review.id,
            kind: "review_translation",
            target_language: target_language,
            body: body,
            model: model
          })
        end
      end
    end
  end

  @doc """
  Backtranslation of a draft for an internal reviewer (`draft_backtranslation`); reuses an existing one.
  Returns `{:ok, %ReviewTranslation{}}`.
  """
  def backtranslate_draft(tenant_id, draft_id, target_language \\ "German") do
    opts = Tenancy.system_opts(tenant_id)

    existing =
      ReviewTranslation
      |> Ash.Query.filter(
        draft_id == ^draft_id and kind == "draft_backtranslation" and target_language == ^target_language
      )
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(opts)

    cond do
      existing ->
        {:ok, existing}

      draft = Ash.get!(ReviewDraft, draft_id, Keyword.put(opts, :not_found_error?, false)) ->
        with {:ok, _review, app} <- Drafts.review_context(tenant_id, draft.review_id) do
          safe = Privacy.redact_text(tenant_id, draft.body)

          instructions =
            "Translate this proposed public response faithfully into #{target_language} for an internal human reviewer. Do not improve or rewrite it. Return only the translation."

          with {:ok, %{text: body, model: model} = result} <-
                 OpenAI.respond(
                   tenant_id,
                   "draft_backtranslation",
                   %{
                     model: Drafts.model_for(app),
                     instructions: instructions,
                     input: safe || "",
                     max_output_tokens: 1400
                   },
                   app_id: app.id,
                   review_id: draft.review_id
                 ),
               :ok <- OpenAI.complete(result),
               :ok <- OpenAI.non_empty(body, "Leere Rückübersetzung.", "Empty backtranslation.") do
            create_translation(opts, %{
              review_id: draft.review_id,
              draft_id: draft.id,
              kind: "draft_backtranslation",
              target_language: target_language,
              body: body,
              model: model
            })
          end
        end

      true ->
        {:error, UserError.new("Entwurf nicht gefunden.", "Draft not found.")}
    end
  end

  defp create_translation(opts, attrs) do
    ReviewTranslation |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)
  end

  @doc "All stored translations of a review, newest first (`opts`: the viewer's Ash options or system options)."
  def translations_for_review(opts, review_id) do
    ReviewTranslation
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(opts)
  end

  @doc "True for detected languages other than German/English."
  def foreign_language?(code) do
    value = String.downcase(to_string(code || ""))
    value != "" and not String.starts_with?(value, "de") and not String.starts_with?(value, "en")
  end

  @doc """
  Enriches up to `limit` (1–30, default 8) unchecked reviews (historical imports only with `include_imported`) and
  translates foreign-language ones into German. Returns `%{completed, failed}`.
  """
  def process_review_enrichment(tenant_id, limit \\ 8, include_imported \\ false) do
    tenant_id
    |> Candidates.unchecked_reviews(limit |> max(1) |> min(30), include_imported)
    |> Enum.reduce(%{completed: 0, failed: 0}, fn review_id, acc ->
      # Like the TS loop: an enriched review counts as completed even if its translation fails afterwards.
      case enrich_review(tenant_id, review_id) do
        {:ok, result} ->
          acc = %{acc | completed: acc.completed + 1}

          case maybe_translate(tenant_id, review_id, result.language) do
            {:ok, _} -> acc
            {:error, error} -> failed(acc, review_id, error)
          end

        {:error, error} ->
          failed(acc, review_id, error)
      end
    end)
  end

  defp failed(acc, review_id, error) do
    Logger.warning("[worker] review enrichment failed for #{review_id}: #{inspect_error(error)}")
    %{acc | failed: acc.failed + 1}
  end

  defp maybe_translate(tenant_id, review_id, language) do
    if foreign_language?(language), do: translate_review_to(tenant_id, review_id, "German"), else: {:ok, nil}
  end

  @doc """
  Backtranslates up to `limit` (1–20, default 5) open drafts of foreign-language reviews into German.
  German/English drafts are filtered in the query, so they cannot starve the queue. Returns `%{completed, failed}`.
  """
  def process_draft_backtranslations(tenant_id, limit \\ 5) do
    tenant_id
    |> Candidates.drafts_needing_backtranslation(limit |> max(1) |> min(20))
    |> Enum.filter(fn {_id, language} -> foreign_language?(language) end)
    |> Enum.reduce(%{completed: 0, failed: 0}, fn {draft_id, _language}, acc ->
      case backtranslate_draft(tenant_id, draft_id, "German") do
        {:ok, _} ->
          %{acc | completed: acc.completed + 1}

        {:error, error} ->
          Logger.warning("[worker] backtranslation failed for #{draft_id}: #{inspect_error(error)}")
          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp inspect_error(%UserError{en: en}), do: en
  defp inspect_error(error), do: inspect(error)
end
