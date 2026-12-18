defmodule MetriOwl.Notifications.WorkflowTest do
  @moduledoc "Escalations, approval policies, SLA / new-review / draft-ready / trend notifications."
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications
  require Ash.Query

  alias MetriOwl.Notifications.{
    ApprovalPolicies,
    ApprovalPolicy,
    Core,
    DraftReady,
    Escalations,
    Ext,
    Notification,
    ReviewAlerts,
    ReviewEscalation,
    TrendAlerts
  }

  alias MetriOwl.Reviews.{Review, ReviewDraft}

  defmodule GithubIntegration do
    @moduledoc false
    def github_token(_tenant_id, owner, repo, _app_id \\ nil)
    def github_token(_tenant_id, "acme", "app", _app_id), do: {:ok, "ghs_test"}
    def github_token(_tenant_id, _owner, _repo, _app_id), do: {:error, :not_configured}
  end

  defmodule Trends do
    @moduledoc false
    def detect_trends(_tenant_id), do: Application.get_env(:metriowl, :test_trends, [])
  end

  setup do
    on_exit(fn ->
      Ext.clear_overrides()
      Application.delete_env(:metriowl, :test_trends)
    end)

    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant), opts: MetriOwl.Tenancy.system_opts(tenant.id)}
  end

  defp notifications(opts, filter) do
    Notification |> Ash.Query.filter(^filter) |> Ash.read!(opts)
  end

  describe "escalations" do
    test "createReviewEscalation: support mail + GitHub issue, delivery results stored, other admins notified", ctx do
      %{tenant: tenant, admin: admin} = ctx
      smtp_fixture(tenant)
      fake_smtp()
      Ext.put_override(MetriOwl.Settings.Integrations, GithubIntegration)
      other_admin = user_fixture(tenant, %{role: "admin"})
      app = app_fixture(tenant, %{support_email: "support@example.com", github_repo: "acme/app"})
      review = review_fixture(tenant, app, %{rating: 1, title: "Absturz"})
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:github, conn.request_path, conn.req_headers, Jason.decode!(body)})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(201, ~s({"number": 7, "html_url": "https://github.com/acme/app/issues/7"}))
      end)

      editor = user_fixture(tenant, %{role: "editor", display_name: "Eva"})

      assert {:ok, result} =
               Escalations.create(tenant.id, actor(tenant, editor), review, "development", " Bitte prüfen ",
                 send_support_email: true,
                 create_github_issue: true
               )

      assert result.delivery_errors == []
      assert result.github_issue_number == 7
      assert %DateTime{} = result.support_email_sent_at
      assert_receive {:smtp, :deliver, email, _}
      assert email.subject == "[MetriOwl] 1★ Review eskaliert – #{app.name}"
      assert email.text_body =~ "Interne Notiz:\nBitte prüfen"
      assert_receive {:github, "/repos/acme/app/issues", headers, %{"title" => "[MetriOwl] 1★ Absturz"}}
      assert {"x-github-api-version", "2026-03-10"} in headers

      for admin_id <- [admin.id, other_admin.id] do
        assert [%{type: "escalation", title: "Entwicklung-Eskalation: " <> _}] =
                 notifications(ctx.opts, user_id: admin_id)
      end

      assert {:ok, %{status: "resolved"}} = Escalations.resolve(tenant.id, actor(tenant, editor), result.id)
      assert {:ok, %{status: "resolved"}} = Escalations.resolve(tenant.id, actor(tenant, editor), result.id)
    end

    test "the GitHub issue goes to the chosen repository of the app and remembers it", ctx do
      %{tenant: tenant} = ctx
      Ext.put_override(MetriOwl.Settings.Integrations, GithubIntegration)
      app = app_fixture(tenant, %{github_repo: "acme/web"})
      app_repository_fixture(tenant, app, %{repo: "acme/app", role: "server"})
      review = review_fixture(tenant, app, %{rating: 1, title: "Login"})
      editor = user_fixture(tenant, %{role: "editor"})
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        send(test_pid, {:github, conn.request_path})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(201, ~s({"number": 3, "html_url": "https://github.com/acme/app/issues/3"}))
      end)

      assert {:ok, %{github_issue_number: 3, github_repo: "acme/app", escalation: escalation}} =
               Escalations.create(tenant.id, actor(tenant, editor), review, "development", nil,
                 create_github_issue: true,
                 github_repository: "acme/app"
               )

      assert_receive {:github, "/repos/acme/app/issues"}
      assert escalation.github_repo == "acme/app"

      assert {:ok, %{delivery_errors: [error], github_issue_number: nil}} =
               Escalations.create(tenant.id, actor(tenant, editor), review, "development", nil,
                 create_github_issue: true,
                 github_repository: "other/repo"
               )

      assert error == "GitHub-Issue: Das Repository other/repo gehört nicht zu dieser App."
    end

    test "missing support address and repository are reported, not fatal; viewers cannot escalate", ctx do
      %{tenant: tenant} = ctx
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)
      editor = user_fixture(tenant, %{role: "editor"})

      assert {:ok, %{delivery_errors: errors}} =
               Escalations.create(tenant.id, actor(tenant, editor), review.id, "support", nil,
                 send_support_email: true,
                 create_github_issue: true
               )

      assert errors == [
               "Keine Support-E-Mail für diese App konfiguriert.",
               "GitHub-Issue: Für diese App ist kein gültiges GitHub-Repository konfiguriert."
             ]

      viewer = user_fixture(tenant, %{role: "viewer"})

      assert {:error, %Ash.Error.Forbidden{}} =
               Escalations.create(tenant.id, actor(tenant, viewer), review, "support", "x")

      assert [_] = Ash.read!(ReviewEscalation, ctx.opts)
    end
  end

  describe "approval policies" do
    test "approvalDecision: first enabled match by priority, else the app default", ctx do
      %{tenant: tenant, admin: admin} = ctx
      actor = actor(tenant, admin)
      app = app_fixture(tenant, %{requires_admin_approval: true})
      low = review_fixture(tenant, app, %{rating: 1})
      high = review_fixture(tenant, app, %{rating: 5})

      {:ok, strict} =
        ApprovalPolicies.save(actor, %{name: "Low ratings", priority_order: "10", max_rating: "2", require_admin: true})

      {:ok, relaxed} =
        ApprovalPolicies.save(actor, %{
          name: "Editors on good ratings",
          app_id: app.id,
          priority_order: 20,
          min_rating: 4,
          author_role: "editor",
          require_admin: false
        })

      assert %{required: true, policy_id: ^strict, reason: "Low ratings"} =
               ApprovalPolicies.decide(tenant.id, low, nil, "editor")

      assert %{required: false, policy_id: ^relaxed} = ApprovalPolicies.decide(tenant.id, high, nil, "editor")
      assert %{required: true, policy_id: nil} = ApprovalPolicies.decide(tenant.id, high, nil, "admin")

      draft = create!(tenant, ReviewDraft, %{review_id: high.id, body: "x", status: "draft"})

      {:ok, _} =
        ApprovalPolicies.save(actor, %{
          name: "Gate warning",
          priority_order: 1,
          quality_status: "warning",
          require_admin: true
        })

      # no gate result for the draft → the quality policy does not match
      assert %{policy_id: ^relaxed} = ApprovalPolicies.decide(tenant.id, high, draft, "editor")

      create!(tenant, MetriOwl.Reviews.QualityGateResult, %{
        review_id: high.id,
        draft_id: draft.id,
        status: "warning",
        checked_at: DateTime.utc_now()
      })

      assert %{reason: "Gate warning", required: true} = ApprovalPolicies.decide(tenant.id, high, draft, "editor")
    end

    test "saveApprovalPolicy normalizes values; min > max is rejected; admin only and audited", ctx do
      %{tenant: tenant, admin: admin} = ctx
      actor = actor(tenant, admin)

      assert {:error, %{de: "Die minimale Bewertung darf nicht größer als die maximale sein."}} =
               ApprovalPolicies.save(actor, %{name: "X", min_rating: "4", max_rating: "2"})

      assert {:error, %{de: "Bitte einen Namen für die Freigaberegel eingeben."}} =
               ApprovalPolicies.save(actor, %{name: " "})

      {:ok, id} =
        ApprovalPolicies.save(actor, %{
          name: "N",
          priority_order: "99999",
          min_rating: "9",
          route: "bogus",
          quality_status: "block",
          label_slug: " Crash ",
          author_role: "root"
        })

      policy = Ash.get!(ApprovalPolicy, id, ctx.opts)
      assert policy.priority_order == 100
      assert is_nil(policy.min_rating) and is_nil(policy.route) and is_nil(policy.author_role)
      assert policy.quality_status == "block"
      assert policy.label_slug == "crash"

      editor = user_fixture(tenant, %{role: "editor"})
      assert {:error, _} = ApprovalPolicies.save(actor(tenant, editor), %{name: "E"})
      assert :ok = ApprovalPolicies.delete(actor, id)

      events =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(entity_type == "approval_policy")
        |> Ash.read!(ctx.opts)
        |> Enum.map(& &1.event)

      assert "approval_policy.created" in events and "approval_policy.deleted" in events
    end
  end

  describe "new review and SLA notifications" do
    test "processNewReviewNotifications: notifies app users once, imported reviews get no notification and no SLA",
         ctx do
      %{tenant: tenant, admin: admin, opts: opts} = ctx
      app = app_fixture(tenant, %{sla_enabled: true, sla_low_hours: 4, sla_normal_hours: 24})
      review = review_fixture(tenant, app, %{rating: 1, app_version: "2.0"})
      imported = review_fixture(tenant, app, %{status: "imported"})

      assert ReviewAlerts.process_new_reviews(tenant.id) == 1
      assert ReviewAlerts.process_new_reviews(tenant.id) == 0
      assert [%{title: title}] = notifications(opts, user_id: admin.id, type: "new_review")
      assert title == "1★ Review für #{app.name} · Version 2.0"

      reloaded = Ash.get!(Review, review.id, opts)
      assert DateTime.diff(reloaded.sla_due_at, reloaded.created_at, :second) == 4 * 3600
      assert %{sla_due_at: nil, notification_generated_at: %DateTime{}} = Ash.get!(Review, imported.id, opts)
    end

    test "processSlaNotifications: warning 1 h before due to the assignee, breach to assignee + admins, once each",
         ctx do
      %{tenant: tenant, admin: admin, opts: opts} = ctx
      app = app_fixture(tenant, %{sla_enabled: true})
      editor = user_fixture(tenant, %{role: "editor"})
      due = DateTime.add(DateTime.utc_now(), 1800, :second)

      review =
        review_fixture(tenant, app, %{
          sla_due_at: due,
          assigned_user_id: editor.id,
          notification_generated_at: DateTime.utc_now()
        })

      assert ReviewAlerts.process_sla(tenant.id) == 1
      assert [%{type: "sla_warning"}] = notifications(opts, user_id: editor.id)
      assert [] = notifications(opts, user_id: admin.id)
      assert ReviewAlerts.process_sla(tenant.id) == 0

      assert ReviewAlerts.process_sla(tenant.id, DateTime.add(due, 60, :second)) == 2
      assert [_] = notifications(opts, user_id: admin.id, type: "sla_breach")
      assert %{sla_breached_at: %DateTime{}} = Ash.get!(Review, review.id, opts)
      assert ReviewAlerts.process_sla(tenant.id, DateTime.add(due, 120, :second)) == 0

      events = MetriOwl.Accounts.AuditLog |> Ash.Query.filter(entity_id == ^review.id) |> Ash.read!(opts)
      assert Enum.map(events, & &1.event) |> Enum.sort() == ["review.sla_breached", "review.sla_warning"]
    end

    test "review-regression-test.ts: bulk assignment notifies the assignee like the single route", ctx do
      %{tenant: tenant, admin: admin, opts: opts} = ctx
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)
      editor = user_fixture(tenant, %{role: "editor"})
      assert :ok = Core.notify_assignment(tenant.id, review, editor.id, actor(tenant, admin))
      assert [%{type: "assigned", review_id: review_id}] = notifications(opts, user_id: editor.id)
      assert review_id == review.id
    end

    test "notifyMentions: only enabled users with app access, never the author", ctx do
      %{tenant: tenant, admin: admin, opts: opts} = ctx
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)
      anna = user_fixture(tenant, %{username: "anna#{unique()}"})
      restricted = user_fixture(tenant, %{username: "rita#{unique()}", access_all_apps: false})

      ids =
        Core.mention_ids(
          tenant.id,
          review,
          "Hallo @#{anna.username} und @#{restricted.username} @#{admin.username}",
          admin
        )

      assert length(ids) == 1
      assert [%{type: "mention"}] = notifications(opts, user_id: anna.id)
      assert [] = notifications(opts, user_id: restricted.id)
    end
  end

  test "processDraftReadyNotifications: notifies the author of an ai_* draft once", ctx do
    %{tenant: tenant, opts: opts} = ctx
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    editor = user_fixture(tenant, %{role: "editor"})

    create!(tenant, ReviewDraft, %{
      review_id: review.id,
      body: "Entwurf",
      status: "draft",
      source: "ai_web",
      version_number: 2,
      created_by_user_id: editor.id
    })

    create!(tenant, ReviewDraft, %{review_id: review.id, body: "manuell", status: "draft", source: "manual"})

    assert DraftReady.process(tenant.id) == 1
    assert DraftReady.process(tenant.id) == 0
    assert [%{type: "draft_ready", body: body}] = notifications(opts, user_id: editor.id)
    assert body =~ "Entwurf Version 2"
  end

  test "draft ready: drafts older than 24 hours are not notified later (no flood after re-enabling)", ctx do
    %{tenant: tenant, opts: opts} = ctx
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    editor = user_fixture(tenant, %{role: "editor"})
    # every channel of "AI draft ready" off: the notification is not created
    for channel <- ~w(web email push telegram), do: matrix_cell(tenant, editor, "draft_ready", channel, false)

    create!(tenant, ReviewDraft, %{
      review_id: review.id,
      body: "Alt",
      status: "draft",
      source: "ai_web",
      created_by_user_id: editor.id,
      created_at: DateTime.add(DateTime.utc_now(), -25, :hour)
    })

    DraftReady.process(tenant.id)
    assert [] = notifications(opts, user_id: editor.id)

    # the user turns the inbox back on: the old draft stays quiet
    MetriOwl.Notifications.NotificationChannelPreference
    |> Ash.Query.filter(user_id == ^editor.id and event_type == "draft_ready" and channel == "web")
    |> Ash.read_one!(opts)
    |> then(&MetriOwl.Notifications.Data.update!(tenant.id, &1, %{enabled: true}))

    assert DraftReady.process(tenant.id) == 0
    assert [] = notifications(opts, user_id: editor.id)
  end

  test "processTrendAlerts is edge-triggered per trend key", ctx do
    %{tenant: tenant, admin: admin, opts: opts} = ctx
    Ext.put_override(MetriOwl.Intelligence.Analytics, Trends)
    app = app_fixture(tenant)

    trend = %{key: "#{app.id}:low", app_id: app.id, kind: "low", severity: "warning", title: "Mehr 1★", detail: "+40 %"}
    Application.put_env(:metriowl, :test_trends, [trend])

    assert TrendAlerts.process(tenant.id) == 1
    assert TrendAlerts.process(tenant.id) == 0
    Application.put_env(:metriowl, :test_trends, [])
    assert TrendAlerts.process(tenant.id) == 0
    Application.put_env(:metriowl, :test_trends, [trend])
    assert TrendAlerts.process(tenant.id) == 1
    assert length(notifications(opts, user_id: admin.id, type: "trend_alert")) == 2
  end
end
