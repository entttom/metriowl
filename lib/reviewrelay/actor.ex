defmodule ReviewRelay.Actor do
  @moduledoc """
  The actor passed to every Ash call.

  * `:user` – a tenant user (web session); `tenant_id`, `user` and `role` are set.
  * `:api_token` – a tenant user acting through an API token; `scopes` and `token_id` are set as well.
  * `:server_admin` – a server administrator (control data only, never tenant data).
  * `:system` – background jobs, the importer and tenant provisioning.

  `financial?` is filled when a tenant user's actor is built (`ReviewRelay.Auth.Access.actor_for_user/3`): true for
  admins and for users with an explicit `sales_financial_access` grant. Ask with `financial?/1`, which also covers
  the system actor and never says yes to API tokens.

  `app_ids` is `:all` for admins and users with `access_all_apps`, otherwise the list of accessible app ids.
  Policy checks compare `tenant_id` with the tenant of the query, so a user of tenant A can never read tenant B
  even if a tenant is passed by mistake.
  """

  defstruct kind: nil,
            tenant_id: nil,
            tenant_slug: nil,
            user_id: nil,
            user: nil,
            role: nil,
            app_ids: [],
            scopes: [],
            token_id: nil,
            server_admin_id: nil,
            server_admin: nil,
            session_jti: nil,
            label: nil,
            financial?: false

  @type t :: %__MODULE__{}

  @doc "Actor for background work, tenant provisioning and the importer."
  def system(label \\ "system"), do: %__MODULE__{kind: :system, label: label}

  def system?(%__MODULE__{kind: :system}), do: true
  def system?(_), do: false

  def admin?(%__MODULE__{kind: kind, role: "admin"}) when kind in [:user, :api_token], do: true
  def admin?(_), do: false

  def editor?(%__MODULE__{kind: kind, role: role}) when kind in [:user, :api_token],
    do: role in ["admin", "editor"]

  def editor?(_), do: false

  def tenant_member?(%__MODULE__{kind: kind, tenant_id: id}) when kind in [:user, :api_token],
    do: is_binary(id)

  def tenant_member?(_), do: false

  @doc """
  True when the actor may see financial data (proceeds, revenue, payouts of the sales area): the system actor, admin
  users and users with an explicit grant. API tokens and server administrators never may.
  """
  def financial?(%__MODULE__{kind: :system}), do: true
  def financial?(%__MODULE__{kind: :user, role: "admin"}), do: true
  def financial?(%__MODULE__{kind: :user, financial?: true}), do: true
  def financial?(_), do: false

  def server_admin?(%__MODULE__{kind: :server_admin, server_admin_id: id}), do: is_binary(id)
  def server_admin?(_), do: false

  @doc "True when the actor may see data of the given app."
  def can_access_app?(%__MODULE__{app_ids: :all} = actor, _app_id), do: tenant_member?(actor)

  def can_access_app?(%__MODULE__{app_ids: ids} = actor, app_id) when is_list(ids),
    do: tenant_member?(actor) and app_id in ids

  def can_access_app?(_, _), do: false

  @doc "Audit actor label as written by the Node.js version (`web:<email>`, `api:<token>`, ...)."
  def audit_label(%__MODULE__{label: label}) when is_binary(label), do: label
  def audit_label(%__MODULE__{kind: :api_token, token_id: id}), do: "api:#{id}"

  def audit_label(%__MODULE__{kind: :user, user: user}) when is_map(user),
    do: "web:#{Map.get(user, :email) || Map.get(user, :username)}"

  def audit_label(%__MODULE__{kind: :server_admin, server_admin: admin}) when is_map(admin),
    do: "server:#{Map.get(admin, :username)}"

  def audit_label(%__MODULE__{kind: :system}), do: "system"
  def audit_label(_), do: "unknown"
end
