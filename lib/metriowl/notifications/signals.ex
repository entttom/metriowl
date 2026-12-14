defmodule MetriOwl.Notifications.Signals do
  @moduledoc """
  Refresh signals for the widgets of the mobile apps (interface module of the Notifications area; design.md section
  10 of `add-mobile-app-foundation`). Other areas call `touch/3` when data of a topic changed for an app; the
  matching device push subscriptions are marked as due (`signal_pending`). The delivery pass
  (`MetriOwl.Notifications.DevicePush.process_signals/2`) sends at most one empty request per device in 15 minutes.

  Topics: `sales`, `reviews`, `approvals`, `support`, `rating`.

  Signals are no notifications: no inbox row, no hourly budget, no quiet hours, no matrix. Recipients are the
  devices of enabled users with access to the app (all apps when no app is given) whose target subscribed to the
  topic; `sales` reaches only users with financial access. Nothing is marked in demo mode or when device push is not
  available on the instance.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Notifications.{Data, PushSubscription}

  @topics ~w(sales reviews approvals support rating)

  @doc "The topics a device can subscribe to."
  def topics, do: @topics

  @doc """
  Marks the device subscriptions of users with access to `opts[:app_id]` (all apps when nil) that subscribed to
  `topic` as due. `sales` reaches only users with financial access. Returns `:ok`; never raises.
  """
  def touch(tenant_id, topic, opts \\ []) when is_binary(tenant_id) and topic in @topics and is_list(opts) do
    if MetriOwl.Public.Meta.device_push_available?() do
      mark(tenant_id, topic, opts[:app_id])
    end

    :ok
  rescue
    error ->
      Logger.error("[signals:#{tenant_id}] touch #{topic} failed: #{Exception.message(error) |> String.slice(0, 200)}")
      :ok
  end

  defp mark(tenant_id, topic, app_id) do
    rows =
      PushSubscription
      |> Ash.Query.filter(
        kind == "device" and signal_pending == false and not is_nil(signal_endpoint) and ^topic in signal_topics
      )
      |> Ash.read!(Data.opts(tenant_id))

    if rows != [] do
      allowed = recipients(tenant_id, topic, app_id)

      rows
      |> Enum.filter(&MapSet.member?(allowed, &1.user_id))
      |> Enum.each(&Data.update!(tenant_id, &1, %{signal_pending: true}))
    end
  end

  defp recipients(tenant_id, topic, app_id) do
    users =
      if is_binary(app_id),
        do: Data.users_for_app(tenant_id, app_id),
        else: Enum.filter(Data.users(tenant_id), & &1.enabled)

    users
    |> Enum.filter(&(topic != "sales" or financial?(tenant_id, &1)))
    |> MapSet.new(& &1.id)
  end

  defp financial?(_tenant_id, %{role: "admin"}), do: true
  defp financial?(tenant_id, %{id: id}), do: MetriOwl.Sales.Access.granted?(tenant_id, id)
end
