defmodule ReviewRelayWeb.Settings.SettingsPagesTest do
  # Tenant settings pages of the Settings area: hub, backups (+ download controller), support, GitHub
  # (+ manifest controller), diagnostics and onboarding.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SettingsFixtures
  alias ReviewRelay.Public.Telemetry
  alias ReviewRelay.Settings.{GithubApp, IssueLink, IssueSync, ServiceStatus, SupportTickets}
  alias ReviewRelay.UserError

  setup_all do
    warm_tenant_migrations!()
  end

  setup do
    on_exit(fn -> Application.delete_env(:reviewrelay, ReviewRelay.Settings.Contracts) end)
    a = TestTenants.a()
    admin = TestTenants.admin(a)
    conn = log_in_user(build_conn(), a, admin)
    {:ok, conn: conn, tenant: a, admin: admin}
  end

  defp contracts(map), do: Application.put_env(:reviewrelay, ReviewRelay.Settings.Contracts, map)

  defp audit_events(tenant) do
    ReviewRelay.Accounts.AuditLog |> Ash.read!(opts(tenant)) |> Enum.map(& &1.event)
  end

  test "only tenant admins reach the settings pages", %{tenant: a} do
    editor = user_fixture(a, %{role: "editor"})
    conn = log_in_user(build_conn(), a, editor)

    for path <- ~w(/settings /settings/backups /settings/support /github /debug /onboarding) do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
    end
  end

  test "editors are sent away from the backup and support subpages", %{tenant: a} do
    editor = user_fixture(a, %{role: "editor"})
    conn = log_in_user(build_conn(), a, editor)

    for path <- ~w(/settings/backups/external /settings/backups/restore-check /settings/support/integrations
                   /settings/support/issues /settings/support/telemetry /settings/support/status) do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
    end
  end

  test "settings hub shows every group with status pills", %{conn: conn, tenant: a} do
    app_fixture(a)
    {:ok, _view, html} = live(conn, "/settings")
    assert html =~ "admHubCard"
    assert html =~ ~s(href="/settings/backups")
    assert html =~ "LegacyPlatformHash"
    assert html =~ "badge"
  end

  test "settings hub: a disabled App Store Connect account does not count as connected", %{conn: conn, tenant: a} do
    store_card = fn ->
      {:ok, view, _html} = live(conn, "/settings")
      view |> element(~s(a.admHubCard[href="/stores"])) |> render()
    end

    connection = app_store_connection_fixture(a, enabled: false)
    assert store_card.() =~ "Nicht eingerichtet"

    connection |> Ash.Changeset.for_update(:update, %{enabled: true}) |> Ash.update!(opts(a))
    assert store_card.() =~ "Verbunden"
  end

  describe "backups" do
    test "the overview keeps the download and opens each area on its own page", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/settings/backups")
      assert html =~ "backupButtonForm"
      refute html =~ ~s(id="backup-settings")
      refute html =~ "restore_drill"

      for path <- ~w(/settings/backups/external /settings/backups/restore-check) do
        assert html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="forward"/
        {:ok, _page, page_html} = live(conn, path)
        assert page_html =~ ~r/<a[^>]*href="\/settings\/backups"[^>]*data-nav-transition="back"/
      end

      assert get(conn, "/settings/backups/unknown").status == 404
    end

    test "saving an external target needs a step-up; restore drill runs from the page", %{conn: conn, tenant: a} do
      {:ok, view, html} = live(conn, "/settings/backups/external")
      assert html =~ "stepUpPassword"

      params = %{
        "enabled" => "1",
        "provider" => "webdav",
        "endpoint" => "https://dav.example.com/x",
        "backupPassphrase" => "backup-passphrase-123"
      }

      view |> element("#backup-settings") |> render_submit(params)
      assert ReviewRelay.Settings.ExternalBackup.get(a.id) == nil

      contracts(%{{ReviewRelay.Auth.StepUp, :verify} => {ReviewRelay.SettingsFixtures.StepUpOk, :verify}})
      view |> element("#backup-settings") |> render_submit(Map.put(params, "stepUpPassword", "correct-password"))
      assert ReviewRelay.Settings.ExternalBackup.get(a.id).enabled
      assert "backup.external_settings_saved" in audit_events(a)
      # Saving stays on the subpage; the overview row now names the target.
      assert render(view) =~ ~s(id="backup-settings")
      {:ok, _overview, html} = live(conn, "/settings/backups")
      assert html =~ "Ziel: WebDAV"

      {:ok, view, _} = live(conn, "/settings/backups/restore-check")
      html = view |> element("button[phx-click=restore_drill]") |> render_click()
      assert html =~ "drill-"
    end

    test "download: step-up required (403 stepUpRequired), passphrase >= 16, encrypted RVBK1 file + audit",
         %{conn: conn, tenant: a} do
      forbidden = post(conn, "/api/backup/database", %{"backupPassphrase" => "backup-passphrase-123"})
      assert %{"stepUpRequired" => true} = json_response(forbidden, 403)

      contracts(%{{ReviewRelay.Auth.StepUp, :verify} => {ReviewRelay.SettingsFixtures.StepUpOk, :verify}})

      short =
        post(conn, "/api/backup/database", %{"stepUpPassword" => "correct-password", "backupPassphrase" => "short"})

      assert json_response(short, 400)["error"] =~ "16"

      ok =
        post(conn, "/api/backup/database", %{
          "stepUpPassword" => "correct-password",
          "backupPassphrase" => "backup-passphrase-123"
        })

      assert ok.status == 200
      assert [disposition] = get_resp_header(ok, "content-disposition")
      assert disposition =~ ~r/reviewrelay-backup-.*\.rvbk/

      assert {:ok, %{header: %{"tenantId" => tid}}} =
               ReviewRelay.Settings.TenantExport.open_bundle(ok.resp_body, "backup-passphrase-123")

      assert tid == a.id
      assert "backup.database_downloaded" in audit_events(a)

      editor = user_fixture(a, %{role: "editor"})
      denied = a |> then(&log_in_user(build_conn(), &1, editor)) |> post("/api/backup/database", %{})
      assert json_response(denied, 403)["error"]
    end
  end

  describe "support" do
    test "support integrations are created, listed and deleted from the page", %{conn: conn, tenant: a} do
      app = app_fixture(a, %{name: "Support App"})
      {:ok, view, html} = live(conn, "/settings/support/integrations")
      assert html =~ "support-new"

      view
      |> element("#support-new")
      |> render_submit(%{
        "appId" => app.id,
        "name" => "Desk",
        "endpoint" => "https://desk.example.com/api",
        "enabled" => "1"
      })

      [integration] = SupportTickets.list(a.id)
      html = render(view)
      assert html =~ "Desk"
      refute html =~ "desk.example.com/api"

      # The list opens each integration on its own page (slides in), the page leads back to the list (slides back).
      assert html =~
               ~r/<a[^>]*href="\/settings\/support\/integrations\/#{integration.id}"[^>]*data-nav-transition="forward"/

      refute html =~ "support-form-#{integration.id}"
      {:ok, page, page_html} = live(conn, "/settings/support/integrations/#{integration.id}")
      assert page_html =~ ~r/<a[^>]*href="\/settings\/support\/integrations"[^>]*data-nav-transition="back"/
      refute page_html =~ "desk.example.com/api"

      # Changing an existing integration needs the password / 2FA confirmation.
      page
      |> form("#support-form-#{integration.id}", %{"appId" => app.id, "name" => "Hijacked"})
      |> render_submit()

      assert [%{name: "Desk"}] = SupportTickets.list(a.id)
      conn = with_step_up(conn)
      {:ok, page, _} = live(conn, "/settings/support/integrations/#{integration.id}")

      # Saving stays on the integration's page.
      html =
        page
        |> form("#support-form-#{integration.id}", %{"appId" => app.id, "name" => "Help desk"})
        |> render_submit()

      assert html =~ "Support-Integration gespeichert."
      assert html =~ ~s(id="support-form-#{integration.id}")
      assert [%{name: "Help desk"}] = SupportTickets.list(a.id)

      # Deleting goes back to the list with the confirmation.
      {:ok, _list, html} =
        page
        |> element("#support-delete button.danger")
        |> render_click()
        |> follow_redirect(conn, "/settings/support/integrations")

      assert html =~ "Support-Integration „Help desk“ gelöscht."
      assert SupportTickets.list(a.id) == []
    end

    test "a support integration page of another tenant or an unknown integration is not found", %{conn: conn} do
      b = TestTenants.b()
      app = app_fixture(b)

      {:ok, _} =
        SupportTickets.save(b.id, actor(b, TestTenants.admin(b)), %{
          app_id: app.id,
          name: "Foreign desk",
          endpoint: "https://desk.example.com/api",
          enabled: true
        })

      [foreign] = SupportTickets.list(b.id)

      assert_raise ReviewRelayWeb.SettingsLive.NotFoundError, fn ->
        live(conn, "/settings/support/integrations/#{foreign.id}")
      end

      assert_raise ReviewRelayWeb.SettingsLive.NotFoundError, fn ->
        live(conn, "/settings/support/integrations/unknown")
      end

      # The integration pages moved below /settings/support/integrations; other slugs have no route.
      assert get(conn, "/settings/support/#{foreign.id}").status == 404
      assert get(conn, "/settings/support/unknown").status == 404
    end

    test "the overview opens each area on its own page with a back link", %{conn: conn, tenant: a} do
      app_fixture(a)
      {:ok, _view, html} = live(conn, "/settings/support")
      refute html =~ "support-new"

      for path <-
            ~w(/settings/support/integrations /settings/support/issues /settings/support/telemetry /settings/support/status) do
        assert html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="forward"/
        {:ok, _page, page_html} = live(conn, path)
        assert page_html =~ ~r/<a[^>]*href="\/settings\/support"[^>]*data-nav-transition="back"/
      end
    end

    test "issue, status and telemetry sources are saved (telemetry through the Public area)", %{conn: conn, tenant: a} do
      app = app_fixture(a)
      {:ok, view, _} = live(conn, "/settings/support/issues")

      view
      |> element("#issue-new")
      |> render_submit(%{
        "appId" => app.id,
        "provider" => "jira",
        "name" => "Jira",
        "baseUrl" => "https://jira.example.com",
        "projectKey" => "APP",
        "token" => "tok",
        "enabled" => "1"
      })

      assert [_] = IssueSync.list(a.id)

      {:ok, view, _} = live(conn, "/settings/support/status")

      html =
        view
        |> element("#status-new")
        |> render_submit(%{
          "appId" => "",
          "provider" => "statuspage",
          "name" => "Vendor",
          "url" => "https://status.example.com"
        })

      # The pages call them sources; the messages use the same word.
      assert html =~ "Statusquelle gespeichert."
      assert [_] = ServiceStatus.list(a.id)
      {:ok, view, html} = live(conn, "/settings/support/telemetry")
      assert html =~ "Telemetrie-Quelle speichern"
      html = view |> element("#telemetry-new") |> render_submit(%{"appId" => app.id, "name" => "Sentry"})
      assert html =~ "Telemetrie-Quelle gespeichert."

      html =
        view
        |> element("#telemetry-new")
        |> render_submit(%{"appId" => app.id, "name" => "Own", "provider" => "generic"})

      assert html =~ "/api/telemetry/ingest/"
      assert Enum.count(audit_events(a), &(&1 == "operations.telemetry_saved")) == 2
    end

    test "issue integrations, telemetry and status sources open on their own page, are changed and deleted there", %{
      conn: conn,
      tenant: a,
      admin: admin
    } do
      app = app_fixture(a)
      actor = actor(a, admin)

      {:ok, issue_id} =
        IssueSync.save(a.id, actor, %{
          app_id: app.id,
          provider: "jira",
          name: "Jira",
          base_url: "https://jira.example.com",
          project_key: "APP",
          token: "s3cr3t-issue-value"
        })

      {:ok, status_id} =
        ServiceStatus.save(a.id, actor, %{
          name: "Vendor",
          provider: "statuspage",
          url: "https://status.example.com",
          auth: "s3cr3t-status-value"
        })

      {:ok, %{id: telemetry_id, ingest_secret: first_secret}} =
        Telemetry.save_integration(actor, %{
          app_id: app.id,
          provider: "generic",
          name: "Own",
          auth: "s3cr3t-telemetry-value"
        })

      assert is_binary(first_secret)

      secrets = fn ->
        {issue(a, issue_id).token_encrypted, status(a, status_id).auth_encrypted, telemetry(a, telemetry_id)}
      end

      {issue_token, status_auth, %{auth_encrypted: telemetry_auth, ingest_secret_hash: ingest_hash}} = secrets.()

      entries = [
        {"/settings/support/issues", issue_id, "#issue-form-#{issue_id}", "#issue-delete", "Jira Cloud"},
        {"/settings/support/telemetry", telemetry_id, "#telemetry-form-#{telemetry_id}", "#telemetry-delete",
         "Own ingest"},
        {"/settings/support/status", status_id, "#status-form-#{status_id}", "#status-delete", "Vendor status"}
      ]

      # Without the password / 2FA confirmation nothing is changed (a changed URL would redirect the stored token).
      for {list, id, form, _delete, _renamed} <- entries do
        {:ok, page, html} = live(conn, "#{list}/#{id}")
        assert html =~ ~s(name="stepUpPassword")
        page |> form(form, %{"name" => "Hijacked"}) |> render_submit()
      end

      assert issue(a, issue_id).name == "Jira" and status(a, status_id).name == "Vendor"
      assert telemetry(a, telemetry_id).name == "Own"

      conn = with_step_up(conn)

      for {list, id, form, _delete, renamed} <- entries do
        {:ok, _view, html} = live(conn, list)
        assert html =~ ~r/<a[^>]*href="#{Regex.escape("#{list}/#{id}")}"[^>]*data-nav-transition="forward"/

        {:ok, page, page_html} = live(conn, "#{list}/#{id}")
        assert page_html =~ ~r/<a[^>]*href="#{Regex.escape(list)}"[^>]*data-nav-transition="back"/
        refute page_html =~ "s3cr3t-"

        # Saving follows the rename, can disable the entry, empties the form in the browser – and ignores a
        # crafted provider.
        # (the provider of a status source is a regular select on its page)
        crafted = if list =~ "status", do: %{}, else: %{"provider" => "linear"}
        html = page |> form(form, %{"name" => renamed}) |> render_submit(Map.put(crafted, "enabled", "0"))
        assert html =~ renamed
        assert html =~ "Deaktiviert"
        assert page_title(page) =~ renamed
        assert_push_event(page, "form-reset", %{id: reset_id})
        assert "#" <> reset_id == form
      end

      # Blank secret fields keep the stored values; the provider of an existing entry is fixed.
      assert {^issue_token, ^status_auth, %{auth_encrypted: ^telemetry_auth, ingest_secret_hash: ^ingest_hash}} =
               secrets.()

      assert issue(a, issue_id).provider == "jira"
      assert telemetry(a, telemetry_id).provider == "generic"

      # Stored secrets can be removed, and a generic source gets a new ingest secret that is shown once.
      {:ok, page, _} = live(conn, "/settings/support/status/#{status_id}")
      page |> form("#status-form-#{status_id}", %{}) |> render_submit(%{"clearAuth" => "1"})
      assert is_nil(status(a, status_id).auth_encrypted)

      {:ok, page, _} = live(conn, "/settings/support/telemetry/#{telemetry_id}")

      html =
        page
        |> form("#telemetry-form-#{telemetry_id}", %{})
        |> render_submit(%{"clearAuth" => "1", "rotateIngestSecret" => "1"})

      assert html =~ ~s(id="ingest-secret")
      rotated = telemetry(a, telemetry_id)
      assert is_nil(rotated.auth_encrypted)
      assert rotated.ingest_secret_hash != ingest_hash
      assert {:error, :invalid_secret} = Telemetry.ingest(a.id, telemetry_id, first_secret, [])

      # Saving under an id that no longer exists is an error, not a silently created new entry.
      assert {:error, %UserError{}} = IssueSync.save(a.id, actor, %{id: "gone", app_id: app.id, name: "X", repo: "a/b"})

      assert {:error, %UserError{}} =
               ServiceStatus.save(a.id, actor, %{id: "gone", name: "X", url: "https://x.example"})

      assert {:error, %UserError{}} =
               Telemetry.save_integration(actor, %{id: "gone", app_id: app.id, provider: "sentry", name: "X"})

      for {list, id, _form, delete, _renamed} <- entries do
        {:ok, page, _} = live(conn, "#{list}/#{id}")
        page |> element("#{delete} button.danger") |> render_click() |> follow_redirect(conn, list)
        assert_raise ReviewRelayWeb.SettingsLive.NotFoundError, fn -> live(conn, "#{list}/#{id}") end
      end

      assert IssueSync.list(a.id) == []
      assert ServiceStatus.list(a.id) == []
      assert Telemetry.list_integrations(actor) == []

      for event <-
            ~w(operations.issue_integration_deleted operations.telemetry_deleted operations.service_status_deleted) do
        assert event in audit_events(a)
      end
    end

    defp issue(tenant, id), do: Ash.get!(ReviewRelay.Settings.IssueIntegration, id, opts(tenant))
    defp status(tenant, id), do: Ash.get!(ReviewRelay.Settings.ServiceStatusIntegration, id, opts(tenant))
    defp telemetry(tenant, id), do: Ash.get!(ReviewRelay.Public.TelemetryIntegration, id, opts(tenant))

    test "entries of another tenant are not found; an issue integration with review links cannot be deleted", %{
      conn: conn,
      tenant: a,
      admin: admin
    } do
      b = TestTenants.b()
      foreign_actor = actor(b, TestTenants.admin(b))

      {:ok, foreign_status} =
        ServiceStatus.save(b.id, foreign_actor, %{
          name: "Foreign",
          provider: "statuspage",
          url: "https://status.example.com"
        })

      for path <- ~w(/settings/support/status /settings/support/issues /settings/support/telemetry) do
        assert_raise ReviewRelayWeb.SettingsLive.NotFoundError, fn -> live(conn, "#{path}/#{foreign_status}") end
      end

      assert {:error, _} = ServiceStatus.delete(a.id, actor(a, admin), foreign_status)
      assert [_] = ServiceStatus.list(b.id)

      foreign_app = app_fixture(b)

      {:ok, foreign_issue} =
        IssueSync.save(b.id, foreign_actor, %{
          app_id: foreign_app.id,
          provider: "github",
          name: "F",
          repo: "a/b",
          token: "t"
        })

      {:ok, %{id: foreign_telemetry}} =
        Telemetry.save_integration(foreign_actor, %{app_id: foreign_app.id, provider: "sentry", name: "F"})

      assert {:error, _} = IssueSync.delete(a.id, actor(a, admin), foreign_issue)
      assert {:error, _} = Telemetry.delete_integration(actor(a, admin), foreign_telemetry)
      assert [_] = IssueSync.list(b.id)
      assert [_] = Telemetry.list_integrations(foreign_actor)

      # The entry pages are admin pages like their lists.
      editor = log_in_user(build_conn(), a, user_fixture(a, %{role: "editor"}))

      for path <- ~w(/settings/support/status /settings/support/issues /settings/support/telemetry) do
        assert {:error, {:redirect, %{to: "/"}}} = live(editor, "#{path}/#{foreign_status}")
      end

      app = app_fixture(a)
      review = review_fixture(a, app)
      actor = actor(a, admin)

      {:ok, issue_id} =
        IssueSync.save(a.id, actor, %{
          app_id: app.id,
          provider: "github",
          name: "GitHub",
          repo: "acme/app",
          token: "tok"
        })

      IssueLink
      |> Ash.Changeset.for_create(:create, %{
        integration_id: issue_id,
        review_id: review.id,
        external_id: "1",
        external_key: "#1",
        external_url: "https://github.com/acme/app/issues/1",
        state: "open"
      })
      |> Ash.create!(opts(a))

      {:ok, _page, html} = live(conn, "/settings/support/issues/#{issue_id}")
      refute html =~ ~s(phx-click="issue_delete")
      assert {:error, %UserError{}} = IssueSync.delete(a.id, actor, issue_id)
      assert [_] = IssueSync.list(a.id)
    end
  end

  describe "GitHub" do
    test "register renders the auto-submit manifest form with its own nonce CSP", %{conn: conn, tenant: a} do
      denied = get(conn, "/api/github-app/register")
      assert redirected_to(denied, 303) == "/github"
      conn = conn |> with_step_up() |> get("/api/github-app/register")
      html = html_response(conn, 200)
      [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "form-action https://github.com"
      [_, nonce] = Regex.run(~r/script-src 'nonce-([^']+)'/, csp)
      assert html =~ ~s(nonce="#{nonce}")
      assert html =~ "https://github.com/settings/apps/new?state="
      assert html =~ "ReviewRelay-" <> String.slice(String.replace(a.id, "-", ""), 0, 8)
    end

    test "callback rejects a forged state; valid state stores the app and redirects to the installation", %{
      conn: conn,
      tenant: a,
      admin: admin
    } do
      bad = get(conn, "/api/github-app/manifest/callback?code=abc&state=forged.state")
      assert redirected_to(bad, 303) == "/github"
      assert GithubApp.get_config(a.id) == nil

      pem = X509.PrivateKey.new_rsa(2048) |> X509.PrivateKey.to_pem()

      stub_json(fn conn ->
        assert conn.request_path == "/app-manifests/abc/conversions"

        {201,
         %{
           id: 7,
           client_id: "Iv1.x",
           slug: "reviewrelay-abc",
           name: "ReviewRelay-abc",
           pem: pem,
           owner: %{login: "octo"}
         }}
      end)

      state = GithubApp.create_state(a.id, admin.id)
      ok = get(conn, "/api/github-app/manifest/callback?code=abc&state=#{URI.encode_www_form(state)}")
      assert redirected_to(ok, 303) == "https://github.com/apps/reviewrelay-abc/installations/new"
      assert GithubApp.get_config(a.id).owner_login == "octo"

      {:ok, view, html} = live(conn, "/github")
      assert html =~ "reviewrelay-abc"
      refute html =~ "BEGIN"
      # Once connected the guide stays available as a reference (adding repositories later).
      assert has_element?(view, "#github-usage #github-guide")
      view |> element("button.danger") |> render_click()
      assert GithubApp.get_config(a.id) == nil
      assert "github_app.disconnected" in audit_events(a)
    end
  end

  test "the repository field explains when the repositories cannot be loaded", %{conn: conn, tenant: a} do
    pem = X509.PrivateKey.new_rsa(2048) |> X509.PrivateKey.to_pem()
    {:ok, _} = GithubApp.save_config(a.id, %{app_id: 1, client_id: "Iv1.t", slug: "rv", private_key_pem: pem})
    stub_json(fn _conn -> {401, %{message: "Bad credentials"}} end)

    {:ok, view, _} = live(conn, "/github")
    html = render_async(view)
    assert html =~ "Die Repositories konnten nicht geladen werden"
    assert html =~ "trotzdem eintippen"
    refute html =~ "repoPickerOption"
  end

  test "the GitHub page explains the GitHub App setup step by step", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/github")
    guide = view |> element("#github-setup #github-guide") |> render()
    assert guide =~ "Schritt-für-Schritt-Anleitung: GitHub verbinden"
    assert guide =~ "Only select repositories"

    assert guide =~
             ~s(href="https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest")

    assert guide =~ ~s(rel="noopener noreferrer")
  end

  test "the App Store Connect and Google Play connect pages carry the same guides as the onboarding", %{conn: conn} do
    {:ok, view, html} = live(conn, "/stores/new?store=apple")
    guide = view |> element("#store-connect-form #connect-guide") |> render()
    assert guide =~ "Issuer ID kopieren"
    # The guide names this form's own submit button.
    assert guide =~ "„Verbinden und testen“"
    refute html =~ "Wo finde ich die API-Zugangsdaten?"

    {:ok, view, _html} = live(conn, "/stores/new?store=google")
    guide = view |> element("#store-connect-form #connect-guide") |> render()
    assert guide =~ "JSON-Schlüssel erstellen"
    refute guide =~ "Im nächsten Schritt"
  end

  describe "diagnostics" do
    test "test buttons call the owning areas (App Store, Telegram, test email, poll)", %{conn: conn, tenant: a} do
      connection =
        app_store_connection_fixture(a, %{
          issuer_id: "issuer",
          private_key_encrypted:
            ReviewRelay.Crypto.encrypt_secret(a.id, ReviewRelay.ReviewsFixtures.ec_private_key_pem())
        })

      {:ok, view, html} = live(conn, "/debug")
      assert html =~ "Telegram"
      assert html =~ connection.key_id

      stub_json(fn conn ->
        cond do
          conn.host == "api.appstoreconnect.apple.com" ->
            {200, %{data: [%{id: "1", attributes: %{name: "Real Demo", bundleId: "x.y"}}]}}

          conn.host == "api.telegram.org" ->
            {200, %{ok: true, result: %{message_id: 1, chat: %{id: 42}}}}
        end
      end)

      html = view |> element("#debug-appstore") |> render_submit(%{"connectionId" => connection.id})
      assert html =~ "Lesetest erfolgreich: Real Demo"
      assert "debug.appstore_test_completed" in audit_events(a)

      contracts(%{appstore_test: {ReviewRelay.SettingsFixtures.Contracts, :failing}})
      html = view |> element("#debug-appstore") |> render_submit(%{"connectionId" => connection.id})
      assert html =~ "App Store Connect"
      refute html =~ "401 Unauthorized"

      bot =
        ReviewRelay.Notifications.TelegramBot
        |> Ash.Changeset.for_create(:register, %{name: "Bot", token: "123:abc", enabled: true})
        |> Ash.create!(opts(a))

      target =
        ReviewRelay.Fixtures.create!(a, ReviewRelay.Notifications.TelegramTarget, %{
          bot_id: bot.id,
          name: "Team",
          chat_id: "42",
          enabled: true
        })

      {:ok, view, _} = live(conn, "/debug")
      html = view |> element("#debug-telegram") |> render_submit(%{"targetId" => target.id})
      assert html =~ "Telegram-Testnachricht wurde gesendet."
      assert "debug.telegram_test_sent" in audit_events(a)

      html = view |> element("#debug-email") |> render_submit(%{"to" => "not-an-address"})
      assert html =~ "gültige Empfänger-E-Mail-Adresse"

      view |> element("#debug-poll") |> render_submit(%{})
      assert "debug.review_poll_completed" in audit_events(a)
    end
  end

  describe "diagnostics transcription and GitHub repository test" do
    test "transcription upload calls the AI area and shows the text", %{conn: conn, tenant: a} do
      ReviewRelay.Fixtures.create!(a, ReviewRelay.AI.OpenaiSetting, %{
        id: 1,
        api_key_encrypted: "enc",
        model: "gpt-test",
        system_prompt: "p"
      })

      contracts(%{transcribe: {ReviewRelay.SettingsFixtures.Contracts, :transcribe}})
      {:ok, view, _} = live(conn, "/debug")

      audio =
        file_input(view, "#debug-transcription", :audio, [
          %{name: "hello.webm", content: String.duplicate("a", 1000), type: "audio/webm"}
        ])

      render_upload(audio, "hello.webm")
      html = view |> element("#debug-transcription") |> render_submit(%{})
      assert html =~ "whisper-test: heard 1000 bytes"
      assert "debug.transcription_test_completed" in audit_events(a)
    end

    test "test_repo verifies access through the installation token", %{conn: conn, tenant: a} do
      pem = X509.PrivateKey.new_rsa(2048) |> X509.PrivateKey.to_pem()
      {:ok, _} = GithubApp.save_config(a.id, %{app_id: 1, client_id: "Iv1.t", slug: "rv", private_key_pem: pem})

      stub_json(fn conn ->
        cond do
          conn.request_path == "/app/installations" ->
            {200, [%{id: 5}]}

          String.ends_with?(conn.request_path, "/installation") ->
            {200, %{id: 5}}

          String.ends_with?(conn.request_path, "/access_tokens") ->
            {201, %{token: "ghs_t"}}

          conn.request_path == "/installation/repositories" ->
            {200, %{repositories: [%{full_name: "octo/app", private: true}]}}

          conn.request_path == "/repos/octo/app" ->
            {200, %{full_name: "octo/app", private: true}}
        end
      end)

      {:ok, view, _} = live(conn, "/github")

      # The repository field offers the repositories of the app's installations (loaded in the background).
      html = render_async(view)
      assert html =~ ~s(role="combobox")
      assert html =~ ~s(data-value="octo/app")
      assert html =~ "1 Repository verfügbar"
      assert view |> element("#github-test-repo button", "Neu laden") |> render_click() =~ "github-test-repo"
      assert render_async(view) =~ "1 Repository verfügbar"

      # Apps page: the GitHub escalation offers the same list.
      picker = app_fixture(a, %{name: "Picker App"})
      {:ok, apps_view, _} = live(conn, "/apps/#{picker.id}")
      apps_html = render_async(apps_view)
      assert apps_html =~ ~s(phx-hook="RepoPicker")
      assert apps_html =~ ~s(data-value="octo/app")

      # Saving an app keeps its PAT section open (the browser owns the open state, no fold-and-jump).
      assert apps_html =~ ~r/<details[^>]*id="app-[^"]+-pat"[^>]*phx-mounted="[^"]*ignore_attrs/
      html = view |> element("#github-test") |> render_submit(%{"repo" => "octo/app"})
      assert html =~ "octo/app (privat)"
      html = view |> element("#github-test") |> render_submit(%{"repo" => "../x"})
      assert html =~ "Ungültiges GitHub-Repository"
    end
  end

  describe "onboarding" do
    test "the inline store and OpenAI forms need the step-up like their own pages", %{conn: conn, tenant: a} do
      required = "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code."
      {:ok, view, html} = live(conn, "/onboarding")

      for form <- ~w(onb-asc onb-gp onb-ai) do
        assert view |> element("##{form} input[name=stepUpPassword]") |> has_element?()
      end

      assert view
             |> element("#onb-gp")
             |> render_submit(%{"name" => "GP", "serviceAccountJson" => ~s({"client_email":"a@b.c"})}) =~ required

      assert view |> element("#onb-asc") |> render_submit(%{"name" => "ASC", "keyId" => "KEY"}) =~ required

      assert view |> element("#onb-ai") |> render_submit(%{"apiKey" => String.duplicate("k", 40), "model" => "m"}) =~
               required

      admin_actor = actor(a, TestTenants.admin(a))
      assert ReviewRelay.Reviews.Connections.list(admin_actor) == []
      assert ReviewRelay.Reviews.AppSettings.google_connections(admin_actor) == []
      assert ReviewRelay.AI.OpenAI.settings(a.id) == nil
      assert html =~ "onbSteps"
    end

    test "skip, resume, dismiss and restore from the page", %{conn: conn, tenant: a} do
      {:ok, view, html} = live(conn, "/onboarding")
      assert html =~ "onbSteps"
      assert html =~ ~s(data-status="next")

      view |> element("#step-ai .onbStepSide button[phx-click=skip]") |> render_click()
      assert ReviewRelay.Onboarding.tenant_flags(a.id).skipped |> MapSet.member?("ai")
      view |> element("#step-ai button[phx-click=resume]") |> render_click()
      refute ReviewRelay.Onboarding.tenant_flags(a.id).skipped |> MapSet.member?("ai")

      view |> element(".onbFooter button") |> render_click()
      assert ReviewRelay.Onboarding.tenant_flags(a.id).dismissed
      view |> element(".onbNotice button") |> render_click()
      refute ReviewRelay.Onboarding.tenant_flags(a.id).dismissed
    end

    test "focus stays with the step the user worked on and disclosures keep their open state", %{conn: conn} do
      {:ok, view, html} = live(conn, "/onboarding")

      # Skipping an optional step keeps focus on that step instead of jumping to the next one.
      view |> element("#step-ai .onbStepSide button[phx-click=skip]") |> render_click()
      assert_push_event(view, "onb:focus", %{target: "#step-ai-title"})
      view |> element("#step-ai button[phx-click=resume]") |> render_click()
      assert_push_event(view, "onb:focus", %{target: "#step-ai-title"})

      # Open/closed state of the disclosures belongs to the browser, not to the next patch.
      for id <- ~w(step-ai-more onb-asc-choice onb-gp-choice onb-asc-paste onb-asc-guide onb-gp-guide) do
        assert html =~ ~r/id="#{id}"[^>]*phx-mounted="[^"]*ignore_attrs/
      end

      # Links leave a hint for the return to this step.
      assert html =~ ~s(data-return-scope=".onbStep")
    end

    test "a finished setup is marked as such at the top of the page", %{conn: conn, tenant: a, admin: admin} do
      {:ok, _view, html} = live(conn, "/onboarding")
      assert html =~ "onbProgress"
      refute html =~ "onbComplete"

      # Required steps: a Google Play connection, an Android app and a successful poll.
      gp = google_play_connection_fixture(a)

      app_fixture(a, %{
        name: "Done App",
        bundle_id: nil,
        connection_id: nil,
        google_play_connection_id: gp.id,
        google_package_name: "com.example.done",
        google_play_enabled: true,
        google_last_polled_at: DateTime.utc_now()
      })

      {:ok, view, html} = live(conn, "/onboarding")
      assert html =~ "Einrichtung abgeschlossen."
      assert html =~ "Alle Pflichtschritte erledigt"
      assert html =~ "optionale Schritte sind noch offen"
      refute html =~ "onbProgress"

      # Finished steps fold into one row; the open optional steps stay in view.
      folded = view |> element("#onb-done-steps") |> render()
      assert folded =~ ~s(id="step-store") and folded =~ ~s(id="step-reviews")
      refute folded =~ ~s(id="step-ai")
      assert has_element?(view, ".onbStepsWrap > ol #step-ai")

      # Every optional step skipped: nothing is left open.
      summary = ReviewRelay.Onboarding.summary(a.id, admin.id)

      for step <- summary.steps, not step.done and not step.skipped do
        :ok = ReviewRelay.Onboarding.skip_step(a.id, actor(a, admin), step.id)
      end

      {:ok, view, html} = live(conn, "/onboarding")
      assert html =~ "Alle Schritte sind erledigt oder übersprungen."
      refute has_element?(view, ".onbStepsWrap > ol")
      assert has_element?(view, "#onb-done-steps #step-ai")
    end

    test "security and notification settings offer the way back while the setup is open", %{conn: conn, tenant: a} do
      for path <- ~w(/security /notification-settings) do
        {:ok, _view, html} = live(conn, path)
        assert html =~ "admSetupReturn", path
        assert html =~ ~s(href="/onboarding#next"), path
      end

      :ok = ReviewRelay.Onboarding.dismiss(a.id, actor(a, TestTenants.admin(a)))
      {:ok, _view, html} = live(conn, "/security")
      refute html =~ "admSetupReturn"
    end

    test "store step explains where the App Store key and the Google Play JSON come from", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/onboarding")

      asc = view |> element("#onb-asc-guide") |> render()
      assert asc =~ "Issuer ID kopieren"
      assert asc =~ "Key ID kopieren und .p8-Datei herunterladen"
      assert asc =~ ~s(href="https://appstoreconnect.apple.com/access/integrations/api")
      assert asc =~ ~s(rel="noopener noreferrer")
      assert asc =~ "creating-api-keys-for-app-store-connect-api"

      gp = view |> element("#onb-gp-guide") |> render()
      assert gp =~ "JSON-Schlüssel erstellen"
      assert gp =~ "Auf Rezensionen antworten"
      assert gp =~ "&quot;client_email&quot;"
      assert gp =~ ~s(href="https://console.cloud.google.com/iam-admin/serviceaccounts")
      assert gp =~ ~s(href="https://support.google.com/googleplay/android-developer/answer/9844686")
      refute gp =~ ~r/<a [^>]*href="http(?!s:)/
    end
  end
end
