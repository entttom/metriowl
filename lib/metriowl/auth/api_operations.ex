defmodule MetriOwl.Auth.APIOperations do
  @moduledoc """
  API operations of the Auth area (REST `/api/v1/…` and MCP, see `MetriOwl.Public.Operations`):

    * users (`users:manage`): list, read, create, change (role, app access, enabled, password reset), Telegram link
    * security (`security:manage`): API tokens, AI connections (list, disconnect, switch off) and SSO; revoking the
      calling credential itself needs no permission
    * activity log (`audit:read`): paged, filtered by category, event, actor, entity and time
    * devices of the MetriOwl apps: a device session reads, updates and signs out itself (`/v1/devices/self`, no
      permission, REST only, 403 `forbidden` for other credentials); with `security:manage` an API token or AI
      connection lists and removes the workspace's devices and reads or switches off "Mobile apps"

  The functions call the same domain functions as the web pages (`MetriOwl.Auth.Users`, `ApiTokens`, `OAuth`,
  `OIDC`), so role, last-admin rule, step-up and audit apply as in the web. Rules that only exist for API credentials:
  a credential cannot change the role or app access of its own user, never grants more than it has or any `manage`
  permission to a new token, and cannot switch the AI connections on (403 `permission_escalation` /
  `confirmation_required`). Creating an admin, raising a user to admin, setting an admin's password and an SSO
  set-up that provisions admins are web-only as well (403 `confirmation_required`). Passwords, token hashes and the SSO client secret are never returned.
  """

  require Ash.Query

  alias MetriOwl.Accounts.{AuditLog, User}
  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Auth.{ApiTokens, EventLabels, OAuth, OIDC, Permissions, StepUp, Users}
  alias MetriOwl.Auth.OAuth.Devices
  alias MetriOwl.Public.{Executor, Meta, Operation}

  @roles ["admin", "editor", "viewer"]
  @locale %{type: "string", enum: ["de", "en"], description: "Language of labels (default en)"}

  def operations do
    user_operations() ++
      token_operations() ++
      connection_operations() ++ device_operations() ++ sso_operations() ++ activity_operations()
  end

  # ------------------------------------------------------------------------------------------------ users

  defp user_operations do
    [
      Operation.new(
        name: "users_user_list",
        method: :get,
        path: "/v1/users",
        permissions: ["users:manage"],
        min_role: "admin",
        paginated?: true,
        summary: "List the users of the workspace with role and app access",
        run: &__MODULE__.list_users/2
      ),
      Operation.new(
        name: "users_user_get",
        method: :get,
        path: "/v1/users/:id",
        permissions: ["users:manage"],
        min_role: "admin",
        summary: "Read one user with role and app access",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        run: &__MODULE__.get_user/2
      ),
      Operation.new(
        name: "users_user_create",
        method: :post,
        path: "/v1/users",
        permissions: ["users:manage"],
        min_role: "admin",
        read_only?: false,
        summary: "Create a user with role, app access and an initial password",
        input: %{
          type: "object",
          properties: %{
            displayName: %{type: "string", maxLength: 200},
            email: %{type: "string", format: "email", maxLength: 254},
            password: %{type: "string", writeOnly: true, minLength: 10, maxLength: 1024},
            role: %{type: "string", enum: @roles},
            accessAllApps: %{type: "boolean"},
            appIds: %{type: "array", items: %{type: "string"}, maxItems: 500},
            telegramUserId: %{type: "string", maxLength: 32}
          },
          required: ["displayName", "email", "password"],
          additionalProperties: false
        },
        run: &__MODULE__.create_user/2
      ),
      Operation.new(
        name: "users_user_update",
        method: :patch,
        path: "/v1/users/:id",
        permissions: ["users:manage"],
        min_role: "admin",
        read_only?: false,
        summary: "Change a user: name, email, role, app access, enabled, password reset",
        description:
          "Change a user; fields left out keep their value. Setting enabled to false deactivates the user. " <>
            "The last active admin cannot be disabled or demoted, and a credential cannot change the role or app " <>
            "access of its own user.",
        input: %{
          type: "object",
          properties: %{
            id: %{type: "string"},
            displayName: %{type: "string", maxLength: 200},
            email: %{type: "string", format: "email", maxLength: 254},
            role: %{type: "string", enum: @roles},
            enabled: %{type: "boolean"},
            accessAllApps: %{type: "boolean"},
            appIds: %{type: "array", items: %{type: "string"}, maxItems: 500},
            newPassword: %{type: "string", writeOnly: true, minLength: 10, maxLength: 1024}
          },
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_user/2
      ),
      Operation.new(
        name: "users_user_telegram_link",
        method: :put,
        path: "/v1/users/:id/telegram",
        permissions: ["users:manage"],
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Link a Telegram user ID to a user (empty or null removes the link)",
        input: %{
          type: "object",
          properties: %{id: %{type: "string"}, telegramUserId: %{type: ["string", "null"], maxLength: 32}},
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.telegram_link/2
      )
    ]
  end

  @doc false
  def list_users(%Actor{} = actor, _input) do
    access = Users.access_map(actor)
    {:ok, Enum.map(Users.list(actor), &user_json(&1, access))}
  end

  @doc false
  def get_user(%Actor{} = actor, %{"id" => id}) do
    case find_user(actor, id) do
      %User{} = user -> {:ok, user_json(user, Users.access_map(actor))}
      nil -> {:error, :not_found}
    end
  end

  @doc false
  def create_user(%Actor{} = actor, %{"role" => "admin"}), do: admin_web_only(actor)

  def create_user(%Actor{} = actor, input) do
    params = %{
      "displayName" => input["displayName"],
      "email" => input["email"],
      "password" => input["password"],
      "role" => input["role"] || "viewer",
      "accessAllApps" => flag(input["accessAllApps"] == true),
      "appIds" => input["appIds"] || [],
      "telegramUserId" => input["telegramUserId"] || ""
    }

    case Users.create(actor, params, nil) do
      {:ok, _message} ->
        email = input["email"] |> to_string() |> String.trim() |> String.downcase()
        user = Enum.find(Users.list(actor), &(&1.email == email))
        {:created, user_json(user, Users.access_map(actor))}

      {:error, error, detail} ->
        user_error(error, detail)
    end
  end

  @doc false
  def update_user(%Actor{} = actor, %{"id" => id} = input) do
    case find_user(actor, id) do
      nil ->
        {:error, :not_found}

      %User{} = user ->
        if raises_admin?(user, input), do: admin_web_only(actor), else: do_update_user(actor, user, input)
    end
  end

  # Raising a user to admin or setting an admin's password.
  defp raises_admin?(%User{role: role}, input),
    do: (role != "admin" and input["role"] == "admin") or (role == "admin" and input["newPassword"] not in [nil, ""])

  defp do_update_user(actor, user, input) do
    current_apps = actor |> Users.access_map() |> Map.get(user.id, MapSet.new()) |> Enum.sort()

    params = %{
      "userId" => user.id,
      "displayName" => value(input, "displayName", user.display_name),
      "email" => value(input, "email", user.email || ""),
      "role" => value(input, "role", user.role),
      "enabled" => flag(value(input, "enabled", user.enabled)),
      "accessAllApps" => flag(value(input, "accessAllApps", user.access_all_apps)),
      "appIds" => value(input, "appIds", current_apps),
      "newPassword" => input["newPassword"] || ""
    }

    case Users.update(actor, params, nil) do
      {:ok, _message} -> get_user(actor, %{"id" => user.id})
      {:error, error, :permission_escalation} -> {:error, {:status, 403, "permission_escalation", error}}
      {:error, error, detail} -> user_error(error, detail)
    end
  end

  @doc false
  def telegram_link(%Actor{} = actor, %{"id" => id} = input) do
    case find_user(actor, id) do
      nil ->
        {:error, :not_found}

      %User{} ->
        case Users.telegram_link(actor, %{"userId" => id, "telegramUserId" => input["telegramUserId"] || ""}) do
          {:ok, _message} -> get_user(actor, %{"id" => id})
          {:error, error, detail} -> user_error(error, detail)
        end
    end
  end

  defp find_user(actor, id), do: Enum.find(Users.list(actor), &(&1.id == id))

  defp user_json(%User{} = user, access) do
    %{
      id: user.id,
      username: user.username,
      display_name: user.display_name,
      email: user.email,
      role: user.role,
      enabled: user.enabled,
      access_all_apps: user.access_all_apps,
      app_ids: access |> Map.get(user.id, MapSet.new()) |> Enum.sort(),
      telegram_user_id: user.telegram_user_id,
      two_factor_enabled: user.totp_enabled == true,
      last_login_at: user.last_login_at,
      created_at: user.created_at,
      updated_at: user.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------------ tokens

  defp token_operations do
    [
      Operation.new(
        name: "security_token_list",
        method: :get,
        path: "/v1/tokens",
        permissions: ["security:manage"],
        min_role: "admin",
        paginated?: true,
        summary: "List the API tokens of the workspace (prefix and permissions, never the token)",
        run: &__MODULE__.list_tokens/2
      ),
      Operation.new(
        name: "security_token_create",
        method: :post,
        path: "/v1/tokens",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        summary: "Create an API token (returns the token once)",
        description:
          "Create an API token for a user (default: the calling user). It gets at most the calling credential's " <>
            "effective permissions and never a manage permission (403 permission_escalation / " <>
            "confirmation_required), and expires within 90 days (default 90 days). The token is returned exactly once.",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", maxLength: 200},
            scopes: %{type: "array", items: %{type: "string", enum: Permissions.names()}, maxItems: 64},
            userId: %{type: "string"},
            expiresAt: %{type: "string", description: "Date (YYYY-MM-DD, end of day UTC) or ISO 8601 date-time"}
          },
          required: ["name", "scopes"],
          additionalProperties: false
        },
        run: &__MODULE__.create_token/2
      ),
      # Before /v1/tokens/:id, which would otherwise match "self".
      Operation.new(
        name: "security_token_self_revoke",
        method: :delete,
        path: "/v1/tokens/self",
        permissions: [],
        read_only?: false,
        destructive?: true,
        summary: "Revoke the calling token or AI connection itself",
        run: &__MODULE__.revoke_self/2
      ),
      Operation.new(
        name: "security_token_revoke",
        method: :delete,
        path: "/v1/tokens/:id",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Revoke an API token of the workspace",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        run: &__MODULE__.revoke_token/2
      )
    ]
  end

  @doc false
  def list_tokens(%Actor{} = actor, _input), do: {:ok, Enum.map(ApiTokens.list(actor), &token_json/1)}

  @doc false
  def create_token(%Actor{} = actor, input) do
    with {:ok, expires_at} <- ApiTokens.expiry_from_form(input["expiresAt"]),
         {:ok, result} <-
           ApiTokens.create(actor, %{
             user_id: input["userId"] || actor.user_id,
             name: input["name"],
             scopes: input["scopes"] || [],
             expires_at: expires_at
           }) do
      {:created,
       %{
         id: result.id,
         token: result.token,
         prefix: result.prefix,
         scopes: result.scopes,
         user_id: input["userId"] || actor.user_id,
         expires_at: result.expires_at
       }}
    else
      {:error, %UserError{} = error} -> token_error(error)
      {:error, other} -> {:error, other}
    end
  end

  defp token_error(error) do
    cond do
      error == ApiTokens.escalation_error() -> {:error, {:status, 403, "permission_escalation", error}}
      error == ApiTokens.confirmation_required_error() -> {:error, {:status, 403, "confirmation_required", error}}
      true -> {:error, error}
    end
  end

  @doc false
  def revoke_self(%Actor{} = actor, _input) do
    case ApiTokens.revoke_self(actor) do
      :ok -> {:ok, %{revoked: true}}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  @doc false
  def revoke_token(%Actor{} = actor, %{"id" => id}) do
    if Enum.any?(ApiTokens.list(actor), &(&1.token.id == id)) do
      case ApiTokens.revoke(actor, id) do
        :ok -> {:ok, %{id: id, revoked: true}}
        {:error, error} -> {:error, error}
      end
    else
      {:error, :not_found}
    end
  end

  defp token_json(%{token: token} = row) do
    %{
      id: token.id,
      name: token.name,
      prefix: token.token_prefix,
      scopes: row.scopes,
      user_id: token.user_id,
      user_display_name: row.display_name,
      username: row.username,
      enabled: token.enabled,
      live: ApiTokens.live?(token),
      created_via: token.created_via,
      created_at: token.created_at,
      last_used_at: token.last_used_at,
      expires_at: token.expires_at,
      revoked_at: token.revoked_at
    }
  end

  # ------------------------------------------------------------------------------------------------ AI connections

  defp connection_operations do
    [
      Operation.new(
        name: "security_ai_connection_list",
        method: :get,
        path: "/v1/ai-connections",
        permissions: ["security:manage"],
        min_role: "admin",
        paginated?: true,
        summary: "List the AI apps (MCP clients) connected to the workspace",
        run: &__MODULE__.list_connections/2
      ),
      Operation.new(
        name: "security_ai_connections_settings_get",
        method: :get,
        path: "/v1/ai-connections/settings",
        permissions: ["security:manage"],
        min_role: "admin",
        summary: "Whether users of the workspace may connect AI apps by signing in",
        run: &__MODULE__.connection_settings/2
      ),
      Operation.new(
        name: "security_ai_connections_settings_update",
        method: :put,
        path: "/v1/ai-connections/settings",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        idempotent?: true,
        summary: "Switch AI app connections off (ends every connection); switching on is web only",
        input: %{
          type: "object",
          properties: %{enabled: %{type: "boolean"}},
          required: ["enabled"],
          additionalProperties: false
        },
        run: &__MODULE__.update_connection_settings/2
      ),
      Operation.new(
        name: "security_ai_connection_disconnect",
        method: :delete,
        path: "/v1/ai-connections/:id",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Disconnect one connected AI app",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        run: &__MODULE__.disconnect/2
      )
    ]
  end

  @doc false
  def list_connections(%Actor{} = actor, _input) do
    names = actor |> Users.list() |> Map.new(&{&1.id, &1.display_name})

    {:ok,
     actor
     |> OAuth.list_grants(:tenant)
     |> Enum.map(fn grant ->
       %{
         id: grant.id,
         client_name: grant.client_name,
         redirect_host: grant.redirect_host,
         user_id: grant.user_id,
         user_display_name: names[grant.user_id],
         permissions: grant.api_scopes,
         created_at: grant.created_at,
         last_used_at: grant.last_used_at,
         expires_at: grant.absolute_expires_at
       }
     end)}
  end

  @doc false
  def connection_settings(%Actor{tenant_id: tenant_id}, _input), do: {:ok, %{enabled: OAuth.enabled?(tenant_id)}}

  @doc false
  def update_connection_settings(%Actor{tenant_id: tenant_id} = actor, %{"enabled" => enabled}) do
    cond do
      # Nothing to widen: already on.
      enabled and OAuth.enabled?(tenant_id) ->
        {:ok, %{enabled: true}}

      enabled ->
        {:error, {:status, 403, "confirmation_required", ApiTokens.confirmation_required_error()}}

      true ->
        case OAuth.set_enabled(actor, false, nil) do
          :ok -> {:ok, %{enabled: false}}
          {:error, %UserError{} = error} -> {:error, {:forbidden, error}}
        end
    end
  end

  @doc false
  def disconnect(%Actor{} = actor, %{"id" => id}) do
    case OAuth.disconnect(actor, id) do
      :ok -> {:ok, %{id: id, disconnected: true}}
      {:error, %UserError{}} -> {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------------------------------------ devices

  defp device_operations do
    [
      Operation.new(
        name: "devices_self_get",
        method: :get,
        path: "/v1/devices/self",
        permissions: [],
        rest_only?: true,
        summary: "The calling device of a MetriOwl app: details, workspace, person and push sender key",
        run: &__MODULE__.device_self/2
      ),
      Operation.new(
        name: "devices_self_update",
        method: :patch,
        path: "/v1/devices/self",
        permissions: [],
        rest_only?: true,
        read_only?: false,
        idempotent?: true,
        summary: "Update name, app version, OS version or language of the calling device",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", maxLength: 120},
            appVersion: %{type: "string", maxLength: 64},
            osVersion: %{type: "string", maxLength: 64},
            locale: %{type: "string", maxLength: 16}
          },
          additionalProperties: false
        },
        run: &__MODULE__.update_device_self/2
      ),
      Operation.new(
        name: "devices_self_sign_out",
        method: :delete,
        path: "/v1/devices/self",
        permissions: [],
        rest_only?: true,
        read_only?: false,
        destructive?: true,
        summary: "Sign the calling device out (ends its session and removes its push target)",
        run: &__MODULE__.sign_out_device_self/2
      ),
      Operation.new(
        name: "security_device_list",
        method: :get,
        path: "/v1/devices",
        permissions: ["security:manage"],
        min_role: "admin",
        paginated?: true,
        summary: "List the devices signed in to the workspace with the MetriOwl apps",
        run: &__MODULE__.list_devices/2
      ),
      Operation.new(
        name: "security_device_remove",
        method: :delete,
        path: "/v1/devices/:id",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Remove a signed-in device (ends its session at once)",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        run: &__MODULE__.remove_device/2
      ),
      Operation.new(
        name: "security_mobile_apps_get",
        method: :get,
        path: "/v1/mobile-apps/settings",
        permissions: ["security:manage"],
        min_role: "admin",
        summary: "Whether users of the workspace may sign in with the MetriOwl apps",
        run: &__MODULE__.mobile_apps_settings/2
      ),
      Operation.new(
        name: "security_mobile_apps_update",
        method: :put,
        path: "/v1/mobile-apps/settings",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        idempotent?: true,
        summary: "Switch the mobile apps off (ends every device session); switching on is web only",
        input: %{
          type: "object",
          properties: %{enabled: %{type: "boolean"}},
          required: ["enabled"],
          additionalProperties: false
        },
        run: &__MODULE__.update_mobile_apps_settings/2
      )
    ]
  end

  @doc false
  def device_self(%Actor{} = actor, _input) do
    with true <- Devices.device_actor?(actor) || :not_device,
         %{} = device <- Devices.get_self(actor) || :not_found do
      {:ok,
       actor
       |> device_json(device)
       |> Map.merge(%{
         workspace: workspace_json(actor),
         user: %{id: actor.user_id, display_name: actor.user && actor.user.display_name, role: actor.role},
         push: %{
           available: Meta.device_push_available?(),
           relay: Meta.push_relay_url(),
           sender_key: MetriOwl.Notifications.DevicePush.public_key(actor.tenant_id),
           target: MetriOwl.Notifications.DevicePush.target(actor)
         }
       })}
    else
      :not_device -> not_device()
      :not_found -> {:error, :not_found}
    end
  end

  @doc false
  def update_device_self(%Actor{} = actor, input) do
    with true <- Devices.device_actor?(actor) || :not_device,
         {:ok, device} <- Devices.update_self(actor, input) do
      {:ok, device_json(actor, device)}
    else
      :not_device -> not_device()
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  @doc false
  def sign_out_device_self(%Actor{} = actor, _input) do
    with true <- Devices.device_actor?(actor) || :not_device,
         :ok <- Devices.sign_out(actor) do
      {:ok, %{signed_out: true}}
    else
      :not_device -> not_device()
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  @doc false
  def list_devices(%Actor{} = actor, _input) do
    {:ok,
     actor
     |> Devices.list_all()
     |> Enum.map(&(actor |> device_json(&1) |> Map.merge(%{user_id: &1.user_id, user_display_name: &1[:user_name]})))}
  end

  @doc false
  def remove_device(%Actor{} = actor, %{"id" => id}) do
    case Devices.remove(actor, id) do
      :ok -> {:ok, %{id: id, removed: true}}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  @doc false
  def mobile_apps_settings(%Actor{tenant_id: tenant_id}, _input),
    do: {:ok, %{enabled: Devices.enabled?(tenant_id), available: Meta.mobile_apps_enabled?()}}

  @doc false
  def update_mobile_apps_settings(%Actor{tenant_id: tenant_id} = actor, %{"enabled" => enabled}) do
    cond do
      enabled and Devices.enabled?(tenant_id) ->
        {:ok, %{enabled: true}}

      enabled ->
        {:error, {:status, 403, "confirmation_required", ApiTokens.confirmation_required_error()}}

      true ->
        case Devices.set_enabled(actor, false) do
          :ok -> {:ok, %{enabled: false}}
          {:error, %UserError{} = error} -> {:error, {:forbidden, error}}
        end
    end
  end

  defp workspace_json(%Actor{tenant_id: tenant_id, tenant_slug: slug}) do
    name =
      case MetriOwl.Tenants.get(tenant_id) do
        {:ok, tenant} -> tenant.name
        _ -> nil
      end

    %{id: tenant_id, slug: to_string(slug), name: name}
  end

  defp device_json(_actor, device) do
    %{
      id: device.id,
      name: device.name,
      platform: device.platform,
      model: device.model,
      app_version: device.app_version,
      os_version: device.os_version,
      locale: device.locale,
      created_at: device.created_at,
      last_used_at: device.last_used_at
    }
  end

  defp not_device,
    do:
      {:error,
       {:forbidden,
        UserError.new(
          "Nur angemeldete Geräte der MetriOwl-Apps können das aufrufen.",
          "Only devices signed in with the MetriOwl apps can call this."
        )}}

  # ------------------------------------------------------------------------------------------------ SSO

  defp sso_operations do
    [
      Operation.new(
        name: "security_sso_get",
        method: :get,
        path: "/v1/sso",
        permissions: ["security:manage"],
        min_role: "admin",
        summary: "Read the OpenID Connect (SSO) settings (the client secret only as configured or not)",
        run: &__MODULE__.get_sso/2
      ),
      Operation.new(
        name: "security_sso_update",
        method: :patch,
        path: "/v1/sso",
        permissions: ["security:manage"],
        min_role: "admin",
        read_only?: false,
        summary: "Change the OpenID Connect (SSO) settings",
        description:
          "Change the SSO settings; fields left out keep their value. clientSecret replaces the stored secret, " <>
            "clearClientSecret removes it. Enabling needs at least one allowed email domain.",
        input: %{
          type: "object",
          properties: %{
            enabled: %{type: "boolean"},
            issuer: %{type: ["string", "null"], maxLength: 500},
            clientId: %{type: ["string", "null"], maxLength: 500},
            clientSecret: %{type: "string", writeOnly: true, maxLength: 2000},
            clearClientSecret: %{type: "boolean"},
            scopes: %{type: "string", maxLength: 500},
            allowedDomains: %{type: ["string", "null"], maxLength: 2000},
            autoProvision: %{type: "boolean"},
            defaultRole: %{type: "string", enum: @roles}
          },
          additionalProperties: false
        },
        run: &__MODULE__.update_sso/2
      )
    ]
  end

  @doc false
  def get_sso(%Actor{tenant_id: tenant_id}, _input), do: {:ok, sso_json(OIDC.settings(tenant_id))}

  @doc false
  def update_sso(%Actor{tenant_id: tenant_id} = actor, input) do
    current = OIDC.settings(tenant_id)

    secret =
      cond do
        input["clearClientSecret"] == true -> ""
        String.trim(to_string(input["clientSecret"] || "")) == "" -> nil
        true -> input["clientSecret"]
      end

    attrs = %{
      enabled: value(input, "enabled", current.enabled),
      # Nullable fields: null clears them, leaving them out keeps them.
      issuer: Map.get(input, "issuer", current.issuer),
      client_id: Map.get(input, "clientId", current.client_id),
      client_secret: secret,
      scopes: value(input, "scopes", current.scopes),
      allowed_domains: Map.get(input, "allowedDomains", current.allowed_domains),
      auto_provision: value(input, "autoProvision", current.auto_provision),
      default_role: value(input, "defaultRole", current.default_role)
    }

    # The web asks for a step-up here; a confirmed credential with `security:manage` stands in for it. An SSO set-up
    # that would sign new people in as admins stays web-only (it would turn a credential into an interactive admin).
    with :ok <- no_admin_provisioning(attrs),
         :ok <- StepUp.verify(actor, %{}, nil),
         {:ok, row} <- OIDC.save_settings(actor, attrs) do
      {:ok, sso_json(row)}
    else
      {:error, %UserError{} = error} -> {:error, error}
      {:error, %Ash.Error.Forbidden{}} -> {:error, :forbidden}
      {:error, other} -> {:error, other}
    end
  end

  defp no_admin_provisioning(%{auto_provision: true, default_role: "admin"}),
    do: {:error, {:status, 403, "confirmation_required", ApiTokens.confirmation_required_error()}}

  defp no_admin_provisioning(_attrs), do: :ok

  # Creating an admin, raising someone to admin and setting an admin's password stay in the web interface: a
  # credential must not be able to turn itself into an interactive admin session outside the permission matrix.
  defp admin_web_only(_actor),
    do: {:error, {:status, 403, "confirmation_required", ApiTokens.confirmation_required_error()}}

  defp sso_json(settings) do
    %{
      enabled: settings.enabled,
      active: OIDC.enabled?(settings),
      issuer: settings.issuer,
      client_id: settings.client_id,
      client_secret_configured: settings.client_secret_encrypted not in [nil, ""],
      scopes: settings.scopes,
      allowed_domains: settings.allowed_domains,
      auto_provision: settings.auto_provision,
      default_role: settings.default_role,
      updated_at: settings.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------------ activity log

  defp activity_operations do
    [
      Operation.new(
        name: "audit_activity_list",
        method: :get,
        path: "/v1/activity",
        permissions: ["audit:read"],
        min_role: "admin",
        paginated?: true,
        summary: "Read the activity log, newest first, with filters",
        input: %{
          type: "object",
          properties: %{
            category: %{type: "string", enum: EventLabels.categories()},
            event: %{
              type: "string",
              maxLength: 200,
              description: "Exact event name, or a prefix ending in a dot (e.g. user.)"
            },
            actor: %{type: "string", maxLength: 300, description: "Actor label, e.g. web:anna@example.com or api:<id>"},
            userId: %{type: "string"},
            entityType: %{type: "string", maxLength: 100},
            entityId: %{type: "string", maxLength: 300},
            from: %{type: "string", format: "date-time"},
            to: %{type: "string", format: "date-time"},
            locale: @locale
          },
          additionalProperties: false
        },
        run: &__MODULE__.list_activity/2
      )
    ]
  end

  @doc false
  def list_activity(%Actor{} = actor, input) do
    limit = input["limit"] || 50
    locale = input["locale"] || "en"

    with {:ok, offset} <- offset(input["cursor"], "audit_activity_list") do
      opts = Tenancy.opts(actor)

      rows =
        AuditLog
        |> activity_filters(input)
        |> Ash.Query.sort(created_at: :desc, id: :desc)
        |> Ash.Query.offset(offset)
        |> Ash.Query.limit(limit + 1)
        |> Ash.read!(opts)

      page = Enum.take(rows, limit)
      names = actor |> Users.list() |> Map.new(&{&1.id, &1.display_name})
      next = if length(rows) > limit, do: Executor.encode_cursor(offset + limit, "audit_activity_list")
      {:page, Enum.map(page, &activity_json(&1, names, locale)), next}
    end
  end

  defp offset(nil, _name), do: {:ok, 0}
  defp offset("", _name), do: {:ok, 0}

  defp offset(cursor, name) do
    case Executor.decode_cursor(cursor, name) do
      {:ok, offset} -> {:ok, offset}
      {:error, :cursor} -> {:error, {:validation, %{"cursor" => "is invalid"}}}
    end
  end

  defp activity_filters(query, input) do
    Enum.reduce(input, query, fn
      {"category", category}, q when is_binary(category) ->
        case EventLabels.category_prefixes(category) do
          {:in, list} -> Ash.Query.filter(q, fragment("split_part(?, '.', 1)", event) in ^list)
          {:not_in, list} -> Ash.Query.filter(q, fragment("split_part(?, '.', 1)", event) not in ^list)
        end

      {"event", name}, q when is_binary(name) and name != "" ->
        if String.ends_with?(name, "."),
          do: Ash.Query.filter(q, fragment("starts_with(?, ?)", event, ^name)),
          else: Ash.Query.filter(q, event == ^name)

      {"actor", label}, q when is_binary(label) and label != "" ->
        Ash.Query.filter(q, actor == ^label)

      {"userId", user_id}, q when is_binary(user_id) and user_id != "" ->
        Ash.Query.filter(q, user_id == ^user_id)

      {"entityType", type}, q when is_binary(type) and type != "" ->
        Ash.Query.filter(q, entity_type == ^type)

      {"entityId", id}, q when is_binary(id) and id != "" ->
        Ash.Query.filter(q, entity_id == ^id)

      {"from", from}, q when is_binary(from) and from != "" ->
        {:ok, at, _} = DateTime.from_iso8601(from)
        Ash.Query.filter(q, created_at >= ^at)

      {"to", to}, q when is_binary(to) and to != "" ->
        {:ok, at, _} = DateTime.from_iso8601(to)
        Ash.Query.filter(q, created_at <= ^at)

      _, q ->
        q
    end)
  end

  defp activity_json(entry, names, locale) do
    %{
      id: entry.id,
      event: entry.event,
      event_label: EventLabels.event_label(entry.event, locale),
      category: EventLabels.category(entry.event),
      actor: entry.actor,
      user_id: entry.user_id,
      actor_name: entry.user_id && names[entry.user_id],
      entity_type: entry.entity_type,
      entity_label: EventLabels.entity_label(entry.entity_type, locale),
      entity_id: entry.entity_id,
      detail: decode_detail(entry.detail),
      created_at: entry.created_at
    }
  end

  defp decode_detail(nil), do: nil

  defp decode_detail(text) do
    case Jason.decode(text) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  # The web forms send checkboxes as "true"/"false"; the domain functions read them that way.
  defp flag(true), do: "true"
  defp flag(_), do: "false"

  # Input value, or the current one when the field was left out or is null.
  defp value(input, key, default) do
    case Map.get(input, key) do
      nil -> default
      value -> value
    end
  end

  defp user_error(%UserError{} = error, %UserError{} = detail),
    do:
      {:error,
       UserError.new(
         error.de <> " " <> detail.de,
         error.en <> " " <> detail.en
       )}

  defp user_error(%UserError{} = error, _detail), do: {:error, error}
end
