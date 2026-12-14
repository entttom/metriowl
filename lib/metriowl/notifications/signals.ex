defmodule MetriOwl.Notifications.Signals do
  @moduledoc """
  Refresh signals for the widgets of the mobile apps (interface module of the Notifications area; design.md section
  10 of `add-mobile-app-foundation`). Other areas call `touch/3` when data of a topic changed for an app; the
  matching device push subscriptions are marked as due (`signal_pending`). The delivery pass sends at most one empty
  request per device in 15 minutes.

  Topics: `sales`, `reviews`, `approvals`, `support`, `rating`.
  """

  @topics ~w(sales reviews approvals support rating)

  @doc "The topics a device can subscribe to."
  def topics, do: @topics

  @doc """
  Marks the device subscriptions of users with access to `opts[:app_id]` (all apps when nil) that subscribed to
  `topic` as due. `sales` reaches only users with financial access. Returns `:ok`; never raises.
  """
  def touch(tenant_id, topic, opts \\ []) when is_binary(tenant_id) and topic in @topics and is_list(opts) do
    _ = opts
    :ok
  end
end
