defmodule MetriOwlWeb.Settings.ServerPagesTest do
  # Setup route (web-security-test.ts: setup route + flash feedback), server tenants page, runtime page and the
  # server recovery export controller.
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query
  alias MetriOwl.Accounts.{AuditLog, User}
  alias MetriOwl.Auth.{Login, LoginThrottle, Passwords}
  alias MetriOwl.Control.{ControlAuditLog, ServerAdmin}
  alias MetriOwl.Tenancy

  @password "server-admin-password-123"

  # The router pipelines do not call fetch_session yet (see "Wünsche an das Fundament"); anonymous test conns
  # therefore start with an initialised test session.
  setup %{conn: conn}, do: {:ok, conn: init_test_session(conn, %{})}

  defp anon, do: init_test_session(build_conn(), %{})

  defp server_admin_fixture(attrs \\ %{}) do
    ServerAdmin
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(
        %{
          username: "root#{System.unique_integer([:positive])}",
          display_name: "Root Admin",
          email: "root#{System.unique_integer([:positive])}@example.test",
          password_hash: Passwords.hash(@password),
          enabled: true
        },
        attrs
      )
    )
    |> Ash.create!(actor: MetriOwl.Actor.system())
  end

  defp setup_params(overrides \\ %{}) do
    Map.merge(
      %{
        "locale" => "en",
        "displayName" => "Ops Admin",
        "email" => "Ops@Example.test",
        "password" => @password,
        "passwordConfirm" => @password,
        "pollIntervalSeconds" => "120"
      },
      overrides
    )
  end

  defp audit_actions do
    ControlAuditLog |> Ash.read!(actor: MetriOwl.Actor.system()) |> Enum.map(& &1.action)
  end

  describe "first-run setup (web-security-test: setup route)" do
    test "renders the form while no server admin exists", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/setup")
      assert html =~ "setupForm"
      assert html =~ ~s(name="passwordConfirm")
      assert html =~ "_csrf_token"
    end

    test "creates the admin atomically, signs in, sets the language cookie and redirects", %{conn: conn} do
      conn = post(conn, "/setup", setup_params())
      assert conn.status == 303
      assert redirected_to(conn, 303) == "/server/tenants?welcome=1"
      assert %{"scope" => "server"} = get_session(conn, "mo_session")
      assert conn.resp_cookies["metriowl_locale"].value == "en"
      assert MetriOwl.RuntimeConfig.poll_interval_seconds() == 120
      assert "server_admin.bootstrap_created" in audit_actions()

      [admin] = Ash.read!(ServerAdmin, actor: MetriOwl.Actor.system())
      assert to_string(admin.email) == "ops@example.test"
      assert to_string(admin.username) == "ops"
      assert String.starts_with?(admin.password_hash, "$argon2id$")

      # Once an admin exists the setup is gone.
      second = post(anon(), "/setup", setup_params(%{"email" => "other@example.test"}))
      assert redirected_to(second, 303) == "/server/login"
      assert Phoenix.Flash.get(second.assigns.flash, :error) =~ "bereits eingerichtet"
      assert {:error, {:redirect, %{to: "/server/login"}}} = live(anon(), "/setup")
      assert [_] = Ash.read!(ServerAdmin, actor: MetriOwl.Actor.system())
    end

    test "validation errors come back as flash (never in the URL) and are shown inline", %{conn: conn} do
      conn = post(conn, "/setup", setup_params(%{"email" => "not-an-email", "locale" => "de"}))
      assert redirected_to(conn, 303) == "/setup"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Bitte eine gültige E-Mail-Adresse eingeben."
      refute get_resp_header(conn, "location") |> hd() =~ "error"

      for {params, text} <- [
            {%{"password" => "short", "passwordConfirm" => "short"}, "between 12 and 1024"},
            {%{"passwordConfirm" => "different-password-123"}, "do not match"},
            {%{"pollIntervalSeconds" => "30"}, "between 60 and 86400"},
            {%{"displayName" => String.duplicate("x", 101)}, "valid display name"}
          ] do
        conn = post(anon(), "/setup", setup_params(params))
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ text
      end

      follow =
        build_conn()
        |> init_test_session(%{"phoenix_flash" => %{"error" => "Bitte eine gültige E-Mail-Adresse eingeben."}})
        |> get("/setup")

      assert html_response(follow, 200) =~ "notice bad loginError"
      assert Ash.read!(ServerAdmin, actor: MetriOwl.Actor.system()) == []
    end

    test "cross-origin and oversized posts are refused", %{conn: conn} do
      cross = conn |> put_req_header("origin", "https://evil.example") |> post("/setup", setup_params())
      assert cross.status == 403

      big =
        anon()
        |> put_req_header("content-length", "40000")
        |> post("/setup", setup_params())

      assert big.status == 413
      assert Ash.read!(ServerAdmin, actor: MetriOwl.Actor.system()) == []
    end
  end

  describe "server tenants page" do
    setup %{conn: conn} do
      admin = server_admin_fixture()
      {:ok, conn: log_in_server_admin(conn, admin), admin: admin}
    end

    test "lists tenants, shows the welcome checklist and the 2FA nudge", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/server/tenants?welcome=1")
      assert html =~ "Tenant A"
      assert html =~ "onbHero"
      assert html =~ "/server/security"
    end

    test "create validates input, creates the tenant and shows the 24 h hand-off panel", %{conn: conn, admin: admin} do
      {:ok, view, _html} = live(conn, "/server/tenants")

      html =
        view
        |> element("#new-tenant")
        |> render_submit(%{
          "name" => "Acme",
          "slug" => "Bad Slug!",
          "adminDisplayName" => "Admin",
          "adminEmail" => "a@acme.test",
          "adminPassword" => @password,
          "adminPasswordConfirm" => @password,
          "stepUpPassword" => @password
        })

      assert html =~ "slug is invalid" or html =~ "Kürzel ist ungültig"

      view
      |> element("#new-tenant")
      |> render_submit(%{
        "name" => "Acme Apps",
        "slug" => "acme",
        "adminDisplayName" => "Admin",
        "adminEmail" => "boss@acme.test",
        "adminPassword" => @password,
        "adminPasswordConfirm" => @password,
        "stepUpPassword" => @password
      })

      {:ok, tenant} = MetriOwl.Tenants.get_by_slug("acme")
      assert_patch(view, "/server/tenants?created=#{tenant.id}")
      html = render(view)
      assert html =~ "onbHandoff"
      assert html =~ "boss@acme.test"
      refute html =~ @password

      [entry] =
        ControlAuditLog
        |> Ash.Query.filter(action == "tenant.created" and tenant_id == ^tenant.id)
        |> Ash.read!(actor: MetriOwl.Actor.system())

      assert entry.server_admin_id == admin.id
      Tenancy.drop_schema!(tenant.id)
    end

    test "toggle disables and enables a tenant with audit entries", %{conn: conn} do
      b = TestTenants.b()
      {:ok, view, _} = live(conn, "/server/tenants")
      step_up = %{"stepUpPassword" => @password}
      html = view |> element("#tenant-#{b.id} form") |> render_submit(step_up)
      assert html =~ "deaktiviert"
      refute MetriOwl.Tenants.enabled(b.id)
      view |> element("#tenant-#{b.id} form") |> render_submit(step_up)
      assert MetriOwl.Tenants.enabled(b.id)
      assert "tenant.disabled" in audit_actions() and "tenant.enabled" in audit_actions()
    end

    test "restores a locked-out tenant admin's access with step-up, audit and ended throttle", %{
      conn: conn,
      admin: server_admin
    } do
      a = TestTenants.a()
      tenant_admin = TestTenants.admin(a)
      directory_scope = Login.directory_scope()

      for _ <- 1..3, do: LoginThrottle.record_failure(directory_scope, tenant_admin.email)
      {:ok, view, _} = live(conn, "/server/tenants")
      refute has_element?(view, "#reset-admin")

      view |> element("#tenant-reset-open-#{a.id}") |> render_click()
      assert has_element?(view, ~s(#reset-admin select[name="userId"] option[value="#{tenant_admin.id}"]))

      submit = %{
        "userId" => tenant_admin.id,
        "password" => "recovered-password-12",
        "passwordConfirm" => "recovered-password-12",
        "resetTotp" => "on"
      }

      # Without the server admin's password nothing changes.
      view |> element("#reset-admin") |> render_submit(submit)
      user = Ash.get!(User, tenant_admin.id, Tenancy.system_opts(a.id))
      refute Passwords.verify("recovered-password-12", user.password_hash)

      html =
        view
        |> element("#reset-admin")
        |> render_submit(Map.merge(submit, %{"passwordConfirm" => "other-password-123", "stepUpPassword" => @password}))

      assert html =~ "do not match" or html =~ "stimmen nicht überein"

      html = view |> element("#reset-admin") |> render_submit(Map.put(submit, "stepUpPassword", @password))
      assert html =~ "Neues Passwort für" or html =~ "New password set for"
      refute has_element?(view, "#reset-admin")

      user = Ash.get!(User, tenant_admin.id, Tenancy.system_opts(a.id))
      assert Passwords.verify("recovered-password-12", user.password_hash)
      refute user.totp_enabled
      refute LoginThrottle.status(directory_scope, tenant_admin.email).blocked

      [entry] =
        ControlAuditLog
        |> Ash.Query.filter(action == "tenant.admin_access_reset" and tenant_id == ^a.id)
        |> Ash.read!(actor: MetriOwl.Actor.system())

      assert entry.server_admin_id == server_admin.id
      refute entry.detail =~ "recovered-password-12"

      assert AuditLog
             |> Ash.Query.filter(event == "user.access_reset_by_server" and entity_id == ^tenant_admin.id)
             |> Ash.exists?(Tenancy.system_opts(a.id))
    end

    test "access recovery only works for admins of the tenant", %{} do
      a = TestTenants.a()
      editor = user_fixture(a, %{role: "editor"})

      assert {:error, %{en: "The admin was not found."}} =
               MetriOwl.Tenants.reset_admin_access(a.id, editor.id, "recovered-password-12", "recovered-password-12")

      assert {:error, %{en: "The admin was not found."}} =
               MetriOwl.Tenants.reset_admin_access(
                 TestTenants.b().id,
                 TestTenants.admin(a).id,
                 "recovered-password-12",
                 "recovered-password-12"
               )

      assert {:error, %{en: "The password must be between 12 and 1024 characters long."}} =
               MetriOwl.Tenants.reset_admin_access(a.id, TestTenants.admin(a).id, "short", "short")
    end

    test "tenant users are redirected away", %{} do
      a = TestTenants.a()
      conn = log_in_user(build_conn(), a, TestTenants.admin(a))
      assert {:error, {:redirect, %{to: "/server/login"}}} = live(conn, "/server/tenants")
    end
  end

  describe "runtime page" do
    setup %{conn: conn} do
      {:ok, conn: log_in_server_admin(conn, server_admin_fixture())}
    end

    test "saves the poll interval with control audit; rejects out-of-range values", %{conn: conn} do
      {:ok, view, html} = live(conn, "/runtime")
      assert html =~ "pollIntervalSeconds"

      html =
        view
        |> element("#runtime-form")
        |> render_submit(%{"pollIntervalSeconds" => "30", "stepUpPassword" => @password})

      assert html =~ "zwischen 60 und 86400"

      html =
        view
        |> element("#runtime-form")
        |> render_submit(%{"pollIntervalSeconds" => "600", "stepUpPassword" => @password})

      assert html =~ "gespeichert"
      assert MetriOwl.RuntimeConfig.poll_interval_seconds() == 600
      assert "runtime.settings_updated" in audit_actions()
    end
  end

  describe "server recovery export (security-test: recovery kit)" do
    setup do
      on_exit(fn -> Application.delete_env(:metriowl, MetriOwl.Settings.Contracts) end)
      :ok
    end

    test "requires a server admin, step-up and a 16+ character passphrase", %{conn: conn} do
      assert post(conn, "/api/server/recovery/export", %{}).status == 401

      admin = server_admin_fixture()
      conn = log_in_server_admin(anon(), admin)

      Application.put_env(:metriowl, MetriOwl.Settings.Contracts, %{
        {MetriOwl.Auth.StepUp, :verify} => {MetriOwl.SettingsFixtures.StepUpOk, :verify}
      })

      wrong =
        post(conn, "/api/server/recovery/export", %{
          "password" => "nope",
          "recoveryPassphrase" => String.duplicate("p", 20)
        })

      assert wrong.status == 400
      assert wrong.resp_body =~ "TOTP"

      short =
        post(conn, "/api/server/recovery/export", %{"password" => "correct-password", "recoveryPassphrase" => "short"})

      assert short.status == 400

      ok =
        post(conn, "/api/server/recovery/export", %{
          "password" => "correct-password",
          "recoveryPassphrase" => "security-test-recovery-passphrase"
        })

      assert ok.status == 200
      assert [disposition] = get_resp_header(ok, "content-disposition")
      assert disposition =~ ~r/metriowl-server-recovery-\d{4}-\d{2}-\d{2}\.mosrk/
      assert get_resp_header(ok, "cache-control") == ["no-store, max-age=0"]
      assert {:ok, _} = MetriOwl.Settings.ServerRecovery.open_kit(ok.resp_body, "security-test-recovery-passphrase")
      assert "server_recovery.exported" in audit_actions()
    end
  end
end
