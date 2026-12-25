defmodule MetriOwl.ProductAnalytics.DashboardAPIOperations do
  @moduledoc """
  API operations for the personal layout of the product analytics overview (REST `/api/v1/usage/dashboard/…` and
  MCP), see `MetriOwl.Public.Operations` and `MetriOwl.ProductAnalytics.DashboardLayout`.

  The layout always belongs to the token's user (`dashboards:write`); what is saved here is what that user sees on
  `/usage` in the web, and no other user's layout can be read or changed.
  """

  alias MetriOwl.ProductAnalytics.DashboardLayout
  alias MetriOwl.Public.Operation

  @permissions ["dashboards:write"]

  def operations do
    block = %{
      type: "object",
      properties: %{
        id: %{
          type: "string",
          maxLength: 40,
          description:
            "Block id (unknown ids are dropped): #{Enum.join(DashboardLayout.ids(), ", ")}. `apps` shows for several apps, `versions` and `builds` for one app"
        },
        width: %{type: "string", enum: ["full", "half"]},
        collapsed: %{type: "boolean"},
        hidden: %{type: "boolean"},
        settings: %{type: "object", description: "Only the compare block has settings: {\"events\": [names]}"}
      },
      required: ["id"]
    }

    events = %{type: "array", items: %{type: "string", minLength: 1, maxLength: 60}, maxItems: 8}

    [
      Operation.new(
        name: "usage_dashboard_layout_get",
        method: :get,
        path: "/v1/usage/dashboard/layout",
        permissions: @permissions,
        summary: "Own layout of the product analytics overview (blocks in order, width, collapsed, hidden)",
        run: &__MODULE__.get/2
      ),
      Operation.new(
        name: "usage_dashboard_layout_save",
        method: :put,
        path: "/v1/usage/dashboard/layout",
        permissions: @permissions,
        read_only?: false,
        idempotent?: true,
        summary: "Save the own layout of the product analytics overview (unknown blocks are dropped, missing added)",
        input: %{
          type: "object",
          properties: %{blocks: %{type: "array", items: block, maxItems: 50}},
          required: ["blocks"]
        },
        run: &__MODULE__.save/2
      ),
      Operation.new(
        name: "usage_dashboard_events_set",
        method: :put,
        path: "/v1/usage/dashboard/layout/events",
        permissions: @permissions,
        read_only?: false,
        idempotent?: true,
        summary: "Set the events of the comparison chart in the own overview (at most 8)",
        input: %{type: "object", properties: %{events: events}, required: ["events"]},
        run: &__MODULE__.put_events/2
      ),
      Operation.new(
        name: "usage_dashboard_layout_reset",
        method: :post,
        path: "/v1/usage/dashboard/layout/reset",
        permissions: @permissions,
        read_only?: false,
        idempotent?: true,
        summary: "Reset the own overview layout to the default",
        run: &__MODULE__.reset/2
      )
    ]
  end

  @doc false
  def get(actor, _input), do: {:ok, view(DashboardLayout.get(actor))}

  @doc false
  def save(actor, %{"blocks" => blocks}) when is_list(blocks),
    do: {:ok, view(DashboardLayout.save(actor, Enum.filter(blocks, &is_map/1)))}

  @doc false
  def put_events(actor, %{"events" => events}) when is_list(events) do
    layout = actor |> DashboardLayout.get() |> DashboardLayout.put_events(events)
    {:ok, view(DashboardLayout.save(actor, layout))}
  end

  @doc false
  def reset(actor, _input), do: {:ok, view(DashboardLayout.save(actor, DashboardLayout.default()))}

  defp view(layout), do: %{blocks: layout, events: DashboardLayout.events(layout)}
end
