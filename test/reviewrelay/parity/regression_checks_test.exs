defmodule ReviewRelay.Parity.RegressionChecksTest do
  # Ports of src/scripts/review-regression-test.ts cases without an ExUnit test so far: :438-443 the incident-reopen
  # trigger restarts the SLA, :600-610 index-plan (perf) guards.
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Repo

  setup do
    tenant = TestTenants.a()
    prefix = ReviewRelay.Tenancy.prefix(tenant.id)
    Repo.query!("SET LOCAL search_path TO #{prefix}")
    %{tenant: tenant, prefix: prefix}
  end

  test "review-regression-test.ts:438-443: closing the GitHub issue of an incident reopens its reviews with a fresh SLA",
       %{tenant: tenant} do
    app = app_fixture(tenant, %{sla_enabled: true, sla_low_hours: 4, sla_normal_hours: 24})
    review = review_fixture(tenant, app, %{rating: 1, status: "resolved"})

    Repo.query!(
      "INSERT INTO incidents (id,app_id,incident_key,title,github_state) VALUES ('pl-incident',$1,'pl-key','Crash','open')",
      [app.id]
    )

    Repo.query!("INSERT INTO incident_reviews (id,incident_id,review_id) VALUES ('pl-ir','pl-incident',$1)", [review.id])

    {:ok, closed_at, 0} = DateTime.from_iso8601("2026-05-01T10:00:00.000000Z")
    Repo.query!("UPDATE incidents SET github_state='closed', updated_at=$1 WHERE id='pl-incident'", [closed_at])

    %{rows: [[status, sla_due_at]]} = Repo.query!("SELECT status, sla_due_at FROM reviews WHERE id=$1", [review.id])
    assert status == "new"
    assert DateTime.compare(sla_due_at |> DateTime.from_naive!("Etc/UTC"), ~U[2026-05-01 14:00:00Z]) == :eq
  end

  # Postgres chooses plans by cost, so the guards disable sequential scans and check that each hot query shape can be
  # served by the index the TS version relied on (an index that does not fit the query would fall back to a seq scan).
  test "review-regression-test.ts:600-610: hot queries use their indexes", %{prefix: prefix} do
    Repo.query!("SET LOCAL enable_seqscan = off")
    iso = DateTime.utc_now()
    ts = "COALESCE(r.apple_created_at, r.created_at)"

    expectations = [
      {"trend windows", "SELECT r.app_id, COUNT(*) FROM reviews r WHERE #{ts} >= $1 GROUP BY r.app_id", [iso],
       "reviews_"},
      {"first publish per review",
       "SELECT entity_id, MIN(created_at) FROM audit_logs WHERE event IN ('review.web_published','review.submitted','review.api_published') AND entity_type = 'review' AND entity_id IS NOT NULL GROUP BY entity_id",
       [], ~r/audit_logs_(event_)?entity_idx/},
      {"unnotified reviews", "SELECT * FROM reviews WHERE notification_generated_at IS NULL", [],
       "reviews_notification_pending_idx"},
      {"draft intelligence batch",
       "SELECT d.id FROM review_drafts d JOIN reviews r ON r.id = d.review_id LEFT JOIN draft_intelligence x ON x.draft_id = d.id ORDER BY d.updated_at DESC LIMIT $1",
       [300], "review_drafts_updated_idx"},
      {"published replies per app",
       "SELECT published_response_body FROM reviews WHERE app_id = $1 AND published_response_body IS NOT NULL AND id <> $2 ORDER BY updated_at DESC LIMIT 30",
       ["a", "b"], "reviews_published_app_updated_idx"},
      {"alert fatigue window",
       "SELECT type, COUNT(*) FROM notifications WHERE created_at >= $1 AND app_id IN ($2) GROUP BY type", [iso, "a"],
       "notifications_created_idx"},
      {"comment backfill queue",
       ~s{SELECT id, metadata_json FROM feedback_items WHERE source_id = $1 AND (metadata_json LIKE '%"comments_omitted":true%' OR metadata_json LIKE '%"comments_omitted":1%') ORDER BY updated_at DESC LIMIT $2},
       ["s", 40], "feedback_items_comment_backfill_idx"},
      {"new-review notification dedupe", "SELECT id FROM notifications WHERE review_id = $1 AND type = $2",
       ["r", "new_review"], "notifications_review_type_idx"},
      {"analytics per-app aggregate (covering)",
       "SELECT r.app_id, COUNT(*), SUM(CASE WHEN #{ts} >= $1 THEN 1 ELSE 0 END), SUM(CASE WHEN COALESCE(r.published_response_body,'') <> '' OR r.status IN ('published','pending_publish') THEN 1 ELSE 0 END) FROM reviews r WHERE r.app_id IN ($2) GROUP BY r.app_id",
       [iso, "a"], "reviews_analytics_cover_idx"},
      {"outcome draft source per review (seek by review)",
       "SELECT (SELECT d.source FROM review_drafts d WHERE d.review_id = r.id AND d.status = 'submitted' ORDER BY d.created_at DESC LIMIT 1) FROM reviews r WHERE r.app_id = $1",
       ["a"], "review_drafts_review_version_idx"}
    ]

    %{rows: index_rows} = Repo.query!("SELECT indexname FROM pg_indexes WHERE schemaname = $1", [prefix])
    indexes = List.flatten(index_rows)

    for {label, sql, params, index} <- expectations do
      # the index of the TS guard exists …
      assert Enum.any?(indexes, &(&1 =~ index)), "Perf guard: index #{inspect(index)} for #{label} is missing"
      # … and the query is answered through an index, never by scanning a large table. With empty tables the planner
      # may pick another index of equal cost, so the exact name is not asserted per plan.
      %{rows: rows} = Repo.query!("EXPLAIN " <> sql, params)
      plan = rows |> List.flatten() |> Enum.join(" | ")
      assert plan =~ "Index", "Perf guard: #{label} uses no index: #{plan}"

      refute plan =~ ~r/Seq Scan on (reviews|audit_logs|notifications|review_drafts|feedback_items)\b/,
             "Perf guard: #{label} scans a large table: #{plan}"
    end
  end
end
