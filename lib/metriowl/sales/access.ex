defmodule MetriOwl.Sales.Access do
  @moduledoc """
  Who may see what in the sales area (contract: `docs/inventory/sales.md`, "Financial access").

  * `scope/1` – the data scope of an actor: `%{app_ids: :all | [app_id], financial?: boolean}`. Every raw-SQL
    aggregation (`Sales.Metrics`, `Sales.Combined`, ...) restricts itself to `app_ids` and omits money unless
    `financial?`, because raw SQL bypasses the Ash policies.
  * `financial?/1` – may the actor see proceeds, revenue and payouts? System actor, admins and users with an explicit
    grant; API credentials only with the effective permission `sales:financial` (see `MetriOwl.Actor.financial?/1`).
  * `grant/2`, `revoke/2`, `list_grants/1` – admin-only management of explicit grants (table `sales_financial_access`),
    audited as `sales.financial_access_granted` / `sales.financial_access_revoked`. Web sessions of admins (the page
    asks for step-up first); API credentials of an admin only with the effective permission `sales:manage`, and
    `grant/2` / `revoke/2` additionally pass `MetriOwl.Auth.StepUp.verify/3` (a confirmed credential).

  A grant takes effect with the next actor that is built for the user. Web actors are rebuilt on every request and on
  every LiveView mount/event re-verification (`MetriOwlWeb.UserAuth.resolve/2` calls `Auth.Access.actor_for_user/3`),
  they are not cached in the session, so a grant or revoke is effective at the user's next page load or event.
  Background jobs build their own actors.
  """

  require Ash.Query
  alias MetriOwl.Accounts.User
  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Sales.SalesFinancialAccess

  @type scope :: %{app_ids: :all | [String.t()], financial?: boolean}

  @doc "Data scope of the actor (app ids and financial visibility)."
  @spec scope(Actor.t()) :: scope()
  def scope(%Actor{kind: :system}), do: %{app_ids: :all, financial?: true}

  def scope(%Actor{kind: kind, app_ids: app_ids} = actor) when kind in [:user, :api_token] do
    %{app_ids: app_ids, financial?: financial?(actor)}
  end

  # Server administrators and anything unknown see no tenant data at all.
  def scope(_actor), do: %{app_ids: [], financial?: false}

  @doc "True when the actor may see financial data (see `MetriOwl.Actor.financial?/1`)."
  @spec financial?(Actor.t() | term()) :: boolean()
  def financial?(%Actor{} = actor), do: Actor.financial?(actor)
  def financial?(_), do: false

  @doc """
  True when the user holds an explicit grant. One indexed lookup on the tenant schema; used when an actor is built
  (`MetriOwl.Auth.Access.actor_for_user/3`).
  """
  @spec granted?(String.t(), String.t()) :: boolean()
  def granted?(tenant_id, user_id) when is_binary(tenant_id) and is_binary(user_id) do
    SalesFinancialAccess
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.exists?(Tenancy.system_opts(tenant_id))
  end

  def granted?(_tenant_id, _user_id), do: false

  @doc """
  All explicit grants of the tenant (admin only), oldest first, as plain maps with the user's name for the settings
  page. Admins are not listed because they always have access.
  """
  @spec list_grants(Actor.t()) :: {:ok, [map()]} | {:error, UserError.t()}
  def list_grants(%Actor{} = actor) do
    with :ok <- require_admin(actor) do
      grants =
        SalesFinancialAccess
        |> Ash.Query.sort(created_at: :asc)
        |> Ash.read!(Tenancy.opts(actor))

      users = users_by_id(actor.tenant_id, Enum.map(grants, & &1.user_id))

      {:ok,
       Enum.map(grants, fn grant ->
         user = Map.get(users, grant.user_id)

         %{
           id: grant.id,
           user_id: grant.user_id,
           granted_by: grant.granted_by,
           granted_at: grant.created_at,
           display_name: user && user.display_name,
           email: user && user.email,
           role: user && user.role
         }
       end)}
    end
  end

  def list_grants(_actor), do: {:error, forbidden()}

  @doc """
  Gives a (non-admin) user financial visibility. Idempotent: an existing grant is returned unchanged and not
  audited again.
  """
  @spec grant(Actor.t(), String.t()) :: {:ok, struct()} | {:error, UserError.t()}
  def grant(%Actor{} = actor, user_id) when is_binary(user_id) do
    opts = Tenancy.opts(actor)

    with :ok <- require_admin(actor),
         :ok <- credential_step_up(actor),
         {:ok, user} <- fetch_user(actor.tenant_id, user_id),
         :ok <- reject_admin_target(user) do
      case existing(actor, user_id) do
        %SalesFinancialAccess{} = row ->
          {:ok, row}

        nil ->
          SalesFinancialAccess
          |> Ash.Changeset.for_create(:create, %{user_id: user.id, granted_by: actor.user_id}, opts)
          |> Ash.create(opts)
          |> case do
            {:ok, row} ->
              audit(actor, "sales.financial_access_granted", user, row)
              {:ok, row}

            {:error, _} ->
              {:error, UserError.new("Der Zugriff konnte nicht erteilt werden.", "The access could not be granted.")}
          end
      end
    end
  end

  def grant(_actor, _user_id), do: {:error, forbidden()}

  @doc "Withdraws an explicit grant. Idempotent: without a grant nothing happens and nothing is audited."
  @spec revoke(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def revoke(%Actor{} = actor, user_id) when is_binary(user_id) do
    with :ok <- require_admin(actor), :ok <- credential_step_up(actor) do
      case existing(actor, user_id) do
        nil ->
          :ok

        %SalesFinancialAccess{} = row ->
          opts = Tenancy.opts(actor)

          case Ash.destroy(row, opts) do
            :ok ->
              audit(actor, "sales.financial_access_revoked", %{id: user_id}, row)
              drop_alert_notifications(actor.tenant_id, user_id)
              :ok

            {:error, _} ->
              {:error, UserError.new("Der Zugriff konnte nicht entzogen werden.", "The access could not be revoked.")}
          end
      end
    end
  end

  def revoke(_actor, _user_id), do: {:error, forbidden()}

  # ------------------------------------------------------------------------------------------------ helpers

  # Tenant admins (web sessions) manage grants. An admin's API credential only with the effective `sales:manage`
  # permission (a plain admin token must not hand out financial access).
  defp require_admin(%Actor{kind: :user} = actor) do
    if Actor.admin?(actor), do: :ok, else: {:error, forbidden()}
  end

  defp require_admin(%Actor{kind: :api_token} = actor) do
    if Actor.admin?(actor) and Actor.permitted?(actor, "sales:manage"), do: :ok, else: {:error, forbidden()}
  end

  defp require_admin(_actor), do: {:error, forbidden()}

  # The web page asks for step-up before a grant or revoke (`MetriOwlWeb.StepUpGuard`); an API credential stands in
  # for it only when it was confirmed by step-up (`StepUp.verify/3`, audited).
  defp credential_step_up(%Actor{kind: :api_token} = actor), do: MetriOwl.Auth.StepUp.verify(actor, %{})
  defp credential_step_up(_actor), do: :ok

  defp forbidden do
    UserError.new(
      "Nur Administratoren dürfen den Zugriff auf Finanzdaten verwalten.",
      "Only administrators can manage access to financial data."
    )
  end

  defp fetch_user(tenant_id, user_id) do
    case Ash.get(User, user_id, Keyword.put(Tenancy.system_opts(tenant_id), :not_found_error?, false)) do
      {:ok, %User{} = user} -> {:ok, user}
      _ -> {:error, UserError.new("Benutzer nicht gefunden.", "User not found.")}
    end
  end

  defp reject_admin_target(%User{role: "admin"}) do
    {:error,
     UserError.new(
       "Administratoren haben immer Zugriff auf Finanzdaten.",
       "Administrators always have access to financial data."
     )}
  end

  defp reject_admin_target(_user), do: :ok

  defp existing(actor, user_id) do
    SalesFinancialAccess
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read_one!(Tenancy.opts(actor))
  end

  # Sales alerts and sales report announcements of a financial user can carry amounts (title/body, also queued
  # e-mails). Their inbox must not keep money after the grant is gone; alerts are transient, so they are removed
  # (QA finding).
  defp drop_alert_notifications(tenant_id, user_id) do
    MetriOwl.Notifications.Notification
    |> Ash.Query.filter(
      user_id == ^user_id and
        (type == "sales_alert" or (type == "report" and contains(group_key, "report:sales:")))
    )
    |> Ash.bulk_destroy(:destroy, %{}, Tenancy.system_opts(tenant_id, strategy: :stream, return_errors?: false))

    :ok
  end

  defp users_by_id(_tenant_id, []), do: %{}

  defp users_by_id(tenant_id, ids) do
    User
    |> Ash.Query.filter(id in ^ids)
    |> Ash.Query.select([:id, :display_name, :email, :role])
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.id, &1})
  end

  defp audit(actor, event, user, row) do
    Audit.log(actor.tenant_id, event,
      entity_type: "user",
      entity_id: user.id,
      detail: %{user_id: user.id, grant_id: row.id},
      actor: actor
    )
  end
end
