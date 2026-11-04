defmodule ReviewRelay.Auth.Access do
  @moduledoc "Roles and app access (`src/lib/access.ts`). Builds the `%ReviewRelay.Actor{}` for a tenant user."

  require Ash.Query
  alias ReviewRelay.Accounts.{User, UserAppAccess}
  alias ReviewRelay.Actor

  def normalize_role(role) when role in ["admin", "editor", "viewer"], do: role
  def normalize_role(_), do: "viewer"

  def can_manage_settings?(%{role: role}), do: role == "admin"
  def can_edit_reviews?(%{role: role}), do: role in ["admin", "editor"]
  def can_publish_reviews?(%{role: role}), do: role in ["admin", "editor"]

  @doc "`:all` for admins and users with access_all_apps, else the list of accessible app ids."
  def accessible_app_ids(tenant_id, %User{} = user) do
    if user.role == "admin" or user.access_all_apps do
      :all
    else
      UserAppAccess
      |> Ash.Query.filter(user_id == ^user.id)
      |> Ash.Query.select([:app_id])
      |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant_id))
      |> Enum.map(& &1.app_id)
    end
  end

  def user_can_access_app?(tenant_id, %User{enabled: true} = user, app_id) do
    case accessible_app_ids(tenant_id, user) do
      :all -> true
      ids -> app_id in ids
    end
  end

  def user_can_access_app?(_tenant_id, _user, _app_id), do: false

  @doc """
  Actor for a tenant user (web session). `financial?` is true for admins and for users holding a `sales_financial_access` grant
  (one small query on the tenant schema; admins and API tokens skip it, see `ReviewRelay.Actor.financial?/1`).
  """
  def actor_for_user(%{id: tenant_id, slug: slug}, %User{} = user, extra \\ []) do
    role = normalize_role(user.role)

    struct!(
      Actor,
      Keyword.merge(
        [
          kind: :user,
          tenant_id: tenant_id,
          tenant_slug: to_string(slug),
          user_id: user.id,
          user: user,
          role: role,
          app_ids: accessible_app_ids(tenant_id, user),
          financial?: financial_access?(tenant_id, user, role, extra[:kind])
        ],
        extra
      )
    )
  end

  # Admins always see financial data and API tokens never do, so neither needs the lookup.
  defp financial_access?(_tenant_id, _user, _role, :api_token), do: false
  defp financial_access?(_tenant_id, _user, "admin", _kind), do: true
  defp financial_access?(tenant_id, user, _role, _kind), do: ReviewRelay.Sales.Access.granted?(tenant_id, user.id)

  @doc "Drops knowledge-graph nodes of apps the actor cannot access (and every edge touching them). Root is kept."
  def filter_graph_for_actor(nil, _actor), do: nil
  def filter_graph_for_actor(graph, %Actor{app_ids: :all}), do: graph

  def filter_graph_for_actor(%{root: root, nodes: nodes, edges: edges} = graph, %Actor{app_ids: ids}) do
    visible =
      nodes
      |> Enum.filter(fn node -> node.id == root.id or is_nil(node[:app_id]) or node[:app_id] in ids end)
      |> MapSet.new(& &1.id)

    %{
      graph
      | nodes: Enum.filter(nodes, &MapSet.member?(visible, &1.id)),
        edges:
          Enum.filter(edges, &(MapSet.member?(visible, &1.from_node_id) and MapSet.member?(visible, &1.to_node_id)))
    }
  end
end
