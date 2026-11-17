defmodule ReviewRelayWeb.SecurityReview.Finding04StepUpCoverageTest do
  # Security review finding 4: outbound destinations, credentials and server changes need a step-up.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  @required "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code."

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{tenant: tenant, admin: admin, conn: log_in_user(build_conn(), tenant, admin)}
  end

  defp events(tenant), do: ReviewRelay.Accounts.AuditLog |> Ash.read!(as(tenant, TestTenants.admin(tenant)))

  test "finding 4: tenant actions refuse without step-up and do not write", %{conn: conn, tenant: tenant} do
    {:ok, view, _} = live(conn, "/settings/api/webhooks")
    hook = %{"name" => "Hook", "url" => "https://hooks.example.test/x", "events" => ["review.created"]}
    assert render_submit(view, "webhook_save", hook) =~ @required

    {:ok, view, _} = live(conn, "/settings/api/channels")
    channel = %{"kind" => "slack", "name" => "C", "webhook" => "https://hooks.slack.com/services/T/B/X"}
    assert render_submit(view, "collab_save", channel) =~ @required
    assert render_submit(view, "collab_link", %{"channelId" => "x", "externalUserId" => "U1"}) =~ @required

    {:ok, view, _} = live(conn, "/settings/delivery/email")
    smtp = %{"enabled" => "1", "host" => "smtp.example.com", "port" => "587", "fromEmail" => "a@example.com"}
    assert render_submit(view, "save_smtp", smtp) =~ @required
    assert ReviewRelay.Notifications.Mailer.settings(tenant.id) == nil

    {:ok, view, _} = live(conn, "/telegram")
    assert render_submit(view, "create_bot", %{"name" => "Bot", "token" => "123:abc"}) =~ @required

    admin_actor = actor(tenant, TestTenants.admin(tenant))

    {:ok, view, _} = live(conn, "/stores/new?store=apple")
    assert render_submit(view, "create", %{"name" => "ASC", "issuerId" => "x", "keyId" => "y"}) =~ @required

    {:ok, view, _} = live(conn, "/stores/new?store=google")
    assert render_submit(view, "create", %{"name" => "GP", "serviceAccountJson" => "{}"}) =~ @required

    assert ReviewRelay.Reviews.Connections.list(admin_actor) == []
    assert ReviewRelay.Reviews.AppSettings.google_connections(admin_actor) == []

    # Changing the credentials of an existing account needs the step-up as well.
    asc = ReviewRelay.ReviewsFixtures.asc_connection_fixture(tenant, %{name: "ASC alt"})
    {:ok, view, _} = live(conn, "/stores/apple/#{asc.id}?tab=access")
    assert render_submit(view, "update", %{"name" => "ASC neu", "keyId" => "z"}) =~ @required

    gp = ReviewRelay.ReviewsFixtures.google_connection_fixture(tenant, %{name: "GP alt"})
    {:ok, view, _} = live(conn, "/stores/google/#{gp.id}?tab=access")
    assert render_submit(view, "save_connection", %{"name" => "GP neu", "serviceAccountJson" => "{}"}) =~ @required

    assert [%{name: "ASC alt"}] = ReviewRelay.Reviews.Connections.list(admin_actor)
    assert [%{name: "GP alt"}] = ReviewRelay.Reviews.AppSettings.google_connections(admin_actor)

    {:ok, view, _} = live(conn, "/openai/access")
    assert render_submit(view, "save_openai", %{"apiKey" => "sk-test", "model" => "gpt-4o-mini"}) =~ @required

    assert redirected_to(get(conn, "/api/github-app/register"), 303) == "/github"

    assert ReviewRelay.Auth.Integrations.list_webhooks(actor(tenant, TestTenants.admin(tenant))) == []
    refute Enum.any?(events(tenant), &(&1.event in ["webhook.created", "collaboration.channel_saved"]))
  end

  test "finding 4: the inline password opens the window for the session", %{conn: conn, tenant: tenant} do
    {:ok, view, _} = live(conn, "/settings/delivery/email")
    assert render(view) =~ ~s(name="stepUpPassword")

    smtp = %{
      "enabled" => "1",
      "host" => "smtp.example.com",
      "port" => "587",
      "fromName" => "Team",
      "fromEmail" => "a@example.com",
      "stepUpPassword" => TestTenants.password()
    }

    assert {:error, {:live_redirect, _}} = render_submit(view, "save_smtp", smtp)
    assert %{host: "smtp.example.com"} = ReviewRelay.Notifications.Mailer.settings(tenant.id)

    {:ok, view, html} = live(conn, "/github")
    refute html =~ ~s(name="stepUpPassword")
    assert render(view) =~ "/api/github-app/register"
    assert Enum.any?(events(tenant), &(&1.event == "user.step_up_succeeded"))
  end

  test "finding 4: a window that expired after mount brings the password field back", %{conn: conn} do
    {:ok, view, _} = live(conn, "/settings/delivery/email")

    smtp = %{
      "enabled" => "1",
      "host" => "smtp.example.com",
      "port" => "587",
      "fromName" => "Team",
      "fromEmail" => "a@example.com",
      "stepUpPassword" => TestTenants.password()
    }

    assert {:error, {:live_redirect, _}} = render_submit(view, "save_smtp", smtp)

    {:ok, view, html} = live(conn, "/telegram")
    refute html =~ ~s(name="stepUpPassword")

    ReviewRelay.Control.SecurityStepUpWindow
    |> Ash.read!(actor: ReviewRelay.Actor.system())
    |> Enum.each(fn row ->
      row
      |> Ash.Changeset.for_update(:update, %{elevated_until: DateTime.add(DateTime.utc_now(), -1, :second)})
      |> Ash.update!(actor: ReviewRelay.Actor.system())
    end)

    html = render_submit(view, "create_bot", %{"name" => "Bot", "token" => "123:abc"})
    assert html =~ @required
    assert html =~ ~s(name="stepUpPassword")
  end

  test "finding 4: server tenant toggle and runtime need the password every time", %{tenant: tenant} do
    admin = server_admin_fixture()
    conn = log_in_server_admin(build_conn(), admin)

    {:ok, view, _} = live(conn, "/server/tenants")
    html = view |> element("#tenant-#{tenant.id} form") |> render_submit(%{"stepUpPassword" => "wrong"})
    assert html =~ "Passwort oder 2FA-Code ist nicht korrekt."
    assert ReviewRelay.Tenants.enabled(tenant.id)

    {:ok, view, _} = live(conn, "/runtime")
    assert render_submit(view, "save", %{"pollIntervalSeconds" => "600"}) =~ @required

    refute Enum.any?(
             Ash.read!(ReviewRelay.Control.ControlAuditLog, actor: ReviewRelay.Actor.system()),
             &(&1.action in ["runtime.settings_updated", "tenant.disabled"])
           )
  end
end
