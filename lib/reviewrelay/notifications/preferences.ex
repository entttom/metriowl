defmodule ReviewRelay.Notifications.Preferences do
  @moduledoc """
  Personal notification preferences (port of the preference part of src/lib/notifications.ts): channel master
  toggles, the 11 × 4 event/channel matrix (a missing row means enabled), digest settings and quiet hours.

  Background code loads a user's settings once with `load/2` (`%{prefs, matrix}`) and asks `channel_enabled?/4`.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{LocalTime, NotificationChannelPreference, NotificationPreference}
  alias ReviewRelay.Tenancy

  @types ~w(new_review assigned mention draft_ready publish_error approval_required sla_warning sla_breach trend_alert escalation sales_alert)
  @channels ~w(web email push telegram)
  @critical ~w(publish_error sla_breach escalation)

  @defaults %{
    web_enabled: true,
    email_enabled: false,
    push_enabled: false,
    telegram_enabled: false,
    email_digest_enabled: false,
    digest_hour: 8,
    timezone: "Europe/Vienna",
    quiet_hours_enabled: false,
    quiet_start: "22:00",
    quiet_end: "07:00",
    critical_bypass_quiet_hours: false,
    last_digest_at: nil,
    new_review_enabled: true,
    new_review_max_rating: 5,
    assignment_enabled: true,
    mention_enabled: true,
    publish_error_enabled: true,
    approval_required_enabled: true,
    sla_enabled: true
  }

  def types, do: @types
  def channels, do: @channels
  def defaults, do: @defaults
  def critical?(type), do: to_string(type) in @critical

  @doc "Preference map of a user (defaults when no row exists)."
  def for_user(tenant_id, user_id) do
    case row(tenant_id, user_id) do
      nil -> @defaults
      row -> Map.take(row, Map.keys(@defaults))
    end
  end

  @doc "The stored preference row or nil."
  def row(tenant_id, user_id) do
    NotificationPreference
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  @doc "Matrix of stored cells `%{\"type:channel\" => boolean}` (missing cells are enabled)."
  def stored_matrix(tenant_id, user_id) do
    NotificationChannelPreference
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{"#{&1.event_type}:#{&1.channel}", &1.enabled})
  end

  @doc "Full matrix with defaults (every type × channel)."
  def matrix(tenant_id, user_id) do
    stored = stored_matrix(tenant_id, user_id)

    for type <- @types,
        channel <- @channels,
        into: %{},
        do: {"#{type}:#{channel}", Map.get(stored, "#{type}:#{channel}", true)}
  end

  @doc "Preferences and stored matrix of a user, for repeated checks in one pass."
  def load(tenant_id, user_id), do: %{prefs: for_user(tenant_id, user_id), matrix: stored_matrix(tenant_id, user_id)}

  @doc "Event toggle (new reviews also honour the star threshold)."
  def event_enabled?(prefs, type, rating \\ nil)

  def event_enabled?(prefs, "new_review", rating),
    do: prefs.new_review_enabled and (is_nil(rating) or rating <= prefs.new_review_max_rating)

  def event_enabled?(prefs, "assigned", _), do: prefs.assignment_enabled
  def event_enabled?(prefs, "mention", _), do: prefs.mention_enabled
  def event_enabled?(prefs, "publish_error", _), do: prefs.publish_error_enabled
  def event_enabled?(prefs, "approval_required", _), do: prefs.approval_required_enabled
  def event_enabled?(prefs, type, _) when type in ["sla_warning", "sla_breach"], do: prefs.sla_enabled
  def event_enabled?(_prefs, _type, _), do: true

  @doc "Master toggle of a channel."
  def channel_master?(prefs, "web"), do: prefs.web_enabled
  def channel_master?(prefs, "email"), do: prefs.email_enabled
  def channel_master?(prefs, "push"), do: prefs.push_enabled
  def channel_master?(prefs, _), do: prefs.telegram_enabled

  @doc "Event enabled AND channel master AND matrix cell (`ctx` from `load/2`)."
  def channel_enabled?(%{prefs: prefs, matrix: matrix}, type, channel, rating \\ nil) do
    type = to_string(type)

    event_enabled?(prefs, type, rating) and channel_master?(prefs, channel) and
      Map.get(matrix, "#{type}:#{channel}", true)
  end

  @doc "`notificationChannelEnabled` for a single check."
  def channel_enabled_for?(tenant_id, user_id, type, channel, rating \\ nil),
    do: channel_enabled?(load(tenant_id, user_id), type, channel, rating)

  @doc "Writes all 44 matrix cells of the user (`matrix` maps \"type:channel\" to boolean; missing = false)."
  def save_matrix(tenant_id, actor_or_system, user_id, matrix) do
    opts = ash_opts(tenant_id, actor_or_system)

    inputs =
      for type <- @types, channel <- @channels do
        %{user_id: user_id, event_type: type, channel: channel, enabled: Map.get(matrix, "#{type}:#{channel}") == true}
      end

    result =
      Ash.bulk_create(
        inputs,
        NotificationChannelPreference,
        :set,
        Keyword.merge(opts, return_errors?: true, stop_on_error?: true, transaction: :all)
      )

    case result do
      %Ash.BulkResult{status: :success} -> :ok
      %Ash.BulkResult{errors: errors} -> {:error, errors}
    end
  end

  defp ash_opts(tenant_id, :system), do: Tenancy.system_opts(tenant_id)
  defp ash_opts(_tenant_id, %ReviewRelay.Actor{} = actor), do: Tenancy.opts(actor)

  # ------------------------------------------------------------------------------------------- quiet hours

  @doc "Minutes since midnight for \"HH:MM\", nil when invalid."
  def minutes_of_day(value) when is_binary(value) do
    case Regex.run(~r/^(\d{2}):(\d{2})$/, value) do
      [_, h, m] ->
        {hour, minute} = {String.to_integer(h), String.to_integer(m)}
        if hour > 23 or minute > 59, do: nil, else: hour * 60 + minute

      _ ->
        nil
    end
  end

  def minutes_of_day(_), do: nil

  @doc "True while the user's quiet hours are active (local time of the user's zone; ranges may wrap midnight)."
  def quiet_time?(prefs, now \\ DateTime.utc_now()) do
    start = minutes_of_day(prefs.quiet_start)
    stop = minutes_of_day(prefs.quiet_end)

    if not prefs.quiet_hours_enabled or is_nil(start) or is_nil(stop) or start == stop do
      false
    else
      local = LocalTime.parts(prefs.timezone, now)
      current = local.hour * 60 + local.minute
      if start < stop, do: current >= start and current < stop, else: current >= start or current < stop
    end
  end

  @doc "Quiet hours hold the notification back unless it is critical and the user lets critical ones through."
  def quiet_hours_block?(prefs, type, now \\ DateTime.utc_now()),
    do: quiet_time?(prefs, now) and not (prefs.critical_bypass_quiet_hours and critical?(type))
end
