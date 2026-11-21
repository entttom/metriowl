defmodule ReviewRelay.ProductAnalytics.Query do
  @moduledoc """
  Read context of the product analytics area. Raw SQL bypasses the Ash policies, so every aggregation goes through a
  `t:ctx/0` built from the actor: it carries the tenant and the accessible app ids, and `scope/2` intersects them with
  the app filter. A scope of `:none` never reaches the database. The same contexts serve the dashboard, CSV export,
  REST (`/api/v1/usage/*`) and MCP, so all of them apply exactly the same app permissions.
  """

  alias ReviewRelay.{Actor, Tenancy}
  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Reviews.App

  @type ctx :: %{tenant_id: String.t(), app_ids: :all | [String.t()], today: Date.t()}

  @doc "Context of a tenant member (user or API token), or nil."
  @spec ctx(Actor.t() | term(), keyword()) :: ctx() | nil
  def ctx(actor, opts \\ [])

  def ctx(%Actor{kind: kind, tenant_id: tenant_id, app_ids: app_ids} = actor, opts)
      when kind in [:user, :api_token] and is_binary(tenant_id) do
    if Actor.tenant_member?(actor) do
      %{
        tenant_id: tenant_id,
        app_ids: app_ids,
        today: Keyword.get_lazy(opts, :today, &Date.utc_today/0)
      }
    end
  end

  def ctx(%Actor{kind: :system, tenant_id: tenant_id}, opts) when is_binary(tenant_id),
    do: %{tenant_id: tenant_id, app_ids: :all, today: Keyword.get_lazy(opts, :today, &Date.utc_today/0)}

  def ctx(_actor, _opts), do: nil

  @doc "System context of a tenant (maintenance, rollups)."
  def system_ctx(tenant_id, opts \\ []), do: ctx(%{Actor.system("product_analytics") | tenant_id: tenant_id}, opts)

  @doc """
  App scope for SQL: `nil` = every app of the tenant, a list = these apps, `:none` = nothing accessible. A requested
  app the actor may not access yields `:none` (never "all").
  """
  @spec scope(ctx(), String.t() | nil) :: nil | [String.t()] | :none
  def scope(%{app_ids: :all}, nil), do: nil
  def scope(%{app_ids: :all}, app_id), do: [app_id]
  def scope(%{app_ids: []}, _app_id), do: :none
  def scope(%{app_ids: ids}, nil) when is_list(ids), do: ids
  def scope(%{app_ids: ids}, app_id) when is_list(ids), do: if(app_id in ids, do: [app_id], else: :none)

  @doc "Runs `fun` in the tenant schema (one transaction, `search_path` = tenant)."
  def run(%{tenant_id: tenant_id}, fun), do: SQL.run(tenant_id, fun)

  @doc "Apps the actor may access, sorted by name (Ash, policies apply)."
  @spec accessible_apps(Actor.t()) :: [App.t()]
  def accessible_apps(%Actor{} = actor) do
    App
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.filter(&Actor.can_access_app?(actor, &1.id))
  rescue
    _ -> []
  end

  @doc "One accessible app, or nil."
  @spec accessible_app(Actor.t(), String.t()) :: App.t() | nil
  def accessible_app(%Actor{} = actor, app_id) when is_binary(app_id) do
    if Actor.can_access_app?(actor, app_id) do
      case Ash.get(App, app_id, Tenancy.opts(actor, not_found_error?: false)) do
        {:ok, %App{} = app} -> app
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  def accessible_app(_actor, _app_id), do: nil
end
