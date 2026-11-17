defmodule ReviewRelay.AI.Drafts do
  @moduledoc """
  AI drafts, translation and classification (owner: AI, port of the review part of `src/lib/openai.ts`).

  Draft prompt order (unchanged from the TS version): store, app, bundle id, version (+platform), rating, territory,
  redacted reviewer/title/body, structured app knowledge, brand rules, known-issue register, release notes, VoC
  context, accepted style rules, response memory, redacted human instruction, redacted previous draft. Drafts
  longer than the app's `response_max_chars` are rejected.
  """

  require Ash.Query

  alias ReviewRelay.AI.{
    BrandRules,
    DraftExplanations,
    Labels,
    OpenAI,
    Privacy,
    ResponseMemory,
    StyleLearning,
    Text,
    VocContext
  }

  alias ReviewRelay.Reviews.{App, ReleaseNote, Review}
  alias ReviewRelay.{Tenancy, UserError}

  @classification_instructions ~s(Classify this mobile app store review using only the supplied label slugs. Select every clearly applicable label, preferably 1 to 3. Use 'other' only if nothing else fits. Return ONLY a JSON array of slug strings, for example ["bug","performance"].)

  @doc """
  Generates a draft for a review (struct or id). Options: `:instruction`, `:previous_draft`, `:actor`.
  Returns `{:ok, %{body, model}}` or `{:error, %ReviewRelay.UserError{}}`.
  """
  def generate(tenant_id, review, opts \\ []) do
    with {:ok, review, app} <- review_context(tenant_id, review) do
      instruction = present(opts[:instruction])
      previous = present(opts[:previous_draft])
      redact = &safe_user_text(tenant_id, &1)

      input =
        [
          "Store: #{if review.source == "google_play", do: "Google Play", else: "Apple App Store"}",
          "App: #{app.name}",
          present(app.bundle_id) && "Bundle ID: #{app.bundle_id}",
          present(review.app_version) &&
            "App version: #{review.app_version}#{if present(review.platform), do: " (#{review.platform})", else: ""}",
          "Rating: #{review.rating}/5",
          present(review.territory) && "Territory: #{review.territory}",
          present(review.reviewer_nickname) && "Reviewer: #{redact.(review.reviewer_nickname)}",
          present(review.title) && "Review title: #{redact.(review.title)}",
          "Review body: #{present(redact.(review.body)) || "(no written text)"}",
          structured_app_context(app),
          BrandRules.context(tenant_id, app.id),
          VocContext.known_issue_register(tenant_id, app.id, review.app_version),
          release_notes_context(tenant_id, app.id, review.app_version),
          VocContext.for_review(tenant_id, review),
          StyleLearning.accepted_rules(tenant_id, app.id),
          ResponseMemory.context(tenant_id, review.id),
          instruction && "Human instruction:\n#{redact.(instruction)}",
          previous && "Previous draft to improve:\n#{redact.(previous)}"
        ]
        |> join_parts()

      operation = if previous, do: "draft_revision", else: "draft"
      settings = OpenAI.settings(tenant_id)
      instructions = (settings && present(settings.system_prompt)) || OpenAI.default_system_prompt()

      with {:ok, %{text: text, model: model} = result} <-
             OpenAI.respond(
               tenant_id,
               operation,
               %{model: model_for(app), instructions: instructions, input: input, max_output_tokens: 1200},
               app_id: app.id,
               review_id: review.id,
               user_id: actor_user_id(opts[:actor])
             ),
           :ok <- OpenAI.complete(result),
           :ok <-
             OpenAI.non_empty(text, "OpenAI hat einen leeren Entwurf geliefert.", "OpenAI returned an empty draft."),
           :ok <- check_length(text, app.response_max_chars) do
        {:ok, %{body: text, model: model}}
      end
    end
  end

  defp check_length(text, max) when is_integer(max) and max > 0 do
    if String.length(text) > max do
      {:error,
       UserError.new(
         "Die OpenAI-Antwort überschreitet das konfigurierte Maximum von #{max} Zeichen.",
         "OpenAI response exceeds configured maximum of #{max} characters."
       )}
    else
      :ok
    end
  end

  defp check_length(_text, _max), do: :ok

  @doc """
  Stored translation of a review (struct or id) into `target_language` ("German"/"English"), the
  `/api/reviews/integrations` action `translate_review` (`translateReviewTo`). Reuses an existing translation.
  Returns `{:ok, %ReviewRelay.AI.ReviewTranslation{}}` or `{:error, %UserError{}}`.
  """
  def translate_review_to(tenant_id, review, target_language \\ "German"),
    do: ReviewRelay.AI.Enrichment.translate_review_to(tenant_id, record_id(review), target_language)

  @doc """
  Stored back-translation of a draft (struct or id) for an internal reviewer (`backtranslateDraft`, kind
  `draft_backtranslation`). Reuses an existing one. Returns `{:ok, %ReviewRelay.AI.ReviewTranslation{}}` or
  `{:error, %UserError{}}`.
  """
  def backtranslate_draft(tenant_id, draft, target_language \\ "German"),
    do: ReviewRelay.AI.Enrichment.backtranslate_draft(tenant_id, record_id(draft), target_language)

  defp record_id(%{id: id}), do: id
  defp record_id(id), do: id

  @doc """
  Translates a review (struct or id) into German (`"de"`) or English (`"en"`) without storing it (operation
  `translation`, used by Telegram). Returns `{:ok, %{title: nil, body, language}}`.
  """
  def translate_review(tenant_id, review, target \\ "de") do
    language = if target in ["en", "English"], do: "English", else: "German"

    with {:ok, review, app} <- review_context(tenant_id, review) do
      source =
        join_lines([
          present(review.title) && "Title: #{safe_user_text(tenant_id, review.title)}",
          "Review: #{present(safe_user_text(tenant_id, review.body)) || "(no written text)"}"
        ])

      instructions =
        "Translate the app-store review faithfully into #{language}. Preserve the meaning and tone. Do not answer the review and do not add commentary. Return only the translation."

      with {:ok, %{text: text} = result} <-
             OpenAI.respond(
               tenant_id,
               "translation",
               %{model: model_for(app), instructions: instructions, input: source, max_output_tokens: 1400},
               app_id: app.id,
               review_id: review.id
             ),
           :ok <- OpenAI.complete(result),
           :ok <-
             OpenAI.non_empty(
               text,
               "OpenAI hat eine leere Übersetzung geliefert.",
               "OpenAI returned an empty translation."
             ) do
        {:ok, %{title: nil, body: text, language: if(language == "English", do: "en", else: "de")}}
      end
    end
  end

  @doc """
  Classifies a review (struct or id) into enabled label slugs (at most 5, only known slugs).
  Returns `{:ok, [slug]}` (empty without enabled labels) or `{:error, %ReviewRelay.UserError{}}`.
  """
  def classify(tenant_id, review) do
    with {:ok, review, app} <- review_context(tenant_id, review) do
      case Labels.enabled(tenant_id) do
        [] ->
          {:ok, []}

        labels ->
          label_list =
            Enum.map_join(labels, "\n", fn l ->
              "#{l.slug}: #{l.name}#{if present(l.description), do: " — #{l.description}", else: ""}"
            end)

          input =
            join_parts([
              "App: #{app.name}",
              "Rating: #{review.rating}/5",
              present(review.title) && "Title: #{safe_user_text(tenant_id, review.title)}",
              "Review: #{present(safe_user_text(tenant_id, review.body)) || "(no written text)"}",
              "Available labels:\n#{label_list}"
            ])

          with {:ok, %{text: raw}} <-
                 OpenAI.respond(
                   tenant_id,
                   "classification",
                   %{
                     model: model_for(app),
                     instructions: @classification_instructions,
                     input: input,
                     max_output_tokens: 300
                   },
                   app_id: app.id,
                   review_id: review.id
                 ),
               :ok <-
                 OpenAI.non_empty(
                   raw,
                   "OpenAI hat eine leere Klassifizierung geliefert.",
                   "OpenAI returned an empty classification."
                 ),
               {:ok, slugs} <- parse_classification(raw) do
            allowed = MapSet.new(labels, & &1.slug)

            {:ok,
             slugs |> Enum.map(&to_string/1) |> Enum.filter(&MapSet.member?(allowed, &1)) |> Enum.uniq() |> Enum.take(5)}
          end
      end
    end
  end

  @doc false
  def parse_classification(raw) do
    case Text.lenient_json(raw, "[", "]") do
      {:ok, list} when is_list(list) ->
        {:ok, Enum.reject(list, &(is_map(&1) or is_list(&1)))}

      _ ->
        {:error,
         UserError.new(
           "OpenAI hat eine ungültige Label-Klassifizierung geliefert.",
           "OpenAI returned an invalid label classification."
         )}
    end
  end

  @doc "Stores the deterministic draft explanation (facts used) for a draft (`%{id, review_id}`)."
  def store_draft_explanation(tenant_id, %{id: draft_id, review_id: review_id}) do
    DraftExplanations.store(tenant_id, draft_id, review_id)
    :ok
  end

  def store_draft_explanation(_tenant_id, _draft), do: :ok

  # -- context -------------------------------------------------------------------------------------------------------

  @doc false
  def review_context(tenant_id, review_id) when is_binary(review_id) do
    case Ash.get(Review, review_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %Review{} = review} -> review_context(tenant_id, review)
      _ -> {:error, UserError.new("Review nicht gefunden.", "Review not found.")}
    end
  end

  def review_context(tenant_id, %{app_id: app_id} = review) do
    with true <-
           OpenAI.configured?(tenant_id) ||
             {:error, UserError.new("OpenAI ist nicht eingerichtet.", "OpenAI is not configured.")},
         {:ok, %App{} = app} <- Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, review, app}
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, UserError.new("App nicht gefunden.", "App not found.")}
    end
  end

  @doc false
  def model_for(%{model_override: override}) do
    case present(override && String.trim(override)) do
      nil -> nil
      model -> model
    end
  end

  def model_for(_), do: nil

  defp structured_app_context(app) do
    rows =
      [
        present(app.support_email) && "Support email: #{app.support_email}",
        present(app.support_url) && "Support URL: #{app.support_url}",
        present(app.tone) && "Preferred tone: #{app.tone}",
        present(app.addressing) && "Preferred form of address: #{app.addressing}",
        present(app.known_issues) && "Known issues / current factual notes:\n#{app.known_issues}",
        present(app.allowed_claims) && "Allowed factual claims:\n#{app.allowed_claims}",
        present(app.forbidden_claims) && "Forbidden claims / things that must not be stated:\n#{app.forbidden_claims}",
        (is_integer(app.response_max_chars) and app.response_max_chars > 0) &&
          "Maximum response length: #{app.response_max_chars} characters",
        present(app.ai_prompt) && "Additional app-specific context / rules:\n#{app.ai_prompt}"
      ]
      |> Enum.filter(&is_binary/1)

    if rows == [], do: "", else: "Structured app knowledge:\n" <> Enum.join(rows, "\n\n")
  end

  @doc "Official release notes block (`releaseNotesContext`): notes of the version, else the 30 latest; at most 8."
  def release_notes_context(tenant_id, app_id, version) do
    opts = Tenancy.system_opts(tenant_id)

    rows =
      if present(version) do
        ReleaseNote
        |> Ash.Query.filter(app_id == ^app_id and version == ^version)
        |> Ash.Query.sort(locale: :asc)
        |> Ash.read!(opts)
      else
        ReleaseNote
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.read!(opts)
        |> Enum.sort_by(&{-unix(&1.released_at || &1.synced_at), &1.locale})
        |> Enum.take(30)
      end

    case Enum.take(rows, 8) do
      [] ->
        ""

      list ->
        "Official release notes (authoritative only for what they explicitly state):\n" <>
          Enum.map_join(list, "\n", &"- #{&1.source} #{&1.version} #{&1.locale}: #{&1.notes}")
    end
  end

  defp unix(nil), do: 0
  defp unix(%DateTime{} = dt), do: DateTime.to_unix(dt, :microsecond)

  defp safe_user_text(_tenant_id, value) when value in [nil, ""], do: ""
  defp safe_user_text(tenant_id, value), do: Privacy.redact_text(tenant_id, value)

  defp actor_user_id(%ReviewRelay.Actor{user_id: id}), do: id
  defp actor_user_id(_), do: nil

  defp join_parts(parts), do: parts |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.join("\n\n")
  defp join_lines(parts), do: parts |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.join("\n")

  defp present(value) when value in [nil, "", false], do: nil
  defp present(value), do: value
end
