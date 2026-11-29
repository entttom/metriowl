defmodule MetriOwl.Auth.OAuth do
  @moduledoc """
  OAuth 2.1 authorization server of the MCP endpoint (interface module of the Auth area; `docs/MCP.md`). AI apps
  such as Claude (claude.ai, the Claude apps, Claude Code) and ChatGPT connect as a custom connector: the user signs
  in to MetriOwl, chooses what the app may read and allows the connection; the app then calls `POST /api/mcp`
  with a short-lived access token and renews it with a rotating refresh token.

  Rules:
  * Only the authorization code flow with PKCE (S256), only public clients (`MetriOwl.Auth.OAuth.Clients`).
  * Issuer and resource come from configuration, never from the request; tokens are bound to `/api/mcp`.
  * Before client and redirect address are confirmed, nothing is redirected (no open redirector).
  * A tenant admin switches the connections on for the tenant (`set_enabled/3`, off by default; off ends them all).
  * Every token use re-checks: tenant enabled and switched on, user enabled, account version unchanged (a new
    password, role or MFA setup ends the connection, like sign-in sessions), scopes still allowed for the role.
  * Secrets are stored as sha256 only and never logged. Admin and security actions are audited (`oauth_app.*`).

  The MCP endpoint sees a connection as an `%MetriOwl.Actor{kind: :api_token}` with the scopes the user granted
  (`token_id` = connection id, audit label `oauth:<id>`), so all tool checks work as for API tokens.
  """

  require Logger

  alias MetriOwl.{Actor, Audit, Repo, UserError}
  alias MetriOwl.Auth.{Access, ApiTokens, Permissions, Session, StepUp}
  alias MetriOwl.Auth.OAuth.{Clients, Config, Error, Secrets}

  @now "(now() AT TIME ZONE 'utc')"
  @max_param 2048
  @touch_seconds 60
  @uuid ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

  # ------------------------------------------------------------------------------------------- metadata

  @doc "RFC 9728 metadata of the protected resource (`/.well-known/oauth-protected-resource[/api/mcp]`)."
  def protected_resource_metadata do
    %{
      resource: Config.resource(),
      authorization_servers: [Config.issuer()],
      # Without offline_access: per the MCP specification it does not belong here.
      scopes_supported: ["mcp"],
      bearer_methods_supported: ["header"],
      resource_name: "MetriOwl"
    }
  end

  @doc "RFC 8414 metadata of the authorization server (`/.well-known/oauth-authorization-server`)."
  def authorization_server_metadata do
    issuer = Config.issuer()

    %{
      issuer: issuer,
      authorization_endpoint: issuer <> "/oauth/authorize",
      token_endpoint: issuer <> "/api/oauth/token",
      registration_endpoint: issuer <> "/api/oauth/register",
      revocation_endpoint: issuer <> "/api/oauth/revoke",
      response_types_supported: ["code"],
      response_modes_supported: ["query"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      # Public clients only; Claude uses client metadata documents only when "none" is listed here.
      token_endpoint_auth_methods_supported: ["none"],
      revocation_endpoint_auth_methods_supported: ["none"],
      scopes_supported: Config.oauth_scopes(),
      client_id_metadata_document_supported: true,
      # RFC 9207: iss is part of every authorization response.
      authorization_response_iss_parameter_supported: true,
      service_documentation: issuer <> "/settings/api/ai"
    }
  end

  @doc "Address of the protected resource metadata, for `WWW-Authenticate` on a 401 of the MCP endpoint."
  def resource_metadata_url, do: Config.issuer() <> "/.well-known/oauth-protected-resource/api/mcp"

  def access_token?(value), do: Secrets.access_token?(value)

  # ------------------------------------------------------------------------------------------- tenant switch

  @doc "May the users of this tenant connect AI apps by signing in?"
  def enabled?(tenant_id) when is_binary(tenant_id) do
    match?(
      %{rows: [[true]]},
      Repo.query!("SELECT enabled FROM oauth_tenant_settings WHERE tenant_id = $1", [tenant_id])
    )
  end

  def enabled?(_), do: false

  @doc """
  Tenant admin switches the connections on or off. Off ends every connection of the tenant at once. An API
  credential (`security:manage`) may only switch them off; switching on widens access and stays with the web
  interface (step-up): `{:error, ApiTokens.confirmation_required_error()}`.
  """
  def set_enabled(%Actor{kind: :api_token, role: "admin"}, true, _ip),
    do: {:error, ApiTokens.confirmation_required_error()}

  def set_enabled(%Actor{kind: kind, role: "admin", tenant_id: tenant_id} = actor, enabled, _ip)
      when kind in [:user, :api_token] and is_boolean(enabled) do
    Repo.query!(
      """
      INSERT INTO oauth_tenant_settings (tenant_id, enabled, updated_at) VALUES ($1, $2, #{@now})
      ON CONFLICT (tenant_id) DO UPDATE SET enabled = EXCLUDED.enabled, updated_at = EXCLUDED.updated_at
      """,
      [tenant_id, enabled]
    )

    ended = if enabled, do: 0, else: length(revoke({:tenant, tenant_id}, "disabled_for_tenant"))

    Audit.log(tenant_id, "oauth_settings.updated",
      entity_type: "tenant",
      entity_id: tenant_id,
      actor: actor,
      detail: %{enabled: enabled, endedConnections: ended}
    )

    :ok
  end

  def set_enabled(_actor, _enabled, _ip),
    do: {:error, UserError.new("Nur Admins können das ändern.", "Only admins can change this.")}

  # ------------------------------------------------------------------------------------------- 1. authorize

  @doc """
  Checks `GET /oauth/authorize`. Returns `{:error_page, status, %UserError{}}` while client or redirect address are
  not confirmed (never redirect then), `{:redirect, url}` for errors that go back to the client, or
  `{:consent, request_id}` when the request is stored and the user should decide.
  """
  def start_authorization(query, ip) when is_map(query) do
    maybe_purge()

    with {:ok, client_id, redirect_uri} <- client_and_redirect(query),
         {:ok, client} <- known_client(client_id, ip),
         :ok <- allowed_redirect(client, redirect_uri) do
      case param(query, "state") do
        {:ok, state} ->
          store_request(client, redirect_uri, state, query)

        :error ->
          {:redirect, redirect_url(redirect_uri, error: "invalid_request", error_description: "state is malformed")}
      end
    end
  end

  defp client_and_redirect(query) do
    case {param(query, "client_id", 512), param(query, "redirect_uri")} do
      {{:ok, client_id}, {:ok, redirect_uri}} when is_binary(client_id) and is_binary(redirect_uri) ->
        {:ok, client_id, redirect_uri}

      _ ->
        {:error_page, 400,
         UserError.new(
           "Die Anfrage der Anwendung ist unvollständig oder fehlerhaft.",
           "The app's request is incomplete or malformed."
         )}
    end
  end

  defp known_client(client_id, ip) do
    case Clients.resolve(client_id, fetch: true, ip: ip) do
      nil ->
        {:error_page, 400,
         UserError.new(
           "Diese Anwendung ist hier nicht bekannt oder nicht zugelassen. Wenn du die Verbindung schon einmal eingerichtet hattest: Entferne den Konnektor in der App und füge ihn neu hinzu.",
           "This app is not known or not allowed here. If you set up the connection before, remove the connector in the app and add it again."
         )}

      client ->
        {:ok, client}
    end
  end

  # The current allow-list applies in addition to the registration (it may have changed since).
  defp allowed_redirect(client, redirect_uri) do
    if Clients.redirect_uri_matches?(client.redirect_uris, redirect_uri) and Clients.allowed_redirect_uri?(redirect_uri) do
      :ok
    else
      Logger.warning("[oauth] redirect address rejected: #{loggable(redirect_uri)}")

      {:error_page, 400,
       UserError.new(
         "Die Rückruf-Adresse der Anwendung ist nicht zugelassen.",
         "The app's redirect address is not allowed."
       )}
    end
  end

  defp store_request(client, redirect_uri, state, query) do
    with {:ok, "code"} <-
           required(query, "response_type", "unsupported_response_type", "only response_type=code is supported"),
         {:ok, challenge} <- challenge(query),
         :ok <- check_resource(query),
         {:ok, scope} <- normalize_scope(query) do
      %{rows: [[id]]} =
        Repo.query!(
          """
          INSERT INTO oauth_authorization_requests
            (client_id, redirect_uri, state, code_challenge, resource, scope, expires_at)
          VALUES ($1::text::uuid, $2, $3, $4, $5, $6, #{@now} + make_interval(secs => $7)) RETURNING id::text
          """,
          [client.id, redirect_uri, state, challenge, Config.resource(), scope, Config.get(:request_ttl_seconds)]
        )

      {:consent, id}
    else
      {:ok, _other} ->
        error_redirect(
          redirect_uri,
          state,
          Error.new("unsupported_response_type", "only response_type=code is supported")
        )

      {:error, %Error{} = error} ->
        error_redirect(redirect_uri, state, error)
    end
  end

  defp required(query, name, code, description) do
    case param(query, name) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:ok, nil} -> {:error, Error.new("invalid_request", "#{name} is required")}
      :error -> {:error, Error.new(code, description)}
    end
  end

  # PKCE is mandatory, and only S256: no fallback to plain or none.
  defp challenge(query) do
    with {:ok, challenge} when is_binary(challenge) <- param(query, "code_challenge", 128),
         true <- Secrets.valid_challenge?(challenge),
         {:ok, "S256"} <- param(query, "code_challenge_method", 16) do
      {:ok, challenge}
    else
      _ -> {:error, Error.new("invalid_request", "code_challenge with code_challenge_method S256 is required")}
    end
  end

  defp check_resource(params) do
    case param(params, "resource") do
      {:ok, nil} -> :ok
      {:ok, value} -> if same_resource?(value), do: :ok, else: {:error, invalid_target()}
      :error -> {:error, invalid_target()}
    end
  end

  defp invalid_target, do: Error.new("invalid_target", "resource does not identify this MCP server")

  defp normalize_scope(query) do
    case param(query, "scope", 255) do
      {:ok, raw} ->
        requested = String.split(raw || "", ~r/\s+/, trim: true)

        if Enum.all?(requested, &(&1 in Config.oauth_scopes())),
          do: {:ok, Enum.filter(Config.oauth_scopes(), &(&1 == "mcp" or &1 in requested)) |> Enum.join(" ")},
          else: {:error, Error.new("invalid_scope", "requested scope is not supported")}

      :error ->
        {:error, Error.new("invalid_scope", "requested scope is not supported")}
    end
  end

  defp error_redirect(redirect_uri, state, %Error{code: code, description: description}),
    do: {:redirect, redirect_url(redirect_uri, error: code, error_description: description, state: state)}

  # ------------------------------------------------------------------------------------------- 2. consent

  @doc """
  The open request for the consent page: `{:ok, info}` or `{:error, %UserError{}}`. `session` is the sign-in session
  map (for the freshness of the sign-in).
  """
  def consent_request(request_id, %Actor{} = actor, session) do
    with :ok <- may_connect(actor),
         {:ok, request, client} <- open_request(request_id) do
      {:ok,
       %{
         id: request.id,
         client_name: client.client_name,
         redirect_host: Clients.redirect_host(request.redirect_uri),
         loopback: Clients.loopback?(URI.parse(request.redirect_uri)),
         expires_at: request.expires_at,
         confirm_required: confirm_required?(session),
         scopes: grantable_scopes(actor),
         default_scopes: grantable_scopes(actor) -- Config.write_scopes()
       }}
    end
  end

  @doc """
  API permissions the actor can give a connected app: what the tenant's permission matrix allows for the actor's
  role (`Permissions.allowed_for_role/2`).
  """
  def grantable_scopes(%Actor{tenant_id: tenant_id, role: role}) when is_binary(tenant_id) and is_binary(role),
    do: Permissions.allowed_for_role(tenant_id, role)

  def grantable_scopes(_actor), do: []

  defp may_connect(%Actor{kind: :user, tenant_id: tenant_id}) when is_binary(tenant_id) do
    if enabled?(tenant_id),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Das Verbinden von KI-Apps ist für deinen Arbeitsbereich nicht eingeschaltet. Ein Admin schaltet es unter Einstellungen → API & Webhooks → KI-Apps (MCP) ein.",
           "Connecting AI apps is not switched on for your workspace. An admin switches it on under Settings → API & webhooks → AI apps (MCP)."
         )}
  end

  defp may_connect(_),
    do:
      {:error,
       UserError.new(
         "Bitte melde dich mit deinem Konto in einem Arbeitsbereich an.",
         "Please sign in with your account in a workspace."
       )}

  defp confirm_required?(session) do
    fresh = Config.get(:fresh_login_seconds)

    case session do
      %{"iat" => iat} when is_integer(iat) and fresh > 0 -> System.system_time(:millisecond) - iat > fresh * 1000
      _ -> true
    end
  end

  defp open_request(request_id) do
    with true <- is_binary(request_id) and Regex.match?(@uuid, request_id),
         %{rows: [[id, client_id, redirect_uri, state, challenge, resource, scope, expires_at]]} <-
           Repo.query!(
             """
             SELECT id::text, client_id::text, redirect_uri, state, code_challenge, resource, scope, expires_at
               FROM oauth_authorization_requests
              WHERE id = $1::text::uuid AND consumed_at IS NULL AND expires_at > #{@now}
             """,
             [request_id]
           ),
         %{} = client <- Clients.find(client_id) do
      {:ok,
       %{
         id: id,
         client_id: client_id,
         redirect_uri: redirect_uri,
         state: state,
         code_challenge: challenge,
         resource: resource,
         scope: scope,
         expires_at: DateTime.from_naive!(expires_at, "Etc/UTC")
       }, client}
    else
      _ -> {:error, request_expired()}
    end
  end

  defp request_expired,
    do:
      UserError.new(
        "Diese Anfrage ist abgelaufen oder wurde bereits verwendet. Bitte starte das Verbinden in der App erneut.",
        "This request has expired or was already used. Please start connecting in the app again."
      )

  @doc """
  Consent: creates the connection and the one-time code. `params`: `"scopes"` (API scopes), `"stepUpPassword"` /
  `"stepUpCode"` when the sign-in is older than the freshness window. Returns `{:ok, redirect_url}` or
  `{:error, %UserError{}}`.
  """
  def approve(request_id, %Actor{} = actor, session, params, ip) do
    with :ok <- may_connect(actor),
         {:ok, request, client} <- open_request(request_id),
         {:ok, scopes} <- chosen_scopes(actor, params),
         manage? = Enum.any?(scopes, &Permissions.manage?/1),
         :ok <- confirm(actor, session, params, ip, manage?),
         version when is_binary(version) <- Session.tenant_version(actor.tenant_id, actor.user_id) do
      code = Secrets.authorization_code()
      redirect_host = Clients.redirect_host(request.redirect_uri)

      result =
        Repo.transaction(fn ->
          # Once only: two parallel clicks create one connection.
          case Repo.query!(
                 """
                 UPDATE oauth_authorization_requests SET consumed_at = #{@now}
                  WHERE id = $1::text::uuid AND consumed_at IS NULL AND expires_at > #{@now} RETURNING id
                 """,
                 [request.id]
               ) do
            %{num_rows: 1} -> :ok
            _ -> Repo.rollback(:expired)
          end

          %{rows: [[grant_id]]} =
            Repo.query!(
              """
              INSERT INTO oauth_grants (tenant_id, user_id, client_id, client_name, redirect_host, resource, scope,
                                        api_scopes, user_version, absolute_expires_at, created_ip)
              VALUES ($1, $2, $3::text::uuid, $4, $5, $6, $7, $8, $9, #{@now} + make_interval(days => $10), $11)
              RETURNING id::text
              """,
              [
                actor.tenant_id,
                actor.user_id,
                client.id,
                client.client_name,
                redirect_host,
                request.resource,
                request.scope,
                scopes,
                version,
                if(manage?,
                  do: min(Config.get(:refresh_absolute_days), Permissions.max_manage_days()),
                  else: Config.get(:refresh_absolute_days)
                ),
                ip_text(ip)
              ]
            )

          Repo.query!(
            """
            INSERT INTO oauth_authorization_codes (code_hash, grant_id, client_id, redirect_uri, code_challenge, expires_at)
            VALUES ($1, $2::text::uuid, $3::text::uuid, $4, $5, #{@now} + make_interval(secs => $6))
            """,
            [
              Secrets.hash(code),
              grant_id,
              client.id,
              request.redirect_uri,
              request.code_challenge,
              Config.get(:code_ttl_seconds)
            ]
          )

          Clients.touch(client.id)
          grant_id
        end)

      case result do
        {:ok, grant_id} ->
          Audit.log(actor.tenant_id, "oauth_app.connected",
            entity_type: "oauth_grant",
            entity_id: grant_id,
            actor: actor,
            detail: %{clientName: client.client_name, redirectHost: redirect_host, scopes: scopes}
          )

          {:ok, redirect_url(request.redirect_uri, code: code, state: request.state)}

        {:error, :expired} ->
          {:error, request_expired()}
      end
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, request_expired()}
    end
  end

  # A `manage` permission always needs the confirmation, however fresh the sign-in is.
  defp confirm(actor, session, params, ip, manage?) do
    if manage? or confirm_required?(session) do
      input = %{password: params["stepUpPassword"], code: params["stepUpCode"]}

      case StepUp.verify_tenant(actor.tenant_id, actor.user_id, input, ip) do
        :ok ->
          :ok

        _ ->
          {:error,
           UserError.new(
             "Bitte bestätige das Verbinden mit deinem Passwort oder einem 2FA-Code.",
             "Please confirm the connection with your password or a 2FA code."
           )}
      end
    else
      :ok
    end
  end

  defp chosen_scopes(actor, params) do
    requested = params |> Map.get("scopes", []) |> List.wrap() |> Enum.map(&to_string/1)
    allowed = grantable_scopes(actor)
    # analytics:read is the endpoint scope of /api/mcp: without it no tool is callable.
    {:ok, Enum.filter(Config.api_scopes(), &(&1 == Config.required_api_scope() or (&1 in requested and &1 in allowed)))}
  end

  @doc "The user declines: `{:ok, redirect_url}` (back to the app with `access_denied`) or `{:error, %UserError{}}`."
  def deny(request_id, %Actor{kind: :user} = actor) do
    with {:ok, request, client} <- open_request(request_id) do
      Repo.query!(
        "UPDATE oauth_authorization_requests SET consumed_at = #{@now} WHERE id = $1::text::uuid AND consumed_at IS NULL",
        [request.id]
      )

      Audit.log(actor.tenant_id, "oauth_app.denied",
        entity_type: "oauth_request",
        entity_id: request.id,
        actor: actor,
        detail: %{clientName: client.client_name, redirectHost: Clients.redirect_host(request.redirect_uri)}
      )

      {:ok,
       redirect_url(request.redirect_uri,
         error: "access_denied",
         error_description: "the user denied the request",
         state: request.state
       )}
    end
  end

  def deny(_request_id, _actor), do: {:error, request_expired()}

  # ------------------------------------------------------------------------------------------- 3. token endpoint

  @doc "`POST /api/oauth/token` with `grant_type=authorization_code`. `{:ok, body}` or `{:error, %Error{}}`."
  def exchange_code(params, ip) do
    with {:ok, code} when is_binary(code) <- param(params, "code", 512),
         {:ok, verifier} when is_binary(verifier) <- param(params, "code_verifier", 256),
         {:ok, client_id} <- param(params, "client_id", 512),
         {:ok, redirect_uri} <- param(params, "redirect_uri"),
         :ok <- check_resource(params) do
      code_hash = Secrets.hash(code)

      # Without client_id (a client that leaves it out): the client the code was issued for. PKCE binds the code to
      # whoever started the sign-in anyway.
      client = if client_id, do: Clients.resolve(client_id), else: code_client(code_hash)
      owner = code_owner(code_hash)
      allowed = owner && user_allowed(owner)

      if is_nil(client) do
        {:error, Error.new("invalid_client", "unknown client", 401)}
      else
        {:ok, outcome} =
          Repo.transaction(fn ->
            consume_code(code_hash, client, redirect_uri, verifier, allowed, ip)
          end)

        finish(outcome, ip, owner, "authorization code is invalid, expired or already used")
      end
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, Error.new("invalid_request", "code and code_verifier are required")}
    end
  end

  defp consume_code(code_hash, client, redirect_uri, verifier, allowed, ip) do
    # Atomic: of two parallel redemptions exactly one wins.
    case Repo.query!(
           """
           UPDATE oauth_authorization_codes SET consumed_at = #{@now}
            WHERE code_hash = $1 AND consumed_at IS NULL
           RETURNING grant_id::text, client_id::text, redirect_uri, code_challenge, (expires_at > #{@now})
           """,
           [code_hash]
         ) do
      %{rows: [[grant_id, code_client, code_redirect, challenge, valid]]} ->
        # The code is burnt from here on, even when one of the checks below fails.
        if not valid or code_client != client.id or (is_binary(redirect_uri) and redirect_uri != code_redirect) or
             not Secrets.pkce_ok?(verifier, challenge) do
          {:revoke, grant_id, "code_invalid"}
        else
          case lock_grant(grant_id) do
            nil -> {:reject, "revoked"}
            %{revoked_at: revoked} when not is_nil(revoked) -> {:reject, "revoked"}
            # Brand new and never used: end it if the user may no longer connect.
            grant when allowed != true -> {:revoke, grant.id, "user_not_allowed"}
            grant -> {:tokens, issue_tokens(grant, ip)}
          end
        end

      _ ->
        # Already used: intercepted or redeemed twice. End the connection it created (OAuth 2.1 §4.1.3).
        case Repo.query!("SELECT grant_id::text FROM oauth_authorization_codes WHERE code_hash = $1", [code_hash]) do
          %{rows: [[grant_id]]} -> {:revoke, grant_id, "code_replay"}
          _ -> {:reject, "unknown"}
        end
    end
  end

  defp code_client(code_hash) do
    case Repo.query!("SELECT client_id::text FROM oauth_authorization_codes WHERE code_hash = $1", [code_hash]) do
      %{rows: [[id]]} -> Clients.find(id)
      _ -> nil
    end
  end

  defp code_owner(code_hash) do
    case Repo.query!(
           """
           SELECT g.tenant_id, g.user_id, g.user_version FROM oauth_authorization_codes c
             JOIN oauth_grants g ON g.id = c.grant_id WHERE c.code_hash = $1
           """,
           [code_hash]
         ) do
      %{rows: [[tenant_id, user_id, version]]} -> %{tenant_id: tenant_id, user_id: user_id, user_version: version}
      _ -> nil
    end
  end

  @doc "`POST /api/oauth/token` with `grant_type=refresh_token`. `{:ok, body}` or `{:error, %Error{}}`."
  def refresh(params, ip) do
    with {:ok, token} when is_binary(token) <- param(params, "refresh_token", 512),
         {:ok, client_id} <- param(params, "client_id", 512),
         :ok <- check_resource(params) do
      hash = Secrets.hash(token)
      owner = refresh_owner(hash)
      allowed = owner && user_allowed(owner)
      {:ok, outcome} = Repo.transaction(fn -> rotate(token, hash, client_id, allowed, ip) end)
      finish(outcome, ip, owner, "refresh token is invalid, expired or revoked")
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, Error.new("invalid_request", "refresh_token is required")}
    end
  end

  defp refresh_owner(hash) do
    case Repo.query!(
           """
           SELECT g.tenant_id, g.user_id, g.user_version FROM oauth_refresh_tokens r
             JOIN oauth_grants g ON g.id = r.grant_id WHERE r.token_hash = $1
           """,
           [hash]
         ) do
      %{rows: [[tenant_id, user_id, version]]} -> %{tenant_id: tenant_id, user_id: user_id, user_version: version}
      _ -> nil
    end
  end

  defp rotate(token, hash, client_id, allowed, ip) do
    grace = Config.get(:refresh_grace_seconds)

    # Lock the connection first: parallel refreshes run one after the other; read the token only after the lock.
    with %{rows: [[grant_id]]} <-
           Repo.query!(
             """
             SELECT g.id::text FROM oauth_refresh_tokens r JOIN oauth_grants g ON g.id = r.grant_id
              WHERE r.token_hash = $1 FOR UPDATE OF g
             """,
             [hash]
           ),
         %{rows: [[rt_id, superseded, successor, within_grace]]} <-
           Repo.query!(
             """
             SELECT id::text, superseded_at IS NOT NULL, successor,
                    (superseded_at IS NOT NULL AND superseded_at > #{@now} - make_interval(secs => $2))
               FROM oauth_refresh_tokens WHERE token_hash = $1
             """,
             [hash, grace]
           ),
         %{} = grant <- lock_grant(grant_id) do
      cond do
        grant.revoked_at -> {:reject, "revoked"}
        client_id && client_id != grant.client_ref -> {:reject, "client_mismatch"}
        grant.expired -> {:revoke, grant.id, "expired"}
        # A long superseded token shows up again: theft or a copy. The whole connection ends.
        superseded and not within_grace -> {:revoke, grant.id, "refresh_reuse"}
        # Disabled user or tenant: refuse, but keep the connection (works again after re-enabling).
        allowed == :disabled -> {:reject, "user_not_allowed"}
        allowed != true -> {:revoke, grant.id, to_string(allowed)}
        superseded -> {:tokens, replay(grant, token, successor) || issue_tokens(grant, ip)}
        true -> {:tokens, rotate_fresh(grant, token, rt_id, grace, ip)}
      end
    else
      _ -> {:reject, "unknown"}
    end
  end

  # A retry within the grace period (lost response, parallel request) gets the same successor pair again, so there
  # is never a second token line. Whoever presents the then superseded successor second ends the connection.
  defp replay(grant, old_token, sealed) do
    with {access, refresh} <- Secrets.open_successor(old_token, sealed),
         %{rows: [[seconds]]} when is_integer(seconds) and seconds > 0 <-
           Repo.query!(
             """
             SELECT EXTRACT(EPOCH FROM (a.expires_at - #{@now}))::int FROM oauth_access_tokens a
               JOIN oauth_refresh_tokens r ON r.grant_id = a.grant_id AND r.token_hash = $2
              WHERE a.token_hash = $1 AND a.grant_id = $3::text::uuid
             """,
             [Secrets.hash(access), Secrets.hash(refresh), grant.id]
           ) do
      token_body(access, refresh, seconds, grant.scope)
    else
      _ -> nil
    end
  end

  defp rotate_fresh(grant, old_token, rt_id, grace, ip) do
    # Successors of older links are gone after their grace period: at most the newest successor stays stored.
    Repo.query!(
      """
      UPDATE oauth_refresh_tokens SET successor = NULL
       WHERE grant_id = $1::text::uuid AND successor IS NOT NULL
         AND superseded_at < #{@now} - make_interval(secs => $2)
      """,
      [grant.id, grace]
    )

    body = issue_tokens(grant, ip)

    Repo.query!(
      "UPDATE oauth_refresh_tokens SET superseded_at = #{@now}, successor = $2 WHERE id = $1::text::uuid",
      [rt_id, Secrets.seal_successor(old_token, {body.access_token, body.refresh_token})]
    )

    body
  end

  defp finish({:tokens, body}, _ip, _owner, _message), do: {:ok, body}

  defp finish({:revoke, grant_id, reason}, _ip, owner, message) do
    revoke_automatically(grant_id, reason, owner)
    {:error, Error.new("invalid_grant", message)}
  end

  defp finish({:reject, _reason}, _ip, _owner, message), do: {:error, Error.new("invalid_grant", message)}

  defp lock_grant(grant_id) do
    case Repo.query!(
           """
           SELECT g.id::text, g.tenant_id, g.user_id, c.client_id, g.scope, g.revoked_at,
                  (g.absolute_expires_at <= #{@now}
                   OR (g.refresh_expires_at IS NOT NULL AND g.refresh_expires_at <= #{@now}))
             FROM oauth_grants g JOIN oauth_clients c ON c.id = g.client_id
            WHERE g.id = $1::text::uuid FOR UPDATE OF g
           """,
           [grant_id]
         ) do
      %{rows: [[id, tenant_id, user_id, client_ref, scope, revoked_at, expired]]} ->
        %{
          id: id,
          tenant_id: tenant_id,
          user_id: user_id,
          client_ref: client_ref,
          scope: scope,
          revoked_at: revoked_at,
          expired: expired
        }

      _ ->
        nil
    end
  end

  defp issue_tokens(grant, ip) do
    access = Secrets.access_token()
    refresh = Secrets.refresh_token()
    ttl = Config.get(:access_ttl_seconds)

    Repo.query!(
      """
      INSERT INTO oauth_access_tokens (token_hash, grant_id, expires_at)
      VALUES ($1, $2::text::uuid, #{@now} + make_interval(secs => $3))
      """,
      [Secrets.hash(access), grant.id, ttl]
    )

    Repo.query!("INSERT INTO oauth_refresh_tokens (token_hash, grant_id) VALUES ($1, $2::text::uuid)", [
      Secrets.hash(refresh),
      grant.id
    ])

    # Sliding expiry: unused, the connection ends after the idle period, at the latest at the absolute limit.
    Repo.query!(
      """
      UPDATE oauth_grants
         SET refresh_expires_at = LEAST(#{@now} + make_interval(days => $2), absolute_expires_at),
             last_used_at = #{@now}, last_used_ip = $3, updated_at = #{@now}
       WHERE id = $1::text::uuid
      """,
      [grant.id, Config.get(:refresh_idle_days), ip_text(ip)]
    )

    token_body(access, refresh, ttl, grant.scope)
  end

  defp token_body(access, refresh, expires_in, scope),
    do: %{access_token: access, token_type: "Bearer", expires_in: expires_in, refresh_token: refresh, scope: scope}

  # true, :disabled (user or tenant disabled: refuse but keep) or a revocation reason (keep nothing).
  defp user_allowed(%{tenant_id: tenant_id, user_id: user_id, user_version: version}) do
    cond do
      is_nil(MetriOwl.Tenants.enabled(tenant_id)) -> :disabled
      not enabled?(tenant_id) -> "disabled_for_tenant"
      true -> version_check(Session.tenant_version(tenant_id, user_id), version)
    end
  end

  defp version_check(nil, _), do: :disabled
  defp version_check(current, stored) when current == stored, do: true
  defp version_check(_current, _stored), do: "credentials_changed"

  @doc "RFC 7009: revocation by the client. Whichever token it is, the whole connection ends. Unknown tokens are fine."
  def revoke_token(params) do
    case param(params, "token", 512) do
      {:ok, token} when is_binary(token) ->
        hash = Secrets.hash(token)

        case Repo.query!(
               """
               SELECT grant_id::text FROM oauth_refresh_tokens WHERE token_hash = $1
               UNION SELECT grant_id::text FROM oauth_access_tokens WHERE token_hash = $1
               """,
               [hash]
             ) do
          %{rows: [[grant_id] | _]} -> revoke({:grant, grant_id}, "client_request")
          _ -> []
        end

        :ok

      _ ->
        {:error, Error.new("invalid_request", "token is required")}
    end
  end

  # ------------------------------------------------------------------------------------------- 4. MCP endpoint

  defp to_datetime(%DateTime{} = value), do: value
  defp to_datetime(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")
  defp to_datetime(_), do: nil

  @doc """
  Checks an access token presented at `POST /api/mcp`: `{:ok, %Actor{kind: :api_token}}` or `:error`. The actor has
  the effective permissions (`Permissions.effective/1`): what the user granted, limited by the
  tenant's matrix for the user's role today.
  """
  def verify_access_token(token, ip) when is_binary(token) do
    with true <- Secrets.access_token?(token),
         %{rows: [[grant_id, tenant_id, user_id, version, resource, api_scopes, revoked_at, valid, touch, absolute]]} <-
           Repo.query!(
             """
             SELECT g.id::text, g.tenant_id, g.user_id, g.user_version, g.resource, g.api_scopes, g.revoked_at,
                    (t.expires_at > #{@now}),
                    (g.last_used_at IS NULL OR g.last_used_at < #{@now} - make_interval(secs => $2)),
                    g.absolute_expires_at
               FROM oauth_access_tokens t JOIN oauth_grants g ON g.id = t.grant_id
              WHERE t.token_hash = $1
             """,
             [Secrets.hash(token), @touch_seconds]
           ),
         true <- valid and is_nil(revoked_at) and same_resource?(resource),
         owner = %{tenant_id: tenant_id, user_id: user_id, user_version: version},
         true <- check_owner(grant_id, owner),
         {:ok, tenant} <- MetriOwl.Tenants.get(tenant_id),
         {:ok, %MetriOwl.Accounts.User{enabled: true} = user} <-
           Ash.get(
             MetriOwl.Accounts.User,
             user_id,
             MetriOwl.Tenancy.system_opts(tenant_id, not_found_error?: false)
           ) do
      if touch, do: touch_grant(grant_id, ip)

      actor =
        Access.actor_for_user(tenant, user,
          kind: :api_token,
          scopes: api_scopes,
          token_id: grant_id,
          label: "oauth:#{grant_id}"
        )

      granted = List.wrap(api_scopes)
      # A grant with `manage` was confirmed by step-up on the consent page and ends within 90 days.
      confirmed? = Enum.any?(granted, &Permissions.manage?/1)

      {scopes, denied} =
        Permissions.effective(
          tenant_id: tenant_id,
          role: actor.role,
          granted: granted,
          financial?: "sales:financial" in granted and ApiTokens.financial_access?(tenant_id, user, actor.role),
          confirmed?: confirmed?,
          expires_at: to_datetime(absolute)
        )

      {:ok, %{actor | scopes: scopes, denied: denied, credential_confirmed?: confirmed? and not is_nil(absolute)}}
    else
      _ -> :error
    end
  rescue
    error ->
      Logger.error("[oauth] access token check failed: #{Exception.message(error) |> String.slice(0, 300)}")
      :error
  end

  def verify_access_token(_, _), do: :error

  defp check_owner(grant_id, owner) do
    case user_allowed(owner) do
      true ->
        true

      :disabled ->
        false

      reason ->
        revoke_automatically(grant_id, reason, owner)
        false
    end
  end

  defp touch_grant(grant_id, ip) do
    Repo.query!(
      "UPDATE oauth_grants SET last_used_at = #{@now}, last_used_ip = $2 WHERE id = $1::text::uuid AND revoked_at IS NULL",
      [grant_id, ip_text(ip)]
    )
  rescue
    _ -> :ok
  end

  # ------------------------------------------------------------------------------------------- 5. management

  @doc """
  Active connections for the settings pages: `:own` (the user's) or `:tenant` (all of the tenant, admins only).
  Read through the `MetriOwl.Auth.OAuth.Grant` policies with the user as actor.
  """
  def list_grants(%Actor{kind: :user} = actor, which) when which in [:own, :tenant] do
    require Ash.Query
    now = DateTime.utc_now()

    query =
      MetriOwl.Auth.OAuth.Grant
      |> Ash.Query.filter(
        tenant_id == ^actor.tenant_id and is_nil(revoked_at) and absolute_expires_at > ^now and
          not is_nil(refresh_expires_at) and refresh_expires_at > ^now
      )
      |> Ash.Query.sort(created_at: :desc)

    query = if which == :own, do: Ash.Query.filter(query, user_id == ^actor.user_id), else: query

    case Ash.read(query, actor: actor) do
      {:ok, grants} -> grants
      _ -> []
    end
  end

  # API credentials of tenant admins (`security:manage`, checked by the operation) see the connections of their
  # tenant; the Grant policies only know web users, so the read runs as the system with the tenant filter.
  def list_grants(%Actor{kind: :api_token, role: "admin", tenant_id: tenant_id} = actor, which)
      when which in [:own, :tenant] and is_binary(tenant_id) do
    require Ash.Query
    now = DateTime.utc_now()

    query =
      MetriOwl.Auth.OAuth.Grant
      |> Ash.Query.filter(
        tenant_id == ^tenant_id and is_nil(revoked_at) and absolute_expires_at > ^now and
          not is_nil(refresh_expires_at) and refresh_expires_at > ^now
      )
      |> Ash.Query.sort(created_at: :desc)

    query = if which == :own, do: Ash.Query.filter(query, user_id == ^actor.user_id), else: query

    case Ash.read(query, actor: Actor.system()) do
      {:ok, grants} -> grants
      _ -> []
    end
  end

  def list_grants(_actor, _which), do: []

  @doc "\"Disconnect\" in the settings: the user's own connection, or any connection of the tenant for an admin."
  def disconnect(%Actor{kind: kind} = actor, grant_id) when kind in [:user, :api_token] and is_binary(grant_id) do
    visible =
      Enum.find(list_grants(actor, :own), &(&1.id == grant_id)) ||
        (actor.role == "admin" && Enum.find(list_grants(actor, :tenant), &(&1.id == grant_id)))

    case visible do
      %{} = grant ->
        revoke({:grant, grant.id}, "user_request")

        Audit.log(actor.tenant_id, "oauth_app.disconnected",
          entity_type: "oauth_grant",
          entity_id: grant.id,
          actor: actor,
          detail: %{clientName: grant.client_name, redirectHost: grant.redirect_host, owner: grant.user_id}
        )

        :ok

      _ ->
        {:error, UserError.new("Verbindung nicht gefunden.", "Connection not found.")}
    end
  end

  def disconnect(_actor, _grant_id), do: {:error, UserError.new("Verbindung nicht gefunden.", "Connection not found.")}

  @doc """
  The connected app ends its own connection (`DELETE /api/v1/tokens/self` with an OAuth access token): the grant of
  the calling actor (`label: "oauth:<grant id>"`) is revoked like a disconnect in the settings.
  """
  def disconnect_self(%Actor{kind: :api_token, label: "oauth:" <> grant_id, tenant_id: tenant_id} = actor)
      when is_binary(tenant_id) do
    case revoke({:grant, grant_id}, "self_revoked") do
      [_] ->
        Audit.log(tenant_id, "oauth_app.disconnected",
          entity_type: "oauth_grant",
          entity_id: grant_id,
          actor: actor,
          detail: %{owner: actor.user_id, selfRevoked: true}
        )

        :ok

      _ ->
        {:error, UserError.new("Verbindung nicht gefunden.", "Connection not found.")}
    end
  end

  def disconnect_self(_actor), do: {:error, UserError.new("Verbindung nicht gefunden.", "Connection not found.")}

  # Revocation the server triggers itself (code replay, refresh reuse, changed credentials …), audited so it stays
  # traceable why an app was disconnected.
  defp revoke_automatically(grant_id, reason, owner) do
    case revoke({:grant, grant_id}, reason) do
      [_] when is_map(owner) ->
        event = if reason == "refresh_reuse", do: "oauth_app.refresh_reuse", else: "oauth_app.revoked"

        Audit.log(owner.tenant_id, event,
          entity_type: "oauth_grant",
          entity_id: grant_id,
          actor: "system",
          user_id: owner.user_id,
          detail: %{reason: reason}
        )

      _ ->
        :ok
    end
  rescue
    error -> Logger.error("[oauth] automatic revocation failed: #{Exception.message(error) |> String.slice(0, 300)}")
  end

  # Tokens and codes go at once: a revoked access token must not live until it expires. Target: one connection
  # ({:grant, id}) or every connection of a tenant ({:tenant, id}); the SQL stays literal (no interpolated clauses).
  defp revoke({kind, value}, reason) when kind in [:grant, :tenant] and is_binary(value) do
    reason = String.slice(reason, 0, 64)

    {:ok, ids} =
      Repo.transaction(fn ->
        %{rows: rows} =
          case kind do
            :grant ->
              Repo.query!(
                """
                UPDATE oauth_grants SET revoked_at = #{@now}, revoked_reason = $1, updated_at = #{@now}
                 WHERE revoked_at IS NULL AND id = $2::text::uuid RETURNING id::text
                """,
                [reason, value]
              )

            :tenant ->
              Repo.query!(
                """
                UPDATE oauth_grants SET revoked_at = #{@now}, revoked_reason = $1, updated_at = #{@now}
                 WHERE revoked_at IS NULL AND tenant_id = $2 RETURNING id::text
                """,
                [reason, value]
              )
          end

        ids = Enum.map(rows, &hd/1)

        if ids != [] do
          Repo.query!("DELETE FROM oauth_access_tokens WHERE grant_id::text = ANY($1)", [ids])
          Repo.query!("DELETE FROM oauth_refresh_tokens WHERE grant_id::text = ANY($1)", [ids])
          Repo.query!("DELETE FROM oauth_authorization_codes WHERE grant_id::text = ANY($1)", [ids])
        end

        ids
      end)

    ids
  end

  @doc """
  Clean-up (also run now and then from the public endpoints): expired requests, codes and tokens, old revoked or
  expired connections and clients that never connected.
  """
  def purge do
    %{
      requests: Repo.query!("DELETE FROM oauth_authorization_requests WHERE expires_at < #{@now}").num_rows,
      codes:
        Repo.query!("DELETE FROM oauth_authorization_codes WHERE expires_at < #{@now} - interval '1 day'").num_rows,
      access_tokens: Repo.query!("DELETE FROM oauth_access_tokens WHERE expires_at < #{@now}").num_rows,
      # Superseded refresh tokens stay as long as their connection (reuse detection); only the sealed successor goes.
      successors:
        Repo.query!("""
        UPDATE oauth_refresh_tokens SET successor = NULL
         WHERE successor IS NOT NULL AND superseded_at < #{@now} - interval '1 hour'
        """).num_rows,
      grants:
        Repo.query!("""
        DELETE FROM oauth_grants
         WHERE (revoked_at IS NOT NULL AND revoked_at < #{@now} - interval '30 days')
            OR absolute_expires_at < #{@now} - interval '30 days'
            OR (refresh_expires_at IS NOT NULL AND refresh_expires_at < #{@now} - interval '30 days')
            OR (refresh_expires_at IS NULL AND created_at < #{@now} - interval '1 day')
        """).num_rows,
      clients: Clients.purge()
    }
  end

  defp maybe_purge do
    if :rand.uniform() < 0.02 do
      purge()
    end
  rescue
    error -> Logger.error("[oauth] clean-up failed: #{Exception.message(error) |> String.slice(0, 300)}")
  end

  # ------------------------------------------------------------------------------------------- helpers

  @doc """
  A parameter as string: `{:ok, value | nil}` or `:error` for lists, maps (repeated parameters, `a[b]=c`) and
  values longer than `max`, so `client_id=a&client_id=b` cannot confuse a check.
  """
  def param(source, name, max \\ @max_param) do
    case Map.get(source || %{}, name) do
      nil -> {:ok, nil}
      "" -> {:ok, nil}
      value when is_binary(value) and byte_size(value) <= max -> {:ok, value}
      _ -> :error
    end
  end

  # Canonical form of a resource (RFC 8707): scheme and host lower case, default port and trailing slash removed;
  # clients pass the user's input through as it is (`https://HOST:443/api/mcp/`).
  defp same_resource?(value), do: normalize_resource(value) == normalize_resource(Config.resource())

  defp normalize_resource(value) when is_binary(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host, port: port, path: path, query: nil, fragment: nil, userinfo: nil}
      when is_binary(scheme) and is_binary(host) ->
        default = (scheme == "https" and port == 443) or (scheme == "http" and port == 80)
        port = if default or is_nil(port), do: "", else: ":#{port}"
        "#{String.downcase(scheme)}://#{String.downcase(host)}#{port}#{String.trim_trailing(path || "", "/")}"

      _ ->
        value
    end
  end

  defp normalize_resource(_), do: nil

  # RFC 9207: the issuer is part of every authorization response, errors included (mix-up protection; ChatGPT uses
  # its fixed callback only when iss always comes along).
  defp redirect_url(redirect_uri, params) do
    uri = URI.parse(redirect_uri)
    existing = if uri.query, do: URI.decode_query(uri.query), else: %{}

    added =
      params
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("iss", Config.issuer())

    URI.to_string(%{uri | query: URI.encode_query(Map.merge(existing, added))})
  end

  defp ip_text(ip) when is_binary(ip), do: String.slice(ip, 0, 128)
  defp ip_text(_), do: nil

  defp loggable(uri) do
    case URI.parse(uri) do
      %URI{scheme: s, host: h, path: p} when is_binary(h) -> String.slice("#{s}://#{h}#{p}", 0, 300)
      _ -> "invalid address"
    end
  end
end
