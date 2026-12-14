defmodule MetriOwl.Auth.ApiTokens do
  @moduledoc """
  API tokens (owner: Auth, port of `src/lib/api-tokens.ts`). Used by the REST API and MCP (Public area).

  * Token `mo_` + base64url(32 random bytes); only `sha256_hex(token)` and the first 12 characters are stored.
  * Scopes are the permissions of `MetriOwl.Auth.Permissions`. When a token is created they must be allowed by the
    tenant's matrix for the user's role; a token with a `manage` permission belongs to an admin and expires within
    90 days. Tokens created through the API (`created_via: "api"`) get at most the calling credential's effective
    permissions, never `manage`, and always expire within 90 days.
  * Every call recomputes the effective permissions (`MetriOwl.Auth.Permissions.effective/1`): stored scopes ∩
    matrix of the user's current role; the actor carries them in `scopes` and the reasons for the rest in `denied`.
  * Optional expiry; revoking sets `enabled = false` and `revoked_at`.
  * A token acts as its user: role and app access of the user apply (`%MetriOwl.Actor{kind: :api_token}`).
  """

  require Ash.Query
  alias MetriOwl.Accounts.{ApiToken, User}
  alias MetriOwl.{Actor, Crypto, Tenancy, UserError}
  alias MetriOwl.Auth.Permissions

  @doc "All permissions a token can hold (the catalog of `MetriOwl.Auth.Permissions`)."
  def scopes, do: Permissions.names()

  @doc """
  Authenticates `Authorization: Bearer mo_…` plus `X-MetriOwl-Tenant` (request headers as `[{name, value}]`) for
  `scope`. Returns `{:ok, %MetriOwl.Actor{kind: :api_token}}` or `:error`.
  """
  def authenticate(headers, scope) when is_list(headers) and is_binary(scope) do
    case authenticate(headers) do
      {:ok, %Actor{scopes: scopes} = actor} -> if scope in scopes, do: {:ok, actor}, else: :error
      :error -> :error
    end
  end

  def authenticate(_, _), do: :error

  @doc """
  Authenticates `Authorization: Bearer mo_…` plus `X-MetriOwl-Tenant` without requiring a permission. Returns
  `{:ok, actor}` with the effective permissions in `scopes` (and `denied`), or `:error` (401).

  The prefix says what is tried first: a device token of a MetriOwl app (`mo_app_at_…`,
  `MetriOwl.Auth.OAuth.verify_device_token/2`) needs no tenant header, because its session fixes the tenant; a
  header that names another tenant is a 401. The prefix is no proof of the kind, though: an API token is random
  text after `mo_` and may start with `app_` or `mcp_`, so whatever is no device session is looked up as an API
  token. Access tokens of connected AI apps (`mo_mcp_at_…`) are bound to `/api/mcp` and never accepted here: they
  are no API tokens, so that lookup finds nothing.
  """
  def authenticate(headers) when is_list(headers) do
    case bearer(headers) do
      "mo_app_" <> _ = token ->
        with :error <- authenticate_device(headers, token), do: authenticate_token(headers)

      _ ->
        authenticate_token(headers)
    end
  rescue
    _ -> :error
  end

  def authenticate(_), do: :error

  defp bearer(headers) do
    case Regex.run(~r/^Bearer\s+(.+)$/i, header(headers, "authorization")) do
      [_, raw] -> String.trim(raw)
      _ -> nil
    end
  end

  defp authenticate_device(headers, token) do
    slug = header(headers, "x-metriowl-tenant") |> String.trim() |> String.downcase()

    with {:ok, actor} <- MetriOwl.Auth.OAuth.verify_device_token(token, nil),
         true <- slug == "" or slug == String.downcase(to_string(actor.tenant_slug)) do
      {:ok, actor}
    else
      _ -> :error
    end
  end

  defp authenticate_token(headers) do
    with slug when slug != "" <- header(headers, "x-metriowl-tenant") |> String.trim() |> String.downcase(),
         {:ok, %{enabled: true} = tenant} <- MetriOwl.Tenants.get_by_slug(slug),
         [_, raw] <- Regex.run(~r/^Bearer\s+(.+)$/i, header(headers, "authorization")),
         {:ok, actor} <- authenticate_in_tenant(tenant, String.trim(raw)) do
      {:ok, actor}
    else
      _ -> :error
    end
  end

  defp authenticate_in_tenant(tenant, raw) do
    opts = Tenancy.system_opts(tenant.id)
    hash = Crypto.sha256_hex(raw)
    now = DateTime.utc_now()

    with %ApiToken{} = token <-
           ApiToken |> Ash.Query.filter(token_hash == ^hash and enabled == true) |> Ash.read_one!(opts),
         true <- is_nil(token.revoked_at),
         true <- is_nil(token.expires_at) or DateTime.compare(token.expires_at, now) == :gt,
         {:ok, %User{enabled: true} = user} <- Ash.get(User, token.user_id, Keyword.put(opts, :not_found_error?, false)) do
      token |> Ash.Changeset.for_update(:touch, %{last_used_at: now}) |> Ash.update(opts)

      role = MetriOwl.Auth.Access.normalize_role(user.role)
      granted = decode_scopes(token.scopes_json)

      {scopes, denied} =
        Permissions.effective(
          tenant_id: tenant.id,
          role: role,
          granted: granted,
          financial?: "sales:financial" in granted and financial_access?(tenant.id, user, role),
          confirmed?: token.created_via == "web",
          expires_at: token.expires_at
        )

      actor =
        MetriOwl.Auth.Access.actor_for_user(tenant, user,
          kind: :api_token,
          scopes: scopes,
          token_id: token.id,
          label: "api:#{token.id}"
        )

      {:ok,
       %{actor | denied: denied, credential_confirmed?: token.created_via == "web" and not is_nil(token.expires_at)}}
    else
      _ -> :error
    end
  end

  @doc false
  def financial_access?(_tenant_id, _user, "admin"), do: true
  def financial_access?(tenant_id, user, _role), do: MetriOwl.Sales.Access.granted?(tenant_id, user.id)

  @doc "JSON body of a 401 for a missing/invalid token."
  def unauthorized_body(scope),
    do: %{
      error: "unauthorized",
      detail: "A valid bearer token with scope #{scope} and X-MetriOwl-Tenant header is required."
    }

  @doc """
  Creates a token for a user of the actor's tenant. `expires_at` is a `DateTime` or nil.

  * Web (tenant admin session, step-up done by the caller): scopes must be allowed by the matrix for the user's
    role; with a `manage` permission the user must be an admin and the expiry is required, at most 90 days ahead.
  * API (`kind: :api_token` with `security:manage`): scopes ⊆ the caller's effective permissions, never `manage`,
    expiry at most 90 days ahead (default 90 days). Stored with `created_via: "api"`.

  Returns `{:ok, %{id, token, prefix, scopes, expires_at}}` or `{:error, %UserError{}}`.
  """
  def create(%Actor{} = actor, input) do
    with :ok <- MetriOwl.DemoMode.guard(:api_token_create), do: do_create(actor, input)
  end

  defp do_create(%Actor{tenant_id: tenant_id} = actor, %{user_id: user_id, name: name, scopes: scopes} = input) do
    opts = Tenancy.opts(actor)
    name = name |> to_string() |> String.trim()
    requested = scopes |> List.wrap() |> Enum.map(&to_string/1) |> Enum.uniq()
    scopes = Enum.filter(Permissions.names(), &(&1 in requested))
    via_api? = actor.kind == :api_token
    expires_at = input[:expires_at]
    limit = DateTime.add(DateTime.utc_now(), Permissions.max_manage_days() * 86_400, :second)
    expires_at = if via_api? and is_nil(expires_at), do: limit, else: expires_at

    user =
      case Ash.get(User, to_string(user_id), Tenancy.system_opts(tenant_id, not_found_error?: false)) do
        {:ok, %User{enabled: true} = user} -> user
        _ -> nil
      end

    role = user && MetriOwl.Auth.Access.normalize_role(user.role)

    case validate_create(actor, user, role, name, scopes, expires_at, limit) do
      {:error, _} = error ->
        error

      :ok ->
        raw = "mo_" <> Crypto.random_token(32)
        prefix = String.slice(raw, 0, 12)

        with {:ok, token} <-
               ApiToken
               |> Ash.Changeset.for_create(:create, %{
                 user_id: user.id,
                 name: name,
                 token_hash: Crypto.sha256_hex(raw),
                 token_prefix: prefix,
                 scopes_json: Jason.encode!(scopes),
                 enabled: true,
                 expires_at: expires_at,
                 created_via: if(via_api?, do: "api", else: "web")
               })
               |> Ash.create(opts) do
          MetriOwl.Audit.log(tenant_id, "api_token.created",
            entity_type: "api_token",
            entity_id: token.id,
            actor: actor,
            detail: %{owner: user.id, scopes: scopes, createdVia: token.created_via}
          )

          {:ok, %{id: token.id, token: raw, prefix: prefix, scopes: scopes, expires_at: expires_at}}
        end
    end
  end

  # Every rule a new token must meet; `:ok` or `{:error, %UserError{}}`.
  defp validate_create(actor, user, role, name, scopes, expires_at, limit) do
    via_api? = actor.kind == :api_token
    manage? = Enum.any?(scopes, &Permissions.manage?/1)
    tenant_id = actor.tenant_id

    cond do
      is_nil(user) ->
        {:error, UserError.new("Benutzer nicht gefunden oder deaktiviert.", "User not found or disabled.")}

      name == "" ->
        {:error, UserError.new("Bitte einen Token-Namen eingeben.", "Please enter a token name.")}

      String.length(name) > 200 ->
        {:error, UserError.new("Der Token-Name ist zu lang.", "The token name is too long.")}

      scopes == [] ->
        {:error,
         UserError.new(
           "Mindestens eine Berechtigung (Scope) ist erforderlich.",
           "At least one permission (scope) is required."
         )}

      "reviews:publish" in scopes and role != "admin" ->
        {:error,
         UserError.new(
           "Der Publish-Scope kann nur für Admin-Benutzer erstellt werden.",
           "The publish scope can only be granted to admin users."
         )}

      # Through the API a `manage` permission is never granted, whoever the token is for.
      via_api? and manage? ->
        {:error, confirmation_required_error()}

      manage? and role != "admin" ->
        {:error,
         UserError.new(
           "Verwalten-Berechtigungen können nur Admin-Benutzer erhalten.",
           "Manage permissions can only be granted to admin users."
         )}

      via_api? and scopes -- actor.scopes != [] ->
        {:error, escalation_error()}

      scopes -- Permissions.allowed_for_role(tenant_id, role) != [] ->
        {:error,
         UserError.new(
           "Die Berechtigungsmatrix erlaubt diese Berechtigungen für die Rolle des Benutzers nicht.",
           "The permission matrix does not allow these permissions for the user's role."
         )}

      expires_at && DateTime.compare(expires_at, DateTime.utc_now()) != :gt ->
        {:error, UserError.new("Das Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

      (manage? or via_api?) and (is_nil(expires_at) or DateTime.compare(expires_at, limit) == :gt) ->
        {:error,
         UserError.new(
           "Dieser Token braucht ein Ablaufdatum in höchstens 90 Tagen.",
           "This token needs an expiry date at most 90 days ahead."
         )}

      true ->
        :ok
    end
  end

  @doc "Error of a request that needs a confirmation only the web interface can give."
  def confirmation_required_error,
    do:
      UserError.new(
        "Dafür ist eine Bestätigung mit Passwort oder 2FA in der Weboberfläche nötig.",
        "This needs a confirmation with password or 2FA in the web interface."
      )

  @doc "Error of a request for more permissions than the calling credential has."
  def escalation_error,
    do:
      UserError.new(
        "Ein Zugang kann keine Rechte vergeben, die er selbst nicht hat.",
        "A credential cannot grant permissions it does not have itself."
      )

  @doc """
  Revokes the calling credential itself (`DELETE /api/v1/tokens/self`): an API token, or the AI connection (OAuth
  grant) a connected app calls with.
  """
  def revoke_self(%Actor{kind: :api_token, label: "oauth:" <> _} = actor),
    do: MetriOwl.Auth.OAuth.disconnect_self(actor)

  def revoke_self(%Actor{kind: :api_token, label: "app:" <> _} = actor) do
    case MetriOwl.Auth.OAuth.Devices.sign_out(actor) do
      :ok -> :ok
      _ -> {:error, UserError.new("Das Gerät wurde nicht gefunden.", "The device was not found.")}
    end
  end

  def revoke_self(%Actor{kind: :api_token, token_id: id, tenant_id: tenant_id} = actor) when is_binary(id) do
    opts = Tenancy.system_opts(tenant_id)

    case Ash.get(ApiToken, id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %ApiToken{} = token} ->
        token |> Ash.Changeset.for_update(:revoke, %{}) |> Ash.update!(opts)
        MetriOwl.Audit.log(tenant_id, "api_token.revoked", entity_type: "api_token", entity_id: id, actor: actor)
        :ok

      _ ->
        {:error, UserError.new("API-Token wurde nicht gefunden.", "API token was not found.")}
    end
  end

  def revoke_self(_actor),
    do:
      {:error, UserError.new("Nur API-Tokens können sich selbst widerrufen.", "Only API tokens can revoke themselves.")}

  @doc "Date-only form value (YYYY-MM-DD) → end of that day in UTC; nil for blank."
  def expiry_from_form(value) do
    value = value |> to_string() |> String.trim()

    cond do
      value == "" ->
        {:ok, nil}

      Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, value) ->
        case Date.from_iso8601(value) do
          {:ok, date} ->
            expires = DateTime.new!(date, ~T[23:59:59.999000], "Etc/UTC")

            if DateTime.compare(expires, DateTime.utc_now()) == :gt,
              do: {:ok, expires},
              else:
                {:error,
                 UserError.new("Das Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

          _ ->
            {:error, UserError.new("Das Ablaufdatum ist ungültig.", "The expiry date is invalid.")}
        end

      true ->
        case DateTime.from_iso8601(value) do
          {:ok, dt, _} -> {:ok, dt}
          _ -> {:error, UserError.new("Das Ablaufdatum ist ungültig.", "The expiry date is invalid.")}
        end
    end
  end

  @doc "Tokens of the tenant with their user's names (newest first)."
  def list(%Actor{} = actor) do
    opts = Tenancy.opts(actor)
    tokens = ApiToken |> Ash.Query.sort(created_at: :desc) |> Ash.read!(opts)
    users = User |> Ash.read!(opts) |> Map.new(&{&1.id, &1})

    Enum.map(tokens, fn token ->
      user = users[token.user_id]

      %{
        token: token,
        display_name: user && user.display_name,
        username: user && user.username,
        scopes: decode_scopes(token.scopes_json)
      }
    end)
  end

  def revoke(%Actor{tenant_id: tenant_id} = actor, id) when is_binary(id) do
    opts = Tenancy.opts(actor)

    with {:ok, %ApiToken{} = token} <- Ash.get(ApiToken, id, Keyword.put(opts, :not_found_error?, false)),
         {:ok, _} <- token |> Ash.Changeset.for_update(:revoke, %{}) |> Ash.update(opts) do
      MetriOwl.Audit.log(tenant_id, "api_token.revoked", entity_type: "api_token", entity_id: id, actor: actor)
      :ok
    else
      {:ok, nil} -> {:error, UserError.new("API-Token wurde nicht gefunden.", "API token was not found.")}
      error -> error
    end
  end

  def live?(%ApiToken{} = token) do
    token.enabled and is_nil(token.revoked_at) and
      (is_nil(token.expires_at) or DateTime.compare(token.expires_at, DateTime.utc_now()) == :gt)
  end

  def decode_scopes(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end

  defp header(headers, name) do
    Enum.find_value(headers, "", fn {k, v} -> if String.downcase(to_string(k)) == name, do: to_string(v) end)
  end
end
