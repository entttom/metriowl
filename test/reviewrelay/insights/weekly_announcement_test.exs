defmodule ReviewRelay.Insights.WeeklyAnnouncementTest do
  @moduledoc """
  The weekly Voice-of-Customer reports are announced as one `report` notification per user (no longer one per app),
  only for apps with activity and from the user's digest hour on (docs/NOTIFICATIONS_CONCEPT.md).
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Insights.InsightEngine
  alias ReviewRelay.Notifications.NotificationPreference

  @after_digest ~U[2030-01-07 12:00:00Z]

  setup do
    tenant = TestTenants.a()
    app!(tenant, "wk-busy", "Busy App")
    app!(tenant, "wk-incident", "Incident App")
    app!(tenant, "wk-quiet", "Quiet App")
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp last_monday do
    today = Date.utc_today()
    Date.add(today, -(Date.day_of_week(today) - 1) - 7)
  end

  defp weekly!(tenant, app_id, body) do
    sql!(
      tenant,
      "INSERT INTO insight_reports (id,app_id,type,report_key,title,body_json,created_at) VALUES ($1,$2,'weekly_voc',$3,'x',$4,$5)",
      [
        Ash.UUID.generate(),
        app_id,
        "#{app_id}:#{Date.to_iso8601(last_monday())}",
        Jason.encode!(body),
        NaiveDateTime.utc_now()
      ]
    )
  end

  defp reports!(tenant) do
    weekly!(tenant, "wk-busy", %{
      ratings: %{count: 12, average: 3.5, low: 0.25},
      incidents: [],
      ratingChanges: %{changed: 0}
    })

    weekly!(tenant, "wk-incident", %{ratings: %{count: 0, average: 0, low: 0}, incidents: [%{title: "Crash"}]})

    weekly!(tenant, "wk-quiet", %{ratings: %{count: 0, average: 0, low: 0}, incidents: [], ratingChanges: %{changed: 0}})
  end

  defp notifications(tenant, user) do
    sql!(tenant, "SELECT type,title,body,app_id,group_key FROM notifications WHERE user_id=$1", [user.id])
  end

  defp prefs!(tenant, user, attrs) do
    NotificationPreference
    |> Ash.Changeset.for_create(:create, Map.put(attrs, :user_id, user.id))
    |> Ash.create!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "one notification per user listing only apps with activity, most notable first", %{tenant: tenant, admin: admin} do
    reports!(tenant)

    assert %{notified: notified} = InsightEngine.announce_weekly_reports(tenant.id, @after_digest)
    assert notified >= 1

    week = last_monday() |> Date.to_erl() |> :calendar.iso_week_number() |> elem(1)
    monday = Date.to_iso8601(last_monday())

    assert [row] = notifications(tenant, admin)
    assert row["type"] == "report"
    assert row["title"] == "Wochenbericht KW #{week} · 2 Apps mit Aktivität"
    assert row["group_key"] == "report:weekly:#{monday}"
    assert row["app_id"] == nil

    assert String.split(row["body"], "\n") == [
             "Incident App: 0 Reviews · 1 Incident",
             "Busy App: 12 Reviews · Ø 3,50★",
             "/analytics?tab=reports"
           ]

    # once per user and week
    assert %{notified: 0} = InsightEngine.announce_weekly_reports(tenant.id, @after_digest)
    assert [_] = notifications(tenant, admin)
  end

  test "a week without activity notifies nobody", %{tenant: tenant, admin: admin} do
    weekly!(tenant, "wk-quiet", %{ratings: %{count: 0}, incidents: [], ratingChanges: %{changed: 0}})
    assert %{notified: 0} = InsightEngine.announce_weekly_reports(tenant.id, @after_digest)
    assert notifications(tenant, admin) == []
  end

  test "users are notified from their digest hour on", %{tenant: tenant, admin: admin} do
    reports!(tenant)
    prefs!(tenant, admin, %{digest_hour: 9, timezone: "Etc/UTC"})

    InsightEngine.announce_weekly_reports(tenant.id, ~U[2030-01-07 08:59:00Z])
    assert notifications(tenant, admin) == []
    InsightEngine.announce_weekly_reports(tenant.id, ~U[2030-01-07 09:00:00Z])
    assert [_] = notifications(tenant, admin)
  end

  test "app access, muted apps and the report toggle are honoured", %{tenant: tenant, admin: admin} do
    reports!(tenant)
    {limited, _} = restricted_actor(tenant, ["wk-busy"])
    {muting, _} = restricted_actor(tenant, ["wk-busy", "wk-incident"])
    {off, _} = restricted_actor(tenant, ["wk-busy"])
    prefs!(tenant, muting, %{muted_app_ids_json: Jason.encode!(["wk-busy"])})
    prefs!(tenant, off, %{report_weekly_enabled: false})

    InsightEngine.announce_weekly_reports(tenant.id, @after_digest)

    assert [%{"title" => limited_title, "body" => limited_body, "app_id" => "wk-busy"}] = notifications(tenant, limited)
    assert limited_title =~ "1 App mit Aktivität"
    refute limited_body =~ "Incident App"

    assert [%{"body" => muting_body}] = notifications(tenant, muting)
    assert muting_body =~ "Incident App"
    refute muting_body =~ "Busy App"

    assert notifications(tenant, off) == []
    assert [_] = notifications(tenant, admin)
  end

  test "generating the reports itself notifies nobody", %{tenant: tenant, admin: admin} do
    review!(tenant, "wk-busy", "wk-r1", rating: 2, at: NaiveDateTime.new!(last_monday(), ~T[10:00:00]))
    InsightEngine.generate_weekly_voc_reports(tenant.id)
    assert notifications(tenant, admin) == []
  end
end
