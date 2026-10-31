defmodule ReviewRelayWeb.OidcController do
  @moduledoc """
  SSO hand-off (`src/app/api/auth/oidc/{start,callback}/route.ts`).

  * `start` routes the email to exactly one tenant (login directory, else the auto-provisioning domain index) and
    answers with a small HTML page that meta-refreshes to the identity provider: CSP `form-action 'self'` also
    applies to the redirect chain of a form submission, which would block a direct 303. Every other outcome
    (unknown email, no SSO, ambiguous, disabled workspace, misconfigured provider) is the same redirect, so the
    form does not reveal whether or where an email has SSO. Each start is counted in the `oidc-start` IP bucket.
  * `callback` keeps the path `/api/auth/oidc/callback?tenant=<slug>`; the state must match the state cookie of
    this browser (constant time). Provider `error`/`error_description` are never shown, only logged sanitized.
  """
  use ReviewRelayWeb, :controller

  require Logger
  alias ReviewRelay.Auth.{ClientIP, IpThrottle, OIDC}
  alias ReviewRelay.{Crypto, UserError}
  alias ReviewRelayWeb.{AuthCookies, AuthFeedback, ThrottleResponses, UserAuth}

  @email ~r/^\S+@\S+\.\S+$/

  def start(conn, params) do
    ip_state = IpThrottle.consume("oidc-start", ClientIP.from_conn(conn))
    email = params["email"] |> to_string() |> String.trim() |> String.downcase()

    cond do
      ip_state.blocked ->
        ThrottleResponses.ip_blocked_redirect(conn, "/login", ip_state.retry_after_seconds)

      email == "" or String.length(email) > 254 or not Regex.match?(@email, email) ->
        AuthFeedback.error(
          conn,
          "/login",
          UserError.new(
            "Bitte eine gültige E-Mail-Adresse für SSO eingeben.",
            "Please enter a valid email address for SSO."
          )
        )

      true ->
        hand_off(conn, email)
    end
  end

  defp hand_off(conn, email) do
    with [tenant_id] <- tenant_ids(email),
         %{} = tenant <- ReviewRelay.Tenants.enabled(tenant_id),
         {:ok, location} <- OIDC.begin(tenant, base_url(conn)) do
      state =
        location |> URI.parse() |> Map.get(:query, "") |> to_string() |> URI.decode_query() |> Map.get("state", "")

      target = Phoenix.HTML.html_escape(location) |> Phoenix.HTML.safe_to_string()

      body =
        ~s(<!doctype html><html><head><meta charset="utf-8"><meta name="referrer" content="no-referrer">) <>
          ~s(<meta http-equiv="refresh" content="0;url=#{target}"><title>SSO</title></head>) <>
          ~s(<body><p><a href="#{target}">SSO</a></p></body></html>)

      conn
      |> AuthCookies.put_oidc_state(state)
      |> AuthFeedback.no_store()
      |> put_resp_content_type("text/html")
      |> send_resp(200, body)
    else
      ids when is_list(ids) and length(ids) > 1 ->
        Logger.warning("[web] OIDC start: #{length(ids)} tenants match the email domain; SSO routing is ambiguous")
        sso_unavailable(conn)

      {:error, error} ->
        Logger.error("[web] OIDC login start failed: #{inspect(error)}")
        sso_unavailable(conn)

      _ ->
        sso_unavailable(conn)
    end
  rescue
    error ->
      Logger.error("[web] OIDC login start failed: #{Exception.message(error)}")
      sso_unavailable(conn)
  end

  defp tenant_ids(email) do
    known =
      email
      |> ReviewRelay.LoginDirectory.candidates()
      |> Enum.map(& &1.tenant_id)
      |> Enum.uniq()
      |> Enum.filter(&OIDC.enabled_for_tenant?/1)

    if known == [] do
      domain = email |> String.split("@") |> Enum.at(1, "")
      domain |> OIDC.auto_provision_tenants_for_domain() |> Enum.uniq()
    else
      known
    end
  end

  defp sso_unavailable(conn) do
    AuthFeedback.error(
      conn,
      "/login",
      UserError.new(
        "SSO-Anmeldung ist für dieses Konto nicht verfügbar.",
        "SSO sign-in is not available for this account."
      )
    )
  end

  def callback(conn, params) do
    slug = params["tenant"] |> to_string() |> String.trim() |> String.downcase()

    tenant =
      case ReviewRelay.Tenants.get_by_slug(slug) do
        {:ok, %{enabled: true} = tenant} -> tenant
        _ -> nil
      end

    state = to_string(params["state"] || "")
    code = to_string(params["code"] || "")
    invalid = UserError.new("Ungültige SSO-Antwort.", "Invalid SSO response.")

    cond do
      is_nil(tenant) ->
        AuthFeedback.error(
          conn,
          "/login",
          UserError.new(
            "Ungültiger oder deaktivierter Arbeitsbereich für SSO.",
            "Invalid or disabled workspace for SSO."
          )
        )

      params["error"] not in [nil, ""] ->
        Logger.warning(
          "[web] OIDC provider returned an error for tenant #{tenant.slug}: #{log_safe(params["error"])} — #{log_safe(params["error_description"])}"
        )

        AuthFeedback.error(
          conn,
          "/login",
          UserError.new(
            "SSO-Anmeldung wurde abgebrochen oder vom Identitätsanbieter abgelehnt.",
            "SSO sign-in was cancelled or rejected by the identity provider."
          ),
          UserError.new(
            "Bitte erneut versuchen. Falls das Problem bleibt, die Administration deines Arbeitsbereichs kontaktieren.",
            "Please try again. If the problem persists, contact your workspace administrator."
          )
        )

      state == "" or code == "" ->
        AuthFeedback.error(
          conn,
          "/login",
          invalid,
          UserError.new("State oder Authorization Code fehlt.", "State or authorization code is missing.")
        )

      not state_matches?(AuthCookies.oidc_state(conn), state) ->
        AuthFeedback.error(
          conn,
          "/login",
          invalid,
          UserError.new(
            "Die SSO-Anmeldung wurde nicht in diesem Browser gestartet. Bitte erneut anmelden.",
            "The SSO sign-in was not started in this browser. Please sign in again."
          )
        )

      true ->
        complete(conn, tenant, state, code)
    end
  end

  defp complete(conn, tenant, state, code) do
    with {:ok, user} <- OIDC.complete(tenant, state, code),
         email when is_binary(email) and email != "" <- user.email || {:error, :login_email_required},
         {:ok, _} <- ReviewRelay.LoginDirectory.upsert(tenant.id, user.id, email, user.enabled) do
      conn
      |> UserAuth.log_in_tenant_user(tenant.id, user.id)
      |> AuthCookies.put_oidc_state(nil)
      |> delete_session("return_to")
      |> AuthFeedback.see_other("/")
    else
      {:error, :login_email_already_exists} ->
        AuthFeedback.error(
          conn,
          "/login",
          UserError.new(
            "Diese E-Mail-Adresse wird bereits von einem anderen Benutzer verwendet.",
            "This email address is already used by another user."
          ),
          UserError.new(
            "Eine E-Mail-Adresse kann serverweit nur einem einzigen Benutzer zugeordnet sein.",
            "An email address can only be assigned to a single user across the server."
          )
        )

      {:error, %UserError{} = error} ->
        Logger.warning("[web] OIDC callback failed: #{error.en}")
        AuthFeedback.error(conn, "/login", failed(), error)

      other ->
        Logger.error("[web] OIDC callback failed: #{inspect(other)}")

        AuthFeedback.error(
          conn,
          "/login",
          failed(),
          UserError.new(
            "Bitte erneut versuchen. Details stehen im Server-Log.",
            "Please try again. Details are in the server log."
          )
        )
    end
  rescue
    error ->
      Logger.error("[web] OIDC callback failed: #{Exception.message(error)}")
      AuthFeedback.error(conn, "/login", failed())
  end

  defp failed, do: UserError.new("SSO-Anmeldung ist fehlgeschlagen.", "SSO sign-in failed.")

  defp state_matches?(bound, supplied), do: bound != "" and Crypto.secure_compare(bound, supplied)

  defp log_safe(value), do: value |> to_string() |> String.replace(~r/[\x00-\x1f\x7f]+/, " ") |> String.slice(0, 300)

  @doc false
  def base_url(conn) do
    case configured_base_url() do
      nil -> ReviewRelayWeb.RequestInfo.origin(conn)
      url -> url
    end
  end

  @doc "REVIEWRELAY_BASE_URL without trailing slash when it is a plain http(s) URL without credentials."
  def configured_base_url do
    value = ReviewRelay.Env.app_env("BASE_URL", "") |> String.trim() |> String.trim_trailing("/")

    case URI.parse(value) do
      %URI{scheme: scheme, host: host, userinfo: nil} = uri when scheme in ["http", "https"] and is_binary(host) ->
        port = if uri.port && uri.port != URI.default_port(scheme), do: ":#{uri.port}", else: ""
        "#{scheme}://#{host}#{port}#{String.trim_trailing(uri.path || "", "/")}"

      _ ->
        nil
    end
  end
end
