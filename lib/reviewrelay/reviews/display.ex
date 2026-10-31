defmodule ReviewRelay.Reviews.Display do
  @moduledoc """
  Review presentation helpers shared by the work queue, dashboard, workspace and approvals (`src/lib/review-display.ts`).
  """

  @closed_statuses ~w(published pending_publish ignored no_reply imported)

  @doc """
  Statuses that are not open work: SLA tracking ends, they never count as overdue and they are excluded from the
  open/mine/unassigned scopes and from Inbox Zero.
  """
  def closed_statuses, do: @closed_statuses

  def closed_status?(status), do: status in @closed_statuses

  @doc "Statuses that share one user-facing label are filtered and listed as one canonical status."
  def canonical_status("notified"), do: "new"
  def canonical_status("ignored"), do: "no_reply"
  def canonical_status(status), do: status

  @doc "Store of a review: the `source` column, falling back to the platform."
  def store("google_play", _platform), do: "google_play"
  def store("app_store", _platform), do: "app_store"

  def store(_source, platform),
    do: if(String.upcase(to_string(platform || "")) == "ANDROID", do: "google_play", else: "app_store")

  def store_name("google_play"), do: "Google Play"
  def store_name(_), do: "App Store"

  @doc "Store name for a review-like map (`source`, `platform`)."
  def review_store_name(review), do: store_name(store(Map.get(review, :source), Map.get(review, :platform)))

  @doc "Store-side state of a submitted public response (PUBLISHED / PENDING_PUBLISH …)."
  def response_state_label(state, locale) do
    value = String.upcase(to_string(state || ""))

    cond do
      value == "" -> nil
      value == "PUBLISHED" -> if locale == "en", do: "Live in store", else: "Im Store sichtbar"
      value == "PENDING_PUBLISH" -> if locale == "en", do: "Pending store review", else: "Wartet auf Store-Prüfung"
      true -> String.first(value) <> (value |> String.slice(1..-1//1) |> String.downcase() |> String.replace("_", " "))
    end
  end

  @doc "Badge tone for a review status."
  def status_tone(status) when status in ["failed", "error", "publish_failed"], do: "bad"
  def status_tone(status) when status in ["awaiting_approval", "pending_publish"], do: "warn"
  def status_tone(status) when status in ["published", "approved"], do: "good"
  def status_tone(status) when status in ["new", "notified", "draft_ready"], do: "info"
  def status_tone(_), do: "neutral"

  @doc """
  SLA display (`%{tone, label, overdue}`) or nil when there is nothing to show (no deadline or a closed review).
  `now` is a `DateTime`.
  """
  def sla(%{status: status} = review, now, locale, soon_ms \\ 2 * 3_600_000) do
    due = ReviewRelayWeb.Format.to_datetime(Map.get(review, :sla_due_at))

    if is_nil(due) or closed_status?(status) do
      nil
    else
      diff = DateTime.diff(due, now, :millisecond)
      span = ReviewRelayWeb.Format.duration(diff, locale)

      cond do
        diff <= 0 ->
          %{
            tone: "bad",
            overdue: true,
            label: if(locale == "en", do: "Overdue #{span}", else: "Überfällig seit #{span}")
          }

        diff <= soon_ms ->
          %{tone: "warn", overdue: false, label: if(locale == "en", do: "Due in #{span}", else: "Fällig in #{span}")}

        true ->
          %{tone: "neutral", overdue: false, label: if(locale == "en", do: "Due in #{span}", else: "Fällig in #{span}")}
      end
    end
  end

  @doc "Short review headline: the title, or nil for stores without titles."
  def headline(title) do
    case String.trim(to_string(title || "")) do
      "" -> nil
      value -> value
    end
  end

  @doc "Plain excerpt for aria labels / tooltips."
  def excerpt(review, max \\ 80) do
    text =
      (blank_to_nil(Map.get(review, :title)) || blank_to_nil(Map.get(review, :body)) || "")
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  @doc "Platform display name (IOS → iOS …)."
  def platform_name(platform) do
    names = %{
      "IOS" => "iOS",
      "ANDROID" => "Android",
      "MAC_OS" => "macOS",
      "TV_OS" => "tvOS",
      "VISION_OS" => "visionOS",
      "WATCH_OS" => "watchOS"
    }

    Map.get(names, String.upcase(platform)) || ReviewRelayWeb.UILabels.humanize(String.downcase(platform))
  end

  @doc "UTC ISO string or nil for an Apple timestamp with offset (\"…-07:00\")."
  def utc_iso_or_nil(nil), do: nil
  def utc_iso_or_nil(""), do: nil

  def utc_iso_or_nil(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} ->
        {us, _precision} = dt.microsecond
        %{dt | microsecond: {div(us, 1000) * 1000, 3}} |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_iso8601()

      _ ->
        nil
    end
  end

  @doc "Same as `utc_iso_or_nil/1` but returns a `DateTime`."
  def utc_datetime_or_nil(value) do
    case utc_iso_or_nil(value) do
      nil -> nil
      iso -> iso |> DateTime.from_iso8601() |> elem(1)
    end
  end
end
