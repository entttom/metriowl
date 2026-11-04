defmodule ReviewRelay.ASO.Localization do
  @moduledoc """
  Localisation overview and suggestions. **Owner: ASO agent (4). Consumer: UI agent (tab "Lokalisierung").**

  ## `overview/2` (`t:overview/0`)

  * `locales` – every stored listing: `%{store, locale, primary?, filled_fields, missing_fields, source, limit_status}`;
    `limit_status` maps each filled field to `"ok"`, `"near"` (at least 90 % of the limit) or `"exceeded"` (limits per
    store and locale: a translation can be longer than the original)
  * `missing` – locales the app should have a listing for but has none: the app's primary locale and the languages in
    which customers write reviews (`reason`: `"primary_locale"` | `"review_language"` | `"other_store"`), with the
    review count behind it as evidence (no estimates of market size)
  * `duplicates` – the same text in several locales of one store/field (`%{store, field, locales}`); identical
    text in a different language is usually a missing translation (same-language locales such as de-DE/de-AT are fine)
  * `mismatches` – detected language of a text differs from the locale (`%{store, locale, field, detected_language,
    expected_language}`; heuristic, flagged as such)
  * `limits` – `%{store => ASO.Rules.limits(store)}` so the UI can show limits per field and store
  * `performance` – funnel by country of the last 30 days from `Sales.Metrics.funnel/2` when Analytics data exists
    (`%{by_country: [row], availability: Availability.t()}`; every row gets `language` (typical language of the
    country, a heuristic table) and `localized?` (`true`/`false` whether the app has a listing in that language,
    `nil` for countries without a mapping)); empty otherwise, never zeros

  ## `suggest/6`

  Translation/localisation proposals for `fields` from `from_locale` to `to_locale` via the AI operation
  `aso_localize`. Same rules as `ASO.Suggestions`: proposals only, validated against the target store limits (a
  translation can be longer than the original) and the content rules, nothing is written to the store. Returns the
  stored suggestions (`kind: "ai"`). Without `store:` every store that has a listing in `from_locale` is covered
  (fields a store does not have are skipped).
  """

  alias ReviewRelay.{Actor, UserError}
  alias ReviewRelay.AI.Privacy
  alias ReviewRelay.ASO.{Access, Listings, ReviewData, Rules, SuggestionEngine, Suggestions, Text}
  alias ReviewRelay.ASO.Rules.Copy
  alias ReviewRelay.Sales.{Availability, Filters, Metrics}

  @type locale_entry :: %{
          store: String.t(),
          locale: String.t(),
          primary?: boolean(),
          filled_fields: [String.t()],
          missing_fields: [String.t()],
          source: String.t(),
          limit_status: %{String.t() => String.t()}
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
          limits: %{String.t() => %{String.t() => Rules.limit()}},
          performance: %{by_country: [map()], availability: Availability.t()}
        }

  # typical language per country (ISO 3166 alpha-2): a heuristic for the hint "is there a listing in that language"
  @country_languages %{
    "DE" => "de",
    "AT" => "de",
    "CH" => "de",
    "LI" => "de",
    "LU" => "de",
    "US" => "en",
    "GB" => "en",
    "CA" => "en",
    "AU" => "en",
    "NZ" => "en",
    "IE" => "en",
    "IN" => "en",
    "SG" => "en",
    "ZA" => "en",
    "FR" => "fr",
    "BE" => "fr",
    "ES" => "es",
    "MX" => "es",
    "AR" => "es",
    "CO" => "es",
    "CL" => "es",
    "PE" => "es",
    "IT" => "it",
    "PT" => "pt",
    "BR" => "pt",
    "NL" => "nl",
    "JP" => "ja",
    "CN" => "zh",
    "TW" => "zh",
    "HK" => "zh",
    "KR" => "ko",
    "RU" => "ru",
    "UA" => "uk",
    "PL" => "pl",
    "SE" => "sv",
    "NO" => "no",
    "DK" => "da",
    "FI" => "fi",
    "TR" => "tr",
    "GR" => "el",
    "CZ" => "cs",
    "HU" => "hu",
    "RO" => "ro"
  }

  @near 0.9

  # ------------------------------------------------------------------------------------------------ overview

  @doc "Localisation overview of an app (empty for inaccessible apps)."
  @spec overview(Actor.t(), String.t()) :: overview()
  def overview(actor, app_id) do
    limits = Map.new(Rules.stores(), &{&1, Rules.limits(&1)})
    empty = %{locales: [], missing: [], duplicates: [], mismatches: [], limits: limits, performance: no_performance()}

    with {:ok, app} <- Access.fetch_app(actor, app_id),
         {:ok, tenant_id} <- Access.tenant_id(actor) |> to_result() do
      listings = Listings.list(actor, app.id)
      review_languages = ReviewData.review_languages(tenant_id, app.id)

      %{
        locales: Enum.map(listings, &locale_entry(&1, app)),
        missing: missing(listings, app, review_languages),
        duplicates: duplicates(listings),
        mismatches: mismatches(listings),
        limits: limits,
        performance: performance(actor, app, listings)
      }
    else
      _ -> empty
    end
  end

  defp to_result({:ok, id}), do: {:ok, id}
  defp to_result(:error), do: {:error, :no_tenant}

  defp no_performance, do: %{by_country: [], availability: Availability.no_source()}

  defp locale_entry(listing, app) do
    fields = Rules.fields(listing.store)
    {filled, missing} = Enum.split_with(fields, &(Map.get(listing, String.to_existing_atom(&1)) != nil))

    %{
      store: listing.store,
      locale: listing.locale,
      primary?: primary?(listing.locale, app.primary_locale),
      filled_fields: filled,
      missing_fields: missing,
      source: listing.source,
      limit_status: Map.new(filled, &{&1, limit_status(listing, &1)})
    }
  end

  defp primary?(_locale, nil), do: false
  defp primary?(locale, primary), do: String.downcase(locale) == String.downcase(primary)

  defp limit_status(listing, field) do
    %{max: max, unit: unit} = listing.store |> Rules.limits() |> Map.fetch!(field)
    size = Rules.measure(Map.get(listing, String.to_existing_atom(field)), unit)

    cond do
      size > max -> "exceeded"
      size >= max * @near -> "near"
      true -> "ok"
    end
  end

  # primary locale and review languages without listing (per store with listings), plus languages of the other store
  defp missing(listings, app, review_languages) do
    stores = listings |> Enum.map(& &1.store) |> Enum.uniq() |> Enum.sort()

    per_store =
      Enum.flat_map(stores, fn store ->
        store_listings = Enum.filter(listings, &(&1.store == store))

        analysis =
          Rules.analyze_set(store_listings,
            store: store,
            primary_locale: app.primary_locale,
            review_languages: review_languages
          )

        for %{id: "locale_missing", data: data} <- analysis.findings do
          %{store: store, locale: data["locale"], reason: data["reason"], review_count: data["review_count"]}
        end
      end)

    # a language already reported for the store (primary or review language) is not reported again as "other store"
    Enum.uniq_by(
      per_store ++ other_store_missing(listings, stores, review_languages),
      &{&1.store, Text.language_of(&1.locale)}
    )
  end

  defp other_store_missing(listings, stores, review_languages) when length(stores) > 1 do
    languages_by_store =
      Map.new(stores, fn store ->
        {store, listings |> Enum.filter(&(&1.store == store)) |> MapSet.new(&Text.language_of(&1.locale))}
      end)

    for store <- stores,
        other <- stores,
        other != store,
        listing <- listings,
        listing.store == other,
        language = Text.language_of(listing.locale),
        language != nil,
        not MapSet.member?(languages_by_store[store], language) do
      %{store: store, locale: listing.locale, reason: "other_store", review_count: Map.get(review_languages, language)}
    end
    |> Enum.uniq_by(&{&1.store, Text.language_of(&1.locale)})
  end

  defp other_store_missing(_listings, _stores, _review_languages), do: []

  defp duplicates(listings) do
    for store <- listings |> Enum.map(& &1.store) |> Enum.uniq() |> Enum.sort(),
        field <- Copy.identical_fields(),
        locales = duplicate_locales(Enum.filter(listings, &(&1.store == store)), field),
        locales != [] do
      %{store: store, field: field, locales: locales}
    end
  end

  # groups of identical texts (>= 15 characters) that span at least two languages
  defp duplicate_locales(store_listings, field) do
    key = String.to_existing_atom(field)

    store_listings
    |> Enum.map(&{Copy.normalized(Map.get(&1, key)), &1.locale})
    |> Enum.filter(fn {text, _locale} -> String.length(text) >= 15 end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.filter(fn {_text, locales} -> locales |> Enum.map(&Text.language_of/1) |> Enum.uniq() |> length() > 1 end)
    |> Enum.flat_map(fn {_text, locales} -> locales end)
    |> Enum.sort()
  end

  defp mismatches(listings) do
    for listing <- listings,
        expected = Text.language_of(listing.locale),
        expected != nil,
        field <- ~w(subtitle short_description promotional_text description whats_new),
        text = Map.get(listing, String.to_existing_atom(field)),
        is_binary(text),
        detected = Copy.mismatch(text, expected),
        detected != nil do
      %{
        store: listing.store,
        locale: listing.locale,
        field: field,
        detected_language: detected,
        expected_language: expected
      }
    end
  end

  # ------------------------------------------------------------------------------------------------ performance

  @doc """
  Funnel by country (see `overview/2`, `performance`) for explicit filters. `filters` are normalised
  `Sales.Filters`; the app is forced into `app_ids`. Never shows numbers when there is no Analytics data. Option `metrics`: the module that answers `funnel/2` (default
  `Sales.Metrics`; tests inject a fake).
  """
  @spec performance(Actor.t(), map(), [map()], Filters.t() | nil, keyword()) :: %{
          by_country: [map()],
          availability: Availability.t()
        }
  def performance(actor, app, listings, filters \\ nil, opts \\ []) do
    filters = filters || Filters.normalize_filters(%{})
    metrics = Keyword.get(opts, :metrics, Metrics)
    funnel = metrics.funnel(actor, Map.put(filters, :app_ids, [app.id]))
    languages = listings |> MapSet.new(&Text.language_of(&1.locale))

    rows =
      for row <- funnel.by_country do
        language = Map.get(@country_languages, row.country)
        Map.merge(row, %{language: language, localized?: language && MapSet.member?(languages, language)})
      end

    %{by_country: rows, availability: funnel.availability}
  end

  # ------------------------------------------------------------------------------------------------ suggest

  @instructions """
  You localise app store listing texts of ONE app from a source language into a target language. A human reviews every proposal; nothing is published automatically.
  Rules you must follow:
  - Translate the meaning, adapt the wording naturally for the target market; do not translate word by word.
  - Add NOTHING: no new functions, numbers, awards, prices, user counts or claims that the source text does not contain.
  - Never mention anything listed as NOT supported.
  - No unverifiable superlatives or rankings, no price or promotion terms, no competitor, store or platform names, no emoji, no ALL CAPS words.
  - Keep the brand name of the app unchanged.
  - Respect the character limits of the TARGET store (the keywords field is limited in UTF-8 bytes: comma-separated terms, no spaces after commas, terms longer than 2 characters). Translations are often longer: shorten rather than exceed the limit.
  - Answer with JSON only: {"suggestions":[{"field":"<field>","text":"<localised text>","rationale":"<one short sentence>"}]}
  """

  @doc """
  Proposes translations of `fields` from `from_locale` to `to_locale` (editor rights; audited
  `aso.localization_suggested`). Options: `store`, `variants` (1..3, default 1), `forbidden_terms`.
  """
  @spec suggest(Actor.t(), String.t(), String.t(), String.t(), [String.t()], keyword()) ::
          {:ok, [Suggestions.suggestion()]} | {:error, UserError.t()}
  def suggest(actor, app_id, from_locale, to_locale, fields, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor),
         {:ok, from_locale} <- Suggestions.validate_locale(from_locale),
         {:ok, to_locale} <- Suggestions.validate_locale(to_locale),
         :ok <- different(from_locale, to_locale),
         {:ok, requests} <- requests(actor, app, from_locale, fields, opts[:store]) do
      results = Enum.map(requests, &localize(actor, tenant_id, app, &1, to_locale, opts))

      case Enum.flat_map(results, &successes/1) do
        [] -> results |> Enum.find(&match?({:error, _}, &1)) |> Kernel.||({:ok, []})
        suggestions -> {:ok, suggestions}
      end
    end
  end

  defp successes({:ok, suggestions}), do: suggestions
  defp successes(_error), do: []

  defp tenant(actor) do
    case Access.tenant_id(actor) do
      {:ok, id} -> {:ok, id}
      :error -> Access.forbidden()
    end
  end

  defp different(from, to) do
    if String.downcase(from) == String.downcase(to),
      do: {:error, UserError.new("Ausgangs- und Zielsprache sind gleich.", "Source and target locale are the same.")},
      else: :ok
  end

  # [{source listing, fields with source text}]
  defp requests(actor, app, from_locale, fields, only_store) do
    with true <- (is_list(fields) and fields != []) or {:error, no_fields()} do
      requests =
        for store <- Rules.stores(),
            is_nil(only_store) or store == only_store,
            source = Listings.get(actor, app.id, store, from_locale),
            usable = usable_fields(source, fields),
            usable != [] do
          {source, usable}
        end

      if requests == [],
        do:
          {:error,
           UserError.new(
             "In der Ausgangssprache ist für die gewählten Felder kein Text gespeichert. Bitte zuerst das Listing synchronisieren oder eintragen.",
             "No text is stored in the source locale for the chosen fields. Please sync or enter the listing first."
           )},
        else: {:ok, requests}
    end
  end

  defp no_fields, do: UserError.new("Bitte mindestens ein Feld wählen.", "Please choose at least one field.")

  defp usable_fields(source, fields) do
    supported = Rules.fields(source.store)

    fields
    |> Enum.filter(&(is_binary(&1) and &1 in supported))
    |> Enum.uniq()
    |> Enum.filter(&(Map.get(source, String.to_existing_atom(&1)) not in [nil, ""]))
  end

  defp localize(actor, tenant_id, app, {source, fields}, to_locale, opts) do
    ctx = SuggestionEngine.context(actor, tenant_id, app, source.store, to_locale, opts)
    settings = Privacy.settings(tenant_id)

    source_block =
      Enum.map_join(fields, "\n\n", fn field ->
        text = Map.get(source, String.to_existing_atom(field))
        "#{field}:\n" <> Privacy.redact_with(settings, text).text
      end)

    prompt = %{
      instructions: @instructions,
      input:
        SuggestionEngine.facts(ctx, fields) <>
          "\n\nSource locale: #{source.locale} (#{SuggestionEngine.language_name(source.locale)})\nSource texts:\n" <>
          source_block <>
          "\n\nLocalise these fields into #{SuggestionEngine.language_name(to_locale)} (#{to_locale}): #{Enum.join(fields, ", ")}.",
      max_output_tokens: if("description" in fields or "whats_new" in fields, do: 3500, else: 1500)
    }

    SuggestionEngine.run(ctx, fields, "aso_localize", prompt,
      variants: Keyword.get(opts, :variants, 1),
      audit_event: "aso.localization_suggested",
      audit_detail: %{from_locale: source.locale}
    )
  end
end
