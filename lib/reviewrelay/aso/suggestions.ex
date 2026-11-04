defmodule ReviewRelay.ASO.Suggestions do
  @moduledoc """
  AI and rule suggestions for listing fields (`AsoSuggestion`). **Owner: ASO agent (4). Consumer: UI agent (tab
  "Vorschläge").** Stub: no suggestions; generation is not available.

  ## Hard rules

  * A suggestion is a **proposal shown for review**. Nothing is ever written to the store. "accepted" only means
    "the user will apply it manually in the store".
  * AI operation `aso_suggest` via `ReviewRelay.AI.OpenAI.respond/4` after `OpenAI.configured?/1`; all user text passes
    `AI.Privacy.redact_text/2`; the prompt contains only verified facts (current listing, expected/unsupported
    capabilities, top feature terms from reviews, supported platforms) and forbids promoting unlisted functions,
    unverifiable superlatives, competitor names and price claims. Output is JSON, parsed leniently.
  * **Every** suggestion (AI or rule) is re-validated with `ASO.Rules.validate_field/4` (and the content rules):
    limits, bytes, forbidden terms. Invalid ones are stored and shown **with their violations**, not hidden
    (`checks.valid? == false`).
  * Demo mode: `DemoResponder` answers, no outbound request.

  ## Shapes

  `t:checks/0` – result of the validation: `valid?`, `length`, `bytes`, `limit` (`nil` for fields without limit),
  `unit` (`"chars"` / `"bytes"`), `violations` (`[ASO.Rules.finding()]`).
  `t:comparison/0` – result of `compare/1` for the side-by-side view.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.ASO.Rules
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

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

  @typedoc "Diff segments: `{:eq | :del | :ins, text}` (stub: whole-text replacement; the owner may diff by word)."
  @type comparison :: %{
          field: String.t(),
          current_text: String.t() | nil,
          suggested_text: String.t(),
          current: %{length: non_neg_integer(), bytes: non_neg_integer()},
          suggested: %{length: non_neg_integer(), bytes: non_neg_integer()},
          limit: pos_integer() | nil,
          unit: String.t() | nil,
          diff: [{:eq | :del | :ins, String.t()}],
          checks: checks() | nil
        }

  @type list_opts :: [
          store: String.t(),
          locale: String.t(),
          field: String.t(),
          status: String.t(),
          limit: pos_integer()
        ]

  @doc "Generates suggestions for `fields` of one listing (needs editor rights; audited `aso.suggestions_generated`)."
  @spec generate(Actor.t(), String.t(), String.t(), String.t(), [String.t()], keyword()) ::
          {:ok, [suggestion()]} | {:error, UserError.t()}
  def generate(_actor, _app_id, _store, _locale, _fields, _opts \\ []), do: Stub.not_available()

  @doc "Stored suggestions, newest first. Stub: `[]`."
  @spec list(Actor.t(), String.t(), list_opts()) :: [suggestion()]
  def list(_actor, _app_id, _opts \\ []), do: []

  @doc "Accepts or dismisses a suggestion (editor; audited `aso.suggestion_decided`)."
  @spec decide(Actor.t(), String.t(), :accepted | :dismissed) :: {:ok, suggestion()} | {:error, UserError.t()}
  def decide(_actor, _id, _decision), do: Stub.not_available()

  @doc """
  Side-by-side comparison of the current and the suggested text (pure; lengths and bytes are exact).

      iex> c = ReviewRelay.ASO.Suggestions.compare(%{field: "name", store: "apple", current_text: "Foo", suggested_text: "Foo Pro"})
      iex> {c.current.length, c.suggested.length, c.limit, c.diff}
      {3, 7, 30, [del: "Foo", ins: "Foo Pro"]}
  """
  @spec compare(map()) :: comparison()
  def compare(%{field: field, suggested_text: suggested} = suggestion) do
    current = Map.get(suggestion, :current_text)
    limit = suggestion |> Map.get(:store) |> Rules.limits() |> Map.get(field)

    %{
      field: field,
      current_text: current,
      suggested_text: suggested,
      current: sizes(current),
      suggested: sizes(suggested),
      limit: limit && limit.max,
      unit: limit && Atom.to_string(limit.unit),
      diff: diff(current, suggested),
      checks: Map.get(suggestion, :checks)
    }
  end

  defp sizes(text) when is_binary(text), do: %{length: String.length(text), bytes: byte_size(text)}
  defp sizes(_), do: %{length: 0, bytes: 0}

  defp diff(same, same) when is_binary(same), do: [eq: same]
  defp diff(current, suggested) when is_binary(current) and current != "", do: [del: current, ins: suggested]
  defp diff(_current, suggested), do: [ins: suggested]
end
