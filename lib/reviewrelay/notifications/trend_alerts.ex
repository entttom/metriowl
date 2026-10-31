defmodule ReviewRelay.Notifications.TrendAlerts do
  @moduledoc """
  Edge-triggered trend alerts (port of src/lib/trend-notifications.ts). Active trends come from
  `ReviewRelay.Intelligence.Analytics.detect_trends/1`; admins of the app are notified only when a trend becomes active
  (`trend_alert_state.active` false → true). Trends that disappeared are set inactive, so they alert again later.
  """

  require Ash.Query

  alias ReviewRelay.Notifications.{Core, Data, Ext, TrendAlertState}

  @doc "Returns the number of notifications created."
  def process(tenant_id) do
    alerts = ReviewRelay.Intelligence.Analytics |> Ext.call(:detect_trends, [tenant_id]) |> List.wrap()
    now = Data.now()
    active_keys = MapSet.new(alerts, &field(&1, :key))

    generated =
      Enum.reduce(alerts, 0, fn alert, generated ->
        case Data.app(tenant_id, field(alert, :app_id)) do
          nil -> generated
          app -> generated + handle(tenant_id, alert, app, now)
        end
      end)

    TrendAlertState
    |> Ash.Query.filter(active == true)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.reject(&MapSet.member?(active_keys, &1.alert_key))
    |> Enum.each(&Data.update!(tenant_id, &1, %{active: false}))

    generated
  end

  defp handle(tenant_id, alert, app, now) do
    key = field(alert, :key)
    state = Data.get(TrendAlertState, tenant_id, key)
    already_active = match?(%{active: true}, state)

    created =
      if already_active do
        0
      else
        count =
          tenant_id
          |> Data.admins_for_app(app.id)
          |> Enum.count(fn admin ->
            match?(
              {:ok, _},
              Core.create(tenant_id, admin.id, "trend_alert",
                title: field(alert, :title),
                body: field(alert, :detail),
                app_id: app.id
              )
            )
          end)

        ReviewRelay.Audit.log(tenant_id, "analytics.trend_alert",
          entity_type: "app",
          entity_id: app.id,
          actor: "worker",
          detail: %{
            key: key,
            severity: field(alert, :severity),
            title: field(alert, :title),
            detail: field(alert, :detail)
          }
        )

        count
      end

    values = %{
      app_id: app.id,
      active: true,
      last_sent_at: if(already_active, do: state.last_sent_at, else: now),
      last_seen_at: now
    }

    if state,
      do: Data.update!(tenant_id, state, values),
      else: Data.create!(tenant_id, TrendAlertState, Map.put(values, :alert_key, key))

    created
  end

  defp field(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
