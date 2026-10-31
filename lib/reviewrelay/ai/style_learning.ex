defmodule ReviewRelay.AI.StyleLearning do
  @moduledoc """
  Learned response style (port of `src/lib/style-learning.ts`). Compares the latest AI draft of a published review
  with the published text and suggests style rules per app: `prefer_concise` (published < 72 % of the draft length),
  `avoid_apology_formula`, `support_only_when_needed` and `restrained_exclamation`. Only accepted suggestions become
  prompt context. Every processed review gets the audit event `review.style_learning_processed`.
  """

  require Ash.Query

  alias ReviewRelay.AI.{Candidates, Feedback, ResponseStyleSuggestion}
  alias ReviewRelay.Reviews.ReviewDraft
  alias ReviewRelay.{Tenancy, UserError}

  @apology ~r/\b(sorry|apolog(?:y|ize)|entschuldig|bedauern|leid)\b/i
  @support ~r/\b(support|hilfe|kontakt|contact)\b/i

  @rules [
    {"prefer_concise",
     "Prefer noticeably shorter, more concise public responses when the same factual meaning can be preserved."},
    {"avoid_apology_formula", "Avoid generic apology formulas unless the specific situation clearly warrants one."},
    {"support_only_when_needed",
     "Do not add a generic support/contact invitation unless it is useful for resolving the review."},
    {"restrained_exclamation", "Use restrained punctuation and avoid unnecessary exclamation marks."}
  ]

  @doc "Processes up to `limit` (1–100, default 30) published reviews. Returns `%{processed, suggestions}`."
  def process(tenant_id, limit \\ 30) do
    opts = Tenancy.system_opts(tenant_id)

    tenant_id
    |> Candidates.style_learning_rows(limit |> max(1) |> min(100))
    |> Enum.reduce(%{processed: 0, suggestions: 0}, fn {review_id, app_id, final_body}, acc ->
      before = review_id |> latest_ai_body(opts) |> to_string() |> String.trim()
      after_text = final_body |> to_string() |> String.trim()

      changed = before != "" and after_text != "" and before != after_text

      found =
        if changed do
          keys = suggestion_keys(before, after_text)
          Enum.each(keys, &upsert(opts, app_id, &1, %{before: before, after: after_text}))
          length(keys)
        else
          0
        end

      ReviewRelay.Audit.log(tenant_id, "review.style_learning_processed",
        entity_type: "review",
        entity_id: review_id,
        actor: "worker",
        detail: Jason.encode!(%{changed: changed})
      )

      %{acc | processed: acc.processed + 1, suggestions: acc.suggestions + found}
    end)
  end

  @doc "Rule keys a draft → published edit supports (pure function)."
  def suggestion_keys(before, after_text) do
    [
      String.length(after_text) < String.length(before) * 0.72 && "prefer_concise",
      (Regex.match?(@apology, before) and not Regex.match?(@apology, after_text)) && "avoid_apology_formula",
      (Regex.match?(@support, before) and not Regex.match?(@support, after_text)) && "support_only_when_needed",
      exclamations(before) > exclamations(after_text) && "restrained_exclamation"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp exclamations(text), do: text |> String.graphemes() |> Enum.count(&(&1 == "!"))

  defp latest_ai_body(review_id, opts) do
    ReviewDraft
    |> Ash.Query.filter(review_id == ^review_id and fragment("? LIKE 'ai%'", source))
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.Query.select([:body])
    |> Ash.read_one!(opts)
    |> case do
      %{body: body} -> body
      _ -> nil
    end
  end

  defp upsert(opts, app_id, key, example) do
    {^key, suggestion} = List.keyfind(@rules, key, 0)
    example = %{before: String.slice(example.before, 0, 500), after: String.slice(example.after, 0, 500)}

    existing =
      ResponseStyleSuggestion
      |> Ash.Query.filter(app_id == ^app_id and key == ^key)
      |> Ash.read_one!(opts)

    case existing do
      %ResponseStyleSuggestion{} = row ->
        examples = (decode_examples(row.examples_json) ++ [example]) |> Enum.take(-5)

        row
        |> Ash.Changeset.for_update(:update, %{
          evidence_count: row.evidence_count + 1,
          examples_json: Jason.encode!(examples)
        })
        |> Ash.update!(opts)

      nil ->
        ResponseStyleSuggestion
        |> Ash.Changeset.for_create(:create, %{
          app_id: app_id,
          key: key,
          suggestion: suggestion,
          evidence_count: 1,
          status: "pending",
          examples_json: Jason.encode!([example])
        })
        |> Ash.create!(opts)
    end
  end

  defp decode_examples(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> list
      _ -> []
    end
  end

  @doc "All suggestions (pending, accepted, rejected; then evidence and recency) visible to the admin."
  def list(%ReviewRelay.Actor{} = actor) do
    ResponseStyleSuggestion
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.sort_by(fn s ->
      {status_rank(s.status), -s.evidence_count, -DateTime.to_unix(s.updated_at || DateTime.utc_now(), :microsecond)}
    end)
  end

  defp status_rank("pending"), do: 0
  defp status_rank("accepted"), do: 1
  defp status_rank(_), do: 2

  @doc """
  Accepts or rejects a suggestion (`style_decide`). Any status other than `accepted` rejects.
  Returns `{:ok, %Feedback{}}` or `{:error, %UserError{}}`.
  """
  def decide(%ReviewRelay.Actor{} = actor, id, status) do
    status = if status == "accepted", do: "accepted", else: "rejected"
    opts = Tenancy.opts(actor)

    case Ash.get(ResponseStyleSuggestion, to_string(id || ""), Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %ResponseStyleSuggestion{} = row} ->
        row
        |> Ash.Changeset.for_update(:update, %{status: status, decided_at: DateTime.utc_now()}, opts)
        |> Ash.update!(opts)

        ReviewRelay.Audit.log(actor.tenant_id, "style_suggestion.decided",
          entity_type: "style_suggestion",
          entity_id: row.id,
          actor: actor,
          detail: Jason.encode!(%{status: status})
        )

        {:ok,
         if(status == "accepted",
           do: Feedback.new("Stilregel übernommen.", "Style rule adopted."),
           else: Feedback.new("Stilvorschlag verworfen.", "Style suggestion discarded.")
         )}

      {:error, %Ash.Error.Forbidden{}} ->
        {:error,
         UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")}

      _ ->
        {:error, UserError.new("Stilvorschlag nicht gefunden.", "Style suggestion not found.")}
    end
  end

  @doc "Prompt block with the accepted rules of an app (top 20 by evidence; empty string when none)."
  def accepted_rules(tenant_id, app_id) do
    ResponseStyleSuggestion
    |> Ash.Query.filter(app_id == ^app_id and status == "accepted")
    |> Ash.Query.sort(evidence_count: :desc)
    |> Ash.Query.limit(20)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> case do
      [] -> ""
      rows -> "Approved learned style rules:\n" <> Enum.map_join(rows, "\n", &"- #{&1.suggestion}")
    end
  end
end
