defmodule MetriOwl.Intelligence.ProductIntelligenceTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.IntelligenceFixtures

  alias MetriOwl.Intelligence.{Incident, KnownIssue, ProductIntelligence, Util}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant, %{name: "Alpha"}), opts: MetriOwl.Tenancy.system_opts(tenant.id)}
  end

  defp seeded_label(tenant, slug) do
    tenant.id
    |> MetriOwl.Tenancy.system_opts()
    |> then(&Ash.read!(MetriOwl.AI.ReviewLabel, &1))
    |> Enum.find(&(&1.slug == slug))
  end

  defp negative_reviews(tenant, app, label, n, attrs) do
    for _ <- 1..n do
      review = review_fixture(tenant, app, Map.merge(%{rating: 1, apple_created_at: days_ago(1)}, attrs))
      assign_label(tenant, review, label)
      review
    end
  end

  describe "detect_incidents (detectProductIncidents)" do
    test "groups ≥3 negative labelled reviews per app/label/version, severity and German summary", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      crash = label_fixture(tenant, %{name: "Absturz", slug: "crash-x"})
      praise = seeded_label(tenant, "praise")
      negative_reviews(tenant, app, crash, 3, %{rating: 2, app_version: "4.0.0"})
      negative_reviews(tenant, app, praise, 3, %{rating: 1})
      # Older than 7 days and 4★ reviews are ignored.
      negative_reviews(tenant, app, crash, 2, %{app_version: "4.0.0", apple_created_at: days_ago(9)})
      negative_reviews(tenant, app, crash, 2, %{rating: 4, app_version: "4.0.0"})

      assert %{created: 1, updated: 0} = ProductIntelligence.detect_incidents(tenant.id)
      assert [incident] = Ash.read!(Incident, opts)
      assert incident.incident_key == "#{app.id}:#{crash.id}:4.0.0"
      assert incident.title == "Absturz · Version 4.0.0"
      assert incident.severity == "warning"
      assert incident.review_count == 3
      assert incident.summary == "3 negative Reviews in den letzten 7 Tagen · Ø 2,00 Sterne · Version 4.0.0."

      negative_reviews(tenant, app, crash, 2, %{rating: 1, app_version: "4.0.0"})
      assert %{created: 0, updated: 1} = ProductIntelligence.detect_incidents(tenant.id)
      assert [%{severity: "critical", review_count: 5}] = Ash.read!(Incident, opts)

      assert Util.one(tenant.id, from(l in "audit_logs", where: l.event == "incident.detected", select: count())) == 1
    end

    test "unmapped versions and an average ≤1.8 are critical", %{tenant: tenant, app: app, opts: opts} do
      label = label_fixture(tenant)
      negative_reviews(tenant, app, label, 3, %{rating: 1})
      ProductIntelligence.detect_incidents(tenant.id)
      assert [%{severity: "critical", summary: summary}] = Ash.read!(Incident, opts)
      assert summary =~ " · Version noch nicht zugeordnet."
    end
  end

  describe "known issues" do
    test "create validates app and title, update keeps missing keys and sets resolved_at", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      actor = admin_actor(tenant)

      assert {:error, %MetriOwl.UserError{en: "Known issue title is missing."}} =
               ProductIntelligence.create_known_issue(tenant.id, %{app_id: app.id, title: " "}, actor)

      assert {:error, %MetriOwl.UserError{en: "App not found."}} =
               ProductIntelligence.create_known_issue(tenant.id, %{app_id: "missing", title: "x"}, actor)

      {:ok, id} =
        ProductIntelligence.create_known_issue(
          tenant.id,
          %{app_id: app.id, title: " Login ", status: "bogus", severity: "bogus", description: " Facts "},
          actor
        )

      assert %{title: "Login", status: "investigating", severity: "warning", description: "Facts"} =
               Ash.get!(KnownIssue, id, opts)

      :ok = ProductIntelligence.update_known_issue(tenant.id, id, %{status: "fixed", fixed_version: "2.0"}, actor)
      issue = Ash.get!(KnownIssue, id, opts)
      assert %{status: "fixed", fixed_version: "2.0", description: "Facts", title: "Login"} = issue
      assert issue.resolved_at

      context = ProductIntelligence.known_issue_context(tenant.id, app.id, "2.0")
      assert context =~ "MetriOwl known-issue register"
      assert context =~ "- Login; status=fixed; severity=warning; fixed in=2.0; facts=Facts"
      assert ProductIntelligence.known_issue_context(tenant.id, "other-app") == ""
    end

    test "promote creates a known issue once and sets the incident to monitoring", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      incident =
        incident_fixture(tenant, app, %{
          github_issue_number: 7,
          github_issue_url: "https://github.com/o/r/issues/7",
          github_state: "open"
        })

      actor = admin_actor(tenant)

      {:ok, known_id} = ProductIntelligence.promote_incident(tenant.id, incident.id, actor)
      assert {:ok, ^known_id} = ProductIntelligence.promote_incident(tenant.id, incident.id, actor)
      assert %{status: "monitoring", known_issue_id: ^known_id} = Ash.get!(Incident, incident.id, opts)
      assert %{github_issue_number: 7, response_guidance: guidance} = Ash.get!(KnownIssue, known_id, opts)
      assert guidance =~ "without promising a release date"
    end
  end

  describe "GitHub" do
    setup %{tenant: tenant, app: app} do
      app_repository_fixture(tenant, app, %{
        repo: "acme/app",
        is_default: true,
        token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "pat-test")
      })

      %{app: app}
    end

    test "create issue for an incident (once) with the app PAT fallback", %{tenant: tenant, app: app, opts: opts} do
      incident = incident_fixture(tenant, app, %{title: "Crash", severity: "critical"})
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:github, conn.method, conn.request_path, Plug.Conn.get_req_header(conn, "authorization"), body})
        Req.Test.json(conn, %{number: 42, html_url: "https://github.com/acme/app/issues/42", state: "open"})
      end)

      assert {:ok, %{number: 42}} =
               ProductIntelligence.create_github_issue(tenant.id, :incident, incident.id, admin_actor(tenant))

      assert_receive {:github, "POST", "/repos/acme/app/issues", ["Bearer pat-test"], body}
      assert %{"title" => "[MetriOwl Incident] Crash", "body" => issue_body} = Jason.decode!(body)
      assert issue_body =~ "Severity: critical"

      assert %{github_issue_number: 42, github_state: "open"} = Ash.get!(Incident, incident.id, opts)

      assert {:ok, %{number: 42}} =
               ProductIntelligence.create_github_issue(tenant.id, :incident, incident.id, admin_actor(tenant))

      refute_receive {:github, _, _, _, _}
    end

    test "issue in a chosen repository of the app; the sync keeps using it after the default changes", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      server =
        app_repository_fixture(tenant, app, %{
          repo: "acme/server",
          role: "server",
          token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "pat-server")
        })

      incident = incident_fixture(tenant, app, %{title: "API down"})
      known = known_issue_fixture(tenant, app, %{github_issue_number: 5, github_state: "open"})
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        send(test_pid, {:github, conn.method, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")})
        Req.Test.json(conn, %{number: 11, html_url: "https://github.com/acme/server/issues/11", state: "open"})
      end)

      assert {:ok, %{number: 11, repo: "acme/server"}} =
               ProductIntelligence.create_github_issue(
                 tenant.id,
                 :incident,
                 incident.id,
                 admin_actor(tenant),
                 "acme/server"
               )

      assert_receive {:github, "POST", "/repos/acme/server/issues", ["Bearer pat-server"]}
      assert %{github_repo: "acme/server", github_issue_number: 11} = Ash.get!(Incident, incident.id, opts)

      # The server repository becomes the default: the older known issue (stored without a repository, like rows
      # before the update) is still checked in the repository it was synced with first.
      assert %{checked: 1} = ProductIntelligence.sync_github_states(tenant.id)
      assert_receive {:github, "GET", "/repos/acme/app/issues/5", ["Bearer pat-test"]}
      assert %{github_repo: "acme/app"} = Ash.get!(KnownIssue, known.id, opts)

      {:ok, _} = MetriOwl.Reviews.Repositories.update(admin_actor(tenant), server.id, %{"isDefault" => true})
      assert MetriOwl.Reviews.Repositories.default_repo(tenant.id, app.id) == "acme/server"

      Util.update_all(tenant.id, from(k in "known_issues", where: k.id == ^known.id), github_synced_at: nil)
      Util.update_all(tenant.id, from(i in "incidents", where: i.id == ^incident.id), github_synced_at: nil)
      assert %{checked: 2} = ProductIntelligence.sync_github_states(tenant.id)
      assert_receive {:github, "GET", "/repos/acme/app/issues/5", _}
      assert_receive {:github, "GET", "/repos/acme/server/issues/11", ["Bearer pat-server"]}
    end

    test "missing repository and upstream errors are user errors", %{tenant: tenant, app: app, opts: opts} do
      issue = known_issue_fixture(tenant, app)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{message: "Not Found"})
      end)

      assert {:error, %MetriOwl.UserError{en: en}} =
               ProductIntelligence.create_github_issue(tenant.id, :known_issue, issue.id, admin_actor(tenant))

      assert en == "GitHub request failed (HTTP 404): Not Found"

      assert {:error, %MetriOwl.UserError{en: "The repository other/repo does not belong to this app."}} =
               ProductIntelligence.create_github_issue(
                 tenant.id,
                 :known_issue,
                 issue.id,
                 admin_actor(tenant),
                 "other/repo"
               )

      MetriOwl.Reviews.AppRepository |> Ash.read!(opts) |> Enum.each(&Ash.destroy!(&1, opts))

      assert {:error, %MetriOwl.UserError{en: "No valid GitHub repository is configured for this app."}} =
               ProductIntelligence.create_github_issue(tenant.id, :known_issue, issue.id, admin_actor(tenant))
    end

    test "state sync only reacts to GitHub transitions and keeps manual status otherwise", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      open_incident =
        incident_fixture(tenant, app, %{github_issue_number: 1, github_state: "open", status: "open"})

      manual =
        incident_fixture(tenant, app, %{
          github_issue_number: 2,
          github_state: "open",
          status: "resolved",
          resolved_at: DateTime.utc_now()
        })

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        state = if conn.request_path =~ "/issues/1", do: "closed", else: "open"
        Req.Test.json(conn, %{state: state, number: 1})
      end)

      assert %{checked: 2, changed: 1, failed: 0} = ProductIntelligence.sync_github_states(tenant.id)
      assert %{status: "resolved", github_state: "closed"} = Ash.get!(Incident, open_incident.id, opts)
      # Resolved in MetriOwl while the GitHub issue stays open: not reverted.
      assert %{status: "resolved"} = Ash.get!(Incident, manual.id, opts)

      # Synced just now: not due again.
      assert %{checked: 0} = ProductIntelligence.sync_github_states(tenant.id)

      assert Util.one(
               tenant.id,
               from(l in "audit_logs", where: l.event == "incident.github_state_changed", select: count())
             ) == 1
    end

    test "a failing state check waits for the next slot instead of calling GitHub on every pass", %{
      tenant: tenant,
      app: app,
      opts: opts
    } do
      incident = incident_fixture(tenant, app, %{github_issue_number: 7, github_state: "open", status: "open"})
      known = known_issue_fixture(tenant, app, %{github_issue_number: 8, github_state: "open"})

      feature =
        create!(tenant, MetriOwl.Intelligence.FeatureRequest, %{
          app_id: app.id,
          request_key: "dark-mode",
          title: "Dark Mode",
          github_issue_number: 9,
          github_state: "open",
          updated_at: days_ago(1)
        })

      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        send(test_pid, {:github, conn.request_path})
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{message: "Not Found"})
      end)

      assert %{checked: 0, failed: 2} = ProductIntelligence.sync_github_states(tenant.id)
      assert %{checked: 0, failed: 1} = MetriOwl.Intelligence.FeatureRequests.sync_github_states(tenant.id)
      assert_received {:github, "/repos/acme/app/issues/7"}
      assert_received {:github, "/repos/acme/app/issues/8"}
      assert_received {:github, "/repos/acme/app/issues/9"}

      # The next worker pass a minute later does not call GitHub again for the same rows.
      assert %{checked: 0, failed: 0} = ProductIntelligence.sync_github_states(tenant.id)
      assert %{checked: 0, failed: 0} = MetriOwl.Intelligence.FeatureRequests.sync_github_states(tenant.id)
      refute_received {:github, _}

      # Nothing else changed.
      assert %{status: "open", github_state: "open", github_synced_at: %DateTime{}} =
               Ash.get!(Incident, incident.id, opts)

      assert %{status: "investigating", github_state: "open"} = Ash.get!(KnownIssue, known.id, opts)

      assert %{github_state: "open", title: "Dark Mode"} =
               Ash.get!(MetriOwl.Intelligence.FeatureRequest, feature.id, opts)
    end
  end

  test "release health compares versions per platform", %{tenant: tenant, app: app} do
    for rating <- [5, 5, 4],
        do: review_fixture(tenant, app, %{rating: rating, app_version: "1.0", apple_created_at: days_ago(20)})

    for rating <- [1, 2, 2],
        do: review_fixture(tenant, app, %{rating: rating, app_version: "1.1", apple_created_at: days_ago(2)})

    [current, previous] = ProductIntelligence.release_health(tenant.id, [app.id])
    assert %{version: "1.1", previous_version: "1.0", signal: "critical", count: 3} = current
    assert_in_delta current.average_delta, -3.0, 0.001
    assert %{version: "1.0", previous_version: nil, signal: "stable"} = previous
    assert ProductIntelligence.release_health(tenant.id, []) == []
  end
end
