defmodule ReviewRelay.ASO.Rules do
  @moduledoc """
  Rule-based store listing analysis (no AI, no database, no network). **Owner: ASO agent (4). Consumers:
  `ASO.Analyses`, `ASO.Suggestions` (re-validates every suggestion), `ASO.Localization`, UI agent.**

  ## Listing map (input)

  Atom keys, all optional strings: `name`, `subtitle`, `description`, `keywords`, `promotional_text`, `whats_new`,
  `short_description`, `marketing_url`, `support_url`, plus `store` (`"apple"` | `"google_play"`) and `locale`
  (e.g. `"de-DE"`). A missing key and an empty string both mean "not filled". Texts are trimmed.

  ## Analysis result (`t:analysis/0`)

  * `score` – integer 0..100, or `nil` for an unknown store (nothing could be evaluated). **Score definition:**
    `100 - Σ penalty(finding)` clamped to 0..100, with penalty error = 15, warning = 6, info = 1 points; every
    finding counts once (one finding per rule and field). A listing in which no field is filled scores 0. The score is
    a transparent sum of rule penalties, never a prediction of rankings or downloads.
  * `findings` – `[t:finding/0]`, most serious first, deterministic order.
  * `stats` – facts the UI may show: per field `%{"length", "bytes", "limit", "unit", "filled"}` under `"fields"`,
    plus rule-specific counters (`"keyword_count"`, `"wasted_bytes"`, `"free_bytes"`, `"words"`, `"sentences"`,
    `"average_sentence_words"`, `"reading_ease"`, `"first_paragraph_length"`, `"language"`).

  ## Findings

  Every finding has a **stable `id`**, a `severity` (`"error"` = the store would reject or truncate, `"warning"`,
  `"info"`), the `field` (`nil` for listing-wide findings), a German and an English message (`message_de`,
  `message_en`), an optional advice (`hint_de`, `hint_en`) and `data` with the numbers behind the message. Findings
  are advice for a human; nothing is changed in the store.

  | id | meaning |
  |---|---|
  | `empty_field` | field not filled (error: name, description, short description; warning: subtitle, keywords; info: promotional text, what's new) |
  | `limit_exceeded` | longer than the store limit (characters, keywords: UTF-8 bytes) |
  | `near_limit` | at least 90 % of a short field's limit is used (translations may overflow) |
  | `field_underused` | subtitle / short description uses less than half of its limit |
  | `keywords_space_after_comma`, `keywords_empty_term`, `keywords_duplicate`, `keywords_duplicate_of_title`, `keywords_duplicate_of_subtitle`, `keywords_plural_singular`, `keywords_short_term`, `keywords_generic_term`, `keywords_unused_bytes` | wasted or unused bytes in the Apple keyword field |
  | `title_stuffing`, `title_repeated_term` | keyword-list-like or repetitive name |
  | `subtitle_repeats_title`, `short_description_repeats_title` | the second line repeats the name |
  | `all_caps`, `emoji`, `special_characters`, `url_in_text` | style problems per field |
  | `prohibited_claim`, `price_or_promotion_term`, `competitor_or_store_name` | claims the stores do not allow or that cannot be verified |
  | `description_too_short`, `description_short_first_paragraph`, `description_long_first_paragraph`, `description_long_sentences`, `description_low_readability`, `description_repetition`, `description_no_structure` | description structure and readability |
  | `language_mismatch` | the text does not look like the language of the locale (heuristic) |
  | `locale_identical_text` | the same text stands in a locale of another language |
  | `locale_missing` | (`analyze_set/2`) the primary locale or a review language has no listing |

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

  Values come from the contract (`docs/inventory/sales.md`, checked 2026-11-04 against the store documentation as far
  as available offline); `Rules.limits/1` is the single place to adjust them.
  """

  alias ReviewRelay.ASO.{Language, Text}
  alias ReviewRelay.ASO.Rules.{Claims, Copy, Finding, Keywords}

  @type store :: String.t()
  @type field :: String.t()
  @type unit :: :chars | :bytes
  @type limit :: %{max: pos_integer(), unit: unit()}
  @type finding :: Finding.t()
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

  @all_fields ~w(name subtitle description keywords promotional_text whats_new short_description marketing_url support_url)
  @text_fields ~w(name subtitle description keywords promotional_text whats_new short_description)
  @near_limit_fields ~w(name subtitle short_description promotional_text)
  @underused %{"subtitle" => 0.5, "short_description" => 0.4}

  @empty_severity %{
    "name" => "error",
    "description" => "error",
    "short_description" => "error",
    "subtitle" => "warning",
    "keywords" => "warning",
    "promotional_text" => "info",
    "whats_new" => "info"
  }

  @field_names %{
    "name" => {"Name", "name"},
    "subtitle" => {"Untertitel", "subtitle"},
    "description" => {"Beschreibung", "description"},
    "keywords" => {"Keywords", "keywords"},
    "promotional_text" => {"Werbetext", "promotional text"},
    "whats_new" => {"Neuigkeiten", "what's new"},
    "short_description" => {"Kurzbeschreibung", "short description"}
  }

  @default_locales %{
    "de" => "de-DE",
    "en" => "en-US",
    "fr" => "fr-FR",
    "es" => "es-ES",
    "it" => "it",
    "pt" => "pt-BR",
    "nl" => "nl-NL"
  }

  @doc "Stores with limits."
  @spec stores() :: [store()]
  def stores, do: @limits |> Map.keys() |> Enum.sort()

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

  @doc "Every text field name the listing map knows (all stores, display order irrelevant)."
  @spec all_fields() :: [field()]
  def all_fields, do: @all_fields

  @doc "Display name of a field as `{de, en}`."
  @spec field_name(field()) :: {String.t(), String.t()}
  def field_name(field), do: Map.get(@field_names, field, {field, field})

  @doc ~S|The usual locale tag for a language code ("de" gives "de-DE"), or the code itself.|
  @spec default_locale(String.t()) :: String.t()
  def default_locale(language), do: Map.get(@default_locales, language, language)

  @doc "Normalises a listing map: atom keys of the known fields, texts trimmed (control characters removed), blank as `nil`."
  @spec normalize(map() | nil) :: listing()
  def normalize(nil), do: %{}

  def normalize(listing) when is_map(listing) do
    base = Map.take(listing, [:store, :locale])

    Enum.reduce(@all_fields, base, fn field, acc ->
      key = String.to_existing_atom(field)
      value = Map.get(listing, key, Map.get(listing, field))
      Map.put(acc, key, clean(value))
    end)
  end

  defp clean(value) when is_binary(value) do
    case value
         |> String.replace(~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}]/u, "")
         |> String.trim() do
      "" -> nil
      text -> text
    end
  end

  defp clean(_), do: nil

  # ------------------------------------------------------------------------------------------------ analysis

  @doc """
  Analyses a listing (see the moduledoc for the result and the score). Pure and idempotent: the same input gives the
  same output.
  """
  @spec analyze(listing(), opts()) :: analysis()
  def analyze(listing, opts \\ []) do
    listing = normalize(listing)
    store = Keyword.get(opts, :store) || Map.get(listing, :store)

    if Map.has_key?(@limits, store) do
      ctx = context(listing, store, opts)
      {findings, extra_stats} = collect(ctx)
      findings = sort(findings)
      %{score: score(ctx, findings), findings: findings, stats: stats(ctx, findings, extra_stats)}
    else
      %{score: nil, findings: [], stats: %{"fields" => %{}}}
    end
  end

  defp context(listing, store, opts) do
    locale = Keyword.get(opts, :locale) || Map.get(listing, :locale)
    expected = Text.language_of(locale)

    %{
      store: store,
      locale: locale,
      expected: expected,
      lang: expected || Language.detect_code(listing[:description]),
      listing: listing,
      siblings: Keyword.get(opts, :siblings, []),
      forbidden_terms: Keyword.get(opts, :forbidden_terms, [])
    }
  end

  defp collect(ctx) do
    fields = fields(ctx.store)
    {keyword_findings, keyword_stats} = if ctx.store == "apple", do: Keywords.check(ctx), else: {[], %{}}
    {description_findings, description_stats} = Copy.description(ctx)

    findings =
      Enum.flat_map(fields, &field_findings(ctx, &1)) ++
        keyword_findings ++
        Copy.title(ctx) ++
        Copy.repeats_title(ctx) ++
        description_findings ++
        Copy.language(ctx) ++
        Copy.identical(ctx)

    {findings, Map.merge(keyword_stats, description_stats)}
  end

  defp field_findings(ctx, field) do
    text = Map.get(ctx.listing, String.to_existing_atom(field))

    if text == nil do
      [empty_field(ctx, field)]
    else
      limit_findings(ctx, field, text) ++ Copy.style(ctx, field, text) ++ Claims.check_field(ctx, field, text)
    end
  end

  defp empty_field(ctx, field) do
    {de, en} = field_name(field)

    Finding.new(
      ctx,
      "empty_field",
      Map.fetch!(@empty_severity, field),
      field,
      {"Das Feld „#{de}“ ist nicht ausgefüllt.", "The field “#{en}” is not filled."},
      data: %{"limit" => get_in(@limits, [ctx.store, field, :max])}
    )
  end

  defp limit_findings(ctx, field, text) do
    exceeded = limit_exceeded(ctx.store, field, text, locale: ctx.locale)

    if exceeded == [] do
      near_limit(ctx, field, text) ++ underused(ctx, field, text)
    else
      exceeded
    end
  end

  defp near_limit(ctx, field, text) when field in @near_limit_fields do
    %{max: max, unit: unit} = get_in(@limits, [ctx.store, field])
    size = measure(text, unit)

    if size >= Float.ceil(max * 0.9) and size <= max do
      [
        Finding.new(
          ctx,
          "near_limit",
          "info",
          field,
          {"Das Feld nutzt #{size} von #{max} Zeichen.", "The field uses #{size} of #{max} characters."},
          data: %{"length" => size, "limit" => max},
          hint:
            {"Übersetzungen werden oft länger (Deutsch im Schnitt deutlich); lasse etwas Spielraum.",
             "Translations are often longer (German noticeably so); leave some room."}
        )
      ]
    else
      []
    end
  end

  defp near_limit(_ctx, _field, _text), do: []

  defp underused(ctx, field, text) do
    with share when is_float(share) <- Map.get(@underused, field),
         %{max: max} <- get_in(@limits, [ctx.store, field]),
         size = String.length(text),
         true <- size < max * share do
      [
        Finding.new(
          ctx,
          "field_underused",
          "info",
          field,
          {"Das Feld nutzt nur #{size} von #{max} Zeichen.", "The field uses only #{size} of #{max} characters."},
          data: %{"length" => size, "limit" => max}
        )
      ]
    else
      _ -> []
    end
  end

  defp sort(findings), do: Enum.sort_by(findings, &Finding.sort_key/1)

  defp score(ctx, findings) do
    filled? = Enum.any?(fields(ctx.store), &(Map.get(ctx.listing, String.to_existing_atom(&1)) != nil))

    if filled? do
      penalty = findings |> Enum.map(&Finding.penalty(&1.severity)) |> Enum.sum()
      max(0, 100 - penalty)
    else
      0
    end
  end

  defp stats(ctx, findings, extra_stats) do
    fields =
      Map.new(fields(ctx.store), fn field ->
        text = Map.get(ctx.listing, String.to_existing_atom(field))
        %{max: max, unit: unit} = get_in(@limits, [ctx.store, field])

        {field,
         %{
           "filled" => text != nil,
           "length" => if(text, do: String.length(text), else: 0),
           "bytes" => if(text, do: byte_size(text), else: 0),
           "limit" => max,
           "unit" => Atom.to_string(unit)
         }}
      end)

    Map.merge(extra_stats, %{
      "fields" => fields,
      "language" => ctx.lang,
      "counts" => Enum.frequencies_by(findings, & &1.severity)
    })
  end

  # ------------------------------------------------------------------------------------------------ locale set

  @typedoc """
  Options of `analyze_set/2`: `store`, `primary_locale`, `review_languages` (`%{"fr" => 12}` – reviews per language) and
  `min_review_count` (default 5).
  """
  @type set_opts :: [
          store: store(),
          primary_locale: String.t() | nil,
          review_languages: %{String.t() => non_neg_integer()},
          min_review_count: pos_integer()
        ]

  @doc """
  Completeness of the localisation of one store: `locale_missing` for the primary locale (warning) and for every
  review language with at least `min_review_count` reviews (info) that has no listing. Score and findings as in
  `analyze/2`; `score` is `nil` when the app has no listing in the store at all (nothing to evaluate).
  """
  @spec analyze_set([listing()], set_opts()) :: analysis()
  def analyze_set(listings, opts \\ []) do
    store = Keyword.get(opts, :store)
    languages = listings |> Enum.map(&Text.language_of(&1[:locale])) |> Enum.reject(&is_nil/1) |> MapSet.new()
    ctx = %{locale: nil}

    findings =
      (primary_missing(ctx, languages, opts) ++ review_languages_missing(ctx, languages, opts))
      |> sort()

    if listings == [] do
      %{score: nil, findings: [], stats: %{"fields" => %{}, "locales" => []}}
    else
      penalty = findings |> Enum.map(&Finding.penalty(&1.severity)) |> Enum.sum()

      %{
        score: max(0, 100 - penalty),
        findings: findings,
        stats: %{
          "fields" => %{},
          "store" => store,
          "locales" => listings |> Enum.map(& &1[:locale]) |> Enum.reject(&is_nil/1) |> Enum.sort()
        }
      }
    end
  end

  defp primary_missing(ctx, languages, opts) do
    primary = Keyword.get(opts, :primary_locale)
    language = Text.language_of(primary)

    if language && not MapSet.member?(languages, language) do
      [
        Finding.new(
          ctx,
          "locale_missing",
          "warning",
          nil,
          {"Für die Hauptsprache der App (#{primary}) gibt es keine Store-Lokalisierung.",
           "There is no store localisation for the app's primary language (#{primary})."},
          data: %{"locale" => primary, "language" => language, "reason" => "primary_locale", "review_count" => nil}
        )
      ]
    else
      []
    end
  end

  defp review_languages_missing(ctx, languages, opts) do
    min = Keyword.get(opts, :min_review_count, 5)
    primary_language = Text.language_of(Keyword.get(opts, :primary_locale))

    opts
    |> Keyword.get(:review_languages, %{})
    |> Enum.filter(fn {language, count} ->
      count >= min and not MapSet.member?(languages, language) and language != primary_language
    end)
    |> Enum.sort_by(fn {language, count} -> {-count, language} end)
    |> Enum.map(fn {language, count} ->
      Finding.new(
        ctx,
        "locale_missing",
        "info",
        nil,
        {"Kund:innen schreiben #{count} Bewertungen auf „#{language}“, aber es gibt keine Lokalisierung dafür.",
         "Customers wrote #{count} reviews in “#{language}”, but there is no localisation for it."},
        data: %{
          "locale" => default_locale(language),
          "language" => language,
          "reason" => "review_language",
          "review_count" => count
        }
      )
    end)
  end

  # ------------------------------------------------------------------------------------------------ single fields

  @advisory ["empty_field", "near_limit", "field_underused", "keywords_unused_bytes"]

  @doc """
  Checks one text against the store's limit of the field and the content rules of that field. Returns `[]` when
  nothing is wrong. The limit check is measured in characters or UTF-8 bytes as the store counts and yields one
  `"limit_exceeded"` finding (severity `"error"`); the content rules (prohibited claims, keyword waste, ALL CAPS,
  emoji, special characters, links, language mismatch when `:locale` is given) add findings of the same field.
  Options: `:locale`, `:context` (the other fields of the listing – e.g. `name`/`subtitle` for the keyword
  duplicates check) and `:forbidden_terms`. Used by `ASO.Suggestions` for every suggested text.

      iex> [f] = ReviewRelay.ASO.Rules.validate_field("apple", "name", String.duplicate("a", 31))
      iex> {f.id, f.severity, f.data}
      {"limit_exceeded", "error", %{"length" => 31, "limit" => 30, "unit" => "chars"}}
      iex> ReviewRelay.ASO.Rules.validate_field("apple", "keywords", "tracker,fitness")
      []
  """
  @spec validate_field(store(), field(), String.t() | nil, keyword()) :: [finding()]
  def validate_field(store, field, text, opts \\ []) do
    limit_findings = limit_exceeded(store, field, text, opts)

    if opts[:limit_only] || field not in @text_fields do
      limit_findings
    else
      key = String.to_existing_atom(field)
      listing = (opts[:context] || %{}) |> normalize() |> Map.put(key, clean(text)) |> Map.put(:store, store)
      analysis_opts = [store: store, locale: opts[:locale], forbidden_terms: opts[:forbidden_terms] || []]

      content =
        listing
        |> analyze(analysis_opts)
        |> Map.fetch!(:findings)
        |> Enum.filter(&(&1.field == field and &1.id not in @advisory and &1.id != "limit_exceeded"))

      limit_findings ++ content
    end
  end

  defp limit_exceeded(store, field, text, opts) do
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
          hint_de: nil,
          hint_en: nil,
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
