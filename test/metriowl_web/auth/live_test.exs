defmodule MetriOwlWeb.Auth.LiveTest do
  # Auth pages: login, security, users, API & webhooks, SSO, activity, server security.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.Auth

  alias MetriOwl.Auth.{ApiTokens, Integrations, OIDC, StepUp}

  setup do
    server_admin = server_admin_fixture()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{tenant: tenant, admin: admin, server_admin: server_admin}
  end

  describe "sign-in pages" do
    test "login page renders the password, passkey and SSO forms", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/login")
      assert html =~ ~s(action="/api/auth/login")
      assert html =~ ~s(phx-hook="PasskeyLogin")
      assert html =~ ~s(data-endpoint="/api/auth/passkey")
      assert html =~ ~s(action="/api/auth/oidc/start")
      assert html =~ "Anmelden"
    end

    test "signed-in visitors are sent to their start page", %{tenant: tenant, admin: admin, server_admin: server_admin} do
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), tenant, admin), "/login")

      assert {:error, {:redirect, %{to: "/server/tenants"}}} =
               live(log_in_server_admin(build_conn(), server_admin), "/server/login")
    end

    test "the verify pages need a pending login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, "/login/verify")
      assert {:error, {:redirect, %{to: "/server/login"}}} = live(conn, "/server/login/verify")
    end

    test "server login renders the server passkey form", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/server/login")
      assert html =~ ~s(action="/api/auth/server/login")
      assert html =~ ~s(data-endpoint="/api/auth/server-passkey")
    end
  end

  describe "/security" do
    test "shows password, sessions, TOTP and passkeys; removing a passkey needs the password", %{tenant: tenant} do
      user = user_fixture(tenant)

      passkey =
        create!(tenant, MetriOwl.Accounts.WebauthnCredential, %{
          user_id: user.id,
          credential_id: "cred-1",
          public_key: "{}",
          device_name: "Yubikey-Test"
        })

      {:ok, view, html} = live(log_in_user(build_conn(), tenant, user), "/security")
      assert html =~ ~s(action="/api/security/password")
      assert html =~ ~s(action="/api/security/sessions")
      assert html =~ ~s(action="/api/security/totp")
      assert html =~ "Yubikey-Test"

      html =
        view
        |> element("#passkey-#{passkey.id} form")
        |> render_submit(%{"passkeyId" => passkey.id, "password" => "wrong"})

      assert html =~ "Zum Entfernen eines Passkeys ist dein Passwort"

      html =
        view
        |> element("#passkey-#{passkey.id} form")
        |> render_submit(%{"passkeyId" => passkey.id, "password" => TestTenants.password()})

      assert html =~ "Passkey wurde entfernt."
      refute html =~ "Yubikey-Test"
    end

    test "shows the pending TOTP enrollment once started", %{tenant: tenant} do
      user = user_fixture(tenant)
      {:ok, %{secret: secret}} = MetriOwl.Auth.TOTP.begin({:tenant, tenant.id, user.id})
      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, user), "/security")
      assert html =~ secret
      assert html =~ "Einrichtung läuft"
    end
  end

  describe "/users" do
    test "editors are sent away", %{tenant: tenant} do
      editor = user_fixture(tenant, %{role: "editor"})
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), tenant, editor), "/users")
    end

    test "creates users; an admin needs the inline step-up", %{tenant: tenant, admin: admin} do
      {:ok, view, _html} = live(log_in_user(build_conn(), tenant, admin), "/users")

      base = %{
        "displayName" => "Erika Muster",
        "email" => "erika@example.test",
        "password" => "initial-password-1",
        "role" => "admin"
      }

      html = view |> form("#new-user", base) |> render_submit()
      assert html =~ "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code."

      html = view |> form("#new-user", base) |> render_submit(%{"stepUpPassword" => TestTenants.password()})
      assert html =~ "Benutzer Erika Muster wurde angelegt."
      assert html =~ "erika@example.test"
    end

    test "updates a user and links Telegram", %{tenant: tenant, admin: admin} do
      user = user_fixture(tenant, %{role: "viewer", display_name: "Old Name"})
      conn = log_in_user(build_conn(), tenant, admin)
      {:ok, _list, html} = live(conn, "/users")

      # The list opens each user on their own page (slides in), the page leads back to the list (slides back).
      assert html =~ ~r/<a[^>]*href="\/users\/#{user.id}"[^>]*data-nav-transition="forward"/
      refute html =~ "user-form-#{user.id}"
      {:ok, view, html} = live(conn, "/users/#{user.id}")
      assert html =~ ~r/<a[^>]*href="\/users"[^>]*data-nav-transition="back"/
      assert html =~ "Benutzer &amp; Zugriffe"

      html =
        view
        |> form("#user-form-#{user.id}", %{"displayName" => "New Name", "email" => user.email, "role" => "viewer"})
        |> render_submit()

      # Saving stays on the user's page, now titled with the new name.
      assert html =~ "Benutzer New Name wurde aktualisiert."
      assert html =~ ~s(id="user-form-#{user.id}")
      assert page_title(view) =~ "New Name"

      html = view |> form("#telegram-form-#{user.id}", %{"telegramUserId" => "4711"}) |> render_submit()
      assert html =~ "Telegram wurde mit New Name verknüpft."
      assert has_element?(view, "#telegram-unlink-#{user.id}")
    end

    test "the last active admin stays protected on their own page", %{tenant: tenant, admin: admin} do
      {:ok, view, html} = live(log_in_user(build_conn(), tenant, admin), "/users/#{admin.id}")
      assert html =~ "Der letzte aktive Admin"

      html =
        view
        |> form("#user-form-#{admin.id}", %{"role" => "viewer"})
        |> render_submit(%{"stepUpPassword" => TestTenants.password()})

      refute html =~ "wurde aktualisiert."
      assert Ash.get!(MetriOwl.Accounts.User, admin.id, MetriOwl.Tenancy.system_opts(tenant.id)).role == "admin"
    end

    test "the password reset field only appears on request, never on the own page", %{tenant: tenant, admin: admin} do
      user = user_fixture(tenant, %{role: "viewer"})
      conn = log_in_user(build_conn(), tenant, admin)

      # Another user's page: no password input until the admin asks for it (password managers fill visible fields).
      {:ok, view, _html} = live(conn, "/users/#{user.id}")
      refute has_element?(view, ~s(#user-form-#{user.id} input[name="newPassword"]))
      view |> element("#user-password-reset-open") |> render_click()
      assert has_element?(view, ~s(#user-form-#{user.id} input[name="newPassword"]))
      refute has_element?(view, "#user-password-reset-open")

      # The own page has no reset at all, only the way to the security page.
      {:ok, view, _html} = live(conn, "/users/#{admin.id}")
      refute has_element?(view, ~s(input[name="newPassword"]))
      refute has_element?(view, "#user-password-reset-open")
      assert has_element?(view, ~s(#user-own-password a[href="/security"]))
    end

    test "a user page of another tenant or an unknown user is not found", %{tenant: tenant, admin: admin} do
      foreign = user_fixture(TestTenants.b())
      conn = log_in_user(build_conn(), tenant, admin)
      assert_raise MetriOwlWeb.AuthLive.NotFoundError, fn -> live(conn, "/users/#{foreign.id}") end
      assert_raise MetriOwlWeb.AuthLive.NotFoundError, fn -> live(conn, "/users/unknown") end
    end

    test "editors are sent away from user pages", %{tenant: tenant, admin: admin} do
      editor = user_fixture(tenant, %{role: "editor"})
      conn = log_in_user(build_conn(), tenant, editor)
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/users/#{admin.id}")
    end
  end

  describe "/settings/api" do
    test "the overview opens tokens, webhooks and channels on their own pages", %{tenant: tenant, admin: admin} do
      conn = log_in_user(build_conn(), tenant, admin)
      {:ok, _view, html} = live(conn, "/settings/api")
      refute html =~ "api_token_create"
      assert html =~ ~s(id="api-tokens-row")

      for path <- ~w(/settings/api/tokens /settings/api/webhooks /settings/api/channels) do
        assert html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="forward"/
        {:ok, _page, page_html} = live(conn, path)
        assert page_html =~ ~r/<a[^>]*href="\/settings\/api"[^>]*data-nav-transition="back"/
      end

      assert get(conn, "/settings/api/unknown").status == 404
    end

    test "editors are sent away from the API subpages", %{tenant: tenant} do
      editor = user_fixture(tenant, %{role: "editor"})
      conn = log_in_user(build_conn(), tenant, editor)

      for path <- ~w(/settings/api /settings/api/tokens /settings/api/webhooks /settings/api/channels) do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
      end
    end

    test "creating a token needs a step-up and shows the token once", %{tenant: tenant, admin: admin} do
      {:ok, view, _} = live(log_in_user(build_conn(), tenant, admin), "/settings/api/tokens")
      fields = %{"name" => "n8n", "userId" => admin.id, "scopes" => ["reviews:read"]}

      html = view |> form("form[phx-submit=api_token_create]", fields) |> render_submit()
      assert html =~ "Bitte bestätige diese Aktion"

      html =
        view
        |> form("form[phx-submit=api_token_create]", fields)
        |> render_submit(%{"stepUpPassword" => TestTenants.password()})

      assert html =~ "Neuer MetriOwl API-Token"
      assert [%{token: token}] = ApiTokens.list(actor(tenant, admin))
      # The new token is shown once on the tokens page, next to the list that now contains it.
      assert has_element?(view, "#revealed-secret")
      assert has_element?(view, "#api #token-#{token.id}")
      assert html =~ token.token_prefix
      assert html =~ ~r/mo_[A-Za-z0-9_-]{40,}/

      html = view |> element("#token-#{token.id} form") |> render_submit()
      assert html =~ "API-Token widerrufen."
    end

    test "webhooks are validated and their secret is shown once", %{tenant: tenant, admin: admin} do
      {:ok, view, _} = live(build_conn() |> log_in_user(tenant, admin) |> with_step_up(), "/settings/api/webhooks")

      html =
        view
        |> form("form[phx-submit=webhook_save]", %{
          "name" => "Hook",
          "url" => "http://hooks.example.test/x",
          "events" => ["review.created"]
        })
        |> render_submit()

      assert html =~ "muss HTTPS verwenden"

      html =
        view
        |> form("form[phx-submit=webhook_save]", %{
          "name" => "Hook",
          "url" => "https://hooks.example.test/x",
          "events" => ["review.created"]
        })
        |> render_submit()

      assert html =~ "Neues Webhook-Secret"
      [hook] = Integrations.list_webhooks(actor(tenant, admin))
      assert "v2t." <> _ = hook.url_encrypted

      # A failed delete is reported as a failure, not as "Webhook gelöscht." (it used to be swallowed).
      editor = user_fixture(tenant, %{role: "editor"})
      assert {:error, _} = Integrations.delete_webhook(actor(tenant, editor), hook.id)
      assert [_] = Integrations.list_webhooks(actor(tenant, admin))

      html = render_click(view, "webhook_delete", %{"webhookId" => hook.id})
      assert html =~ "Webhook gelöscht."
      assert [] = Integrations.list_webhooks(actor(tenant, admin))
    end

    test "collaboration channels are validated and saved", %{tenant: tenant, admin: admin} do
      {:ok, view, _} = live(build_conn() |> log_in_user(tenant, admin) |> with_step_up(), "/settings/api/channels")

      html =
        view
        |> form("form[phx-submit=collab_save]", %{
          "name" => "Team",
          "kind" => "slack",
          "webhook" => "https://127.0.0.1/hook"
        })
        |> render_submit()

      refute html =~ "Collaboration-Kanal gespeichert."

      html =
        view
        |> form("form[phx-submit=collab_save]", %{
          "name" => "Team",
          "kind" => "slack",
          "webhook" => "https://hooks.slack.example/x"
        })
        |> render_submit()

      assert html =~ "Collaboration-Kanal gespeichert."
    end
  end

  describe "/settings/sso" do
    test "saving needs a step-up; the redirect URI is shown", %{tenant: tenant, admin: admin} do
      {:ok, view, html} = live(log_in_user(build_conn(), tenant, admin), "/settings/sso")
      assert html =~ "/api/auth/oidc/callback"

      fields = %{
        "issuer" => "https://idp.example.test",
        "clientId" => "rr",
        "enabled" => "1",
        "allowedDomains" => "corp.example"
      }

      html = view |> form("#sso-form", fields) |> render_submit()
      assert html =~ "Bitte bestätige diese Aktion"
      refute OIDC.settings(tenant.id).enabled

      html = view |> form("#sso-form", fields) |> render_submit(%{"stepUpPassword" => TestTenants.password()})
      assert html =~ "OIDC/SSO-Einstellungen gespeichert."
      assert OIDC.settings(tenant.id).enabled
      assert StepUp.active?(%MetriOwl.Actor{kind: :user}) == false
    end
  end

  describe "/activity" do
    test "lists audit entries with labels and filters by area", %{tenant: tenant, admin: admin} do
      MetriOwl.Audit.log(tenant.id, "user.login",
        entity_type: "user",
        entity_id: admin.id,
        user_id: admin.id,
        actor: "web:x"
      )

      MetriOwl.Audit.log(tenant.id, "backup.created", actor: "system")
      {:ok, view, html} = live(log_in_user(build_conn(), tenant, admin), "/activity")
      assert html =~ "Anmeldung"
      assert html =~ "Sicherung · Created"

      html = render_patch(view, "/activity?category=account")
      assert html =~ "Anmeldung"
      refute html =~ "Sicherung · Created"
    end
  end

  describe "/server/security" do
    test "renders for server admins with the recovery-kit form", %{server_admin: server_admin} do
      {:ok, _view, html} = live(log_in_server_admin(build_conn(), server_admin), "/server/security")
      assert html =~ ~s(action="/api/server/recovery/export")
      assert html =~ "data-base=\"/api/server/security/passkeys/register\""
    end

    test "tenant users cannot open it", %{tenant: tenant, admin: admin} do
      assert {:error, {:redirect, _}} = live(log_in_user(build_conn(), tenant, admin), "/server/security")
    end
  end
end
