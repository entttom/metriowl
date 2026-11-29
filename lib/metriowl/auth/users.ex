defmodule MetriOwl.Auth.Users do
  @moduledoc """
  User administration of a tenant (`src/app/api/users/{create,update,telegram-link}/route.ts`).

  * Sign-in emails are unique across the whole server (login directory); the directory row is written first and
    rolled back when the tenant write fails.
  * Creating an admin, and changing role, sign-in email or password or re-enabling an admin need a step-up
    (`MetriOwl.Auth.StepUp.verify/3`, sudo window or inline password/2FA).
  * The last active admin cannot be disabled or demoted.
  * App access rows are replaced on every update.
  * An API credential cannot change the role or app access of its own user (`{:error, error, :permission_escalation}`).

  All functions take the admin actor; writes run with that actor, so the resource policies apply.
  Results: `{:ok, %UserError{} = success_text}` or `{:error, %UserError{} = error, detail :: %UserError{} | nil}`
  (detail `:permission_escalation` for the rule above).
  """

  require Ash.Query
  alias MetriOwl.Accounts.{User, UserAppAccess}
  alias MetriOwl.{Actor, LoginDirectory, Tenancy, UserError}
  alias MetriOwl.Auth.{Access, Passwords, StepUp}

  @email ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/

  def list(%Actor{} = actor) do
    User |> Ash.read!(Tenancy.opts(actor)) |> Enum.sort_by(&String.downcase(&1.display_name))
  end

  @doc "`%{user_id => MapSet(app_id)}` of explicit app access rows."
  def access_map(%Actor{} = actor) do
    UserAppAccess
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.reduce(%{}, fn row, acc ->
      Map.update(acc, row.user_id, MapSet.new([row.app_id]), &MapSet.put(&1, row.app_id))
    end)
  end

  # ------------------------------------------------------------------------------------------- create

  def create(%Actor{tenant_id: tenant_id} = actor, params, client_ip) do
    display_name = params |> text("displayName")
    email = params |> text("email") |> String.downcase()
    password = to_string(params["password"] || "")
    role = Access.normalize_role(text(params, "role", "viewer"))
    telegram = text(params, "telegramUserId")
    telegram = if telegram == "", do: nil, else: telegram
    access_all = params["accessAllApps"] in ["1", "true", "on"]
    app_ids = app_ids(params)

    with :ok <- validate_display_name(display_name),
         :ok <- validate_email(email),
         :ok <- validate_password(password, :initial),
         :ok <- validate_telegram(tenant_id, telegram, nil),
         :ok <- validate_apps(tenant_id, app_ids),
         :ok <- step_up(StepUp.user_create_needs_step_up?(role), actor, params, client_ip),
         password_hash = Passwords.hash(password),
         :ok <- email_available(email, nil) do
      user_id = Ash.UUID.generate()
      username = unique_username(tenant_id, email)

      case LoginDirectory.upsert(tenant_id, user_id, email, true) do
        {:ok, _} -> :ok
        {:error, :login_email_already_exists} -> throw(:email_taken)
      end

      result =
        transaction(fn ->
          opts = Tenancy.opts(actor)

          User
          |> Ash.Changeset.for_create(:create, %{
            id: user_id,
            username: username,
            display_name: display_name,
            email: email,
            password_hash: password_hash,
            role: role,
            telegram_user_id: telegram,
            access_all_apps: access_all,
            enabled: true
          })
          |> Ash.create!(opts)

          Enum.each(app_ids, &create_access!(opts, user_id, &1))
        end)

      case result do
        {:ok, _} ->
          MetriOwl.Audit.log(tenant_id, "user.created",
            entity_type: "user",
            entity_id: user_id,
            actor: actor,
            detail: %{
              username: username,
              displayName: display_name,
              email: email,
              role: role,
              telegramUserId: telegram,
              accessAllApps: access_all,
              appIds: app_ids
            }
          )

          {:ok, UserError.new("Benutzer #{display_name} wurde angelegt.", "User #{display_name} was created.")}

        {:error, _} ->
          LoginDirectory.remove(tenant_id, user_id)
          {:error, generic_error(), nil}
      end
    end
  catch
    :email_taken -> email_taken()
  end

  # ------------------------------------------------------------------------------------------- update

  def update(%Actor{tenant_id: tenant_id} = actor, params, client_ip) do
    opts = Tenancy.opts(actor)
    user_id = to_string(params["userId"] || "")

    with :ok <- MetriOwl.DemoMode.guard(:user_update),
         {:ok, %User{} = target} <- Ash.get(User, user_id, Keyword.put(opts, :not_found_error?, false)) do
      do_update(actor, opts, tenant_id, target, params, client_ip)
    else
      {:error, %UserError{}} ->
        {message, detail} = MetriOwl.DemoMode.refused_pair(:user_update)
        {:error, message, detail}

      _ ->
        {:error, UserError.new("Der Benutzer wurde nicht gefunden.", "The user was not found."), nil}
    end
  end

  defp do_update(actor, opts, tenant_id, target, params, client_ip) do
    display_name = text(params, "displayName")
    email = params |> text("email") |> String.downcase()
    role = Access.normalize_role(text(params, "role", "viewer"))
    enabled = params["enabled"] in ["1", "true", "on"]
    access_all = params["accessAllApps"] in ["1", "true", "on"]
    new_password = to_string(params["newPassword"] || "")
    app_ids = app_ids(params)
    next = %{role: role, email: email, enabled: enabled, new_password: new_password}

    with :ok <- validate_display_name(display_name),
         :ok <- validate_email(email),
         :ok <- own_password_guard(actor, target, new_password),
         :ok <- own_access_guard(actor, target, %{role: role, access_all: access_all, app_ids: app_ids}),
         :ok <- if(new_password == "", do: :ok, else: validate_password(new_password, :reset)),
         :ok <- last_admin_guard(tenant_id, target, enabled, role),
         :ok <- validate_apps(tenant_id, app_ids),
         :ok <-
           step_up(
             StepUp.user_update_needs_step_up?(Map.from_struct(target), next),
             actor,
             params,
             client_ip
           ),
         password_hash = if(new_password == "", do: nil, else: Passwords.hash(new_password)),
         :ok <- email_available(email, {tenant_id, target.id}) do
      previous_email = target.email && target.email |> String.trim() |> String.downcase()

      case LoginDirectory.upsert(tenant_id, target.id, email, enabled) do
        {:ok, _} -> :ok
        {:error, :login_email_already_exists} -> throw(:email_taken)
      end

      previous_app_ids = app_ids_of(tenant_id, target.id)

      attrs =
        %{display_name: display_name, email: email, role: role, enabled: enabled, access_all_apps: access_all}
        |> then(&if(password_hash, do: Map.put(&1, :password_hash, password_hash), else: &1))

      result =
        transaction(fn ->
          target |> Ash.Changeset.for_update(:update_account, attrs) |> Ash.update!(opts)

          UserAppAccess
          |> Ash.Query.filter(user_id == ^target.id)
          |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))

          Enum.each(app_ids, &create_access!(opts, target.id, &1))
        end)

      case result do
        {:ok, _} ->
          MetriOwl.Audit.log(tenant_id, "user.updated",
            entity_type: "user",
            entity_id: target.id,
            actor: actor,
            detail: %{
              displayName: display_name,
              email: email,
              role: role,
              enabled: enabled,
              accessAllApps: access_all,
              appIds: app_ids,
              passwordChanged: new_password != ""
            }
          )

          notify_sessions(tenant_id, target, %{
            role: role,
            enabled: enabled,
            password_changed: new_password != "",
            access_all: access_all,
            app_ids: app_ids,
            previous_app_ids: previous_app_ids
          })

          {:ok, UserError.new("Benutzer #{display_name} wurde aktualisiert.", "User #{display_name} was updated.")}

        {:error, _} ->
          if previous_email && previous_email != "",
            do: LoginDirectory.upsert(tenant_id, target.id, previous_email, target.enabled),
            else: LoginDirectory.remove(tenant_id, target.id)

          {:error, generic_error(), nil}
      end
    end
  catch
    :email_taken -> email_taken()
  end

  # Security review finding 1: a role change, a password reset or disabling ends every session of the account
  # (epoch bump; open LiveViews are redirected to the login). A pure app-access change reloads the open LiveViews,
  # so they pick up the new access at once.
  defp notify_sessions(tenant_id, target, next) do
    account = "tenant:#{tenant_id}:#{target.id}"

    cond do
      next.role != target.role or not next.enabled or next.password_changed ->
        MetriOwl.Auth.Session.bump_epoch(account)

      next.access_all != target.access_all_apps or MapSet.new(next.app_ids) != MapSet.new(next.previous_app_ids) ->
        Phoenix.PubSub.broadcast(MetriOwl.PubSub, "account:" <> account, :access_changed)

      true ->
        :ok
    end
  end

  defp app_ids_of(tenant_id, user_id) do
    UserAppAccess
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.select([:app_id])
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.map(& &1.app_id)
  end

  # The admin form must not replace the signed-in user's own password (a password manager can fill the reset field
  # unnoticed); the own password changes on /security, which asks for the current one.
  defp own_password_guard(%Actor{user_id: user_id}, %User{id: user_id}, new_password)
       when is_binary(user_id) and new_password != "" do
    {:error,
     UserError.new(
       "Dein eigenes Passwort änderst du unter Sicherheit, mit deinem aktuellen Passwort.",
       "Change your own password under Security, with your current password."
     ), nil}
  end

  defp own_password_guard(_actor, _target, _new_password), do: :ok

  # An API credential (token or AI connection) must not change the role or the app access of its own user: that
  # would let a credential widen what it can reach. The third element tells the API to answer 403
  # `permission_escalation`; web sessions are not affected.
  defp own_access_guard(
         %Actor{kind: :api_token, user_id: user_id, tenant_id: tenant_id},
         %User{id: user_id} = target,
         next
       )
       when is_binary(user_id) do
    changed? =
      Access.normalize_role(target.role) != next.role or target.access_all_apps != next.access_all or
        MapSet.new(app_ids_of(tenant_id, target.id)) != MapSet.new(next.app_ids)

    if changed?, do: {:error, MetriOwl.Auth.ApiTokens.escalation_error(), :permission_escalation}, else: :ok
  end

  defp own_access_guard(_actor, _target, _next), do: :ok

  defp last_admin_guard(tenant_id, target, enabled, role) do
    if target.role == "admin" and target.enabled and (not enabled or role != "admin") and
         active_admins(tenant_id) <= 1 do
      {:error,
       UserError.new(
         "Der letzte aktive Admin kann nicht deaktiviert oder herabgestuft werden.",
         "The last active admin cannot be disabled or demoted."
       ), nil}
    else
      :ok
    end
  end

  def active_admins(tenant_id) do
    User
    |> Ash.Query.filter(enabled == true and role == "admin")
    |> Ash.count!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------- telegram

  def telegram_link(%Actor{tenant_id: tenant_id} = actor, params) do
    opts = Tenancy.opts(actor)
    user_id = to_string(params["userId"] || "")
    telegram = text(params, "telegramUserId")
    telegram = if telegram == "", do: nil, else: telegram

    with {:ok, %User{} = target} <- Ash.get(User, user_id, Keyword.put(opts, :not_found_error?, false)),
         :ok <- validate_telegram(tenant_id, telegram, user_id),
         {:ok, _} <-
           target |> Ash.Changeset.for_update(:set_telegram, %{telegram_user_id: telegram}) |> Ash.update(opts) do
      MetriOwl.Audit.log(tenant_id, "user.telegram_link_updated",
        entity_type: "user",
        entity_id: user_id,
        actor: actor,
        detail: %{telegramUserId: telegram}
      )

      name = target.display_name

      {:ok,
       if(telegram,
         do: UserError.new("Telegram wurde mit #{name} verknüpft.", "Telegram was linked to #{name}."),
         else:
           UserError.new(
             "Telegram-Verknüpfung für #{name} wurde entfernt.",
             "Telegram link for #{name} was removed."
           )
       )}
    else
      {:ok, nil} -> {:error, UserError.new("Der Benutzer wurde nicht gefunden.", "The user was not found."), nil}
      {:error, %UserError{}, _} = error -> error
      _ -> {:error, generic_error(), nil}
    end
  end

  # ------------------------------------------------------------------------------------------- validation

  defp validate_display_name(""),
    do: {:error, UserError.new("Bitte einen Anzeigenamen eingeben.", "Please enter a display name."), nil}

  defp validate_display_name(_), do: :ok

  defp validate_email(email) do
    if email == "" or String.length(email) > 254 or not Regex.match?(@email, email),
      do:
        {:error, UserError.new("Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address."),
         nil},
      else: :ok
  end

  defp validate_password(password, kind) do
    if String.length(password) < 10 do
      error =
        if kind == :initial,
          do: UserError.new("Das Passwort ist zu kurz.", "The password is too short."),
          else: UserError.new("Das neue Passwort ist zu kurz.", "The new password is too short.")

      {:error, error, UserError.new("Bitte mindestens 10 Zeichen verwenden.", "Please use at least 10 characters.")}
    else
      if String.length(password) > 1024,
        do: {:error, UserError.new("Das Passwort ist zu lang.", "The password is too long."), nil},
        else: :ok
    end
  end

  defp validate_telegram(_tenant_id, nil, _except), do: :ok

  defp validate_telegram(tenant_id, telegram, except) do
    cond do
      not Regex.match?(~r/^\d+$/, telegram) ->
        {:error, UserError.new("Die Telegram User-ID ist ungültig.", "The Telegram user ID is invalid."),
         UserError.new(
           "Sie besteht ausschließlich aus Ziffern und wird vom Bot über /status oder /chatid angezeigt.",
           "It consists of digits only and is shown by the bot via /status or /chatid."
         )}

      User
      |> Ash.Query.filter(telegram_user_id == ^telegram)
      |> then(fn q -> if except, do: Ash.Query.filter(q, id != ^except), else: q end)
      |> Ash.exists?(Tenancy.system_opts(tenant_id)) ->
        {:error,
         UserError.new(
           "Diese Telegram User-ID ist bereits mit einem anderen Benutzer verknüpft.",
           "This Telegram user ID is already linked to another user."
         ), nil}

      true ->
        :ok
    end
  end

  defp validate_apps(_tenant_id, []), do: :ok

  defp validate_apps(tenant_id, app_ids) do
    found =
      MetriOwl.Reviews.App
      |> Ash.Query.filter(id in ^app_ids)
      |> Ash.Query.select([:id])
      |> Ash.read!(Tenancy.system_opts(tenant_id))
      |> length()

    if found == length(app_ids),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Mindestens eine ausgewählte App existiert nicht mehr.",
           "At least one selected app no longer exists."
         ), nil}
  end

  defp step_up(false, _actor, _params, _ip), do: :ok

  defp step_up(true, actor, params, ip) do
    case StepUp.verify(actor, params, ip) do
      :ok -> :ok
      {:error, error} -> {:error, error, StepUp.detail(error)}
    end
  end

  defp email_available(email, except) do
    case LoginDirectory.ensure_available(email, except) do
      :ok -> :ok
      _ -> email_taken()
    end
  end

  # Security review finding 11: the answer does not reveal whether (or where on the server) the address exists, so a
  # tenant admin cannot probe the sign-in emails of other tenants.
  defp email_taken, do: {:error, email_unavailable_error(), email_unavailable_detail()}

  @doc "Generic answer when a sign-in email cannot be used (finding 11)."
  def email_unavailable_error,
    do: UserError.new("Diese E-Mail-Adresse kann nicht verwendet werden.", "This email address cannot be used.")

  def email_unavailable_detail,
    do: UserError.new("Bitte eine andere E-Mail-Adresse wählen.", "Please choose a different email address.")

  defp generic_error,
    do:
      UserError.new(
        "Die Datenbankoperation ist fehlgeschlagen.",
        "The database operation failed."
      )

  # Runs the writes in one transaction; a raised error (e.g. a forbidden write) rolls back and becomes `{:error, _}`.
  defp transaction(fun) do
    MetriOwl.Repo.transaction(fn ->
      try do
        fun.()
      rescue
        error -> MetriOwl.Repo.rollback(error)
      end
    end)
  end

  defp create_access!(opts, user_id, app_id) do
    UserAppAccess
    |> Ash.Changeset.for_create(:create, %{user_id: user_id, app_id: app_id})
    |> Ash.create!(opts)
  end

  defp unique_username(tenant_id, email) do
    base =
      email
      |> String.split("@")
      |> hd()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9._-]+/, "-")
      |> String.replace(~r/^-+|-+$/, "")
      |> String.slice(0, 54)

    base = if base == "", do: "user", else: base

    existing =
      User
      |> Ash.Query.select([:username])
      |> Ash.read!(Tenancy.system_opts(tenant_id))
      |> MapSet.new(&String.downcase(&1.username))

    if MapSet.member?(existing, base) do
      Stream.iterate(2, &(&1 + 1))
      |> Stream.map(fn n -> "#{String.slice(base, 0, max(1, 60 - String.length(to_string(n))))}-#{n}" end)
      |> Enum.find(&(not MapSet.member?(existing, &1)))
    else
      base
    end
  end

  defp app_ids(params) do
    params
    |> Map.get("appIds", [])
    |> List.wrap()
    |> Enum.map(&to_string/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp text(params, key, default \\ ""), do: (params[key] || default) |> to_string() |> String.trim()
end
