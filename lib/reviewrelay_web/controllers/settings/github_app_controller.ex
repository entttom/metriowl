defmodule ReviewRelayWeb.GithubAppController do
  @moduledoc """
  GitHub App manifest flow (port of `src/app/api/github-app/register/route.ts` and
  `src/app/api/github-app/manifest/callback/route.ts`).

  * `register` renders an auto-submitting form that posts the manifest to GitHub. It sends its own CSP
    (`script-src 'nonce-…'; form-action https://github.com`), because the page CSP only allows same-origin form
    targets. Refused when a GitHub App is already configured.
  * `callback` verifies the signed state (tenant + user, 60 min), converts the code, stores the credentials and
    redirects (303) to the app's installation page.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Settings.GithubApp
  alias ReviewRelayWeb.Feedback

  def register(conn, _params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user, role: "admin"} = actor ->
        # Security review finding 4: creating the GitHub App (credentials) needs an open step-up window; the
        # /github page opens it with the password or 2FA code.
        with {:configured, nil} <- {:configured, GithubApp.get_config(actor.tenant_id)},
             :ok <- ReviewRelay.Auth.StepUp.verify(actor, %{}, ReviewRelay.Auth.ClientIP.from_conn(conn)) do
          render_register(conn, actor)
        else
          {:configured, _} ->
            conn
            |> Feedback.put_error_text({"GitHub App ist bereits eingerichtet.", "The GitHub App is already set up."})
            |> see_other("/github")

          {:error, error} ->
            conn |> Feedback.put_error_text({error.de, error.en}) |> see_other("/github")
        end

      _ ->
        send_resp(conn, 403, "Forbidden")
    end
  end

  defp render_register(conn, actor) do
    origin = ReviewRelay.Env.app_env("BASE_URL", ReviewRelayWeb.RequestInfo.origin(conn)) |> String.trim_trailing("/")
    state = GithubApp.create_state(actor.tenant_id, actor.user_id)
    manifest = GithubApp.manifest(actor.tenant_id, origin)
    nonce = Base.encode64(:crypto.strong_rand_bytes(16))

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'nonce-#{nonce}'; form-action https://github.com; base-uri 'none'; frame-ancestors 'none'"
    )
    |> put_format("html")
    |> put_root_layout(false)
    |> put_layout(false)
    |> put_view(html: ReviewRelayWeb.GithubAppHTML)
    |> render(:register,
      action: "https://github.com/settings/apps/new?state=" <> URI.encode_www_form(state),
      manifest: Jason.encode!(manifest),
      nonce: nonce
    )
  end

  def callback(conn, params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user, role: "admin"} = actor ->
        code = to_string(params["code"] || "")
        state = to_string(params["state"] || "")

        if code == "" or not GithubApp.consume_state(state, actor.tenant_id, actor.user_id) do
          conn
          |> Feedback.put_error_text(
            {"Ungültige oder abgelaufene GitHub-App-Registrierung.", "Invalid or expired GitHub App registration."}
          )
          |> see_other("/github")
        else
          convert(conn, actor, code)
        end

      _ ->
        send_resp(conn, 403, "Forbidden")
    end
  end

  defp convert(conn, actor, code) do
    case GithubApp.convert_manifest(actor.tenant_id, code) do
      {:ok, config} ->
        ReviewRelay.Audit.log(actor.tenant_id, "github_app.connected",
          entity_type: "github_app",
          entity_id: "tenant",
          actor: actor,
          detail: %{slug: config.slug}
        )

        conn |> put_status(303) |> redirect(external: GithubApp.install_url(config))

      {:error, error} ->
        conn |> Feedback.put_error(error, :generic) |> see_other("/github")
    end
  end

  defp see_other(conn, path), do: conn |> put_status(303) |> redirect(to: path)
end
