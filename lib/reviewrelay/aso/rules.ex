defmodule ReviewRelay.ASO.Rules do
  @moduledoc """
  Rule-based store listing analysis (no AI, no database, no network). **Owner: ASO agent (4). Consumers:
  `ASO.Analyses`, `ASO.Suggestions` (re-validates every suggestion), `ASO.Localization`, UI agent.**
  `limits/1` and `validate_field/4` are final in their basic form; `analyze/2` is a stub returning an empty analysis.

  ## Listing map (input)

  Atom keys, all optional strings: `name`, `subtitle`, `description`, `keywords`, `promotional_text`, `whats_new`,
  `short_description`, `marketing_url`, `support_url`, plus `store` (`"apple"` | `"google_play"`) and `locale`
  (e.g. `"de-DE"`). A missing key and an empty string both mean "not filled".

  ## Analysis result (`t:analysis/0`)

  * `score` – integer 0..100, or `nil` when nothing could be evaluated (stub). The score is a transparent sum of rule
    penalties, never a prediction of rankings or downloads.
  * `findings` – `[t:finding/0]`
  * `stats` – facts the UI may show: per field `%{length:, bytes:, limit:, unit:}` under `"fields"`, plus rule-specific
    counters (`"keyword_count"`, `"wasted_bytes"`, `"words"`, ...)

  ## Findings

  Every finding has a **stable `id`** (e.g. `"limit_exceeded"`, `"empty_field"`, `"keywords_duplicate_of_title"`,
  `"keywords_space_after_comma"`, `"keywords_plural_singular"`, `"title_stuffing"`, `"subtitle_repeats_title"`,
  `"description_short_first_paragraph"`, `"description_long_sentences"`, `"all_caps"`, `"special_characters"`,
  `"prohibited_claim"`, `"competitor_or_store_name"`, `"price_or_promotion_term"`, `"locale_missing"`,
  `"locale_identical_text"`, `"language_mismatch"`), a `severity` (`"info"`, `"warning"`, `"error"`; `"error"` = the
  store would reject or truncate), the `field` (`nil` for listing-wide findings) and a German and an English
  message. `data` holds the numbers behind the message (`%{"length" => 34, "limit" => 30}`), `locale` the locale
  analysed. Findings are advice for a human; nothing is changed in the store.

  ## Limits (`limits/1`)

  | store | field | limit |
  |---|---|---|
  | apple | `name`, `subtitle` | 30 characters |
  | apple | `keywords` | 100 **bytes** (each keyword longer than 2 characters, comma separated, no spaces) |
  | apple | `promotional_text` | 170 characters |
  | apple | `description`, `whats_new` | 4000 characters |
  | google_play | `name` (title) | 30 characters |
  | google_play | `short_description` | 80 characters |
  | google_play | `description` | 4000 characters |

  Values come from the contract (`docs/inventory/sales.md`); the ASO agent verifies the Google Play numbers against the
  current documentation and extends the table.
  """

  @type store :: String.t()
  @type field :: String.t()
  @type unit :: :chars | :bytes
  @type limit :: %{max: pos_integer(), unit: unit()}

  @type finding :: %{
          id: String.t(),
          severity: String.t(),
          field: field() | nil,
          locale: String.t() | nil,
          message_de: String.t(),
          message_en: String.t(),
          data: map()
        }

  @type analysis :: %{score: 0..100 | nil, findings: [finding()], stats: map()}

  @type listing :: %{
          optional(:store) => store(),
          optional(:locale) => String.t(),
          optional(:name) => String.t() | nil,
          optional(:subtitle) => String.t() | nil,
          optional(:description) => String.t() | nil,
          optional(:keywords) => String.t() | nil,
          optional(:promotional_text) => String.t() | nil,
          optional(:whats_new) => String.t() | nil,
          optional(:short_description) => String.t() | nil,
          optional(:marketing_url) => String.t() | nil,
          optional(:support_url) => String.t() | nil
        }

  @typedoc """
  `store` (default from the listing), `locale`, `siblings` (other locales' listing maps of the same app and store,
  for the identical-text check), `forbidden_terms` (extra terms such as competitor names), `primary_locale`.
  """
  @type opts :: [
          store: store(),
          locale: String.t(),
          siblings: [listing()],
          forbidden_terms: [String.t()],
          primary_locale: String.t()
        ]

  @limits %{
    "apple" => %{
      "name" => %{max: 30, unit: :chars},
      "subtitle" => %{max: 30, unit: :chars},
      "keywords" => %{max: 100, unit: :bytes},
      "promotional_text" => %{max: 170, unit: :chars},
      "description" => %{max: 4000, unit: :chars},
      "whats_new" => %{max: 4000, unit: :chars}
    },
    "google_play" => %{
      "name" => %{max: 30, unit: :chars},
      "short_description" => %{max: 80, unit: :chars},
      "description" => %{max: 4000, unit: :chars}
    }
  }

  @doc "Stores with limits."
  @spec stores() :: [store()]
  def stores, do: Map.keys(@limits)

  @doc """
  Field limits of a store (`%{field => %{max:, unit:}}`); `%{}` for an unknown store.

      iex> ReviewRelay.ASO.Rules.limits("apple")["keywords"]
      %{max: 100, unit: :bytes}
      iex> ReviewRelay.ASO.Rules.limits("nope")
      %{}
  """
  @spec limits(store()) :: %{field() => limit()}
  def limits(store), do: Map.get(@limits, store, %{})

  @doc "Fields the store supports, in display order."
  @spec fields(store()) :: [field()]
  def fields("apple"), do: ~w(name subtitle keywords promotional_text description whats_new)
  def fields("google_play"), do: ~w(name short_description description)
  def fields(_), do: []

  @doc """
  Analyses a listing. Stub: no findings and `score: nil` (nothing evaluated – no score is invented).
  """
  @spec analyze(listing(), opts()) :: analysis()
  def analyze(_listing, _opts \\ []), do: %{score: nil, findings: [], stats: %{"fields" => %{}}}

  @doc """
  Checks one text against the store's limit of the field: characters or bytes (UTF-8), as the store counts. Returns
  `[]` when it fits or the field has no limit, otherwise one `"limit_exceeded"` finding (severity `"error"`). The
  ASO agent extends it with the content rules (prohibited claims, keyword rules, ...); `ASO.Suggestions` calls it for
  every suggested text.

      iex> [f] = ReviewRelay.ASO.Rules.validate_field("apple", "name", String.duplicate("a", 31))
      iex> {f.id, f.severity, f.data}
      {"limit_exceeded", "error", %{"length" => 31, "limit" => 30, "unit" => "chars"}}
      iex> ReviewRelay.ASO.Rules.validate_field("apple", "keywords", "tracker,fitness")
      []
  """
  @spec validate_field(store(), field(), String.t() | nil, keyword()) :: [finding()]
  def validate_field(store, field, text, opts \\ []) do
    with %{max: max, unit: unit} <- Map.get(limits(store), field),
         text when is_binary(text) <- text,
         size when size > max <- measure(text, unit) do
      [
        %{
          id: "limit_exceeded",
          severity: "error",
          field: field,
          locale: opts[:locale],
          message_de: "Das Feld überschreitet das Limit von #{max} #{unit_de(unit)} (aktuell #{size}).",
          message_en: "The field exceeds the limit of #{max} #{unit_en(unit)} (currently #{size}).",
          data: %{"length" => size, "limit" => max, "unit" => Atom.to_string(unit)}
        }
      ]
    else
      _ -> []
    end
  end

  @doc """
  Size of a text in the unit of its limit (`:chars` = Unicode graphemes, `:bytes` = UTF-8 bytes).

      iex> ReviewRelay.ASO.Rules.measure("Größe", :chars)
      5
      iex> ReviewRelay.ASO.Rules.measure("Größe", :bytes)
      7
  """
  @spec measure(String.t(), unit()) :: non_neg_integer()
  def measure(text, :bytes), do: byte_size(text)
  def measure(text, :chars), do: String.length(text)

  defp unit_de(:bytes), do: "Bytes"
  defp unit_de(:chars), do: "Zeichen"
  defp unit_en(:bytes), do: "bytes"
  defp unit_en(:chars), do: "characters"
end
