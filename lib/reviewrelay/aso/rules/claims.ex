defmodule ReviewRelay.ASO.Rules.Claims do
  @moduledoc """
  Checks for claims the stores do not allow or that cannot be verified: ranking and superlative claims ("#1", "best"),
  price and promotion terms ("free", "sale", amounts), store, platform and competitor names. **Owner: ASO agent (4).**
  Pure; German and English term lists (the stores' metadata guidelines apply in every language, the lists are a
  starting point, not a legal review). Extra forbidden terms (competitor names) come from `opts[:forbidden_terms]`.
  """

  alias ReviewRelay.ASO.Rules.Finding
  alias ReviewRelay.ASO.Text

  # Folded patterns (diacritics removed, lower case); matched with word boundaries.
  @ranking ~r/(?:#\s?1(?!\d)|\b(?:nr|no|num|nummer|number|platz|rank|rang)\.?\s*(?:1|eins|one)(?!\d)|\b(?:top[- ]rated|best[- ]?sell(?:er|ing)|marktfuhrer|market leader|most popular|meistgeladene?[rsnm]?|most downloaded|beliebteste[rsnm]?|award[- ]winning|preisgekront|world'?s best|weltbeste[rsnm]?|weltweit beste[rsnm]?|unschlagbar|unbeatable|garantiert|guaranteed)\b)/u
  @superlative_short ~r/\b(?:best|beste[rsnm]?|bestes|top)\b/u
  @superlative ~r/\b(?:best|beste[rsnm]?|bestes|ultimate|ultimative[rsnm]?)\b/u
  @price ~r/(?:\b(?:free|gratis|kostenlos[e]?[rsnm]?|umsonst|sale|rabatt|discount|sonderangebot|angebot|giveaway|gewinnspiel|limited time|nur heute|zeitlich begrenzt|no cost|cheap|billig|gunstig|schnappchen|deal)\b|\d+(?:[.,]\d+)?\s?(?:%\s?(?:off|rabatt)|eur\b|usd\b|gbp\b|chf\b)|[€$£]\s?\d|\d\s?[€$£])/u

  @cross_store %{
    "apple" => ["android", "google play", "play store", "googleplay", "playstore"],
    "google_play" => ["ios", "iphone", "ipad", "app store", "appstore", "apple"]
  }
  @own_store %{
    "apple" => ["app store", "appstore"],
    "google_play" => ["google play", "play store", "playstore"]
  }

  @short_fields ~w(name subtitle short_description keywords)
  @fields ~w(name subtitle short_description keywords promotional_text description whats_new)

  @doc "Fields that are checked for claims."
  @spec fields() :: [String.t()]
  def fields, do: @fields

  @doc "Findings of one field's text (`[]` for other fields or empty texts)."
  @spec check_field(map(), String.t(), String.t() | nil) :: [Finding.t()]
  def check_field(_ctx, _field, nil), do: []
  def check_field(_ctx, _field, ""), do: []

  def check_field(ctx, field, text) when field in @fields do
    folded = Text.fold(text)

    Enum.reject(
      [
        prohibited(ctx, field, folded),
        price(ctx, field, folded),
        stores(ctx, field, folded),
        forbidden(ctx, field, folded)
      ],
      &is_nil/1
    )
  end

  def check_field(_ctx, _field, _text), do: []

  # ------------------------------------------------------------------------------------------------ rankings, superlatives

  defp prohibited(ctx, field, folded) do
    ranking = matches(@ranking, folded)

    superlative =
      matches(if(field in @short_fields, do: @superlative_short, else: @superlative), folded)

    terms = Enum.uniq(ranking ++ superlative)

    if terms == [] do
      nil
    else
      categories = Enum.reject([if(ranking != [], do: "ranking"), if(superlative != [], do: "superlative")], &is_nil/1)

      Finding.new(
        ctx,
        "prohibited_claim",
        claim_severity(ctx.store, field, ranking != []),
        field,
        {"Unbelegbare Spitzen- oder Rangbehauptung im Text: #{Finding.list(terms)}.",
         "Unverifiable ranking or superlative claim in the text: #{Finding.list(terms)}."},
        data: %{"terms" => terms, "categories" => categories},
        hint:
          {"Die Stores verlangen belegbare Aussagen; beschreibe stattdessen konkret, was die App kann.",
           "The stores expect verifiable statements; describe concretely what the app does instead."}
      )
    end
  end

  defp claim_severity("google_play", field, true) when field in @short_fields, do: "error"
  defp claim_severity(_store, _field, true), do: "warning"
  defp claim_severity(_store, field, false) when field in @short_fields, do: "warning"
  defp claim_severity(_store, _field, false), do: "info"

  # ------------------------------------------------------------------------------------------------ price and promotion

  defp price(_ctx, "promotional_text", _folded), do: nil

  defp price(ctx, field, folded) do
    case matches(@price, folded) do
      [] ->
        nil

      terms ->
        Finding.new(
          ctx,
          "price_or_promotion_term",
          price_severity(ctx.store, field),
          field,
          {"Preis- oder Aktionsbegriffe im Text: #{Finding.list(terms)}.",
           "Price or promotion terms in the text: #{Finding.list(terms)}."},
          data: %{"terms" => terms},
          hint:
            {"Preise und Aktionen ändern sich je Land und Zeitraum; nenne sie nicht in Name, Untertitel oder Keywords.",
             "Prices and promotions change by country and period; do not name them in the name, subtitle or keywords."}
        )
    end
  end

  defp price_severity("google_play", "name"), do: "error"
  defp price_severity(_store, field) when field in @short_fields, do: "warning"
  defp price_severity(_store, _field), do: "info"

  # ------------------------------------------------------------------------------------------------ store and competitor names

  defp stores(ctx, field, folded) do
    cross = find_terms(Map.get(@cross_store, ctx.store, []), folded)
    own = find_terms(Map.get(@own_store, ctx.store, []), folded)

    cond do
      cross != [] ->
        store_finding(
          ctx,
          field,
          "warning",
          cross,
          {"Der Text verweist auf eine andere Plattform oder einen anderen Store: #{Finding.list(cross)}.",
           "The text refers to another platform or store: #{Finding.list(cross)}."}
        )

      own != [] and field in @short_fields ->
        store_finding(
          ctx,
          field,
          "info",
          own,
          {"Der Text nennt den Store-Namen: #{Finding.list(own)}.", "The text names the store: #{Finding.list(own)}."}
        )

      true ->
        nil
    end
  end

  defp store_finding(ctx, field, severity, terms, message) do
    Finding.new(
      ctx,
      "competitor_or_store_name",
      severity,
      field,
      message,
      data: %{"terms" => terms, "kind" => "store"},
      hint:
        {"Verweise auf andere Plattformen oder Stores sind in den Metadaten nicht erlaubt.",
         "References to other platforms or stores are not allowed in the metadata."}
    )
  end

  defp forbidden(ctx, field, folded) do
    terms =
      ctx
      |> Map.get(:forbidden_terms, [])
      |> Enum.filter(&(Text.fold(&1) != ""))
      |> then(&find_terms(Enum.map(&1, fn term -> Text.fold(term) end), folded))

    if terms == [] do
      nil
    else
      Finding.new(
        ctx,
        "competitor_or_store_name",
        "error",
        field,
        {"Der Text enthält gesperrte Begriffe (z. B. Wettbewerber): #{Finding.list(terms)}.",
         "The text contains forbidden terms (for example competitor names): #{Finding.list(terms)}."},
        data: %{"terms" => terms, "kind" => "forbidden"},
        hint:
          {"Fremde Marken und Wettbewerbernamen dürfen nicht in Name, Untertitel, Keywords oder Beschreibung stehen.",
           "Third-party brands and competitor names must not appear in the name, subtitle, keywords or description."}
      )
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp matches(regex, folded) do
    regex
    |> Regex.scan(folded)
    |> Enum.map(&(&1 |> hd() |> String.trim()))
    |> Enum.uniq()
    |> Enum.take(8)
  end

  defp find_terms(terms, folded) do
    Enum.filter(terms, fn term ->
      Regex.match?(~r/(?<![\p{L}\p{N}])#{Regex.escape(term)}(?![\p{L}\p{N}])/u, folded)
    end)
  end
end
