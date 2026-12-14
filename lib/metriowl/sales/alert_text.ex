defmodule MetriOwl.Sales.AlertText do
  @moduledoc """
  Texts of the `sales_alert` notifications (German and English) and the small formatters they need. **Owner:
  notifications agent (6).** Pure, no database access.

  A notification row stores one text (`title`/`body`) per recipient; `Sales.Alerts` and `Sales.ReportDelivery` render
  it in the recipient's language (`Notifications.UserLocale`, German when unknown) unless a caller forces `locale:`.

  Rules the texts follow (hard product rules of `docs/inventory/sales.md`):

  * Money appears **only** when the caller says the audience is financial (`insight.financial` is true, which the
    producers only deliver to financial recipients) and always together with its currency; currencies are never
    converted.
  * Wording is "coincides with" / "in the same period", never "caused by".
  * Missing values are left out, never rendered as `0`.
  """

  alias MetriOwl.Sales.Money

  @type locale :: String.t()

  @doc "German or English text."
  @spec t(locale(), String.t(), String.t()) :: String.t()
  def t("en", _de, en), do: en
  def t(_locale, de, _en), do: de

  # ------------------------------------------------------------------------------------------------ formatters

  @doc "Integer with thousands separators (`1.234` / `1,234`); `nil` for non-numbers."
  @spec int(term(), locale()) :: String.t() | nil
  def int(value, locale) do
    case to_decimal(value) do
      nil -> nil
      decimal -> decimal |> Decimal.round(0) |> Decimal.to_integer() |> group(locale)
    end
  end

  @doc "Decimal number with `digits` fraction digits and locale separators."
  @spec num(term(), locale(), non_neg_integer()) :: String.t() | nil
  def num(value, locale, digits) do
    case to_decimal(value) do
      nil -> nil
      decimal -> decimal |> Decimal.round(digits) |> Decimal.to_string(:normal) |> localize(locale, digits)
    end
  end

  @doc """
  Signed percent from a percent number (`-33.3` → `-33 %`, `4.25` → `+4,3 %`). One fraction digit below 10 %.
  """
  @spec signed_percent(term(), locale()) :: String.t() | nil
  def signed_percent(value, locale) do
    case to_decimal(value) do
      nil ->
        nil

      pct ->
        digits = if Decimal.compare(Decimal.abs(pct), 10) == :lt, do: 1, else: 0
        sign = if Decimal.compare(pct, 0) == :lt, do: "-", else: "+"
        sign <> num(Decimal.abs(pct), locale, digits) <> " %"
    end
  end

  @doc "Unsigned percent from a ratio (`0.032` → `3,2 %`)."
  @spec ratio_percent(term(), locale()) :: String.t() | nil
  def ratio_percent(value, locale) do
    case to_decimal(value) do
      nil -> nil
      ratio -> num(Decimal.mult(ratio, 100), locale, 1) <> " %"
    end
  end

  @doc "Amount with currency (`1.234,50 EUR`). `nil` without a valid currency (never a bare amount)."
  @spec money(term(), String.t() | nil, locale()) :: String.t() | nil
  def money(value, currency, locale) do
    with %Decimal{} = amount <- to_decimal(value),
         code when is_binary(code) <- Money.normalize_currency(currency) do
      num(amount, locale, 2) <> " " <> code
    else
      _ -> nil
    end
  end

  @doc "`02.02.2026` (German) or `2026-02-02` (English)."
  @spec date(Date.t() | nil, locale()) :: String.t()
  def date(nil, _locale), do: "—"
  def date(%Date{} = date, "en"), do: Date.to_iso8601(date)
  def date(%Date{} = date, _locale), do: Calendar.strftime(date, "%d.%m.%Y")

  @doc "`02.02.2026–08.02.2026`, or one date for a single day."
  @spec period(Date.t() | nil, Date.t() | nil, locale()) :: String.t()
  def period(from, to, locale) when from == to, do: date(from, locale)
  def period(from, to, locale), do: date(from, locale) <> "–" <> date(to, locale)

  @doc "Percent number of a stored `change_pct`/observed/baseline triple, or `nil` (see `Sales.Alerts` for the rules)."
  @spec change_percent(map()) :: Decimal.t() | nil
  def change_percent(%{observed_value: observed, baseline_value: baseline} = insight) do
    with %Decimal{} = obs <- to_decimal(observed),
         %Decimal{} = base <- to_decimal(baseline),
         true <- Decimal.compare(base, 0) != :eq do
      obs |> Decimal.sub(base) |> Decimal.div(Decimal.abs(base)) |> Decimal.mult(100)
    else
      _ -> ratio_to_percent(Map.get(insight, :change_pct))
    end
  end

  def change_percent(_insight), do: nil

  defp ratio_to_percent(nil), do: nil
  defp ratio_to_percent(value), do: value |> to_decimal() |> then(&(&1 && Decimal.mult(&1, 100)))

  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {%Decimal{} = decimal, ""} -> if Decimal.nan?(decimal) or Decimal.inf?(decimal), do: nil, else: decimal
      _ -> nil
    end
  end

  defp to_decimal(_value), do: nil

  defp group(integer, locale) do
    sign = if integer < 0, do: "-", else: ""

    grouped =
      integer
      |> abs()
      |> Integer.to_string()
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.map(&(&1 |> Enum.reverse() |> Enum.join()))
      |> Enum.reverse()
      |> Enum.join(thousands(locale))

    sign <> grouped
  end

  defp localize(plain, locale, _digits) do
    {sign, plain} = if String.starts_with?(plain, "-"), do: {"-", String.slice(plain, 1..-1//1)}, else: {"", plain}

    case String.split(plain, ".", parts: 2) do
      [int, frac] -> sign <> group(String.to_integer(int), locale) <> decimal(locale) <> frac
      [int] -> sign <> group(String.to_integer(int), locale)
    end
  end

  defp thousands("en"), do: ","
  defp thousands(_locale), do: "."
  defp decimal("en"), do: "."
  defp decimal(_locale), do: ","

  # ------------------------------------------------------------------------------------------------ insights

  @doc """
  Title and body of an alert for an insight row. `app_name` is `nil` for workspace-wide insights. Figures: counts for
  non-financial insights, money (with currency) for financial ones; the caller only sends financial insights to
  financial recipients.
  """
  @spec insight(map(), String.t() | nil, locale()) :: {String.t(), String.t()}
  def insight(insight, app_name, locale \\ "de")

  # A failing import is no correlation: no confidence or causality lines, but what it means for the figures.
  def insight(%{kind: "sync_failure"} = insight, app_name, locale) do
    subject = app_name || t(locale, "Alle Apps", "All apps")
    title = t(locale, "Verkaufsdaten-Abruf gestört: ", "Sales data import failing: ") <> subject

    body =
      [
        t(locale, "Gestört seit: ", "Failing since: ") <> date(insight.period_start, locale),
        failure_line(insight, locale),
        t(
          locale,
          "Bis zur Behebung können Verkaufszahlen veraltet sein; fehlende Tage werden nicht als 0 gezählt.",
          "Until this is fixed, sales figures may be out of date; missing days are not counted as 0."
        ),
        t(
          locale,
          "Ursache und Status stehen bei den Store-Konten.",
          "Cause and status are shown under Store accounts."
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    {title, body}
  end

  def insight(insight, app_name, locale) do
    subject = app_name || t(locale, "Alle Apps", "All apps")
    {label_de, label_en} = insight_label(insight.kind, insight.financial, Map.get(insight, :metric))
    store = insight_store(insight)
    title = t(locale, label_de, label_en) <> ": " <> subject <> title_store(store)

    lines =
      [
        store_line(store, locale),
        insight_line(insight, locale),
        t(locale, "Zeitraum: ", "Period: ") <> period(insight.period_start, insight.period_end, locale),
        confidence_line(insight.confidence, locale),
        t(
          locale,
          "Das ist ein zeitliches Zusammentreffen, keine bewiesene Ursache.",
          "This is a coincidence in time, not a proven cause."
        )
      ]
      |> Enum.reject(&is_nil/1)

    {title, Enum.join(lines, "\n")}
  end

  defp insight_label("sales_drop", true, "customer_billing"),
    do: {"Kundenzahlungen gesunken", "Customer billing dropped"}

  defp insight_label("sales_drop", true, _), do: {"Umsatzrückgang", "Revenue drop"}
  defp insight_label("sales_drop", _, _), do: {"Verkäufe gesunken", "Sales dropped"}
  defp insight_label("sales_surge", _, _), do: {"Verkäufe gestiegen", "Sales increased"}
  defp insight_label("downloads_drop", _, "installs"), do: {"Installationen gesunken", "Installs dropped"}
  defp insight_label("downloads_surge", _, "installs"), do: {"Installationen gestiegen", "Installs increased"}
  defp insight_label("downloads_drop", _, _), do: {"Downloads gesunken", "Downloads dropped"}
  defp insight_label("downloads_surge", _, _), do: {"Downloads gestiegen", "Downloads increased"}
  defp insight_label("conversion_decline", _, _), do: {"Conversion gesunken", "Conversion declined"}

  defp insight_label("rating_drop_after_release", _, _),
    do: {"Bewertung nach Release gesunken", "Rating dropped after release"}

  defp insight_label("release_effect", _, _), do: {"Veränderung nach Release", "Change after release"}

  defp insight_label("revenue_up_negative_reviews_up", _, _),
    do: {"Umsatz und negative Reviews steigen", "Revenue and negative reviews rising"}

  defp insight_label("negative_reviews_sales_down", _, _),
    do: {"Negative Reviews bei sinkenden Verkäufen", "Negative reviews while sales fall"}

  defp insight_label("sync_failure", _, _), do: {"Verkaufsdaten-Abruf gestört", "Sales data import failing"}
  defp insight_label(_kind, _, _), do: {"Umsatz-Hinweis", "Sales alert"}

  # The import error of a `sync_failure` insight (sanitised and shortened; Google error codes in the reader's language).
  defp failure_line(insight, locale) do
    message =
      case insight |> Map.get(:evidence_json) |> decode_json() do
        %{"params" => %{"message" => message}} when is_binary(message) -> message
        _ -> ""
      end

    text =
      if MetriOwl.Sales.Google.Errors.stored?(message),
        do: MetriOwl.Sales.Sources.error_message(message, locale),
        else: MetriOwl.ExternalHTTP.sanitize_upstream_text(message, 200)

    if text in [nil, ""], do: nil, else: t(locale, "Meldung: ", "Message: ") <> text
  end

  # The store an insight is about, read from its evidence; insights from before Google Play are the App Store's.
  defp insight_store(%{kind: "sync_failure"}), do: nil

  defp insight_store(insight) do
    case insight |> Map.get(:evidence_json) |> decode_json() do
      %{"params" => %{"store" => store}} when is_binary(store) -> store
      _ -> "apple"
    end
  end

  defp decode_json(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, map} -> map
      _ -> %{}
    end
  end

  defp decode_json(_), do: %{}

  # Only Google Play and the combination are marked in the title (App Store titles stay as they were); the body names
  # every store.
  defp title_store("google_play"), do: " (Google Play)"
  defp title_store("all"), do: " (App Store + Google Play)"
  defp title_store(_), do: ""

  defp store_line("apple", locale), do: t(locale, "Store: App Store.", "Store: App Store.")
  defp store_line("google_play", locale), do: t(locale, "Store: Google Play.", "Store: Google Play.")

  defp store_line("all", locale),
    do:
      t(
        locale,
        "Store: App Store und Google Play zusammen (Kundenzahlungen je Währung, keine Umrechnung).",
        "Stores: App Store and Google Play combined (customer billing per currency, no conversion)."
      )

  defp store_line(_none, _locale), do: nil

  defp insight_line(%{kind: kind} = insight, locale) do
    change = signed_percent(change_percent(insight), locale)

    case values(insight, locale) do
      {observed, baseline} when kind != "release_effect" ->
        base = t(locale, "#{observed} statt #{baseline}", "#{observed} instead of #{baseline}")
        if change, do: base <> " (#{change})", else: base

      _ ->
        if change, do: t(locale, "Veränderung: ", "Change: ") <> change, else: nil
    end
  end

  # Figures to show, or `nil` when the insight has none that are safe and meaningful for its kind.
  defp values(%{kind: kind, financial: true} = insight, locale) when kind in ["sales_drop", "sales_surge"] do
    pair(insight, &money(&1, insight.currency, locale))
  end

  defp values(%{financial: true}, _locale), do: nil

  defp values(%{kind: kind} = insight, locale)
       when kind in ["sales_drop", "sales_surge", "downloads_drop", "downloads_surge"] do
    if is_nil(insight.currency), do: pair(insight, &int(&1, locale)), else: nil
  end

  defp values(%{kind: "conversion_decline"} = insight, locale), do: pair(insight, &ratio_percent(&1, locale))

  defp values(%{kind: "rating_drop_after_release"} = insight, locale) do
    pair(insight, fn value -> with text when is_binary(text) <- num(value, locale, 1), do: "Ø " <> text end)
  end

  defp values(_insight, _locale), do: nil

  defp pair(insight, fun) do
    case {fun.(insight.observed_value), fun.(insight.baseline_value)} do
      {observed, baseline} when is_binary(observed) and is_binary(baseline) -> {observed, baseline}
      _ -> nil
    end
  end

  defp confidence_line("high", locale), do: t(locale, "Aussagekraft: hoch.", "Confidence: high.")
  defp confidence_line("medium", locale), do: t(locale, "Aussagekraft: mittel.", "Confidence: medium.")
  defp confidence_line("low", locale), do: t(locale, "Aussagekraft: gering.", "Confidence: low.")
  defp confidence_line(_other, _locale), do: nil

  @doc "Title and body for a source whose import keeps failing (`last_error` is shown sanitised and shortened)."
  @spec source_failure(map(), locale()) :: {String.t(), String.t()}
  def source_failure(source, locale \\ "de") do
    google? = Map.get(source, :store) == "google_play"
    store_mark = if google?, do: " (Google Play)", else: ""

    title =
      t(locale, "Verkaufsdaten-Abruf gestört: ", "Sales data import failing: ") <>
        to_string(source.name) <> store_mark

    last_error = to_string(source.last_error)

    detail =
      if google? and MetriOwl.Sales.Google.Errors.stored?(last_error) do
        MetriOwl.Sales.Sources.error_message(last_error, locale)
      else
        case MetriOwl.ExternalHTTP.sanitize_upstream_text(last_error, 200) do
          "" -> nil
          text -> text
        end
      end

    status =
      if source.status == "attention",
        do:
          t(
            locale,
            "Die Zugriffsrechte oder die Verbindung brauchen Aufmerksamkeit.",
            "Access or the connection needs attention."
          ),
        else: t(locale, "Der letzte Abruf ist fehlgeschlagen.", "The last import failed.")

    body =
      [
        status,
        detail && t(locale, "Meldung: ", "Message: ") <> detail,
        t(
          locale,
          "Bis zur Behebung können Verkaufszahlen veraltet sein; fehlende Tage werden nicht als 0 gezählt.",
          "Until this is fixed, sales figures may be out of date; missing days are not counted as 0."
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    {title, body}
  end

  @doc "Title and body of the summary that replaces alerts beyond the flood cap (counts only, no figures)."
  @spec flood_summary(pos_integer(), locale()) :: {String.t(), String.t()}
  def flood_summary(count, locale \\ "de") do
    title =
      if count == 1,
        do: t(locale, "Ein weiterer Umsatz-Hinweis", "One more sales alert"),
        else: t(locale, "#{count} weitere Umsatz-Hinweise", "#{count} more sales alerts")

    body =
      t(
        locale,
        "Um dich nicht zu überfluten, werden diese Hinweise nicht einzeln gemeldet. Die Details stehen unter Verkäufe → Insights.",
        "To avoid flooding you, these alerts are not sent one by one. See the details under Sales → Insights."
      )

    {title, body}
  end

  # ------------------------------------------------------------------------------------------------ reports

  @doc """
  Title and body announcing a report. `body_data` is the decoded non-financial `body_json`; `finance` the decoded
  `finance_json` and only passed for financial recipients. Counts and the proceeds line are left out when missing.
  """
  @spec report(map(), String.t() | nil, map(), map() | nil, locale()) :: {String.t(), String.t()}
  def report(report, app_name, body_data, finance, locale \\ "de") do
    title = report_label(report, app_name, locale)

    lines =
      Enum.reject(
        [
          t(locale, "Zeitraum: ", "Period: ") <> period(report.period_start, report.period_end, locale),
          downloads_line(body_data, locale),
          reviews_line(body_data, locale),
          developments_line(body_data, locale),
          finance && proceeds_line(finance, locale),
          t(
            locale,
            "Der Bericht ist unter Verkäufe → Berichte verfügbar.",
            "The report is available under Sales → Reports."
          )
        ],
        &(is_nil(&1) or &1 == false)
      )

    {title, Enum.join(lines, "\n")}
  end

  @doc "Short label of a report: \"Wochenbericht: <App>\" (also the title of a single announcement)."
  @spec report_label(map(), String.t() | nil, locale()) :: String.t()
  def report_label(report, app_name, locale \\ "de") do
    subject = app_name || t(locale, "Alle Apps", "All apps")

    kind =
      if report.kind == "monthly",
        do: t(locale, "Monatsbericht", "Monthly report"),
        else: t(locale, "Wochenbericht", "Weekly report")

    "#{kind}: #{subject}"
  end

  @doc """
  Title and body announcing several reports of one pass in one notification: one line per report (no figures, so
  no amounts), at most `limit` lines plus a count of the rest.
  """
  @spec report_bundle([{map(), String.t() | nil}], locale(), pos_integer()) :: {String.t(), String.t()}
  def report_bundle(reports, locale \\ "de", limit \\ 8) do
    count = length(reports)
    title = t(locale, "#{count} neue Verkaufsberichte", "#{count} new sales reports")
    {shown, rest} = Enum.split(reports, limit)

    lines =
      Enum.map(shown, fn {report, app_name} -> report_label(report, app_name, locale) end) ++
        case length(rest) do
          0 -> []
          n -> [t(locale, "… und #{n} weitere", "… and #{n} more")]
        end ++
        [
          t(
            locale,
            "Die Berichte sind unter Verkäufe → Berichte verfügbar.",
            "The reports are available under Sales → Reports."
          )
        ]

    {title, Enum.join(lines, "\n")}
  end

  defp downloads_line(body, locale) do
    with %{} = kpis <- body["kpis"],
         text when is_binary(text) <- int(kpis["downloads"], locale) do
      line = t(locale, "Downloads: ", "Downloads: ") <> text
      delta = get_in(body, ["delta", "downloads", "pct"])
      change = delta && signed_percent(Decimal.mult(to_decimal(delta) || 0, 100), locale)
      if change, do: line <> " (#{change})", else: line
    else
      _ -> nil
    end
  end

  defp reviews_line(body, locale) do
    case get_in(body, ["reviews", "current"]) do
      %{"count" => count} = current when is_integer(count) ->
        negative =
          if is_integer(current["negative"]),
            do: t(locale, ", davon negativ: ", ", negative: ") <> int(current["negative"], locale),
            else: ""

        t(locale, "Neue Reviews: ", "New reviews: ") <> int(count, locale) <> negative

      _ ->
        nil
    end
  end

  defp developments_line(body, locale) do
    case body["insights"] do
      [_ | _] = insights ->
        t(locale, "Auffällige Entwicklungen: ", "Notable developments: ") <> int(length(insights), locale)

      _ ->
        nil
    end
  end

  defp proceeds_line(finance, locale) do
    case finance["proceeds"] do
      %{} = proceeds when map_size(proceeds) > 0 ->
        amounts =
          proceeds
          |> Enum.sort_by(fn {code, _} -> code end)
          |> Enum.map(fn {code, amount} -> money(amount, code, locale) end)
          |> Enum.reject(&is_nil/1)

        if amounts == [],
          do: nil,
          else: t(locale, "Erlös nach Apple-Anteil: ", "Proceeds after Apple's share: ") <> Enum.join(amounts, " · ")

      _ ->
        nil
    end
  end
end
