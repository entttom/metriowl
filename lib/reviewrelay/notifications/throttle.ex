defmodule ReviewRelay.Notifications.Throttle do
  @moduledoc """
  Hourly budget for interrupting channels (push, personal Telegram), the safety net against floods
  (docs/NOTIFICATIONS_CONCEPT.md). Per user and channel at most `hourly_budget/0` notifications are sent in a
  rolling hour; types of the class `:action` (`Preferences.class/1`) count, but are never held back.

  A notification beyond the budget is not sent on that channel (status `skipped` with the budget note); it stays in
  the inbox. The first time a user hits the budget in an hour the delivery pass sends one summary instead
  ("N more notifications in the inbox"); further skips in the same hour stay silent.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{Data, Notification, Preferences}

  @hourly_budget 6
  @window_seconds 3600

  @notes %{
    "push" => "Push-Limit erreicht (höchstens 6 pro Stunde). Die Benachrichtigung steht im Posteingang.",
    "telegram" => "Telegram-Limit erreicht (höchstens 6 pro Stunde). Die Benachrichtigung steht im Posteingang."
  }

  def hourly_budget, do: @hourly_budget

  @doc "The error note of a budget skip on `channel`."
  def note(channel), do: Map.fetch!(@notes, channel)

  @doc "True when `type` must not be sent on `channel` because the user used up the hourly budget."
  def over_budget?(tenant_id, user_id, channel, type, now \\ DateTime.utc_now()) do
    Preferences.class(type) != :action and sent_in_window(tenant_id, user_id, channel, now) >= @hourly_budget
  end

  @doc "Notifications of the user sent on `channel` in the last hour."
  def sent_in_window(tenant_id, user_id, "push", now) do
    since = window_start(now)

    Notification
    |> Ash.Query.filter(user_id == ^user_id and push_status == "sent" and push_sent_at >= ^since)
    |> Ash.count!(Data.opts(tenant_id))
  end

  def sent_in_window(tenant_id, user_id, "telegram", now) do
    since = window_start(now)

    Notification
    |> Ash.Query.filter(user_id == ^user_id and telegram_status == "sent" and telegram_sent_at >= ^since)
    |> Ash.count!(Data.opts(tenant_id))
  end

  @doc "Marks `row` as skipped on `channel` because of the budget."
  def skip(tenant_id, row, "push"),
    do: Data.update!(tenant_id, row, %{push_status: "skipped", push_error: note("push")})

  def skip(tenant_id, row, "telegram"),
    do: Data.update!(tenant_id, row, %{telegram_status: "skipped", telegram_error: note("telegram")})

  @doc """
  True when the budget skips `skipped_ids` of this pass are the user's first on `channel` within the hour, so the
  pass sends one summary.
  """
  def first_skips?(tenant_id, user_id, channel, skipped_ids, now \\ DateTime.utc_now()) do
    since = window_start(now)
    note = note(channel)

    # `updated_at` is the time of the skip, unless the row was marked read since: reading an old skipped row in the
    # inbox must not count as a skip of this hour (it would suppress the next summary). A row skipped and read within
    # the same hour is not counted either; that costs at most one extra summary.

    query =
      case channel do
        "push" ->
          Ash.Query.filter(Notification, user_id == ^user_id and push_error == ^note and updated_at >= ^since)

        "telegram" ->
          Ash.Query.filter(Notification, user_id == ^user_id and telegram_error == ^note and updated_at >= ^since)
      end

    query
    |> Ash.Query.filter(id not in ^skipped_ids and (is_nil(read_at) or read_at < ^since))
    |> Ash.Query.limit(1)
    |> Ash.read!(Data.opts(tenant_id))
    |> Kernel.==([])
  end

  @doc "Title and body of the summary for `count` held-back notifications."
  def summary(count, "en") do
    {"ReviewRelay",
     if(count == 1,
       do: "1 more notification is waiting in your inbox.",
       else: "#{count} more notifications are waiting in your inbox."
     )}
  end

  def summary(count, _locale) do
    {"ReviewRelay",
     if(count == 1,
       do: "1 weitere Benachrichtigung wartet im Posteingang.",
       else: "#{count} weitere Benachrichtigungen warten im Posteingang."
     )}
  end

  defp window_start(now), do: DateTime.add(now, -@window_seconds, :second)
end
