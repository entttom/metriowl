defmodule MetriOwl.Public.Operations do
  @moduledoc """
  Directory of all public API operations (`MetriOwl.Public.Operation`). REST (`MetriOwlWeb.API.V1.OperationController`),
  MCP (`MetriOwl.Public.MCP`) and the OpenAPI document (`MetriOwl.Public.OpenAPI`) are all built from it.

  Every area contributes its operations in `lib/metriowl/<area>/api_operations.ex` as
  `MetriOwl.<Area>.APIOperations.operations/0` (an area may split them, e.g. `MetriOwl.Reviews.StoreAPIOperations`);
  the functions there call only that area's interface modules. Modules that do not exist contribute nothing.
  """

  alias MetriOwl.Auth.Permissions
  alias MetriOwl.Public.Operation

  @sources [
    MetriOwl.Public.APIOperations,
    MetriOwl.Auth.APIOperations,
    MetriOwl.Reviews.APIOperations,
    MetriOwl.Reviews.StoreAPIOperations,
    MetriOwl.Notifications.APIOperations,
    MetriOwl.AI.APIOperations,
    MetriOwl.Intelligence.APIOperations,
    MetriOwl.Insights.APIOperations,
    MetriOwl.Sales.APIOperations,
    MetriOwl.Sales.DashboardAPIOperations,
    MetriOwl.ASO.APIOperations,
    MetriOwl.ProductAnalytics.APIOperations,
    MetriOwl.ProductAnalytics.DashboardAPIOperations,
    MetriOwl.Support.APIOperations,
    MetriOwl.Support.AnnouncementAPIOperations,
    MetriOwl.Settings.APIOperations,
    MetriOwl.Settings.IntegrationAPIOperations
  ]

  @doc "Modules that may contribute operations."
  def sources, do: @sources

  @doc "All operations (areas without a module contribute nothing)."
  @spec all() :: [Operation.t()]
  def all do
    extra = Application.get_env(:metriowl, :extra_api_operations, [])

    (@sources ++ extra)
    |> Enum.filter(&(Code.ensure_loaded?(&1) and function_exported?(&1, :operations, 0)))
    |> Enum.flat_map(& &1.operations())
  end

  @doc "Operation by MCP tool name."
  def by_name(name) when is_binary(name), do: Enum.find(all(), &(&1.name == name))
  def by_name(_), do: nil

  @doc """
  Operation and path parameters for a REST request, or nil. When several operations match, fixed segments win over
  parameters, compared from the left (`GET /v1/apps/duplicates` beats `GET /v1/apps/:id`).
  """
  def route(method, segments) when is_binary(method) and is_list(segments) do
    all()
    |> Enum.flat_map(fn op ->
      case op.path && Operation.match(op, method, segments) do
        {:ok, params} -> [{op, params}]
        _ -> []
      end
    end)
    |> Enum.max_by(fn {op, _} -> specificity(op) end, fn -> nil end)
  end

  # One digit per segment: 1 for a fixed segment, 0 for a parameter; compared as a list (left to right).
  defp specificity(op), do: Enum.map(Operation.segments(op), &if(String.starts_with?(&1, ":"), do: 0, else: 1))

  @doc "True when some operation has this path with another method (405 instead of 404)."
  def path_exists?(segments) do
    Enum.any?(all(), fn op ->
      op.path && Enum.any?(~w(GET POST PUT PATCH DELETE), &(Operation.match(op, &1, segments) != :nomatch))
    end)
  end

  @doc """
  Consistency problems of the directory (empty when fine): duplicate names or routes, unknown permissions, a
  `min_role` below the minimum role of a permission, names that do not follow the pattern.
  """
  def problems do
    ops = all()

    dup_names = ops |> Enum.frequencies_by(& &1.name) |> Enum.filter(fn {_, n} -> n > 1 end) |> Enum.map(&elem(&1, 0))

    dup_routes =
      ops
      |> Enum.filter(& &1.path)
      |> Enum.frequencies_by(&{&1.method, &1.path})
      |> Enum.filter(fn {_, n} -> n > 1 end)
      |> Enum.map(&elem(&1, 0))

    per_op =
      Enum.flat_map(ops, fn op ->
        unknown = Enum.reject(op.permissions, &Permissions.known?/1)

        low =
          Enum.filter(op.permissions, fn p ->
            Permissions.known?(p) and not Permissions.role_at_least?(op.min_role, Permissions.get(p).min_role)
          end)

        []
        |> add(unknown != [], {:unknown_permission, op.name, unknown})
        |> add(low != [], {:min_role_too_low, op.name, low})
        |> add(not Regex.match?(~r/^[a-z][a-z0-9_]*$/, op.name), {:bad_name, op.name})
        |> add(op.path && not String.starts_with?(op.path, "/v1/"), {:bad_path, op.name})
        |> add(op.read_only? and op.destructive?, {:read_only_destructive, op.name})
      end)

    Enum.map(dup_names, &{:duplicate_name, &1}) ++ Enum.map(dup_routes, &{:duplicate_route, &1}) ++ per_op
  end

  defp add(list, true, item), do: [item | list]
  defp add(list, _, _), do: list
end
