defmodule MetriOwl.Reviews.WorkQueueTest do
  @moduledoc "Ports of review-regression-test.ts: review pipeline (queue search, export, UTC, inbox access) and bulk actions."
  use MetriOwl.DataCase, async: false

  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{Bulk, Display, InboxZero, WorkQueue}

  setup do
    tenant = TestTenants.a()
    {:ok, tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp filters(attrs), do: Map.merge(WorkQueue.parse_params(%{"scope" => "all"}), Map.new(attrs))

  describe "review pipeline (review-regression-test.ts ~l.336)" do
    test "unicode queue search: Review queue search folds non-ASCII case (Ü/ü)", %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant)

      review_fixture(tenant, app, %{
        rating: 1,
        title: "ÜBERWEISUNG kaputt",
        body: "Österreich",
        apple_created_at: ~U[2026-02-01 10:00:00Z]
      })

      for i <- 1..3, do: review_fixture(tenant, app, %{title: "bulk #{i}", body: "bulk"})
      actor = actor(tenant, admin)
      result = WorkQueue.query(actor, filters(query: "überweisung"))
      assert result.matched_count == 1
      assert WorkQueue.query(actor, filters(query: "ÖSTERREICH")).matched_count == 1
    end

    test "review search matches text across related records and treats LIKE wildcards literally", %{
      tenant: tenant,
      admin: admin
    } do
      app = app_fixture(tenant, %{name: "Größe 100%_klar"})
      other_app = app_fixture(tenant, %{name: "Größe 100xxklar"})
      review = review_fixture(tenant, app)
      review_fixture(tenant, other_app)
      actor = actor(tenant, admin)

      assert WorkQueue.query(actor, filters(query: "GRÖẞE 100%_KLAR")).matched_count == 1
      assert WorkQueue.query(actor, filters(query: review.id)).matched_count == 1
    end

    test "non-blocking export: Review export streamed all 621 rows", %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant)
      now = DateTime.utc_now()

      rows =
        for i <- 0..620 do
          %{
            id: Ash.UUID.generate(),
            app_id: app.id,
            apple_review_id: "pl-bulk-#{i}-#{System.unique_integer([:positive])}",
            rating: 1 + rem(i, 5),
            status: "new",
            title: "bulk #{i}",
            body: "bulk",
            source: "app_store",
            spam_state: "unchecked",
            edit_version: 0,
            created_at: now,
            updated_at: now
          }
        end

      Ash.bulk_create!(rows, MetriOwl.Reviews.Review, :create, sys(tenant))
      actor = actor(tenant, admin)
      ids = WorkQueue.export_ids(actor, filters(%{}))
      assert length(ids) == 621
      assert actor |> WorkQueue.export_stream(ids) |> Enum.count() == 621
    end

    test "UTC review timestamps: Apple offset timestamp is normalized to UTC on write" do
      assert Display.utc_iso_or_nil("2026-03-01T09:00:00-08:00") == "2026-03-01T17:00:00.000Z"
      assert Display.utc_iso_or_nil("not a date") == nil
    end

    test "inbox access: Inbox zero neither hides nor leaks reviews for an app-restricted user", %{tenant: tenant} do
      app_a = app_fixture(tenant)
      app_b = app_fixture(tenant)
      for _ <- 1..5, do: review_fixture(tenant, app_a)
      review_fixture(tenant, app_b)
      restricted = user_fixture(tenant, %{access_all_apps: false})
      grant_app(tenant, restricted, app_b)
      inbox = InboxZero.queue(actor(tenant, restricted), 10)
      assert inbox != []
      assert Enum.all?(inbox, &(&1.app_id == app_b.id))
    end
  end

  describe "inbox zero permission (TS /api/reviews/inbox-zero canEditReviews)" do
    test "a viewer cannot claim or decide anything (403 Keine Berechtigung)", %{tenant: tenant} do
      app = app_fixture(tenant)
      viewer = user_fixture(tenant, %{role: "viewer"})
      review = review_fixture(tenant, app)

      for action <- ~w(claim no_reply ignore snooze unsnooze) do
        assert {:error, %MetriOwl.UserError{de: "Keine Berechtigung."}} =
                 InboxZero.apply(tenant.id, actor(tenant, viewer), review.id, action)
      end

      assert is_nil(reload(tenant, review).assigned_user_id)
    end
  end

  describe "inbox/bulk assignment guard (review-regression-test.ts ~l.258)" do
    test "Inbox Zero / bulk decisions on a review assigned to another editor are denied", %{tenant: tenant} do
      app = app_fixture(tenant)
      editor_a = user_fixture(tenant)
      editor_b = user_fixture(tenant)
      mine_a = review_fixture(tenant, app, %{assigned_user_id: editor_a.id})
      free = review_fixture(tenant, app)
      bulk_a = review_fixture(tenant, app, %{assigned_user_id: editor_a.id})
      actor_a = actor(tenant, editor_a)
      actor_b = actor(tenant, editor_b)

      for action <- ~w(no_reply ignore snooze unsnooze) do
        assert {:error, %MetriOwl.UserError{}} = InboxZero.apply(tenant.id, actor_b, mine_a.id, action)
      end

      untouched = reload(tenant, mine_a)
      assert untouched.status == "new" and is_nil(untouched.snoozed_until)
      assert :ok = InboxZero.apply(tenant.id, actor_b, free.id, "snooze")
      assert :ok = InboxZero.apply(tenant.id, actor_a, mine_a.id, "no_reply")
      result = Bulk.apply(tenant.id, actor_b, [bulk_a.id], {:status, "ignored"})
      assert result.updated == 0 and result.skipped.forbidden == 1
      assert reload(tenant, bulk_a).status == "new"
    end
  end

  describe "bulk review actions (review-regression-test.ts ~l.377)" do
    test "per-id access · role rules · closed-status guard · audit/notification parity · done-today excludes snoozes",
         %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant)
      other = app_fixture(tenant)
      [bk1, bk2, bk3] = for _ <- 1..3, do: review_fixture(tenant, app)
      pub = review_fixture(tenant, app, %{status: "published"})
      bkx = review_fixture(tenant, other)
      editor = user_fixture(tenant, %{access_all_apps: false})
      grant_app(tenant, editor, app)
      editor2 = user_fixture(tenant)
      viewer = user_fixture(tenant, %{role: "viewer"})
      label = label_fixture(tenant)
      ed = actor(tenant, editor)
      ad = actor(tenant, admin)
      row = &reload(tenant, &1)

      as_viewer = Bulk.apply(tenant.id, actor(tenant, viewer), [bk1.id, bk2.id], {:claim})
      assert as_viewer.updated == 0 and as_viewer.skipped.forbidden == 2
      assert is_nil(row.(bk1).assigned_user_id)

      claim = Bulk.apply(tenant.id, ed, [bk1.id, bk2.id, bkx.id, "does-not-exist"], {:claim})
      assert claim.updated == 2 and claim.skipped.no_access == 2
      assert is_nil(row.(bkx).assigned_user_id)
      assert row.(bk1).assigned_user_id == editor.id
      assert audit_exists?(tenant, "review.assigned", bk2.id, user_id: editor.id)
      assert Bulk.apply(tenant.id, ed, [bk1.id], {:claim}).unchanged == 1

      assign_others = Bulk.apply(tenant.id, ed, [bk3.id], {:assign, editor2.id})
      assert assign_others.skipped.forbidden == 1 and is_nil(row.(bk3).assigned_user_id)

      admin_assign = Bulk.apply(tenant.id, ad, [bk3.id], {:assign, editor2.id})
      assert admin_assign.updated == 1 and row.(bk3).assigned_user_id == editor2.id

      release = Bulk.apply(tenant.id, ed, [bk1.id, bk3.id], {:unassign})
      assert release.updated == 1 and release.skipped.forbidden == 1
      assert row.(bk3).assigned_user_id == editor2.id

      Bulk.apply(tenant.id, ed, [bk1.id], {:claim})
      labels = Bulk.apply(tenant.id, ed, [bk1.id, bk3.id], {:label, label.id, :add})
      assert labels.updated == 1 and labels.skipped.forbidden == 1

      refute Enum.any?(all(tenant, MetriOwl.Reviews.ReviewLabelAssignment), &(&1.review_id == bk3.id))

      priority = Bulk.apply(tenant.id, ad, [bk1.id, bk3.id], {:priority, "urgent"})
      assert priority.updated == 2
      triage = Ash.get!(MetriOwl.Intelligence.ReviewTriageState, bk3.id, sys(tenant))
      assert triage.priority == "urgent" and is_nil(triage.rule_id)

      snooze = Bulk.apply(tenant.id, ed, [bk2.id, pub.id], {:snooze, 72})
      assert snooze.updated == 1 and snooze.skipped.not_applicable == 1
      assert row.(bk2).snoozed_until && is_nil(row.(pub).snoozed_until)

      start_of_day = DateTime.add(DateTime.utc_now(), -60, :second)
      assert InboxZero.done_today(tenant.id, editor.id, start_of_day) == 0

      done = Bulk.apply(tenant.id, ed, [bk1.id, pub.id, bkx.id], {:status, "no_reply"})
      assert done.updated == 1 and done.skipped.not_applicable == 1 and done.skipped.no_access == 1
      assert row.(bk1).status == "no_reply" and row.(pub).status == "published"
      assert audit_exists?(tenant, "review.inbox_zero_action", bk1.id)
      assert InboxZero.done_today(tenant.id, editor.id, start_of_day) == 1

      assert Bulk.apply(tenant.id, ad, [bk3.id], {:status, "ignored"}).updated == 1
      assert row.(bk3).status == "ignored"

      assert Bulk.normalize_ids(for i <- 0..Bulk.max_ids(), do: "id-#{i}") == nil
      assert Bulk.parse_action("snooze:5") == nil
      assert Bulk.parse_action("priority:critical") == nil
      assert Bulk.parse_action("assign:") == nil
      assert Bulk.parse_action("label_remove:x") == {:label, "x", :remove}

      text =
        Bulk.feedback(%{
          requested: 13,
          updated: 12,
          unchanged: 0,
          skipped: %{no_access: 1, forbidden: 0, not_applicable: 0, conflict: 0}
        })

      assert text.success ==
               {"12 Reviews aktualisiert, 1 übersprungen (kein Zugriff).", "12 reviews updated, 1 skipped (no access)."}
    end
  end

  describe "work queue scopes and summary" do
    test "scope counts and summary use the same definitions", %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant)
      past = DateTime.add(DateTime.utc_now(), -3600, :second)
      review_fixture(tenant, app, %{sla_due_at: past})
      review_fixture(tenant, app, %{status: "published"})
      review_fixture(tenant, app, %{assigned_user_id: admin.id})
      review_fixture(tenant, app, %{snoozed_until: DateTime.add(DateTime.utc_now(), 3600, :second)})
      actor = actor(tenant, admin)
      result = WorkQueue.query(actor, filters(scope: "open"))
      summary = WorkQueue.summary(actor)
      assert result.scope_counts.open == 2 and summary.open == 2
      assert result.scope_counts.overdue == 1 and summary.overdue == 1
      assert result.scope_counts.mine == 1 and summary.mine == 1
      assert result.scope_counts.all == 4 and summary.all == 4
      assert WorkQueue.query(actor, filters(query: "sla überfällig")).matched_count == 1
    end

    test "cross-tenant: a user of tenant A never sees reviews of tenant B", %{tenant: tenant, admin: admin} do
      other = TestTenants.b()
      app_b = app_fixture(other)
      review_fixture(other, app_b)
      assert WorkQueue.summary(actor(tenant, admin)).all == 0

      cross_opts = tenant |> actor(admin) |> MetriOwl.Tenancy.opts(tenant: MetriOwl.Tenancy.prefix(other.id))

      assert match?({:ok, []}, Ash.read(MetriOwl.Reviews.Review, cross_opts)) or
               match?({:error, %Ash.Error.Forbidden{}}, Ash.read(MetriOwl.Reviews.Review, cross_opts))
    end
  end

  describe "language filter" do
    test "normalize_language keeps the primary subtag" do
      assert WorkQueue.normalize_language("de-AT") == "de"
      assert WorkQueue.normalize_language(" EN_us ") == "en"
      assert WorkQueue.normalize_language("ja") == "ja"
      assert WorkQueue.normalize_language("German") == ""
      assert WorkQueue.normalize_language("de%") == ""
      assert WorkQueue.normalize_language("") == ""
    end

    test "the web query string keeps the language", %{tenant: tenant, admin: admin} do
      filters = WorkQueue.parse_params(%{"scope" => "all", "language" => "de-AT"})
      assert filters.language == "de"
      assert WorkQueue.query_string(filters) =~ "language=de"
      app = app_fixture(tenant)
      review_fixture(tenant, app, %{detected_language: "de"})
      review_fixture(tenant, app, %{detected_language: "fr"})
      result = WorkQueue.query(actor(tenant, admin), Map.put(filters, :app_id, app.id))
      assert result.matched_count == 1
      assert "fr" in result.languages
    end
  end
end
