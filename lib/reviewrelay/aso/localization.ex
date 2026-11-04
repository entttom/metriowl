defmodule ReviewRelay.ASO.Localization do
  @moduledoc """
  Localisation overview and suggestions. **Owner: ASO agent (4). Consumer: UI agent (tab "Lokalisierung").**
  Stub: empty overview (only the limits), suggestions not available.

  ## `overview/2` (`t:overview/0`)

  * `locales` – every stored listing: `%{store, locale, primary?, filled_fields, missing_fields, source}`
  * `missing` – locales the app should have a listing for but has none: the app's primary locale and the languages in
    which customers write reviews (`reason`: `"primary_locale"` | `"review_language"` | `"other_store"`), with the
    review count behind it as evidence (no estimates of market size)
  * `duplicates` – the same text in several locales of one store/field (`%{store, field, locales}`); identical
    text in a different language is usually a missing translation
  * `mismatches` – detected language of a text differs from the locale (`%{store, locale, field, detected_language,
    expected_language}`; heuristic, flagged as such)
  * `limits` – `%{store => ASO.Rules.limits(store)}` so the UI can show limits per field and store

  ## `suggest/5`

  Translation/localisation proposals for `fields` from `from_locale` to `to_locale` via the AI operation `aso_localize`.
  Same rules as `ASO.Suggestions`: proposals only, validated against the target store limits (a translation can be longer
  than the original), nothing is written to the store. Returns the stored suggestions (`kind: "ai"`).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.ASO.{Rules, Suggestions}
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @type locale_entry :: %{
          store: String.t(),
          locale: String.t(),
          primary?: boolean(),
          filled_fields: [String.t()],
          missing_fields: [String.t()],
          source: String.t()
        }

  @type overview :: %{
          locales: [locale_entry()],
          missing: [%{store: String.t(), locale: String.t(), reason: String.t(), review_count: non_neg_integer() | nil}],
          duplicates: [%{store: String.t(), field: String.t(), locales: [String.t()]}],
          mismatches: [
            %{
              store: String.t(),
              locale: String.t(),
              field: String.t(),
              detected_language: String.t(),
              expected_language: String.t()
            }
          ],
          limits: %{String.t() => %{String.t() => Rules.limit()}}
        }

  @doc "Localisation overview of an app."
  @spec overview(Actor.t(), String.t()) :: overview()
  def overview(_actor, _app_id) do
    %{
      locales: [],
      missing: [],
      duplicates: [],
      mismatches: [],
      limits: Map.new(Rules.stores(), &{&1, Rules.limits(&1)})
    }
  end

  @doc "Proposes translations of `fields` (editor rights; audited)."
  @spec suggest(Actor.t(), String.t(), String.t(), String.t(), [String.t()]) ::
          {:ok, [Suggestions.suggestion()]} | {:error, UserError.t()}
  def suggest(_actor, _app_id, _from_locale, _to_locale, _fields), do: Stub.not_available()
end
