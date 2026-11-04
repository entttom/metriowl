defmodule ReviewRelay.Sales.ReportText do
  @moduledoc """
  Rule-based summary and recommendations of `ReviewRelay.Sales.Reports` (German and English, no AI). Owner:
  intelligence agent (3). Pure functions over the report figures.

  Every sentence is built from figures of the report; recommendations carry the figures they are based on as
  `evidence`. Wording is "in the same period" / "check" - never a causal claim.
  """

  alias ReviewRelay.Sales.InsightText, as: F
  alias ReviewRelay.Sales.Money

  @type text :: %{de: String.t(), en: String.t()}
  @type recommendation :: %{code: String.t(), de: String.t(), en: String.t(), evidence: map()}

  @doc """
  Summary of a body (non-financial figures only - the text is visible to everybody who may see the report).
  `subject` is the app name or `nil` for the workspace report.
  """
  @spec summary(map(), String.t() | nil) :: text()
  def summary(body, subject) do
    name_de = subject || "Alle Apps"
    name_en = subject || "All apps"
    {from, to} = {Date.to_iso8601(body.period_start), Date.to_iso8601(body.period_end)}
    k = body.kpis

    installs = Map.get(k, :installs)

    head =
      cond do
        not is_nil(k.downloads) ->
          text(
            "#{name_de}: Vom #{from} bis #{to} gab es #{F.number(k.downloads, "de")} Downloads#{change(body, :downloads, "de")}.",
            "#{name_en}: From #{from} to #{to} there were #{F.number(k.downloads, "en")} downloads#{change(body, :downloads, "en")}."
          )

        not is_nil(installs) ->
          text(
            "#{name_de}: Vom #{from} bis #{to} gab es #{F.number(installs, "de")} Installationen auf Google Play#{change(body, :installs, "de")}.",
            "#{name_en}: From #{from} to #{to} there were #{F.number(installs, "en")} installs on Google Play#{change(body, :installs, "en")}."
          )

        true ->
          text(
            "#{name_de}: Für #{from} bis #{to} liegen keine Download-Zahlen vor.",
            "#{name_en}: There are no download figures for #{from} to #{to}."
          )
      end

    parts = [
      head,
      google_installs(k, body),
      units(k),
      engagement(k),
      reviews(body.reviews),
      insights(body.insights)
    ]

    %{
      de: parts |> Enum.reject(&is_nil/1) |> Enum.map_join(" ", & &1.de),
      en: parts |> Enum.reject(&is_nil/1) |> Enum.map_join(" ", & &1.en)
    }
  end

  defp change(%{delta: %{} = delta}, key, locale) do
    case get_in(delta, [key, :pct]) do
      nil ->
        ""

      pct ->
        " (#{F.percent(pct, locale)} #{if locale == "de", do: "gegenüber der Vorperiode", else: "vs. the previous period"})"
    end
  end

  defp change(_body, _key, _locale), do: ""

  # Next to Apple downloads: Google Play user installs - a different measure, said so in the sentence.
  defp google_installs(%{downloads: downloads, installs: installs}, body)
       when not is_nil(downloads) and is_integer(installs) do
    text(
      "Auf Google Play gab es #{F.number(installs, "de")} Installationen (Nutzer-Installationen laut Google; nicht mit den Downloads im App Store gleichzusetzen)#{change(body, :installs, "de")}.",
      "On Google Play there were #{F.number(installs, "en")} installs (user installs according to Google; not equal to App Store downloads)#{change(body, :installs, "en")}."
    )
  end

  defp google_installs(_k, _body), do: nil

  defp units(%{units_sold: units}) when is_integer(units) and units > 0 do
    text(
      "#{F.number(units, "de")} Einheiten wurden verkauft (Käufe, In-App und Abonnements).",
      "#{F.number(units, "en")} units were sold (purchases, in-app and subscriptions)."
    )
  end

  defp units(_), do: nil

  defp engagement(%{impressions: imp, page_views: pv}) when is_integer(imp) and is_integer(pv) do
    text(
      "#{F.number(imp, "de")} Impressionen und #{F.number(pv, "de")} Produktseitenaufrufe (Analytics).",
      "#{F.number(imp, "en")} impressions and #{F.number(pv, "en")} product page views (Analytics)."
    )
  end

  defp engagement(_), do: nil

  defp reviews(%{current: %{count: count, avg_rating: avg, negative: negative}}) when is_integer(count) and count > 0 do
    text(
      "#{count} neue Bewertungen mit durchschnittlich #{F.number(avg, "de", 1)} Sternen, davon #{negative} negativ (1–2 Sterne).",
      "#{count} new reviews averaging #{F.number(avg, "en", 1)} stars, #{negative} of them negative (1–2 stars)."
    )
  end

  defp reviews(%{current: %{count: 0}}), do: text("Keine neuen Bewertungen.", "No new reviews.")
  defp reviews(_), do: nil

  defp insights([]), do: nil

  defp insights(list) do
    text(
      "#{length(list)} Auffälligkeit(en) erkannt (siehe Insights); sie beschreiben Beobachtungen, keine bewiesenen Ursachen.",
      "#{length(list)} notable change(s) detected (see Insights); they describe observations, not proven causes."
    )
  end

  @doc "Summary of the finance part (money; financial actors only)."
  @spec finance_summary(map()) :: text()
  def finance_summary(finance) do
    case {proceeds_summary(finance), billing_summary(finance)} do
      {nil, nil} -> text("Keine Erlösdaten im Zeitraum.", "No proceeds data in this period.")
      {proceeds, nil} -> proceeds
      {nil, billing} -> billing
      {proceeds, billing} -> text(proceeds.de <> " " <> billing.de, proceeds.en <> " " <> billing.en)
    end
  end

  # Customer billing per store and currency, only where Google Play is involved (Apple-only reports keep their text).
  # Google reports no proceeds per sale, so the Google part is customer billing only.
  defp billing_summary(%{stores: [_ | _] = stores}) do
    if Enum.any?(stores, &(&1.store == "google_play")) do
      per_store = fn locale ->
        stores
        |> Enum.map(fn %{store: store, revenue: revenue} ->
          name = F.store_name(store, locale)

          amounts =
            revenue |> Money.entries() |> Enum.map_join("; ", fn {cur, amount} -> F.money(amount, cur, locale) end)

          if amounts == "", do: nil, else: "#{name}: #{amounts}"
        end)
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" · ")
      end

      de = per_store.("de")
      en = per_store.("en")

      if de == "",
        do: nil,
        else:
          text(
            "Kundenzahlungen (inkl. Steuern, je Währung und Store, nicht umgerechnet): #{de}. Google Play meldet keinen Erlös je Verkauf.",
            "Customer billing (incl. taxes, per currency and store, not converted): #{en}. Google Play reports no proceeds per sale."
          )
    end
  end

  defp billing_summary(_finance), do: nil

  defp proceeds_summary(%{proceeds: nil}), do: nil

  defp proceeds_summary(finance) do
    entries = Money.entries(finance.proceeds)

    if entries == [] do
      text("Im Zeitraum gab es keinen Erlös.", "There was no revenue in this period.")
    else
      de =
        Enum.map_join(entries, "; ", fn {cur, amount} ->
          F.money(amount, cur, "de") <> change_money(finance, cur, "de")
        end)

      en =
        Enum.map_join(entries, "; ", fn {cur, amount} ->
          F.money(amount, cur, "en") <> change_money(finance, cur, "en")
        end)

      text(
        "Erlös (Proceeds nach Apples Provision und Steuern, je Währung): #{de}.",
        "Proceeds (after Apple's commission and taxes, per currency): #{en}."
      )
    end
  end

  defp change_money(%{delta: %{proceeds: %{} = delta}}, currency, locale) do
    case get_in(delta, [currency, :pct]) do
      nil -> ""
      pct -> " (#{F.percent(pct, locale)})"
    end
  end

  defp change_money(_finance, _currency, _locale), do: ""

  # ------------------------------------------------------------------------------------------------ recommendations

  @doc """
  Rule-based hints from the body and the releases/incidents of the period. `facts`:
  `%{body, releases: [%{version, ...}], incidents: [%{id, title}], sources?: boolean}`.
  """
  @spec recommendations(map()) :: [recommendation()]
  def recommendations(%{body: body} = facts) do
    [
      negative_after_release(body, facts),
      downloads_drop(body),
      refunds(body),
      rating_fall(body),
      open_insights(body),
      analytics_missing(body, facts)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp negative_after_release(body, facts) do
    with %{current: %{negative: now}, previous: %{negative: prev}} when is_integer(now) and is_integer(prev) <-
           body.reviews,
         true <- now >= 3 and now >= 1.5 * max(prev, 1),
         [release | _] <- facts.releases do
      incidents = facts.incidents
      clause_de = if incidents == [], do: "", else: " und den Vorfall „#{hd(incidents).title}“"
      clause_en = if incidents == [], do: "", else: " and the incident “#{hd(incidents).title}”"

      rec(
        "negative_reviews_after_release",
        "Negative Bewertungen (1–2 Sterne) stiegen von #{prev} auf #{now}; im selben Zeitraum erschien Version #{release.version}. Prüfen Sie die Rezensionen zu dieser Version#{clause_de}. Ein ursächlicher Zusammenhang ist nicht belegt.",
        "Negative reviews (1–2 stars) rose from #{prev} to #{now}; version #{release.version} appeared in the same period. Check the reviews for that version#{clause_en}. A causal link is not proven.",
        %{
          version: release.version,
          negative_previous: prev,
          negative_current: now,
          incident_ids: Enum.map(incidents, & &1.id)
        }
      )
    else
      _ -> nil
    end
  end

  defp downloads_drop(%{delta: %{downloads: %{pct: pct}}, previous: %{downloads: prev}, kpis: %{downloads: now}})
       when is_float(pct) and pct <= -0.2 and is_integer(prev) and prev >= 50 do
    rec(
      "downloads_drop",
      "Die Downloads liegen #{F.percent(pct, "de")} unter der Vorperiode (#{prev} auf #{now}). Prüfen Sie Store-Auftritt, Releases im Zeitraum und saisonale Effekte, bevor Sie Maßnahmen ableiten.",
      "Downloads are #{F.percent(pct, "en")} below the previous period (#{prev} to #{now}). Check the store listing, releases in the period and seasonal effects before taking action.",
      %{previous: prev, current: now, change: pct}
    )
  end

  defp downloads_drop(_), do: nil

  defp refunds(%{kpis: %{refund_units: refunds, units_sold: sold}}) when is_integer(refunds) and is_integer(sold) do
    total = sold + refunds

    if refunds >= 3 and total > 0 and refunds / total >= 0.10 do
      rec(
        "refunds_high",
        "#{refunds} von #{total} Käufen wurden erstattet (#{F.number(refunds / total * 100, "de")} %). Prüfen Sie Produktbeschreibung, Preisdarstellung und Support-Anfragen.",
        "#{refunds} of #{total} purchases were refunded (#{F.number(refunds / total * 100, "en")}%). Check the product description, price presentation and support requests.",
        %{refund_units: refunds, units_sold: sold}
      )
    end
  end

  defp refunds(_), do: nil

  defp rating_fall(%{reviews: %{current: %{count: cn, avg_rating: ca}, previous: %{count: pn, avg_rating: pa}}})
       when is_integer(cn) and is_integer(pn) and cn >= 5 and pn >= 5 and is_float(ca) and is_float(pa) and
              ca <= pa - 0.3 do
    rec(
      "rating_fall",
      "Die durchschnittliche Bewertung fiel von #{F.number(pa, "de", 1)} auf #{F.number(ca, "de", 1)} Sterne (n = #{pn} bzw. #{cn}).",
      "The average rating fell from #{F.number(pa, "en", 1)} to #{F.number(ca, "en", 1)} stars (n = #{pn} and #{cn}).",
      %{previous: pa, current: ca, n_previous: pn, n_current: cn}
    )
  end

  defp rating_fall(_), do: nil

  defp open_insights(%{insights: insights}) do
    notable = Enum.filter(insights, &(&1.severity in ["warning", "critical"]))

    if notable != [] do
      rec(
        "review_open_insights",
        "#{length(notable)} Auffälligkeit(en) mit Warnstufe warten auf Prüfung (Insights).",
        "#{length(notable)} notable change(s) with warning level await review (Insights).",
        %{insight_ids: Enum.map(notable, & &1.id)}
      )
    end
  end

  defp analytics_missing(%{kpis: %{impressions: nil}, availability: %{measures: %{sales: true}}} = body, %{
         sources?: true
       }) do
    if apple_in_scope?(body), do: analytics_missing_rec()
  end

  defp analytics_missing(_body, _facts), do: nil

  # Impressions are an Apple measure: a report of a Google-only app has nothing to request.
  defp apple_in_scope?(body) do
    case Map.get(body, :stores) do
      [_ | _] = stores -> Enum.any?(stores, &(&1.store == "apple"))
      _ -> true
    end
  end

  defp analytics_missing_rec do
    rec(
      "analytics_missing",
      "Impressionen und Konversion fehlen, weil keine Analytics-Daten vorliegen. Fordern Sie die Analytics-Berichte in den Einstellungen an.",
      "Impressions and conversion are missing because there is no Analytics data. Request the Analytics reports in the settings.",
      %{}
    )
  end

  @doc "Finance recommendations (financial actors only): proceeds falling in a currency."
  @spec finance_recommendations(map()) :: [recommendation()]
  def finance_recommendations(%{delta: %{proceeds: %{} = delta}}) do
    for {currency, %{pct: pct}} <- Enum.sort(delta), is_float(pct) and pct <= -0.2 do
      rec(
        "proceeds_drop_#{String.downcase(currency)}",
        "Der Erlös in #{currency} liegt #{F.percent(pct, "de")} unter der Vorperiode. Prüfen Sie Preise, Erstattungen und die Anzahl verkaufter Einheiten.",
        "Proceeds in #{currency} are #{F.percent(pct, "en")} below the previous period. Check prices, refunds and the number of units sold.",
        %{currency: currency, change: pct}
      )
    end
  end

  def finance_recommendations(_), do: []

  defp rec(code, de, en, evidence), do: %{code: code, de: de, en: en, evidence: evidence}
  defp text(de, en), do: %{de: de, en: en}
end
