defmodule MetriOwlWeb.Intelligence.APIOperationsTest do
  @moduledoc """
  REST and MCP operations of the intelligence area (`MetriOwl.Intelligence.APIOperations`): reads limited to the
  accessible apps, feedback work for editors, everything else for admins with `intelligence:manage`, and no access
  to data of another tenant.
  """
  use MetriOwlWeb.ConnCase, async: false

  import Ecto.Query
  import MetriOwl.IntelligenceFixtures
  import MetriOwl.PublicFixtures

  alias MetriOwl.Intelligence.FeedbackHub

  defmodule FakeProcessing do
    @moduledoc false
    def run_tenant(_tenant_id, %{advanced: true}),
      do: {:ok, %{advanced: %{reviews: %{processed: 4}, incidents: %{updated: 2}}}}
  end

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    admin = TestTenants.admin(a)
    app = app_fixture(a, name: "Alpha App")
    other = app_fixture(a, name: "Beta App")
    editor = restricted_user(a, [app.id])
    viewer = user_fixture(a, role: "viewer")

    %{
      a: a,
      b: b,
      app: app,
      other: other,
      admin: admin,
      editor: editor,
      viewer: viewer,
      admin_token: full_token(a, admin),
      editor_token: api_token(a, editor, ["incidents:read", "intelligence:write"]),
      viewer_token: api_token(a, viewer, ["incidents:read"]),
      b_token: full_token(b, TestTenants.admin(b))
    }
  end

  defp api(method, path, tenant, token, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp data(conn, status), do: conn |> json_response(status) |> Map.fetch!("data")

  defp mcp(tenant, token, name, args) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}})
    )
    |> json_response(200)
  end

  defp one(tenant, query), do: sql_one(tenant, query)

  defp source(tenant, app, name \\ "Support") do
    {:ok, id} = FeedbackHub.save_feedback_source(tenant.id, %{name: name, kind: "support", app_id: app.id}, "test")
    id
  end

  defp feedback(tenant, source_id, title) do
    {:ok, id} = FeedbackHub.add_manual_feedback(tenant.id, %{source_id: source_id, title: title, body: "Body"}, "test")
    id
  end

  describe "incidents and known issues" do
    test "lists are limited to the accessible apps; details include timeline and decision", ctx do
      mine = incident_fixture(ctx.a, ctx.app, %{title: "Login broken", severity: "critical", review_count: 4})
      theirs = incident_fixture(ctx.a, ctx.other, %{title: "Other app issue"})

      titles = api(:get, "/v1/intelligence/incidents", ctx.a, ctx.editor_token) |> data(200) |> Enum.map(& &1["title"])
      assert "Login broken" in titles
      refute "Other app issue" in titles

      all = api(:get, "/v1/intelligence/incidents?status=open", ctx.a, ctx.viewer_token) |> data(200)
      assert Enum.any?(all, &(&1["id"] == theirs.id and &1["appName"] == "Beta App"))

      detail = api(:get, "/v1/intelligence/incidents/#{mine.id}", ctx.a, ctx.editor_token) |> data(200)
      assert detail["incident"]["title"] == "Login broken"
      assert [%{"type" => "incident_created"} | _] = detail["timeline"]

      assert api(:get, "/v1/intelligence/incidents/#{theirs.id}", ctx.a, ctx.editor_token) |> json_response(404)
      assert api(:get, "/v1/intelligence/incidents/#{mine.id}", ctx.b, ctx.b_token) |> json_response(404)
      assert api(:get, "/v1/intelligence/incidents", ctx.b, ctx.b_token) |> data(200) == []
    end

    test "admins monitor, resolve and promote incidents; editors are refused", ctx do
      incident = incident_fixture(ctx.a, ctx.app, %{title: "Crash on start"})
      path = "/v1/intelligence/incidents/#{incident.id}"

      assert %{"error" => "missing_permission"} =
               api(:post, path <> "/status", ctx.a, ctx.editor_token, %{status: "resolved"}) |> json_response(403)

      assert %{"status" => "monitoring"} =
               api(:post, path <> "/status", ctx.a, ctx.admin_token, %{status: "monitoring"}) |> data(200)

      assert one(ctx.a, from(i in "incidents", where: i.id == ^incident.id, select: i.status)) == "monitoring"

      assert %{"knownIssueId" => known_id} = api(:post, path <> "/promote", ctx.a, ctx.admin_token, %{}) |> data(200)
      assert one(ctx.a, from(k in "known_issues", where: k.id == ^known_id, select: k.title)) == "Crash on start"

      # Over MCP, too; tenant B cannot touch the incident of A.
      result = mcp(ctx.a, ctx.admin_token, "intelligence_incident_status_set", %{id: incident.id, status: "resolved"})
      assert result["result"]["structuredContent"]["data"]["status"] == "resolved"
      assert one(ctx.a, from(i in "incidents", where: i.id == ^incident.id, select: i.status)) == "resolved"

      assert api(:post, path <> "/status", ctx.b, ctx.b_token, %{status: "monitoring"}).status in [404, 422]
      assert one(ctx.a, from(i in "incidents", where: i.id == ^incident.id, select: i.status)) == "resolved"
    end

    test "known issues: create, partial update, app links, GitHub issue already created", ctx do
      body = %{appId: ctx.app.id, title: "Sync fails", description: "Facts", severity: "critical"}

      assert %{"error" => "missing_permission"} =
               api(:post, "/v1/intelligence/known-issues", ctx.a, ctx.viewer_token, body) |> json_response(403)

      %{"id" => id} = api(:post, "/v1/intelligence/known-issues", ctx.a, ctx.admin_token, body) |> data(201)

      updated =
        api(:patch, "/v1/intelligence/known-issues/#{id}", ctx.a, ctx.admin_token, %{
          status: "fixed",
          fixedVersion: "2.1"
        })
        |> data(200)

      assert %{"status" => "fixed", "fixedVersion" => "2.1", "description" => "Facts", "severity" => "critical"} =
               updated

      assert api(:post, "/v1/intelligence/known-issues/#{id}/apps", ctx.a, ctx.admin_token, %{appId: ctx.other.id})
             |> json_response(200)

      assert %{"linkedAppIds" => [linked]} =
               api(:get, "/v1/intelligence/known-issues/#{id}", ctx.a, ctx.viewer_token) |> data(200)

      assert linked == ctx.other.id

      assert api(:delete, "/v1/intelligence/known-issues/#{id}/apps/#{ctx.other.id}", ctx.a, ctx.admin_token)
             |> json_response(200)

      assert %{"linkedAppIds" => []} =
               api(:get, "/v1/intelligence/known-issues/#{id}", ctx.a, ctx.admin_token) |> data(200)

      assert [%{"id" => ^id}] =
               api(:get, "/v1/intelligence/known-issues?status=fixed&appId=#{ctx.app.id}", ctx.a, ctx.viewer_token)
               |> data(200)

      with_issue = known_issue_fixture(ctx.a, ctx.app, %{github_issue_number: 41, github_issue_url: "https://x/41"})

      assert %{"number" => 41} =
               api(:post, "/v1/intelligence/known-issues/#{with_issue.id}/github-issue", ctx.a, ctx.admin_token, %{})
               |> data(200)

      # Tenant B neither sees nor changes it.
      assert api(:get, "/v1/intelligence/known-issues/#{id}", ctx.b, ctx.b_token) |> json_response(404)
      assert api(:patch, "/v1/intelligence/known-issues/#{id}", ctx.b, ctx.b_token, %{title: "x"}).status in [404, 422]
      assert one(ctx.a, from(k in "known_issues", where: k.id == ^id, select: k.title)) == "Sync fails"
    end

    test "decisions, evidence packs and the overview tabs", ctx do
      incident = incident_fixture(ctx.a, ctx.app, %{title: "Payment loop"})

      %{"id" => _} =
        api(:post, "/v1/intelligence/decisions", ctx.a, ctx.admin_token, %{
          entityType: "incident",
          entityId: incident.id,
          decision: "needs_investigation",
          rationale: "Look at logs"
        })
        |> data(201)

      assert %{"decision" => %{"decision" => "needs_investigation"}} =
               api(:get, "/v1/intelligence/incidents/#{incident.id}", ctx.a, ctx.viewer_token) |> data(200)

      %{"id" => pack_id} =
        api(:post, "/v1/intelligence/evidence-packs", ctx.a, ctx.admin_token, %{
          entityType: "incident",
          entityId: incident.id
        })
        |> data(201)

      assert [%{"id" => ^pack_id}] = api(:get, "/v1/intelligence/evidence-packs", ctx.a, ctx.admin_token) |> data(200)

      assert %{"body" => %{"entityType" => "incident"}} =
               api(:get, "/v1/intelligence/evidence-packs/#{pack_id}", ctx.a, ctx.admin_token) |> data(200)

      assert %{"error" => "forbidden"} =
               api(:get, "/v1/intelligence/evidence-packs", ctx.a, ctx.viewer_token) |> json_response(403)

      assert api(:get, "/v1/intelligence/evidence-packs/#{pack_id}", ctx.b, ctx.b_token) |> json_response(404)

      for path <- ~w(releases signals status), token <- [ctx.viewer_token, ctx.editor_token] do
        assert %{} = api(:get, "/v1/intelligence/#{path}?locale=de", ctx.a, token) |> data(200)
      end

      assert %{"alerts" => _, "appSignals" => _} =
               api(:get, "/v1/intelligence/releases", ctx.a, ctx.viewer_token) |> data(200)
    end
  end

  describe "feedback work (editors)" do
    test "editors add, triage, link and decide feedback of their apps only", ctx do
      own = source(ctx.a, ctx.app, "Support Alpha")
      foreign = source(ctx.a, ctx.other, "Support Beta")
      incident = incident_fixture(ctx.a, ctx.app)

      %{"id" => id} =
        api(:post, "/v1/feedback/items", ctx.a, ctx.editor_token, %{
          sourceId: own,
          body: "Please add dark mode",
          rating: 4
        })
        |> data(201)

      assert one(ctx.a, from(f in "feedback_items", where: f.id == ^id, select: f.app_id)) == ctx.app.id

      assert %{"error" => "forbidden"} =
               api(:post, "/v1/feedback/items", ctx.a, ctx.editor_token, %{sourceId: foreign, body: "x"})
               |> json_response(403)

      assert %{"error" => "missing_permission"} =
               api(:post, "/v1/feedback/items", ctx.a, ctx.viewer_token, %{sourceId: own, body: "x"})
               |> json_response(403)

      assert api(:post, "/v1/feedback/items/#{id}/status", ctx.a, ctx.editor_token, %{status: "triaged"})
             |> json_response(200)

      assert api(:post, "/v1/feedback/items/#{id}/links", ctx.a, ctx.editor_token, %{
               entityType: "incident",
               entityId: incident.id
             })
             |> json_response(200)

      assert api(:post, "/v1/feedback/items/#{id}/decisions", ctx.a, ctx.editor_token, %{decision: "planned"})
             |> json_response(201)

      item = api(:get, "/v1/feedback/items/#{id}", ctx.a, ctx.editor_token) |> data(200)
      assert item["status"] == "linked"
      assert item["links"] == [%{"entityType" => "incident", "entityId" => incident.id}]
      assert item["decision"]["decision"] == "planned"

      foreign_item = feedback(ctx.a, foreign, "Beta feedback")

      assert api(:post, "/v1/feedback/items/#{foreign_item}/status", ctx.a, ctx.editor_token, %{status: "ignored"})
             |> json_response(403)

      assert one(ctx.a, from(f in "feedback_items", where: f.id == ^foreign_item, select: f.status)) == "new"
      assert api(:get, "/v1/feedback/items/#{foreign_item}", ctx.a, ctx.editor_token) |> json_response(404)

      listed = api(:get, "/v1/feedback/items", ctx.a, ctx.editor_token) |> data(200) |> Enum.map(& &1["id"])
      assert id in listed
      refute foreign_item in listed

      assert [%{"id" => ^foreign_item}] =
               api(:get, "/v1/feedback/items?sourceId=#{foreign}", ctx.a, ctx.admin_token) |> data(200)

      # MCP (its endpoint needs analytics:read in the token) and tenant B.
      mcp_token = api_token(ctx.a, ctx.editor, ["analytics:read", "incidents:read", "intelligence:write"])
      result = mcp(ctx.a, mcp_token, "feedback_item_status_set", %{id: id, status: "resolved"})
      assert result["result"]["structuredContent"]["data"]["ok"] == true
      assert api(:get, "/v1/feedback/items/#{id}", ctx.b, ctx.b_token) |> json_response(404)
      assert api(:post, "/v1/feedback/items/#{id}/status", ctx.b, ctx.b_token, %{status: "ignored"}).status == 403
      assert one(ctx.a, from(f in "feedback_items", where: f.id == ^id, select: f.status)) == "resolved"
    end
  end

  describe "feedback sources, competitors and feature requests (admins)" do
    test "sources are created, updated, synced and deleted; secrets never come back", ctx do
      body = %{name: "Website form", kind: "website", appId: ctx.app.id, token: "s3cret-token", enabled: false}

      assert %{"error" => "missing_permission"} =
               api(:post, "/v1/feedback/sources", ctx.a, ctx.editor_token, body) |> json_response(403)

      conn = api(:post, "/v1/feedback/sources", ctx.a, ctx.admin_token, body)
      %{"id" => id} = data(conn, 201)
      refute conn.resp_body =~ "s3cret-token"

      assert one(ctx.a, from(s in "feedback_sources", where: s.id == ^id, select: s.token_encrypted)) =~ "v2t."

      list = api(:get, "/v1/feedback/sources", ctx.a, ctx.viewer_token)
      assert Enum.any?(data(list, 200), &(&1["id"] == id and &1["name"] == "Website form"))
      refute list.resp_body =~ "s3cret"
      refute list.resp_body =~ "v2t."

      assert %{"id" => ^id} =
               api(:put, "/v1/feedback/sources/#{id}", ctx.a, ctx.admin_token, %{name: "Web", kind: "website"})
               |> data(200)

      assert one(ctx.a, from(s in "feedback_sources", where: s.id == ^id, select: s.name)) == "Web"

      assert api(:put, "/v1/feedback/sources/missing", ctx.a, ctx.admin_token, %{name: "x", kind: "website"})
             |> json_response(404)

      assert %{"created" => 0} = api(:post, "/v1/feedback/sources/#{id}/sync", ctx.a, ctx.admin_token) |> data(200)
      assert %{"checked" => _} = api(:post, "/v1/feedback/sources/sync", ctx.a, ctx.admin_token) |> data(200)

      assert api(:delete, "/v1/feedback/sources/#{id}", ctx.b, ctx.b_token).status in [404, 422]
      assert api(:delete, "/v1/feedback/sources/#{id}", ctx.a, ctx.admin_token) |> json_response(200)
      assert one(ctx.a, from(s in "feedback_sources", where: s.id == ^id, select: count())) == 0
    end

    test "competitors are created, updated, polled (paused: nothing to fetch) and deleted", ctx do
      body = %{name: "Rival", appleId: "123456", country: "de", enabled: false}
      %{"id" => id} = api(:post, "/v1/intelligence/competitors", ctx.a, ctx.admin_token, body) |> data(201)

      assert %{"paused" => [%{"id" => ^id, "name" => "Rival"}]} =
               api(:get, "/v1/intelligence/competitors", ctx.a, ctx.viewer_token) |> data(200)

      # Restricted users do not see workspace-wide competitor signals.
      assert %{"paused" => [], "competitors" => []} =
               api(:get, "/v1/intelligence/competitors", ctx.a, ctx.editor_token) |> data(200)

      assert api(:put, "/v1/intelligence/competitors/#{id}", ctx.a, ctx.admin_token, %{
               body
               | name: "Rival Pro"
             })
             |> json_response(200)

      assert one(ctx.a, from(c in "competitor_apps", where: c.id == ^id, select: c.name)) == "Rival Pro"

      assert %{"created" => 0} =
               api(:post, "/v1/intelligence/competitors/#{id}/poll", ctx.a, ctx.admin_token) |> data(200)

      assert %{"checked" => 0} = api(:post, "/v1/intelligence/competitors/poll", ctx.a, ctx.admin_token) |> data(200)

      assert api(:post, "/v1/intelligence/competitors", ctx.a, ctx.admin_token, %{name: "x", appleId: "abc"})
             |> json_response(422)

      assert api(:get, "/v1/intelligence/competitors", ctx.b, ctx.b_token) |> data(200) == %{
               "competitors" => [],
               "paused" => []
             }

      assert api(:delete, "/v1/intelligence/competitors/#{id}", ctx.a, ctx.admin_token) |> json_response(200)
      assert one(ctx.a, from(c in "competitor_apps", where: c.id == ^id, select: count())) == 0
    end

    test "feature requests: list states, update, roadmap, GitHub issue already created", ctx do
      request =
        create!(ctx.a, MetriOwl.Intelligence.FeatureRequest, %{
          app_id: ctx.app.id,
          request_key: "dark-mode",
          title: "Dark mode",
          summary: "Wanted",
          review_count: 3,
          demand_score: 70.0,
          github_issue_number: 7,
          github_issue_url: "https://x/7"
        })

      assert [%{"id" => id, "appName" => "Alpha App"}] =
               api(:get, "/v1/feedback/feature-requests", ctx.a, ctx.editor_token) |> data(200)

      assert id == request.id

      assert %{"error" => "missing_permission"} =
               api(:patch, "/v1/feedback/feature-requests/#{id}", ctx.a, ctx.editor_token, %{status: "planned"})
               |> json_response(403)

      assert %{"status" => "planned", "summary" => "Wanted"} =
               api(:patch, "/v1/feedback/feature-requests/#{id}", ctx.a, ctx.admin_token, %{status: "planned"})
               |> data(200)

      assert api(:put, "/v1/feedback/feature-requests/#{id}/roadmap", ctx.a, ctx.admin_token, %{
               status: "planned",
               targetVersion: "3.0"
             })
             |> json_response(200)

      assert %{"roadmap" => %{"targetVersion" => "3.0", "roadmapStatus" => "planned"}} =
               api(:get, "/v1/feedback/feature-requests/#{id}", ctx.a, ctx.viewer_token) |> data(200)

      assert [%{"id" => ^id}] =
               api(:get, "/v1/feedback/feature-requests?state=planned", ctx.a, ctx.viewer_token) |> data(200)

      assert api(:get, "/v1/feedback/feature-requests?state=shipped", ctx.a, ctx.viewer_token) |> data(200) == []

      assert %{"number" => 7} =
               api(:post, "/v1/feedback/feature-requests/#{id}/github-issue", ctx.a, ctx.admin_token) |> data(200)

      assert api(:get, "/v1/feedback/feature-requests/#{id}", ctx.b, ctx.b_token) |> json_response(404)
    end
  end

  describe "automation and detection settings (admins)" do
    test "watchlists, outages, guardrails and store expectations", ctx do
      watch = %{appId: ctx.app.id, topic: "Login", keywords: ["login", "sign in"], severity: "critical"}
      %{"id" => watch_id} = api(:post, "/v1/intelligence/watchlists", ctx.a, ctx.admin_token, watch) |> data(201)

      assert api(:put, "/v1/intelligence/watchlists/#{watch_id}", ctx.a, ctx.admin_token, %{
               watch
               | topic: "Sign-in",
                 keywords: ["sign in"]
             })
             |> json_response(200)

      assert api(:put, "/v1/intelligence/watchlists/nope", ctx.a, ctx.admin_token, watch) |> json_response(404)

      assert api(:post, "/v1/intelligence/watchlists", ctx.a, ctx.admin_token, %{watch | keywords: []})
             |> json_response(422)

      %{"id" => outage_id} =
        api(:post, "/v1/intelligence/outages", ctx.a, ctx.admin_token, %{appId: ctx.app.id, title: "Backend down"})
        |> data(201)

      assert api(:put, "/v1/intelligence/apps/#{ctx.app.id}/guardrails", ctx.a, ctx.admin_token, %{
               medicalClaims: true,
               refundPromises: false
             })
             |> json_response(200)

      assert api(:put, "/v1/intelligence/apps/#{ctx.app.id}/store-expectations", ctx.a, ctx.admin_token, %{
               storeClaims: "Works offline"
             })
             |> json_response(200)

      config = api(:get, "/v1/intelligence/configuration", ctx.a, ctx.admin_token) |> data(200)
      assert [%{"id" => ^watch_id, "topic" => "Sign-in", "keywords" => ["sign in"]}] = config["watchlists"]
      assert [%{"id" => ^outage_id, "status" => "active"}] = config["outages"]
      assert [%{"medicalClaims" => true, "refundPromises" => false, "guaranteePromises" => true}] = config["guardrails"]
      assert [%{"storeClaims" => "Works offline"}] = config["storeExpectations"]

      assert api(:post, "/v1/intelligence/outages/#{outage_id}/end", ctx.a, ctx.admin_token) |> json_response(200)
      assert one(ctx.a, from(o in "outage_modes", where: o.id == ^outage_id, select: o.status)) == "ended"

      assert api(:delete, "/v1/intelligence/watchlists/#{watch_id}", ctx.a, ctx.admin_token) |> json_response(200)
      assert one(ctx.a, from(w in "release_watchlists", select: count())) == 0

      # Admin pages: viewers are refused, tenant B sees nothing of A.
      assert api(:get, "/v1/intelligence/configuration", ctx.a, ctx.viewer_token) |> json_response(403)
      assert %{"outages" => []} = api(:get, "/v1/intelligence/configuration", ctx.b, ctx.b_token) |> data(200)
    end

    test "triage rules, approval rules and follow-up campaigns", ctx do
      %{"id" => rule_id} =
        api(:post, "/v1/intelligence/triage-rules", ctx.a, ctx.admin_token, %{
          name: "Urgent 1 star",
          maxRating: 1,
          priority: "urgent",
          route: "support"
        })
        |> data(201)

      assert api(:put, "/v1/intelligence/triage-rules/#{rule_id}", ctx.a, ctx.admin_token, %{
               name: "Urgent low",
               maxRating: 2,
               priority: "high"
             })
             |> json_response(200)

      assert [%{"id" => ^rule_id, "name" => "Urgent low", "maxRating" => 2, "priority" => "high"}] =
               api(:get, "/v1/intelligence/triage-rules", ctx.a, ctx.admin_token) |> data(200)

      assert api(:post, "/v1/intelligence/triage-rules", ctx.a, ctx.editor_token, %{name: "x"}) |> json_response(403)
      assert api(:delete, "/v1/intelligence/triage-rules/#{rule_id}", ctx.a, ctx.admin_token) |> json_response(200)
      assert api(:get, "/v1/intelligence/triage-rules", ctx.a, ctx.admin_token) |> data(200) == []

      %{"id" => policy_id} =
        api(:post, "/v1/intelligence/approval-rules", ctx.a, ctx.admin_token, %{
          name: "Low ratings need admin",
          maxRating: 2,
          requireAdmin: true
        })
        |> data(201)

      assert api(:put, "/v1/intelligence/approval-rules/#{policy_id}", ctx.a, ctx.admin_token, %{
               name: "Low ratings",
               maxRating: 2,
               enabled: false
             })
             |> json_response(200)

      assert [%{"id" => ^policy_id, "name" => "Low ratings", "enabled" => false}] =
               api(:get, "/v1/intelligence/approval-rules", ctx.a, ctx.admin_token) |> data(200)

      assert api(:get, "/v1/intelligence/approval-rules", ctx.b, ctx.b_token) |> data(200) == []
      assert api(:delete, "/v1/intelligence/approval-rules/#{policy_id}", ctx.a, ctx.admin_token) |> json_response(200)
      assert api(:get, "/v1/intelligence/approval-rules", ctx.a, ctx.admin_token) |> data(200) == []

      fixed = known_issue_fixture(ctx.a, ctx.app, %{status: "fixed", fixed_version: "2.0"})

      assert %{"detail" => "No already answered reviews were found for this known issue."} =
               api(:post, "/v1/intelligence/followups", ctx.a, ctx.admin_token, %{knownIssueId: fixed.id})
               |> json_response(422)

      answered = review_fixture(ctx.a, ctx.app, %{published_response_body: "We are on it."})

      create!(ctx.a, MetriOwl.Intelligence.KnownIssueReview, %{
        known_issue_id: fixed.id,
        review_id: answered.id,
        source: "manual"
      })

      %{"id" => campaign_id} =
        api(:post, "/v1/intelligence/followups", ctx.a, ctx.admin_token, %{knownIssueId: fixed.id}) |> data(201)

      assert [%{"id" => ^campaign_id, "knownIssueId" => known_id}] =
               api(:get, "/v1/intelligence/followups", ctx.a, ctx.admin_token) |> data(200)

      assert known_id == fixed.id

      open = known_issue_fixture(ctx.a, ctx.app)

      assert api(:post, "/v1/intelligence/followups", ctx.a, ctx.admin_token, %{knownIssueId: open.id})
             |> json_response(422)

      assert %{} = api(:get, "/v1/intelligence/rating-uplift", ctx.a, ctx.admin_token) |> data(200)
    end

    test "analyses, anomalies, release gates and service status", ctx do
      put_contract(MetriOwl.Insights.Processing, FakeProcessing)

      assert %{"reviews" => 4, "incidents" => 2, "escalated" => _} =
               api(:post, "/v1/intelligence/analyses/run", ctx.a, ctx.admin_token) |> data(200)

      assert api(:post, "/v1/intelligence/analyses/run", ctx.a, ctx.editor_token) |> json_response(403)

      signal =
        create!(ctx.a, MetriOwl.Intelligence.AbuseSignal, %{
          app_id: ctx.app.id,
          window_start: "2026-11-01",
          window_end: "2026-11-02",
          signal_type: "burst",
          score: 80.0,
          severity: "warning",
          summary: "Viele 1-Sterne-Bewertungen",
          evidence_json: ~s({"count":12}),
          state: "open"
        })

      assert [%{"id" => id, "evidence" => %{"count" => 12}}] =
               api(:get, "/v1/intelligence/anomalies?state=open", ctx.a, ctx.viewer_token) |> data(200)

      assert id == signal.id

      assert api(:post, "/v1/intelligence/anomalies/#{id}/state", ctx.a, ctx.admin_token, %{state: "dismissed"})
             |> json_response(200)

      assert one(ctx.a, from(s in "abuse_signals", where: s.id == ^id, select: s.state)) == "dismissed"
      assert %{"created" => _} = api(:post, "/v1/intelligence/anomalies/detect", ctx.a, ctx.admin_token) |> data(200)
      assert api(:get, "/v1/intelligence/anomalies", ctx.b, ctx.b_token) |> data(200) == []

      gate =
        create!(ctx.a, MetriOwl.Settings.ReleaseGate, %{
          app_id: ctx.app.id,
          app_version: "2.0",
          state: "warning",
          score: 42.0,
          first_seen_at: DateTime.utc_now()
        })

      assert %{"state" => "acknowledged", "acknowledgedScore" => 42.0} =
               api(:post, "/v1/intelligence/release-gates/#{gate.id}/acknowledge", ctx.a, ctx.admin_token)
               |> data(200)

      assert %{"evaluated" => _} =
               api(:post, "/v1/intelligence/release-gates/evaluate", ctx.a, ctx.admin_token) |> data(200)

      assert %{"checked" => 0} = api(:post, "/v1/intelligence/service-status/sync", ctx.a, ctx.admin_token) |> data(200)
    end
  end
end
