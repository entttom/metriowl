defmodule ReviewRelay.Sales.InsightText do
  @moduledoc """
  German and English texts of insights, built from the language-neutral `kind` and `evidence["params"]` of an insight
  (nothing language-specific is stored). Owner: intelligence agent (3). Used by `Sales.Insights.title/2`/`summary/2`
  (UI), `Sales.Reports` and `Sales.AISummary` (rule-based fallback).

  Wording rule (hard product rule 5): "coincides with", "in the same period", "the data does not show why" - never
  "caused by".
  """

  @type text :: %{de: String.t(), en: String.t()}

  # ------------------------------------------------------------------------------------------------ formatting

  @doc """
  Formats a number for a locale (`"de"` or `"en"`): thousands separators, `decimals` fraction digits.

      iex> ReviewRelay.Sales.InsightText.number(1234567, "de")
      "1.234.567"
      iex> ReviewRelay.Sales.InsightText.number(1234.5, "en", 1)
      "1,234.5"
      iex> ReviewRelay.Sales.InsightText.number(0.25, "de", 2)
      "0,25"
      iex> ReviewRelay.Sales.InsightText.number(nil, "de")
      "—"
  """
  @spec number(number() | Decimal.t() | nil, String.t(), non_neg_integer()) :: String.t()
  def number(value, locale, decimals \\ 0)
  def number(nil, _locale, _decimals), do: "—"
  def number(%Decimal{} = value, locale, decimals), do: number(Decimal.to_float(value), locale, decimals)

  def number(value, locale, decimals) do
    {thousands, point} = if locale == "de", do: {".", ","}, else: {",", "."}
    formatted = :erlang.float_to_binary(value * 1.0, decimals: decimals)
    {int, frac} = split_fraction(formatted)
    sign = if String.starts_with?(int, "-"), do: "-", else: ""
    digits = String.trim_leading(int, "-")

    grouped =
      digits
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.map_join(thousands, &Enum.join/1)
      |> String.reverse()

    sign <> grouped <> if(frac == "", do: "", else: point <> frac)
  end

  defp split_fraction(text) do
    case String.split(text, ".", parts: 2) do
      [int, frac] -> {int, frac}
      [int] -> {int, ""}
    end
  end

  @doc """
  Signed percentage of a ratio (`-0.253` is `-25 %` or `-25.3%`).

      iex> ReviewRelay.Sales.InsightText.percent(-0.253, "de")
      "−25 %"
      iex> ReviewRelay.Sales.InsightText.percent(0.4, "en")
      "+40%"
  """
  @spec percent(number() | nil, String.t()) :: String.t()
  def percent(nil, _locale), do: "—"

  def percent(ratio, locale) do
    value = ratio * 100
    sign = if value < 0, do: "−", else: "+"
    body = number(abs(value), locale, 0)
    if locale == "de", do: "#{sign}#{body} %", else: "#{sign}#{body}%"
  end

  @doc "Amount with currency code: `1.234,50 EUR` / `1,234.50 EUR`."
  @spec money(number() | Decimal.t() | nil, String.t() | nil, String.t()) :: String.t()
  def money(value, currency, locale), do: String.trim("#{number(value, locale, 2)} #{currency}")

  # ------------------------------------------------------------------------------------------------ texts

  @doc "Title of an insight (`%{de, en}`)."
  @spec title(map()) :: text()
  def title(%{kind: "sync_failure"}),
    do: t("Verkaufsdaten-Import gestört", "Sales data import disturbed")

  def title(%{kind: kind, metric: metric}) when kind in ["sales_drop", "sales_surge"] do
    what = if metric == "proceeds", do: {"Erlös", "Proceeds"}, else: {"Verkäufe", "Sales"}
    word = if kind == "sales_drop", do: {"gesunken", "dropped"}, else: {"gestiegen", "rose"}
    t("#{elem(what, 0)} deutlich #{elem(word, 0)}", "#{elem(what, 1)} #{elem(word, 1)} noticeably")
  end

  def title(%{kind: "downloads_drop"}), do: t("Downloads deutlich gesunken", "Downloads dropped noticeably")
  def title(%{kind: "downloads_surge"}), do: t("Downloads deutlich gestiegen", "Downloads rose noticeably")

  def title(%{kind: "conversion_decline"}),
    do: t("Konversion vom Seitenaufruf zum Download gesunken", "Page view to download rate declined")

  def title(%{kind: "rating_drop_after_release", release_version: version}),
    do: t("Bewertungen nach Version #{version} schlechter", "Ratings lower after version #{version}")

  def title(%{kind: "revenue_up_negative_reviews_up"}),
    do: t("Erlös steigt, negative Bewertungen auch", "Proceeds up, negative reviews up too")

  def title(%{kind: "negative_reviews_sales_down"}),
    do: t("Negative Bewertungen steigen, Verkäufe sinken", "Negative reviews rise, sales fall")

  def title(%{kind: "release_effect", release_version: version}),
    do: t("Downloads um Version #{version} verändert", "Downloads changed around version #{version}")

  def title(%{kind: kind}), do: t(kind, kind)

  @doc "Summary of an insight (`%{de, en}`): the figures and the honest reading."
  @spec summary(map()) :: text()
  def summary(insight) do
    params = get_in(insight, [Access.key(:evidence, %{}), Access.key("params", %{})]) || %{}
    insight |> Map.put(:evidence_params, params) |> do_summary()
  end

  defp do_summary(%{kind: "sync_failure"} = insight) do
    message = param(insight, "message") || ""
    t("Der Import der Verkaufsberichte meldet: #{message}", "The sales report import reports: #{message}")
  end

  defp do_summary(%{kind: kind} = insight)
       when kind in ["sales_drop", "sales_surge", "downloads_drop", "downloads_surge"] do
    p = insight.evidence_params
    {obs_de, obs_en} = {figure(p, "observed", "de", insight), figure(p, "observed", "en", insight)}
    {base_de, base_en} = {figure(p, "baseline", "de", insight), figure(p, "baseline", "en", insight)}
    what = metric_label(param(insight, "metric"))
    to = date(insight.period_end)
    from = date(insight.period_start)

    t(
      "#{elem(what, 0)} vom #{from} bis #{to}: #{obs_de}, das sind #{percent(param(insight, "change"), "de")} gegenüber dem wochentagsbereinigten Erwartungswert von #{base_de} (gleiche Wochentage der 4 Wochen davor).#{release_note(insight, "de")} Das ist eine Beobachtung, keine Ursachenanalyse.",
      "#{elem(what, 1)} from #{from} to #{to}: #{obs_en}, #{percent(param(insight, "change"), "en")} against the weekday-adjusted expectation of #{base_en} (same weekdays of the 4 weeks before).#{release_note(insight, "en")} This is an observation, not a root-cause analysis."
    )
  end

  defp do_summary(%{kind: "conversion_decline"} = insight) do
    rate_obs = param(insight, "rate_obs")
    rate_base = param(insight, "rate_base")
    growing = param(insight, "downloads_growing") == true

    t(
      "Erstdownloads je Seitenaufruf: #{number((rate_obs || 0) * 100, "de", 1)} % statt #{number((rate_base || 0) * 100, "de", 1)} % in den 4 Wochen davor (Zählungen aus den Analytics-Berichten, nicht Apples Konversionsrate).#{if growing, do: " Die Downloads stiegen im selben Zeitraum.", else: ""} Mögliche Gründe lassen sich aus diesen Daten nicht ableiten.",
      "First-time downloads per page view: #{number((rate_obs || 0) * 100, "en", 1)}% instead of #{number((rate_base || 0) * 100, "en", 1)}% in the 4 weeks before (counts from the Analytics reports, not Apple's conversion rate).#{if growing, do: " Downloads rose in the same period.", else: ""} The data does not show why."
    )
  end

  defp do_summary(%{kind: "rating_drop_after_release"} = insight) do
    v = insight.release_version

    t(
      "Nach Version #{v} lag die durchschnittliche Bewertung bei #{number(param(insight, "avg_after"), "de", 1)} ★ (n = #{param(insight, "n_after")}) gegenüber #{number(param(insight, "avg_before"), "de", 1)} ★ davor (n = #{param(insight, "n_before")}). Das fällt zeitlich mit dem Release zusammen; ein ursächlicher Zusammenhang ist nicht belegt.",
      "After version #{v} the average rating was #{number(param(insight, "avg_after"), "en", 1)} ★ (n = #{param(insight, "n_after")}) versus #{number(param(insight, "avg_before"), "en", 1)} ★ before (n = #{param(insight, "n_before")}). This coincides with the release; a causal link is not proven."
    )
  end

  defp do_summary(%{kind: "revenue_up_negative_reviews_up"} = insight) do
    t(
      "Der Erlös liegt #{percent(param(insight, "change"), "de")} über dem Erwartungswert (#{money(param(insight, "observed"), insight.currency, "de")} statt #{money(param(insight, "baseline"), insight.currency, "de")}), gleichzeitig gab es #{param(insight, "negative_obs")} negative Bewertungen (1–2 ★) in 7 Tagen statt durchschnittlich #{number(param(insight, "negative_base"), "de", 1)}. Beides fällt in denselben Zeitraum; ein Zusammenhang ist nicht belegt.",
      "Proceeds are #{percent(param(insight, "change"), "en")} above expectation (#{money(param(insight, "observed"), insight.currency, "en")} instead of #{money(param(insight, "baseline"), insight.currency, "en")}) while there were #{param(insight, "negative_obs")} negative reviews (1–2 ★) in 7 days instead of #{number(param(insight, "negative_base"), "en", 1)} on average. Both fall into the same period; a connection is not proven."
    )
  end

  defp do_summary(%{kind: "negative_reviews_sales_down"} = insight) do
    what = metric_label(param(insight, "sales_metric"))

    t(
      "#{elem(what, 0)} liegen #{percent(param(insight, "change"), "de")} unter dem Erwartungswert, im selben Zeitraum gab es #{param(insight, "negative_obs")} negative Bewertungen (1–2 ★) in 7 Tagen statt durchschnittlich #{number(param(insight, "negative_base"), "de", 1)}. Das ist zeitgleich, nicht bewiesen ursächlich.",
      "#{elem(what, 1)} are #{percent(param(insight, "change"), "en")} below expectation, and in the same period there were #{param(insight, "negative_obs")} negative reviews (1–2 ★) in 7 days instead of #{number(param(insight, "negative_base"), "en", 1)} on average. This is simultaneous, not proven causal."
    )
  end

  defp do_summary(%{kind: "release_effect"} = insight) do
    v = insight.release_version
    days = param(insight, "window_days") || 14

    t(
      "In den #{days} Tagen nach Version #{v} wurden #{number(param(insight, "observed"), "de")} Downloads gezählt, #{percent(param(insight, "change"), "de")} gegenüber #{number(param(insight, "baseline"), "de")} in den #{days} Tagen davor (Veröffentlichungstag ausgenommen). Das fällt zeitlich mit dem Release zusammen; Saisonalität und Aktionen sind nicht herausgerechnet.",
      "In the #{days} days after version #{v}, #{number(param(insight, "observed"), "en")} downloads were counted, #{percent(param(insight, "change"), "en")} versus #{number(param(insight, "baseline"), "en")} in the #{days} days before (release day excluded). This coincides with the release; seasonality and promotions are not adjusted."
    )
  end

  defp do_summary(insight), do: title(insight)

  # ------------------------------------------------------------------------------------------------ helpers

  defp t(de, en), do: %{de: de, en: en}

  defp param(%{evidence_params: params}, key), do: Map.get(params, key)
  defp param(_insight, _key), do: nil

  defp date(%Date{} = date), do: Date.to_iso8601(date)
  defp date(other), do: to_string(other)

  defp metric_label("downloads"), do: {"Downloads", "Downloads"}
  defp metric_label("units_sold"), do: {"Verkaufte Einheiten", "Units sold"}
  defp metric_label("proceeds"), do: {"Erlös (Proceeds)", "Proceeds"}
  defp metric_label(_), do: {"Verkäufe", "Sales"}

  # Counts as plain numbers, money with the currency of the insight.
  defp figure(p, key, locale, insight) do
    value = Map.get(p, key)

    if Map.get(p, "metric") == "proceeds",
      do: money(value, insight.currency, locale),
      else: number(value, locale)
  end

  defp release_note(insight, locale) do
    case insight.release_version do
      nil -> ""
      version when locale == "de" -> " Zeitgleich lag das Release #{version} in oder kurz vor dem Zeitraum."
      version -> " Release #{version} fell into or directly before the period."
    end
  end
end
