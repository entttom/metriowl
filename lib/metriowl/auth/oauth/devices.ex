defmodule MetriOwl.Auth.OAuth.Devices do
  @moduledoc """
  Devices signed in with the MetriOwl apps (interface module of the Auth area, `add-mobile-app-foundation`):
  the lists on the security page and over the API, removing a device, the device signing itself out or updating its
  details, and the workspace switch "Mobile apps".

  * A device is listed while its session is valid: grant not revoked, refresh not expired, account version unchanged
    (a new password, 2FA setup or role ends every device of the user at once).
  * Users see and remove their own devices; admins (web, or an API credential with `security:manage`, checked by the
    operation) see and remove every device of their workspace.
  * Switching off ends every device session of the workspace at once; switching on needs step-up in the web and is
    refused for API credentials (`confirmation_required`).
  * Audit: `device.signed_in` (on confirmation, `MetriOwl.Auth.OAuth`), `device.signed_out`, `device.removed`,
    `mobile_apps.updated`. Details carry name and platform, never tokens.
  """

  require Logger

  alias MetriOwl.{Actor, Audit, Repo, UserError}
  alias MetriOwl.Auth.{ApiTokens, OAuth, Session, StepUp}

  @now "(now() AT TIME ZONE 'utc')"
  @uuid ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
  @columns """
  d.id::text, d.user_id, d.name, d.platform, d.model, d.app_version, d.os_version, d.locale, d.created_at,
  g.last_used_at, g.user_version, g.id::text
  """

  @doc "True for the actor of a device session (`label` \"app:<device id>\")."
  def device_actor?(%Actor{kind: :api_token, label: "app:" <> _}), do: true
  def device_actor?(_), do: false

  @doc "The device id of a device actor, or nil."
  def device_id(%Actor{kind: :api_token, label: "app:" <> id}), do: id
  def device_id(_), do: nil

  # ------------------------------------------------------------------------------------------- lists

  @doc "The actor's own signed-in devices (web user or device session), newest first."
  def list(%Actor{kind: kind, tenant_id: tenant_id, user_id: user_id}) when kind in [:user, :api_token] do
    if is_binary(tenant_id) and is_binary(user_id) do
      tenant_id
      |> query_devices(user_id)
      |> valid_only(tenant_id)
    else
      []
    end
  end

  def list(_actor), do: []

  @doc """
  Every signed-in device of the workspace with the owner's name (admins in the web; API credentials of admins with
  `security:manage`, checked by the operation). Others get `[]`.
  """
  def list_all(%Actor{kind: kind, role: "admin", tenant_id: tenant_id} = actor)
      when kind in [:user, :api_token] and is_binary(tenant_id) do
    if device_actor?(actor) do
      []
    else
      devices = tenant_id |> query_devices(nil) |> valid_only(tenant_id)
      names = user_names(tenant_id, devices |> Enum.map(& &1.user_id) |> Enum.uniq())
      Enum.map(devices, &Map.put(&1, :user_name, Map.get(names, &1.user_id)))
    end
  end

  def list_all(_actor), do: []

  defp user_names(_tenant_id, []), do: %{}

  defp user_names(tenant_id, ids) do
    require Ash.Query

    MetriOwl.Accounts.User
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.id, &1.display_name || &1.username})
  end

  @doc "One listed device of the workspace by id (any user), or nil."
  def get(tenant_id, device_id) when is_binary(tenant_id) and is_binary(device_id) do
    if Regex.match?(@uuid, device_id) do
      tenant_id |> query_devices(nil, device_id) |> valid_only(tenant_id) |> List.first()
    end
  end

  def get(_, _), do: nil

  defp query_devices(tenant_id, user_id, device_id \\ nil) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT #{@columns}
          FROM oauth_devices d JOIN oauth_grants g ON g.id = d.grant_id
         WHERE d.tenant_id = $1 AND ($2::text IS NULL OR d.user_id = $2)
           AND ($3::text IS NULL OR d.id = $3::text::uuid)
           AND g.kind = 'device' AND g.revoked_at IS NULL
           AND g.refresh_expires_at IS NOT NULL AND g.refresh_expires_at > #{@now}
         ORDER BY d.created_at DESC
        """,
        [tenant_id, user_id, device_id]
      )

    Enum.map(rows, &to_device/1)
  end

  defp to_device([id, user_id, name, platform, model, app_version, os_version, locale, created, used, version, grant]) do
    %{
      id: id,
      user_id: user_id,
      name: name,
      platform: platform,
      model: model,
      app_version: app_version,
      os_version: os_version,
      locale: locale,
      created_at: utc(created),
      last_used_at: utc(used),
      user_version: version,
      grant_id: grant
    }
  end

  # A changed account version (password, 2FA, role) or a disabled user ends the sessions on their next use; the list
  # already leaves them out.
  defp valid_only(devices, tenant_id) do
    versions =
      devices
      |> Enum.map(& &1.user_id)
      |> Enum.uniq()
      |> Map.new(&{&1, Session.tenant_version(tenant_id, &1)})

    devices
    |> Enum.filter(&(&1.user_version == versions[&1.user_id]))
    |> Enum.map(&Map.drop(&1, [:user_version, :grant_id]))
  end

  defp utc(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")
  defp utc(%DateTime{} = value), do: value
  defp utc(_), do: nil

  # ------------------------------------------------------------------------------------------- ending sessions

  @doc """
  Removes a device: the user's own, or any device of the workspace for an admin (web or API credential with
  `security:manage`). Its session ends at once and its push target is removed. `:ok` or `{:error, :not_found}`.
  """
  def remove(actor, device_id, ip \\ nil)

  def remove(%Actor{kind: kind, tenant_id: tenant_id} = actor, device_id, _ip)
      when kind in [:user, :api_token] and is_binary(tenant_id) and is_binary(device_id) do
    own = Enum.find(list(actor), &(&1.id == device_id))

    device =
      own ||
        if(actor.role == "admin" and not device_actor?(actor), do: get(tenant_id, to_string(device_id)))

    case device && grant_of(tenant_id, device.id) do
      grant_id when is_binary(grant_id) ->
        OAuth.revoke_grant(grant_id, if(own, do: "user_request", else: "admin_request"))

        Audit.log(tenant_id, "device.removed",
          entity_type: "device",
          entity_id: device.id,
          actor: actor,
          detail: %{name: device.name, platform: device.platform, owner: device.user_id}
        )

        :ok

      _ ->
        {:error, :not_found}
    end
  end

  def remove(_actor, _device_id, _ip), do: {:error, :not_found}

  @doc "The device signs itself out (`DELETE /v1/devices/self`): its session and push target end. `:ok` or error."
  def sign_out(%Actor{tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    with id when is_binary(id) <- device_id(actor),
         grant_id when is_binary(grant_id) <- grant_of(tenant_id, id),
         [_] <- OAuth.revoke_grant(grant_id, "self_signed_out") do
      Audit.log(tenant_id, "device.signed_out",
        entity_type: "device",
        entity_id: id,
        actor: actor,
        detail: %{owner: actor.user_id}
      )

      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  def sign_out(_actor), do: {:error, :not_found}

  defp grant_of(tenant_id, device_id) do
    if Regex.match?(@uuid, device_id) do
      case Repo.query!(
             "SELECT grant_id::text FROM oauth_devices WHERE id = $1::text::uuid AND tenant_id = $2",
             [device_id, tenant_id]
           ) do
        %{rows: [[grant_id]]} -> grant_id
        _ -> nil
      end
    end
  end

  # ------------------------------------------------------------------------------------------- self

  @doc "The device's own record (`GET /v1/devices/self`), or nil."
  def get_self(%Actor{tenant_id: tenant_id} = actor) do
    case device_id(actor) do
      nil -> nil
      id -> get(tenant_id, id)
    end
  end

  @doc """
  The device updates its name, app version, OS version or locale (after an app update). Text only, length-limited.
  Returns `{:ok, device}` or `{:error, :not_found}`.
  """
  def update_self(%Actor{tenant_id: tenant_id} = actor, attrs) when is_map(attrs) do
    case get_self(actor) do
      nil ->
        {:error, :not_found}

      device ->
        name = attrs["name"] |> OAuth.device_text(120)
        app_version = attrs["appVersion"] |> OAuth.device_text(64)
        os_version = attrs["osVersion"] |> OAuth.device_text(64)
        locale = attrs["locale"] |> OAuth.device_text(16)

        Repo.query!(
          """
          UPDATE oauth_devices
             SET name = COALESCE($3, name), app_version = COALESCE($4, app_version),
                 os_version = COALESCE($5, os_version), locale = COALESCE($6, locale), updated_at = #{@now}
           WHERE id = $1::text::uuid AND tenant_id = $2
          """,
          [device.id, tenant_id, name, app_version, os_version, locale]
        )

        {:ok, get(tenant_id, device.id)}
    end
  end

  # ------------------------------------------------------------------------------------------- switch

  @doc "Is the workspace switch \"Mobile apps\" on? (On by default.)"
  def enabled?(tenant_id), do: OAuth.mobile_switch?(tenant_id)

  @doc """
  Admin switches the mobile apps on or off for the workspace. Off ends every device session at once. On widens
  access: in the web it needs step-up (`params` with `stepUpPassword`/`stepUpCode` or an open window); API
  credentials get `{:error, ApiTokens.confirmation_required_error()}`. Device sessions never change it.
  """
  def set_enabled(actor, enabled, params \\ %{})

  def set_enabled(%Actor{kind: :api_token, role: "admin"}, true, _params),
    do: {:error, ApiTokens.confirmation_required_error()}

  def set_enabled(%Actor{kind: kind, role: "admin", tenant_id: tenant_id} = actor, enabled, params)
      when kind in [:user, :api_token] and is_boolean(enabled) and is_binary(tenant_id) do
    with false <- device_actor?(actor),
         :ok <- confirm_on(actor, enabled, params) do
      ended = OAuth.store_mobile_switch(tenant_id, enabled)

      Audit.log(tenant_id, "mobile_apps.updated",
        entity_type: "tenant",
        entity_id: tenant_id,
        actor: actor,
        detail: %{enabled: enabled, endedDevices: ended}
      )

      :ok
    else
      true -> {:error, only_admins()}
      {:error, _} = error -> error
    end
  end

  def set_enabled(_actor, _enabled, _params), do: {:error, only_admins()}

  defp confirm_on(_actor, false, _params), do: :ok

  defp confirm_on(%Actor{kind: :user} = actor, true, params) do
    StepUp.verify(actor, params || %{}, params && params["ip"])
  end

  defp only_admins, do: UserError.new("Nur Admins können das ändern.", "Only admins can change this.")

  # ------------------------------------------------------------------------------------------- maintenance

  @doc """
  Clean-up of the maintenance pass: device sessions of the tenant that ended (revoked or unused past their idle
  period, e.g. 91 days) are deleted with their device and push target. `now` for tests. Returns the count.
  """
  def purge_expired(tenant_id, now \\ DateTime.utc_now()) when is_binary(tenant_id) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT d.id::text, g.id::text FROM oauth_devices d JOIN oauth_grants g ON g.id = d.grant_id
         WHERE d.tenant_id = $1 AND g.kind = 'device'
           AND (g.revoked_at IS NOT NULL OR (g.refresh_expires_at IS NOT NULL AND g.refresh_expires_at < $2)
                OR (g.refresh_expires_at IS NULL AND g.created_at < $2 - interval '1 day'))
        """,
        [tenant_id, now]
      )

    if rows != [] do
      MetriOwl.Notifications.DevicePush.remove_devices(tenant_id, Enum.map(rows, &hd/1))
      Repo.query!("DELETE FROM oauth_grants WHERE id::text = ANY($1)", [Enum.map(rows, &List.last/1)])
    end

    length(rows)
  rescue
    error ->
      Logger.error("[oauth] device clean-up failed: #{Exception.message(error) |> String.slice(0, 200)}")
      0
  end
end
