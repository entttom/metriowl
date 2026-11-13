defmodule ReviewRelay.Notifications.CoreTest do
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.Notifications
  require Ash.Query

  alias ReviewRelay.Notifications.{Core, Inbox, Notification, Preferences}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp notifications(tenant, user_id) do
    Notification |> Ash.Query.filter(user_id == ^user_id) |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "notifyUser creates one row with per-channel status (web on, email pending, push/telegram skipped)", %{
    tenant: tenant
  } do
    user = user_fixture(tenant, %{email: "u#{unique()}@example.test"})
    preferences_fixture(tenant, user, %{email_enabled: true})

    assert {:ok, id} = Core.create(tenant.id, user.id, "assigned", title: "T", body: "B")
    [row] = notifications(tenant, user.id)
    assert row.id == id
    assert row.email_status == "pending"
    assert row.push_status == "skipped"
    assert row.telegram_status == "skipped"
  end

  test "digest users get email_status digest_pending; no channel means no row", %{tenant: tenant} do
    user = user_fixture(tenant)
    preferences_fixture(tenant, user, %{email_enabled: true, email_digest_enabled: true})
    assert {:ok, _} = Core.create(tenant.id, user.id, "mention", title: "T", body: "B")
    assert [%{email_status: "digest_pending"}] = notifications(tenant, user.id)

    quiet = user_fixture(tenant)
    preferences_fixture(tenant, quiet, %{web_enabled: false})
    assert :skipped = Core.create(tenant.id, quiet.id, "mention", title: "T", body: "B")
    assert [] = notifications(tenant, quiet.id)
  end

  test "new_review respects newReviewMaxRating and disabled users get nothing", %{tenant: tenant} do
    user = user_fixture(tenant)
    preferences_fixture(tenant, user, %{new_review_max_rating: 2})
    assert :skipped = Core.create(tenant.id, user.id, "new_review", title: "T", body: "B", rating: 4)
    assert {:ok, _} = Core.create(tenant.id, user.id, "new_review", title: "T", body: "B", rating: 2)

    disabled = user_fixture(tenant, %{enabled: false})
    assert :skipped = Core.create(tenant.id, disabled.id, "assigned", title: "T", body: "B")
  end

  test "unread badge counts only unread rows whose web channel is enabled", %{tenant: tenant} do
    user = user_fixture(tenant)
    notification_fixture(tenant, user, %{type: "assigned"})
    notification_fixture(tenant, user, %{type: "mention"})
    notification_fixture(tenant, user, %{type: "mention", read_at: DateTime.utc_now()})
    actor = actor(tenant, user)
    assert Inbox.unread_count(actor) == 2

    matrix_cell(tenant, user, "mention", "web", false)
    assert Inbox.unread_count(actor) == 1
  end

  test "creating and reading notifications broadcasts a change for the user's badge/inbox", %{tenant: tenant} do
    user = user_fixture(tenant)
    Inbox.subscribe(tenant.id, user.id)
    {:ok, id} = Core.create(tenant.id, user.id, "assigned", title: "T", body: "B")
    assert_receive :notifications_changed
    {:ok, _} = Inbox.mark_read(actor(tenant, user), id)
    assert_receive :notifications_changed
  end

  test "matrix save writes all 52 cells; missing cells are disabled", %{tenant: tenant} do
    user = user_fixture(tenant)
    actor = actor(tenant, user)
    assert :ok = Preferences.save_matrix(tenant.id, actor, user.id, %{"assigned:web" => true})
    matrix = Preferences.matrix(tenant.id, user.id)
    assert map_size(matrix) == 52
    assert matrix["assigned:web"]
    refute matrix["mention:web"]
  end

  test "quiet hours wrap midnight in the user's time zone" do
    prefs = %{Preferences.defaults() | quiet_hours_enabled: true, timezone: "Europe/Vienna"}
    # 23:30 Vienna (winter, UTC+1) = 22:30 UTC
    assert Preferences.quiet_time?(prefs, ~U[2026-01-10 22:30:00Z])
    refute Preferences.quiet_time?(prefs, ~U[2026-01-10 12:00:00Z])
    assert Preferences.quiet_time?(prefs, ~U[2026-01-10 05:00:00Z])
    critical = %{prefs | critical_bypass_quiet_hours: true}
    refute Preferences.quiet_hours_block?(critical, "sla_breach", ~U[2026-01-10 22:30:00Z])
    # Everything of the class "action" is critical (also mentions); updates and reports wait.
    refute Preferences.quiet_hours_block?(critical, "mention", ~U[2026-01-10 22:30:00Z])
    assert Preferences.quiet_hours_block?(critical, "new_review", ~U[2026-01-10 22:30:00Z])
    assert Preferences.quiet_hours_block?(critical, "report", ~U[2026-01-10 22:30:00Z])
  end
end
