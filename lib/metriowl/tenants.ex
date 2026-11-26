defmodule MetriOwl.Tenants do
  @moduledoc """
  Tenant lifecycle (port of `src/app/api/server/tenants/*` and the tenant helpers of `src/lib/control-db.ts`).

  Creating a tenant inserts the control row, creates and migrates the schema `tenant_<id>`, seeds defaults,
  inserts the first admin and its login-directory row and writes `tenant.created` to the control audit log.
  Any failure removes the tenant row and the schema again. There is no tenant deletion (as in the Node.js version).
  """

  require Ash.Query
  alias MetriOwl.Accounts.User
  alias MetriOwl.Control.Tenant
  alias MetriOwl.{Tenancy, UserError}

  @system [actor: MetriOwl.Actor.system()]
  @reserved ~w(server admin api setup login help share health www)
  @slug ~r/^[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?$/

  def get(id) when is_binary(id), do: Ash.get(Tenant, id, Keyword.put(@system, :not_found_error?, false))

  def get_by_slug(slug) when is_binary(slug) do
    slug = slug |> String.trim() |> String.downcase()
    Tenant |> Ash.Query.filter(slug == ^slug) |> Ash.read_one(@system)
  end

  @doc "Enabled tenant by id, or nil."
  def enabled(id) do
    case get(id) do
      {:ok, %Tenant{enabled: true} = tenant} -> tenant
      _ -> nil
    end
  end

  def list(include_disabled \\ true) do
    Tenant
    |> then(fn q -> if include_disabled, do: q, else: Ash.Query.filter(q, enabled == true) end)
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(@system)
  end

  @doc """
  Creates a tenant. `attrs`: `name`, `slug`, `admin_display_name`, `admin_email`, `admin_password`,
  `admin_password_confirm`. Options: `server_admin_id` (for the audit entry).
  """
  def create(attrs, opts \\ []) do
    name = attrs |> get_attr(:name) |> String.trim()
    slug = attrs |> get_attr(:slug) |> String.trim() |> String.downcase()
    display_name = attrs |> get_attr(:admin_display_name, "Administrator") |> String.trim()
    email = attrs |> get_attr(:admin_email) |> String.trim() |> String.downcase()
    password = get_attr(attrs, :admin_password)
    confirm = get_attr(attrs, :admin_password_confirm, password)

    with :ok <- validate(name, slug, display_name, email, password, confirm),
         password_hash = MetriOwl.Auth.Passwords.hash(password),
         :ok <- email_available(email),
         {:ok, tenant} <- insert_tenant(name, slug) do
      try do
        Tenancy.create_schema!(tenant.id)
        MetriOwl.Tenancy.Seeds.run(tenant.id)

        user =
          User
          |> Ash.Changeset.for_create(:create, %{
            username: username_from_email(email),
            display_name: display_name,
            email: email,
            password_hash: password_hash,
            role: "admin",
            access_all_apps: true,
            enabled: true
          })
          |> Ash.create!(Tenancy.system_opts(tenant.id))

        case MetriOwl.LoginDirectory.upsert(tenant.id, user.id, email, true) do
          {:ok, _} -> :ok
          {:error, :login_email_already_exists} -> throw(:email_taken)
          {:error, error} -> raise "login directory: #{inspect(error)}"
        end

        tenant = tenant |> Ash.Changeset.for_update(:update, %{enabled: true}) |> Ash.update!(@system)

        MetriOwl.ControlAudit.log("tenant.created",
          server_admin_id: opts[:server_admin_id],
          tenant_id: tenant.id,
          detail: %{slug: slug, name: name, initialAdminEmail: email}
        )

        {:ok, %{tenant: tenant, admin: user}}
      rescue
        error ->
          rollback(tenant)
          reraise error, __STACKTRACE__
      catch
        :email_taken ->
          rollback(tenant)
          {:error, email_taken_error()}

        :exit, reason ->
          rollback(tenant)
          exit(reason)
      end
    end
  end

  @doc "Enables or disables a tenant (workers and bots stop on their next check)."
  def set_enabled(%Tenant{} = tenant, enabled, opts \\ []) do
    with {:ok, tenant} <-
           tenant |> Ash.Changeset.for_update(:update, %{enabled: enabled}) |> Ash.update(@system) do
      MetriOwl.ControlAudit.log(if(enabled, do: "tenant.enabled", else: "tenant.disabled"),
        server_admin_id: opts[:server_admin_id],
        tenant_id: tenant.id,
        detail: %{slug: to_string(tenant.slug)}
      )

      message = {:tenant_changed, tenant.id, enabled}
      Phoenix.PubSub.broadcast(MetriOwl.PubSub, "tenants", message)
      # Open LiveViews of the tenant's users (`MetriOwlWeb.UserAuth`) end at once (security review finding 1).
      Phoenix.PubSub.broadcast(MetriOwl.PubSub, status_topic(tenant.id), message)
      {:ok, tenant}
    end
  end

  @doc "Enabled and disabled admins of a tenant (for the server's access recovery), sorted by name."
  def admins(tenant_id) when is_binary(tenant_id) do
    User
    |> Ash.Query.filter(role == "admin")
    |> Ash.Query.sort(display_name: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Access recovery by a server administrator: sets a new password for an admin of the tenant (12–1024 characters,
  repeated), optionally switches off their authenticator 2FA (`reset_totp: true`), re-enables the login-directory row
  and clears the sign-in throttles. The new password hash ends the admin's open sessions. Audited as
  `tenant.admin_access_reset` (control) and `user.access_reset_by_server` (tenant). Options: `server_admin_id`.
  Returns `{:ok, user}` or `{:error, %UserError{}}`.
  """
  def reset_admin_access(tenant_id, user_id, password, confirm, opts \\ []) do
    password = to_string(password || "")
    reset_totp = opts[:reset_totp] == true

    with {:ok, %Tenant{} = tenant} <- get(to_string(tenant_id || "")),
         %User{role: "admin"} = user <- find_admin(tenant.id, to_string(user_id || "")),
         :ok <- validate_reset_password(password, to_string(confirm || "")) do
      attrs =
        %{password_hash: MetriOwl.Auth.Passwords.hash(password)}
        |> then(
          &if(reset_totp,
            do: Map.merge(&1, %{totp_enabled: false, totp_secret_encrypted: nil, recovery_codes_json: nil}),
            else: &1
          )
        )

      user = user |> Ash.Changeset.for_update(:update_security, attrs) |> Ash.update!(Tenancy.system_opts(tenant.id))
      email = user.email |> to_string() |> String.trim() |> String.downcase()
      if email != "", do: MetriOwl.LoginDirectory.upsert(tenant.id, user.id, email, user.enabled)
      MetriOwl.Auth.LoginThrottle.clear(MetriOwl.Auth.Login.directory_scope(), email)
      MetriOwl.Auth.LoginThrottle.clear("tenant:#{tenant.id}", user.id)

      detail = %{userId: user.id, email: email, totpReset: reset_totp}

      MetriOwl.ControlAudit.log("tenant.admin_access_reset",
        server_admin_id: opts[:server_admin_id],
        tenant_id: tenant.id,
        detail: detail
      )

      MetriOwl.Audit.log(tenant.id, "user.access_reset_by_server",
        entity_type: "user",
        entity_id: user.id,
        actor: MetriOwl.Actor.system(),
        detail: detail
      )

      {:ok, user}
    else
      {:error, %UserError{}} = error -> error
      _ -> err("Der Admin wurde nicht gefunden.", "The admin was not found.")
    end
  end

  defp find_admin(tenant_id, user_id) do
    User
    |> Ash.Query.filter(id == ^user_id and role == "admin")
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  rescue
    _ -> nil
  end

  defp validate_reset_password(password, confirm) do
    cond do
      String.length(password) < 12 or String.length(password) > 1024 ->
        err(
          "Das Passwort muss zwischen 12 und 1024 Zeichen lang sein.",
          "The password must be between 12 and 1024 characters long."
        )

      password != confirm ->
        err("Die beiden Passwörter stimmen nicht überein.", "The two passwords do not match.")

      true ->
        :ok
    end
  end

  @doc "Subscribes the caller to `{:tenant_changed, tenant_id, enabled}` of one tenant."
  def subscribe_status(tenant_id) when is_binary(tenant_id),
    do: Phoenix.PubSub.subscribe(MetriOwl.PubSub, status_topic(tenant_id))

  defp status_topic(tenant_id), do: "tenant_status:" <> tenant_id

  def username_from_email(email) do
    email
    |> String.split("@")
    |> hd()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9._-]+/, "-")
    |> String.replace(~r/^-+|-+$/, "")
    |> String.slice(0, 40)
    |> case do
      "" -> "admin"
      name -> name
    end
  end

  defp validate(name, slug, display_name, email, password, confirm) do
    cond do
      name == "" or String.length(name) > 100 ->
        err("Bitte einen gültigen Mandantennamen eingeben.", "Please enter a valid tenant name.")

      not Regex.match?(@slug, slug) ->
        err("Das Mandanten-Kürzel ist ungültig.", "The tenant slug is invalid.")

      String.length(slug) < 2 or slug in @reserved ->
        err("Dieses Mandanten-Kürzel ist reserviert.", "This tenant slug is reserved.")

      match?({:ok, %Tenant{}}, get_by_slug(slug)) ->
        err("Ein Mandant mit diesem Kürzel existiert bereits.", "A tenant with this slug already exists.")

      display_name == "" or String.length(display_name) > 100 ->
        err("Bitte einen gültigen Anzeigenamen eingeben.", "Please enter a valid display name.")

      email == "" or String.length(email) > 254 or not Regex.match?(~r/^\S+@\S+\.\S+$/, email) ->
        err("Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")

      String.length(password) < 12 or String.length(password) > 1024 ->
        err(
          "Das Passwort muss zwischen 12 und 1024 Zeichen lang sein.",
          "The password must be between 12 and 1024 characters long."
        )

      password != confirm ->
        err("Die beiden Passwörter stimmen nicht überein.", "The two passwords do not match.")

      true ->
        :ok
    end
  end

  defp email_available(email) do
    case MetriOwl.LoginDirectory.ensure_available(email) do
      :ok -> :ok
      _ -> {:error, email_taken_error()}
    end
  end

  defp email_taken_error,
    do: UserError.new("Diese E-Mail-Adresse wird bereits verwendet.", "This email address is already in use.")

  defp insert_tenant(name, slug) do
    Tenant
    # Created disabled: the scheduler only picks up the tenant once its schema, seeds and first admin exist.
    |> Ash.Changeset.for_create(:create, %{name: name, slug: slug, enabled: false})
    |> Ash.create(@system)
    |> case do
      {:ok, tenant} ->
        {:ok, tenant}

      {:error, _} ->
        err("Ein Mandant mit diesem Kürzel existiert bereits.", "A tenant with this slug already exists.")
    end
  end

  defp rollback(tenant) do
    Tenancy.drop_schema!(tenant.id)
    Ash.destroy(tenant, @system)
  rescue
    _ -> :ok
  end

  defp err(de, en), do: {:error, UserError.new(de, en)}

  defp get_attr(attrs, key, default \\ "") do
    value = Map.get(attrs, key) || Map.get(attrs, to_string(key)) || default
    to_string(value)
  end
end
