defmodule ReviewRelay.Settings.PoliciesRuntimeTest do
  # Cross-tenant policy checks for the Settings resources and the runtime checks of src/scripts/runtime-test.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SettingsFixtures
  alias ReviewRelay.RuntimeConfig
  alias ReviewRelayWeb.ServerLive.Runtime

  alias ReviewRelay.Settings.{
    ExternalBackupSetting,
    GithubAppConfig,
    IssueIntegration,
    ReleaseGate,
    RestoreDrill,
    ServiceStatusIntegration,
    SupportIntegration
  }

  defp forbidden_or_empty?(result) do
    case result do
      {:ok, []} -> true
      {:error, %Ash.Error.Forbidden{}} -> true
      _ -> false
    end
  end

  test "runtime-test: poll interval defaults to 300, persists and updates idempotently (clamped 60..86400)" do
    assert RuntimeConfig.poll_interval_seconds() == 300
    {:ok, _} = RuntimeConfig.save_poll_interval(123)
    assert RuntimeConfig.poll_interval_seconds() == 123
    {:ok, _} = RuntimeConfig.save_poll_interval(456)
    assert RuntimeConfig.poll_interval_seconds() == 456
    assert Runtime.parse("59") == :error
    assert Runtime.parse("86401") == :error
    assert Runtime.parse("90.4") == {:ok, 90}
  end

  test "runtime-test: secret sources are reported without values" do
    status = ReviewRelay.Settings.RuntimeStatus.secrets()
    assert status.session_source in ["env", "file"]
    assert status.encryption_source in ["env", "file"]
    refute inspect(status) =~ ReviewRelay.Crypto.session_secret()
  end

  test "a user of tenant A never reads or writes settings rows of tenant B" do
    a = TestTenants.a()
    b = TestTenants.b()
    app_b = app_fixture(b)

    ReviewRelay.Fixtures.create!(b, SupportIntegration, %{app_id: app_b.id, name: "B desk", endpoint_encrypted: "x"})

    ReviewRelay.Fixtures.create!(b, IssueIntegration, %{
      app_id: app_b.id,
      provider: "jira",
      name: "B jira",
      token_encrypted: "x"
    })

    ReviewRelay.Fixtures.create!(b, ExternalBackupSetting, %{id: 1, enabled: false, provider: "webdav"})

    ReviewRelay.Fixtures.create!(b, ServiceStatusIntegration, %{
      name: "B status",
      provider: "generic",
      url: "https://s.example"
    })

    ReviewRelay.Fixtures.create!(b, ReleaseGate, %{
      app_id: app_b.id,
      app_version: "1",
      state: "hold",
      score: 80.0,
      first_seen_at: DateTime.utc_now()
    })

    ReviewRelay.Fixtures.create!(b, RestoreDrill, %{backup_label: "x", status: "passed", checked_at: DateTime.utc_now()})

    admin_a = admin_actor(a)
    tenant_b = ReviewRelay.Tenancy.prefix(b.id)

    for resource <- [
          SupportIntegration,
          IssueIntegration,
          ExternalBackupSetting,
          ServiceStatusIntegration,
          ReleaseGate,
          RestoreDrill,
          GithubAppConfig
        ] do
      assert forbidden_or_empty?(Ash.read(resource, actor: admin_a, tenant: tenant_b)), inspect(resource)
    end

    assert {:error, %Ash.Error.Forbidden{}} =
             SupportIntegration
             |> Ash.Changeset.for_create(:create, %{app_id: app_b.id, name: "evil", endpoint_encrypted: "x"})
             |> Ash.create(actor: admin_a, tenant: tenant_b)

    # Server administrators never reach tenant settings either.
    server = %ReviewRelay.Actor{kind: :server_admin, server_admin_id: Ash.UUID.generate()}
    assert forbidden_or_empty?(Ash.read(ExternalBackupSetting, actor: server, tenant: tenant_b))
  end

  test "inside a tenant: secrets are admin-only, app-scoped rows follow app access" do
    a = TestTenants.a()
    app1 = app_fixture(a)
    app2 = app_fixture(a)
    ReviewRelay.Fixtures.create!(a, SupportIntegration, %{app_id: app1.id, name: "one", endpoint_encrypted: "x"})
    ReviewRelay.Fixtures.create!(a, SupportIntegration, %{app_id: app2.id, name: "two", endpoint_encrypted: "x"})
    ReviewRelay.Fixtures.create!(a, ExternalBackupSetting, %{id: 1, enabled: false, provider: "webdav"})

    editor = user_fixture(a, %{role: "editor", access_all_apps: false})
    ReviewRelay.Fixtures.create!(a, ReviewRelay.Accounts.UserAppAccess, %{user_id: editor.id, app_id: app1.id})
    editor_actor = actor(a, editor)

    assert ["one"] = SupportIntegration |> Ash.read!(ReviewRelay.Tenancy.opts(editor_actor)) |> Enum.map(& &1.name)
    assert forbidden_or_empty?(Ash.read(ExternalBackupSetting, ReviewRelay.Tenancy.opts(editor_actor)))
    assert [_] = Ash.read!(ExternalBackupSetting, ReviewRelay.Tenancy.opts(admin_actor(a)))

    assert {:error, %Ash.Error.Forbidden{}} =
             SupportIntegration
             |> Ash.Changeset.for_create(:create, %{app_id: app1.id, name: "editor", endpoint_encrypted: "x"})
             |> Ash.create(ReviewRelay.Tenancy.opts(editor_actor))
  end

  test "tenants table: server admins and the system read it, tenant users never" do
    a = TestTenants.a()
    assert forbidden_or_empty?(Ash.read(ReviewRelay.Control.Tenant, actor: admin_actor(a)))
    server = %ReviewRelay.Actor{kind: :server_admin, server_admin_id: Ash.UUID.generate()}
    assert {:ok, [_, _ | _]} = Ash.read(ReviewRelay.Control.Tenant, actor: server)
  end

  test "configuration warnings (config-status.ts): email notifications without SMTP, Telegram without link" do
    a = TestTenants.a()
    user = user_fixture(a)

    ReviewRelay.Fixtures.create!(a, ReviewRelay.Notifications.NotificationPreference, %{
      user_id: user.id,
      email_enabled: true,
      telegram_enabled: true
    })

    titles = a.id |> ReviewRelay.Settings.ConfigStatus.warnings("en") |> Enum.map(& &1.title)
    assert "Email notifications enabled without SMTP" in titles
    assert "Telegram direct messages enabled without user link" in titles
    assert [_ | _] = ReviewRelay.Settings.ConfigStatus.warnings(a.id, "de")
  end

  test "database status of a tenant: migrations applied, tables and triggers present" do
    report = ReviewRelay.Settings.DbStatus.report(TestTenants.a().id)
    assert report.ok, inspect(report)
    assert report.applied == report.expected
    assert report.missing_tables == []
  end

  test "friendly errors (http-feedback.ts): user errors as is, raw errors classified, never echoed" do
    alias ReviewRelayWeb.Feedback
    user_error = ReviewRelay.UserError.new("Deutsch", "English")
    assert %{message: "English", detail: nil} = Feedback.friendly_error(user_error, :generic, "en")
    assert %{message: "Deutsch"} = Feedback.friendly_error(user_error, :generic, "de")

    assert %{message: "The external service is currently unreachable."} =
             Feedback.friendly_error(%RuntimeError{message: "econnrefused 10.0.0.1"}, :openai, "en")

    assert %{message: "OpenAI rejected the API key."} =
             Feedback.friendly_error("HTTP 401 invalid api key sk-secret", :openai, "en")

    assert %{message: "Telegram rejected the bot token."} = Feedback.friendly_error("401 Unauthorized", :telegram, "en")

    assert %{message: "The quality gate blocked publishing.", detail: "too short"} =
             Feedback.friendly_error("QUALITY_GATE_BLOCKED:id:too short", :generic, "en")

    generic = Feedback.friendly_error(%RuntimeError{message: "secret-token-xyz"}, :generic, "de")
    refute generic.message =~ "secret-token-xyz"
    refute generic.detail =~ "secret-token-xyz"
  end
end
