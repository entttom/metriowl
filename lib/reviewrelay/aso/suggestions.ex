defmodule ReviewRelay.ASO.Suggestions do
  @moduledoc """
  AI suggestions for listing fields (`AsoSuggestion`). **Owner: ASO agent (4). Consumer: UI agent (tab
  "Vorschläge").**

  ## Hard rules

  * A suggestion is a **proposal shown for review**. Nothing is ever written to the store. "accepted" only means
    "the user will apply it manually in the store" (audited as `aso.suggestion_decided`).
  * AI operation `aso_suggest` via `ReviewRelay.AI.OpenAI.respond/4` (through `ASO.AIClient`) after `configured?/1`; all
    user text passes `AI.Privacy.redact_text/2`; the prompt contains only verified facts (current listing,
    expected/unsupported capabilities, review vocabulary, supported platform) and forbids promoting unlisted functions,
    unverifiable superlatives, competitor names and price claims. Output is JSON, parsed leniently.
  * **Every** suggestion is re-validated with `ASO.Rules.validate_field/4` (limits in characters and bytes, content
    rules) plus unsupported-feature, brand and identical-text checks (`ASO.SuggestionEngine`). Invalid ones are
    stored and shown **with their violations** (`checks.valid? == false`), not hidden.
  * Budget and provider errors of the AI surface as `UserError`s. Demo mode: `DemoResponder` answers, no outbound
    request.

  ## Shapes

  `t:checks/0` – result of the validation: `valid?`, `length`, `bytes`, `limit` (`nil` for fields without limit),
  `unit` (`"chars"` / `"bytes"`), `violations` (`[ASO.Rules.finding()]`).
  `t:comparison/0` – result of `compare/2` for the side-by-side view (word diff, sizes, rule scores before and after).
  """

  require Ash.Query

  alias ReviewRelay.{Actor, UserError}
  alias ReviewRelay.ASO.{Access, AsoSuggestion, Diff, Listings, Rules, SuggestionEngine}

  @type checks :: %{
          valid?: boolean(),
          length: non_neg_integer(),
          bytes: non_neg_integer(),
          limit: pos_integer() | nil,
          unit: String.t() | nil,
          violations: [Rules.finding()]
        }

  @type suggestion :: %{
          id: String.t(),
          app_id: String.t(),
          store: String.t(),
          locale: String.t(),
          field: String.t(),
          kind: String.t(),
          current_text: String.t() | nil,
          suggested_text: String.t(),
          rationale: String.t() | nil,
          checks: checks(),
          status: String.t(),
          model: String.t() | nil,
          listing_hash: String.t() | nil,
          requested_by: String.t() | nil,
          decided_by: String.t() | nil,
          decided_at: DateTime.t() | nil,
          created_at: DateTime.t()
        }

  @typedoc "Diff segments: `{:eq | :del | :ins, text}` by word; scores are `ASO.Rules` scores (`nil` when not computable)."
  @type comparison :: %{
          field: String.t(),
          current_text: String.t() | nil,
          suggested_text: String.t(),
          current: %{length: non_neg_integer(), bytes: non_neg_integer()},
          suggested: %{length: non_neg_integer(), bytes: non_neg_integer()},
          limit: pos_integer() | nil,
          unit: String.t() | nil,
          diff: [{:eq | :del | :ins, String.t()}],
          checks: checks() | nil,
          score_before: non_neg_integer() | nil,
          score_after: non_neg_integer() | nil,
          findings_before: non_neg_integer(),
          findings_after: non_neg_integer()
        }

  @type list_opts :: [
          store: String.t(),
          locale: String.t(),
          field: String.t(),
          status: String.t(),
          limit: pos_integer()
        ]

  @instructions """
  You write proposals for the app store listing texts of ONE app. A human reviews every proposal; nothing is published automatically.
  Rules you must follow:
  - Use ONLY the facts given. Do not invent functions, numbers, awards, prices, user counts or integrations.
  - Never mention, imply or promise anything listed as NOT supported.
  - No unverifiable superlatives or rankings (best, #1, number one, top, leading), no price or promotion terms (free, sale, discount), no competitor, store or platform names, no emoji, no ALL CAPS words.
  - Keep the brand name of the app unchanged.
  - Respect the character limits (the keywords field is limited in UTF-8 bytes: comma-separated terms, no spaces after commas, terms longer than 2 characters, no repetition of words that are already in the name or subtitle).
  - Write in the language of the locale. Use the customers' vocabulary where it matches a verified capability.
  - Answer with JSON only: {"suggestions":[{"field":"<field>","text":"<proposed text>","rationale":"<one short sentence why>"}]}
  """

  # ------------------------------------------------------------------------------------------------ generate

  @doc "Generates suggestions for `fields` of one listing (needs editor rights; audited `aso.suggestions_generated`). Options: `variants` (1..3, default 2), `forbidden_terms`."
  @spec generate(Actor.t(), String.t(), String.t(), String.t(), [String.t()], keyword()) ::
          {:ok, [suggestion()]} | {:error, UserError.t()}
  def generate(actor, app_id, store, locale, fields, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor),
         :ok <- validate_store(store),
         {:ok, locale} <- validate_locale(locale),
         {:ok, fields} <- validate_fields(store, fields) do
      ctx = SuggestionEngine.context(actor, tenant_id, app, store, locale, opts)

      prompt = %{
        instructions: @instructions,
        input:
          SuggestionEngine.facts(ctx, fields) <>
            "\n\nPropose texts for these fields: " <>
            Enum.join(fields, ", ") <> ". Give #{Keyword.get(opts, :variants, 2)} variant(s) per field.",
        max_output_tokens: max_tokens(fields)
      }

      SuggestionEngine.run(ctx, fields, "aso_suggest", prompt, Keyword.take(opts, [:variants]))
    end
  end

  defp tenant(actor) do
    case Access.tenant_id(actor) do
      {:ok, id} -> {:ok, id}
      :error -> Access.forbidden()
    end
  end

  @doc false
  def validate_store(store) do
    if store in Rules.stores(), do: :ok, else: {:error, UserError.new("Unbekannter Store.", "Unknown store.")}
  end

  @doc false
  def validate_locale(locale) when is_binary(locale) do
    normalized = locale |> String.trim() |> String.replace("_", "-")

    if Regex.match?(~r/\A[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,3}\z/, normalized),
      do: {:ok, normalized},
      else: {:error, UserError.new("Ungültige Sprache.", "Invalid locale.")}
  end

  def validate_locale(_), do: validate_locale("")

  @doc false
  def validate_fields(store, fields) when is_list(fields) do
    supported = Rules.fields(store)
    fields = fields |> Enum.filter(&is_binary/1) |> Enum.uniq()

    cond do
      fields == [] ->
        {:error, UserError.new("Bitte mindestens ein Feld wählen.", "Please choose at least one field.")}

      Enum.any?(fields, &(&1 not in supported)) ->
        {:error,
         UserError.new(
           "Mindestens ein Feld gibt es in diesem Store nicht.",
           "At least one field does not exist in this store."
         )}

      true ->
        {:ok, Enum.sort_by(fields, &Enum.find_index(supported, fn field -> field == &1 end))}
    end
  end

  def validate_fields(_store, _fields), do: validate_fields("apple", [])

  defp max_tokens(fields), do: if("description" in fields or "whats_new" in fields, do: 3000, else: 1200)

  # ------------------------------------------------------------------------------------------------ read

  @doc "Stored suggestions, newest first (empty for inaccessible apps)."
  @spec list(Actor.t(), String.t(), list_opts()) :: [suggestion()]
  def list(actor, app_id, opts \\ []) do
    case Access.read_opts(actor) do
      nil ->
        []

      ash ->
        AsoSuggestion
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.Query.sort(created_at: :desc, id: :desc)
        |> filter(:store, opts[:store])
        |> filter(:locale, opts[:locale])
        |> filter(:field, opts[:field])
        |> filter(:status, opts[:status])
        |> Ash.Query.limit(Keyword.get(opts, :limit, 100))
        |> Ash.read!(ash)
        |> Enum.map(&SuggestionEngine.to_map/1)
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  defp filter(query, _attribute, nil), do: query
  defp filter(query, attribute, value), do: Ash.Query.do_filter(query, [{attribute, value}])

  # ------------------------------------------------------------------------------------------------ decide

  @doc "Accepts or dismisses a suggestion (editor with access to the app; audited `aso.suggestion_decided`)."
  @spec decide(Actor.t(), String.t(), :accepted | :dismissed) :: {:ok, suggestion()} | {:error, UserError.t()}
  def decide(actor, id, decision) when decision in [:accepted, :dismissed] do
    with ash when is_list(ash) <- Access.read_opts(actor) || Access.forbidden(),
         {:ok, %AsoSuggestion{} = row} <- fetch(id, ash),
         :ok <- Access.require_editor(actor),
         :ok <- acceptable(row, decision),
         {:ok, tenant_id} <- tenant(actor) do
      case row |> Ash.Changeset.for_update(:decide, %{status: Atom.to_string(decision)}) |> Ash.update(ash) do
        {:ok, updated} ->
          Access.audit(tenant_id, "aso.suggestion_decided",
            entity_type: "aso_suggestion",
            entity_id: updated.id,
            detail: %{decision: decision, field: updated.field, store: updated.store, locale: updated.locale},
            actor: actor
          )

          {:ok, SuggestionEngine.to_map(updated)}

        {:error, _} ->
          Access.forbidden()
      end
    end
  end

  def decide(_actor, _id, _decision), do: {:error, UserError.new("Ungültige Entscheidung.", "Invalid decision.")}

  # A proposal that violates the rules (limits, prohibited claims, unsupported features …) can only be dismissed.
  defp acceptable(row, :accepted) do
    if SuggestionEngine.to_map(row).checks.valid?,
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Ein Vorschlag, der gegen die Regeln verstößt, kann nicht angenommen werden.",
           "A suggestion that violates the rules cannot be accepted."
         )}
  end

  defp acceptable(_row, _decision), do: :ok

  defp fetch(id, ash) when is_binary(id) do
    case Ash.get(AsoSuggestion, id, Keyword.put(ash, :not_found_error?, false)) do
      {:ok, %AsoSuggestion{} = row} -> {:ok, row}
      _ -> {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}
    end
  end

  defp fetch(_id, _ash), do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}

  # ------------------------------------------------------------------------------------------------ compare

  @doc """
  Side-by-side comparison of the current and the suggested text (pure; lengths and bytes are exact, the diff is by
  word). Options: `listing` – the current listing (rules map) for the rule scores before and after; without it the
  scores are computed from the compared field alone, which still shows the direction of the change.

      iex> c = ReviewRelay.ASO.Suggestions.compare(%{field: "name", store: "apple", current_text: "Foo", suggested_text: "Foo Pro"})
      iex> {c.current.length, c.suggested.length, c.limit, c.diff}
      {3, 7, 30, [eq: "Foo", ins: " Pro"]}
  """
  @spec compare(map(), keyword()) :: comparison()
  def compare(%{field: field, suggested_text: suggested} = suggestion, opts \\ []) do
    current = Map.get(suggestion, :current_text)
    store = Map.get(suggestion, :store)
    limit = store |> Rules.limits() |> Map.get(field)
    {before_analysis, after_analysis} = analyses(suggestion, opts[:listing])

    %{
      field: field,
      current_text: current,
      suggested_text: suggested,
      current: sizes(current),
      suggested: sizes(suggested),
      limit: limit && limit.max,
      unit: limit && Atom.to_string(limit.unit),
      diff: Diff.words(current, suggested),
      checks: Map.get(suggestion, :checks),
      score_before: before_analysis && before_analysis.score,
      score_after: after_analysis && after_analysis.score,
      findings_before: count(before_analysis),
      findings_after: count(after_analysis)
    }
  end

  defp count(nil), do: 0
  defp count(analysis), do: length(analysis.findings)

  defp analyses(%{field: field} = suggestion, listing) do
    store = Map.get(suggestion, :store)

    if store in Rules.stores() and field in Rules.all_fields() do
      key = String.to_existing_atom(field)
      base = Map.merge(listing || %{}, %{store: store, locale: Map.get(suggestion, :locale)})
      opts = [store: store, locale: Map.get(suggestion, :locale)]

      {Rules.analyze(Map.put(base, key, Map.get(suggestion, :current_text)), opts),
       Rules.analyze(Map.put(base, key, suggestion.suggested_text), opts)}
    else
      {nil, nil}
    end
  end

  defp sizes(text) when is_binary(text), do: %{length: String.length(text), bytes: byte_size(text)}
  defp sizes(_), do: %{length: 0, bytes: 0}

  @doc "Compares a stored suggestion with the current listing of the app (rules map from `ASO.Listings.rules_map/1`)."
  @spec compare_with_listing(suggestion(), map() | nil) :: comparison()
  def compare_with_listing(suggestion, listing) do
    compare(suggestion, listing: listing && Listings.rules_map(listing))
  end
end
