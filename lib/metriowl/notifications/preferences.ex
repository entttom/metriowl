defmodule MetriOwl.Notifications.Preferences do
  @moduledoc """
  Personal notification preferences: channel master toggles, the 14 × 4 event/channel matrix, digest settings,
  quiet hours, report toggles and muted apps.

  Every type belongs to one urgency class (`class/1`):

  * `:action` – someone has to act (assignment, mention, approval, publishing error, SLA breach, escalation, failing
    data source). Delivered on every enabled channel and counted as critical for quiet hours.
  * `:info` – good to know, can wait (new review, AI draft, SLA warning, trend, sales alert, support message).
  * `:report` – scheduled summaries (weekly report, executive brief, sales reports). Never pushed by default.

  A matrix cell without a stored row takes the default of its class (`default_cell/2`), so new types and users who
  never saved the matrix get the quiet defaults; stored cells always win.

  Background code loads a user's settings once with `load/2` (`%{prefs, matrix}`) and asks `channel_enabled?/4`.
  """

  require Ash.Query
  alias MetriOwl.Notifications.{LocalTime, NotificationChannelPreference, NotificationPreference}
  alias MetriOwl.Tenancy

  @types ~w(new_review assigned mention draft_ready publish_error approval_required sla_warning sla_breach trend_alert escalation sales_alert report source_error support_message)
  @channels ~w(web email push telegram)
  @action ~w(assigned mention approval_required publish_error sla_breach escalation source_error)
  @report ~w(report)
  @report_kinds ~w(weekly brief sales)
  @presets ~w(essential balanced all)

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
    sla_enabled: true,
    new_review_push_max_rating: 2,
    muted_app_ids_json: "[]",
    report_weekly_enabled: true,
    report_brief_enabled: true,
    report_sales_enabled: true
  }

  def types, do: @types
  def channels, do: @channels
  def defaults, do: @defaults
  def report_kinds, do: @report_kinds
  def presets, do: @presets

  @doc "Urgency class of a type: `:action`, `:info` or `:report`."
  def class(type) do
    type = to_string(type)

    cond do
      type in @action -> :action
      type in @report -> :report
      true -> :info
    end
  end

  @doc "Types grouped by class in display order: `[{:action, types}, {:info, types}, {:report, types}]`."
  def types_by_class do
    for class <- [:action, :info, :report], do: {class, Enum.filter(@types, &(class(&1) == class))}
  end

  @doc "Critical types bypass quiet hours when the user allows it: every type of the class `:action`."
  def critical?(type), do: class(type) == :action

  @doc """
  Default of a matrix cell without a stored row: `:action` on every channel; `:info` and `:report` in the inbox and
  by email, push only for new reviews (limited by `new_review_push_max_rating`), Telegram off.
  """
  def default_cell(type, channel) do
    case {class(type), to_string(channel)} do
      {:action, _} -> true
      {_, "web"} -> true
      {_, "email"} -> true
      {:info, "push"} -> to_string(type) == "new_review"
      _ -> false
    end
  end

  @doc "The complete matrix of a preset (`essential`, `balanced`, `all`)."
  def preset_matrix(preset) when preset in @presets do
    for type <- @types, channel <- @channels, into: %{} do
      value =
        case preset do
          "essential" -> class(type) == :action or channel == "web"
          "balanced" -> default_cell(type, channel)
          "all" -> true
        end

      {"#{type}:#{channel}", value}
    end
  end

  @doc "The preset whose matrix equals `matrix` (full matrix from `matrix/2`), or nil."
  def matching_preset(matrix), do: Enum.find(@presets, &(preset_matrix(&1) == matrix))

  @doc "App ids the user muted (hints and reports of these apps are not created)."
  def muted_app_ids(prefs) do
    case Jason.decode(to_string(Map.get(prefs, :muted_app_ids_json) || "[]")) do
      {:ok, ids} when is_list(ids) -> Enum.filter(ids, &is_binary/1)
      _ -> []
    end
  end

  @doc "True when `app_id` is muted for a type; `:action` types are never muted."
  def app_muted?(prefs, type, app_id) do
    is_binary(app_id) and class(type) != :action and app_id in muted_app_ids(prefs)
  end

  @doc "Report toggle (`weekly`, `brief`, `sales`); nil (no report) is always enabled."
  def report_enabled?(_prefs, nil), do: true
  def report_enabled?(prefs, "weekly"), do: Map.get(prefs, :report_weekly_enabled, true)
  def report_enabled?(prefs, "brief"), do: Map.get(prefs, :report_brief_enabled, true)
  def report_enabled?(prefs, "sales"), do: Map.get(prefs, :report_sales_enabled, true)
  def report_enabled?(_prefs, _kind), do: true

  @doc "Reports are announced from the user's digest hour on (local time of the user's zone)."
  def report_due?(prefs, now \\ DateTime.utc_now()) do
    LocalTime.parts(prefs.timezone, now).hour >= prefs.digest_hour
  end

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
        do: {"#{type}:#{channel}", Map.get(stored, "#{type}:#{channel}", default_cell(type, channel))}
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

  @doc """
  Event enabled AND channel master AND matrix cell (stored or class default) AND, for pushed new reviews, the
  push star threshold (`ctx` from `load/2`).
  """
  def channel_enabled?(%{prefs: prefs, matrix: matrix}, type, channel, rating \\ nil) do
    type = to_string(type)
    channel = to_string(channel)

    event_enabled?(prefs, type, rating) and channel_master?(prefs, channel) and
      Map.get(matrix, "#{type}:#{channel}", default_cell(type, channel)) and
      push_rating_ok?(prefs, type, channel, rating)
  end

  defp push_rating_ok?(prefs, "new_review", "push", rating) when is_integer(rating),
    do: rating <= Map.get(prefs, :new_review_push_max_rating, 2)

  defp push_rating_ok?(_prefs, _type, _channel, _rating), do: true

  @doc "`notificationChannelEnabled` for a single check."
  def channel_enabled_for?(tenant_id, user_id, type, channel, rating \\ nil),
    do: channel_enabled?(load(tenant_id, user_id), type, channel, rating)

  @doc "Writes all matrix cells of the user (`matrix` maps \"type:channel\" to boolean; missing = false)."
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
  defp ash_opts(_tenant_id, %MetriOwl.Actor{} = actor), do: Tenancy.opts(actor)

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
