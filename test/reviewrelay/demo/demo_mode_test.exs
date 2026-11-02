defmodule ReviewRelay.DemoModeTest do
  # Public demo mode (REVIEWRELAY_DEMO_MODE=1, ReviewRelay.DemoMode): no outbound traffic, guarded account and server
  # actions, demo accounts on the login page, nightly reset job.
  use ReviewRelayWeb.ConnCase, async: false
  use Oban.Testing, repo: ReviewRelay.Repo

  import Phoenix.LiveViewTest
  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{ApiTokens, PasswordChange, Passwords, Users}
  alias ReviewRelay.{DemoMode, DemoSeed, ExternalHTTP, Tenants, UserError}
  alias ReviewRelay.Workers.DemoReset

  setup do
    tenant = TestTenants.a()

    user =
      user_fixture(tenant, %{role: "admin", access_all_apps: true, password_hash: Passwords.hash("old-password-123")})

    on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, false) end)
    %{tenant: tenant, user: user}
  end

  defp demo_on, do: Application.put_env(:reviewrelay, :demo_mode, true)
  defp flash(conn, kind), do: conn.assigns.flash |> Phoenix.Flash.get(kind) |> Map.get(:message)

  test "off by default: guards pass and nothing is restricted" do
    refute DemoMode.enabled?()
    assert DemoMode.outbound_allowed?()
    for action <- DemoMode.guarded_actions(), do: assert(DemoMode.guard(action) == :ok)
  end

  test "every guarded action is refused with a friendly message in demo mode" do
    demo_on()

    for action <- DemoMode.guarded_actions() do
      assert {:error,
              %UserError{de: "Im Demo-Modus nicht verfügbar: " <> _, en: "Not available in demo mode: " <> _} =
                error} = DemoMode.guard(action)

      assert error.detail_en =~ "reset regularly"
    end
  end

  test "outbound HTTP (user targets and vendor APIs) and SMTP are refused centrally", %{tenant: tenant} do
    demo_on()
    # No Req.Test stub and no DNS stub: the request must not even be attempted.
    assert {:error, %UserError{en: "External connections are disabled in demo mode" <> _}} =
             ExternalHTTP.request(:post, "https://hooks.example.com/x", json: %{})

    assert {:error, %UserError{en: "External connections are disabled in demo mode" <> _}} =
             ExternalHTTP.vendor_request(:post, "https://api.openai.com/v1/responses", json: %{})

    assert {:error, %{message: %UserError{en: "External connections are disabled" <> _}}} =
             ReviewRelay.Notifications.Mailer.deliver(tenant.id, %{to: "a@example.org", subject: "x", text: "y"})

    assert {:error, %{message: %UserError{}}} = ReviewRelay.Notifications.Mailer.verify(tenant.id)
  end

  test "the delivery pass only creates in-app notifications in demo mode", %{tenant: tenant} do
    {:ok, normal} = ReviewRelay.Notifications.Delivery.run_tenant(tenant.id)
    assert Map.has_key?(normal, :email) and Map.has_key?(normal, :webhooks)

    demo_on()
    {:ok, demo} = ReviewRelay.Notifications.Delivery.run_tenant(tenant.id)
    assert Map.keys(demo) |> Enum.sort() == [:drafts, :new_reviews, :sla]
  end

  test "password, user and API token changes are refused in the domain", %{tenant: tenant, user: user} do
    demo_on()

    input = %{
      current_password: "old-password-123",
      new_password: "new-password-456",
      confirm_password: "new-password-456"
    }

    assert {:error, :demo_mode} = PasswordChange.change_tenant(tenant.id, user.id, input)

    assert {%UserError{en: "Not available in demo mode: the demo accounts' passwords."}, %UserError{}} =
             PasswordChange.error(:demo_mode, 12)

    assert Passwords.verify("old-password-123", reload_user(tenant, user).password_hash)

    actor = ReviewRelay.Fixtures.actor(tenant, user)

    assert {:error, %UserError{en: "Not available in demo mode: changing or disabling users."}, %UserError{}} =
             Users.update(actor, %{"userId" => user.id, "enabled" => "0", "displayName" => "X"}, nil)

    assert reload_user(tenant, user).enabled

    assert {:error, %UserError{en: "Not available in demo mode: creating API tokens."}} =
             ApiTokens.create(actor, %{user_id: user.id, name: "abuse", scopes: ["reviews:read"]})
  end

  test "security forms, passkeys and backups are refused over HTTP", %{tenant: tenant, user: user} do
    demo_on()
    conn = log_in_user(build_conn(), tenant, user)

    password =
      post(conn, "/api/security/password", %{
        currentPassword: "old-password-123",
        newPassword: "new-password-456",
        confirmPassword: "new-password-456"
      })

    assert redirected_to(password, 303) == "/security"
    assert flash(password, :error) =~ "Im Demo-Modus nicht verfügbar"

    totp = post(conn, "/api/security/totp", %{action: "start", password: "old-password-123"})
    assert flash(totp, :error) =~ "Im Demo-Modus nicht verfügbar"

    sessions = post(conn, "/api/security/sessions", %{action: "all"})
    assert redirected_to(sessions, 303) == "/security"
    assert flash(sessions, :error) =~ "Im Demo-Modus nicht verfügbar"

    passkey =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/security/passkeys/register/options", Jason.encode!(%{password: "old-password-123"}))

    assert %{"demoMode" => true, "error" => "Im Demo-Modus nicht verfügbar: Passkeys der Demo-Konten."} =
             json_response(passkey, 403)

    backup = post(conn, "/api/backup/database", %{"backupPassphrase" => "backup-passphrase-123"})
    assert %{"demoMode" => true} = json_response(backup, 403)
  end

  test "server admins cannot toggle or create tenants or export the recovery kit", %{tenant: tenant} do
    demo_on()
    admin = server_admin_fixture()
    conn = log_in_server_admin(build_conn(), admin)

    {:ok, view, _html} = live(conn, "/server/tenants")
    html = render_click(view, "toggle", %{"id" => tenant.id, "enabled" => "0"})
    assert html =~ "Im Demo-Modus nicht verfügbar"
    assert ReviewRelay.Tenants.enabled(tenant.id)

    html = render_submit(view, "create", %{"name" => "Abuse", "slug" => "abuse", "adminEmail" => "a@b.test"})
    assert html =~ "Im Demo-Modus nicht verfügbar"
    assert {:ok, nil} = ReviewRelay.Tenants.get_by_slug("abuse")

    recovery = post(conn, "/api/server/recovery/export", %{"recoveryPassphrase" => "recovery-passphrase-123"})
    assert response(recovery, 400) =~ "Im Demo-Modus nicht verfügbar"
  end

  test "the login page lists the demo accounts only in demo mode" do
    server_admin_fixture()
    html = build_conn() |> get("/login") |> html_response(200)
    refute html =~ "demo-accounts" or html =~ "demo-option"

    demo_on()
    html = build_conn() |> get("/login") |> html_response(200)
    assert html =~ "demo-option"
    assert html =~ "admin@demo.test" and html =~ "editor@demo.test" and html =~ "viewer@demo.test"
    assert html =~ ReviewRelay.DemoSeed.password()
  end

  test "in demo mode the sign-in form comes first; ?demo puts the demo above it" do
    server_admin_fixture()
    demo_on()
    position = fn html, needle -> html |> :binary.match(needle) |> elem(0) end

    # Plain /login: sign-in form first, the demo folded below the other sign-in options.
    html = build_conn() |> get("/login") |> html_response(200)
    refute html =~ ~s(id="demo-accounts")
    assert position.(html, ~s(action="/api/auth/login")) < position.(html, ~s(id="demo-option"))

    # /login?demo: the demo box above the sign-in form, no second copy below.
    html = build_conn() |> get("/login?demo=1") |> html_response(200)
    refute html =~ ~s(id="demo-option")
    assert position.(html, ~s(id="demo-accounts")) < position.(html, ~s(<section class="card authPrimary">))
    assert build_conn() |> get("/login?demo") |> html_response(200) =~ ~s(id="demo-accounts")
    refute build_conn() |> get("/login?demo=0") |> html_response(200) =~ ~s(id="demo-accounts")
  end

  test "the reset job only runs in demo mode and seeds once when the tenant is missing" do
    job = %Oban.Job{args: %{"if_missing" => true}}
    assert {:cancel, :demo_mode_disabled} = DemoReset.perform(job)
    refute DemoSeed.exists?()

    demo_on()
    assert :ok = DemoReset.perform(job)
    assert DemoSeed.exists?()
    {:ok, first} = Tenants.get_by_slug("demo")

    # if_missing: an existing demo tenant is kept; the nightly run (no args) replaces it.
    assert :ok = DemoReset.perform(job)
    assert {:ok, %{id: same}} = Tenants.get_by_slug("demo")
    assert same == first.id

    assert :ok = DemoReset.perform(%Oban.Job{args: %{}})
    assert {:ok, %{id: replaced}} = Tenants.get_by_slug("demo")
    refute replaced == first.id
  end

  test "the bootstrap enqueues the seed job only in demo mode when the tenant is missing" do
    ReviewRelay.DemoMode.Bootstrap.run()
    refute_enqueued(worker: ReviewRelay.Workers.DemoReset)

    demo_on()
    ReviewRelay.DemoMode.Bootstrap.run()
    assert_enqueued(worker: ReviewRelay.Workers.DemoReset, args: %{if_missing: true})
  end
end
