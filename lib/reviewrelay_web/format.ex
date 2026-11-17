defmodule ReviewRelayWeb.Format do
  @moduledoc """
  The one formatting module for dates, relative times, durations and numbers (`src/lib/format.ts`).
  German output follows de-AT, English en-US. Every helper renders nil/invalid input as an em dash.
  Times are shown in UTC (the Node.js container ran in UTC as well).
  """

  @dash "—"
  @months_de ~w(Jän. Feb. März Apr. Mai Juni Juli Aug. Sep. Okt. Nov. Dez.)
  @months_en ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  def dash, do: @dash

  @doc """
  An external URL for an `href` (issue, ticket, project or source links from third-party data), or nil unless it is
  an absolute http(s) URL with a host (security review finding 12: no `javascript:` or `data:` links).
  """
  def external_href(value) when is_binary(value) do
    case URI.parse(String.trim(value)) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        String.trim(value)

      _ ->
        nil
    end
  end

  def external_href(_value), do: nil

  @doc "Parses DateTime, NaiveDateTime, Date, ISO strings and unix milliseconds."
  def to_datetime(nil), do: nil
  def to_datetime(""), do: nil
  def to_datetime(%DateTime{} = dt), do: dt
  def to_datetime(%NaiveDateTime{} = n), do: DateTime.from_naive!(n, "Etc/UTC")
  def to_datetime(%Date{} = d), do: DateTime.new!(d, ~T[00:00:00], "Etc/UTC")
  def to_datetime(ms) when is_integer(ms), do: DateTime.from_unix!(ms, :millisecond)

  def to_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} ->
        dt

      _ ->
        case Date.from_iso8601(value) do
          {:ok, d} -> to_datetime(d)
          _ -> nil
        end
    end
  end

  def to_datetime(_), do: nil

  @doc ~S|"25.10.2026, 14:32" / "Oct 25, 2026, 2:32 PM"|
  def date_time(value, locale) do
    case to_datetime(value) do
      nil -> @dash
      dt -> date(dt, locale) <> ", " <> time(dt, locale)
    end
  end

  @doc ~S|"25.10.2026" / "Oct 25, 2026"|
  def date(value, locale) do
    case to_datetime(value) do
      nil -> @dash
      dt when locale == "en" -> "#{Enum.at(@months_en, dt.month - 1)} #{dt.day}, #{dt.year}"
      dt -> "#{pad(dt.day)}.#{pad(dt.month)}.#{dt.year}"
    end
  end

  @doc ~S|"25. Okt." / "Oct 25"|
  def short_date(value, locale) do
    case to_datetime(value) do
      nil -> @dash
      dt when locale == "en" -> "#{Enum.at(@months_en, dt.month - 1)} #{dt.day}"
      dt -> "#{dt.day}. #{Enum.at(@months_de, dt.month - 1)}"
    end
  end

  defp time(dt, "en") do
    hour = rem(dt.hour + 11, 12) + 1
    "#{hour}:#{pad(dt.minute)} #{if dt.hour < 12, do: "AM", else: "PM"}"
  end

  defp time(dt, _), do: "#{pad(dt.hour)}:#{pad(dt.minute)}"

  @units [
    {:year, 365 * 86_400_000},
    {:month, 30 * 86_400_000},
    {:week, 7 * 86_400_000},
    {:day, 86_400_000},
    {:hour, 3_600_000},
    {:minute, 60_000}
  ]

  @doc ~S|"vor 3 Std." / "in 2 Tagen" / "gerade eben" (en: "3 hr. ago" / "in 2 days" / "just now")|
  def relative(value, locale, now \\ DateTime.utc_now()) do
    case to_datetime(value) do
      nil ->
        @dash

      dt ->
        diff = DateTime.diff(dt, now, :millisecond)
        abs = abs(diff)

        if abs < 60_000 do
          if locale == "en", do: "just now", else: "gerade eben"
        else
          {unit, ms} = Enum.find(@units, fn {_, ms} -> abs >= ms end) || {:minute, 60_000}
          relative_text(round(diff / ms), unit, locale)
        end
    end
  end

  defp relative_text(n, unit, "en") do
    labels = %{year: "yr.", month: "mo.", week: "wk.", day: "day", hour: "hr.", minute: "min."}
    label = if unit == :day and abs(n) != 1, do: "days", else: labels[unit]

    cond do
      n == -1 and unit == :day -> "yesterday"
      n == 1 and unit == :day -> "tomorrow"
      n < 0 -> "#{abs(n)} #{label} ago"
      true -> "in #{n} #{label}"
    end
  end

  # Short German wording of `Intl.RelativeTimeFormat("de", style: "short")`: hours and minutes are abbreviated,
  # days, weeks, months and years are written out in the dative ("vor 3 Tagen", "in 1 Monat"). Single letters such
  # as "M." were ambiguous (Monate/Minuten).
  @de_units %{
    year: {"Jahr", "Jahren"},
    month: {"Monat", "Monaten"},
    week: {"Woche", "Wochen"},
    day: {"Tag", "Tagen"},
    hour: {"Std.", "Std."},
    minute: {"Min.", "Min."}
  }

  defp relative_text(n, unit, _) do
    {one, many} = @de_units[unit]
    label = if abs(n) == 1, do: one, else: many

    cond do
      n == -1 and unit == :day -> "gestern"
      n == 1 and unit == :day -> "morgen"
      n < 0 -> "vor #{abs(n)} #{label}"
      true -> "in #{n} #{label}"
    end
  end

  @doc ~S|Duration without direction: "45 Min." / "2 Std." / "3 Tg." (en: "45 min" / "2 h" / "3 d").|
  def duration(ms, locale, digits \\ 0)

  def duration(ms, locale, digits) when is_number(ms) do
    abs = abs(ms)
    en = locale == "en"

    cond do
      abs < 3_600_000 -> "#{max(1, round(abs / 60_000))} #{if en, do: "min", else: "Min."}"
      abs < 2 * 86_400_000 -> "#{number(abs / 3_600_000, locale, 0, digits)} #{if en, do: "h", else: "Std."}"
      true -> "#{number(abs / 86_400_000, locale, 0, digits)} #{if en, do: "d", else: "Tg."}"
    end
  end

  def duration(_, _, _), do: @dash

  @doc "Integer with grouping (1,234 / 1.234)."
  def int(value, locale) do
    case finite(value) do
      nil -> @dash
      n -> number(round(n), locale, 0, 0)
    end
  end

  @doc "Fixed decimals."
  def num(value, locale, digits \\ 1) do
    case finite(value) do
      nil -> @dash
      n -> number(n, locale, digits, digits)
    end
  end

  @doc "Average star rating (2 decimals); zero means no data."
  def rating(value, locale) do
    case finite(value) do
      n when is_number(n) and n > 0 -> number(n, locale, 2, 2)
      _ -> @dash
    end
  end

  @doc "Signed number, e.g. +0.42 / −1.10."
  def signed(value, locale, digits \\ 2) do
    case finite(value) do
      nil -> @dash
      n -> sign(n) <> number(abs(n), locale, digits, digits)
    end
  end

  @doc "Ratio (0–1) as percent; one decimal below 10 %, otherwise whole numbers."
  def pct(ratio, locale, digits \\ nil) do
    case finite(ratio) do
      nil ->
        @dash

      n ->
        v = abs(n * 100)
        d = digits || if(v > 0 and v < 10, do: 1, else: 0)
        number(n * 100, locale, 0, d) <> if(locale == "en", do: "%", else: " %")
    end
  end

  @doc "Difference between two ratios in percentage points."
  def pp(delta, locale) do
    case finite(delta) do
      nil -> @dash
      n -> "#{sign(n)}#{number(abs(round(n * 100)), locale, 0, 0)} #{if locale == "en", do: "pp", else: "PP"}"
    end
  end

  @doc "Relative change between two values (nil when the base is zero)."
  def change(current, previous) do
    with c when is_number(c) <- finite(current),
         p when is_number(p) and p != 0 <- finite(previous) do
      (c - p) / abs(p)
    else
      _ -> nil
    end
  end

  def signed_pct(ratio, locale) do
    case finite(ratio) do
      nil -> @dash
      n -> sign(n) <> pct(abs(n), locale, 0)
    end
  end

  @doc "Currency; small amounts keep up to 4 decimals (AI costs like $0.0042)."
  def money(value, locale, currency \\ "USD") do
    case finite(value) do
      nil ->
        @dash

      n ->
        digits = if n != 0 and abs(n) < 1, do: 4, else: 2
        amount = number(n, locale, 2, digits)
        symbol = if currency == "USD", do: "$", else: currency
        if locale == "en", do: "#{symbol}#{amount}", else: "#{amount} #{symbol}"
    end
  end

  @doc "Durations given in hours (one decimal)."
  def hours(value, locale) do
    case finite(value) do
      n when is_number(n) and n >= 0 -> duration(n * 3_600_000, locale, 1)
      _ -> @dash
    end
  end

  def minutes(value, locale) do
    case finite(value) do
      nil -> @dash
      n -> hours(n / 60, locale)
    end
  end

  @doc "Store platform identifiers → display names."
  def platform_label(nil), do: @dash
  def platform_label(""), do: @dash

  def platform_label(value) do
    %{
      "ios" => "iOS",
      "android" => "Android",
      "macos" => "macOS",
      "ipados" => "iPadOS",
      "tvos" => "tvOS",
      "watchos" => "watchOS",
      "visionos" => "visionOS",
      "apple" => "Apple",
      "google" => "Google Play",
      "google_play" => "Google Play"
    }
    |> Map.get(String.downcase(value), value)
  end

  @doc "Number with locale separators and between `min` and `max` decimals."
  def number(n, locale, min, max) do
    rounded = if max == 0, do: round(n) * 1.0, else: Float.round(n * 1.0, max)
    [int_part | rest] = :erlang.float_to_binary(abs(rounded), decimals: max) |> String.split(".")
    frac = rest |> List.first("") |> String.trim_trailing("0") |> String.pad_trailing(min, "0")
    {group, decimal} = if locale == "en", do: {",", "."}, else: {".", ","}

    grouped =
      int_part
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.map_join(group, &Enum.join/1)
      |> String.reverse()

    prefix = if rounded < 0, do: "−", else: ""
    prefix <> grouped <> if(frac == "", do: "", else: decimal <> frac)
  end

  defp sign(n) when n > 0, do: "+"
  defp sign(n) when n < 0, do: "−"
  defp sign(_), do: ""

  defp finite(nil), do: nil
  defp finite(""), do: nil
  defp finite(n) when is_number(n), do: n

  defp finite(s) when is_binary(s) do
    case Float.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp finite(_), do: nil

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")
end
