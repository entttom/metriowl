defmodule ReviewRelay.Settings.IntegrationsTest do
  # Ports the support-ticket and release-gate checks of src/scripts/review-regression-test.ts and covers issue sync,
  # service status, GitHub App tokens and the processing clocks (src/lib/issue-sync.ts, service-status.ts,
  # github-app.ts, extension-automation.ts).
  use ReviewRelay.DataCase, async: false

  require Ash.Query
  import ReviewRelay.SettingsFixtures

  alias ReviewRelay.Settings.{
    GithubApp,
    Integrations,
    IssueSync,
    Processing,
    ReleaseGates,
    ServiceStatus,
    SupportTickets
  }

  @endpoint "https://support.example.com/api/tickets"

  setup_all do
    warm_tenant_migrations!()
  end

  describe "support tickets" do
    test "review-regression: createSupportTicket validation error is bilingual" do
      t = TestTenants.a()

      assert {:error, %ReviewRelay.UserError{en: "Support integration not found or disabled.", de: de}} =
               Integrations.create_support_ticket(t.id, admin_actor(t), "missing-review", "missing-integration")

      assert de =~ "Support-Integration"
    end

    test "review-regression: support integration edit keeps blank secrets, clear flags remove them, delete guarded by tickets" do
      t = TestTenants.a()
      actor = admin_actor(t)
      app = app_fixture(t)

      {:ok, id} =
        SupportTickets.save(t.id, actor, %{
          app_id: app.id,
          name: "Desk",
          endpoint: @endpoint,
          token: "secret-token",
          status_url_template: @endpoint <> "/{id}"
        })

      {:ok, ^id} =
        SupportTickets.save(t.id, actor, %{id: id, app_id: app.id, name: "Desk renamed", endpoint: "", token: ""})

      row = Ash.get!(ReviewRelay.Settings.SupportIntegration, id, opts(t))
      assert row.name == "Desk renamed"
      assert {:ok, @endpoint} = ReviewRelay.Crypto.decrypt_secret(t.id, row.endpoint_encrypted)
      assert {:ok, "secret-token"} = ReviewRelay.Crypto.decrypt_secret(t.id, row.token_encrypted)
      assert row.status_url_template_encrypted

      {:ok, ^id} =
        SupportTickets.save(t.id, actor, %{
          id: id,
          app_id: app.id,
          name: "Desk renamed",
          clear_token: true,
          clear_status_url_template: true
        })

      row = Ash.get!(ReviewRelay.Settings.SupportIntegration, id, opts(t))
      assert row.token_encrypted == nil and row.status_url_template_encrypted == nil

      review = review_fixture(t, app)

      ticket =
        ReviewRelay.Fixtures.create!(t, ReviewRelay.Reviews.ReviewExternalTicket, %{
          review_id: review.id,
          integration_id: id,
          external_id: "T-1"
        })

      assert {:error, %ReviewRelay.UserError{en: en}} = SupportTickets.delete(t.id, actor, id)
      assert en =~ "linked to 1 ticket(s)"
      assert Ash.get!(ReviewRelay.Reviews.ReviewExternalTicket, ticket.id, opts(t))
      Ash.destroy!(ticket, opts(t))
      assert {:ok, "Desk renamed"} = SupportTickets.delete(t.id, actor, id)
      assert {:error, _} = Ash.get(ReviewRelay.Settings.SupportIntegration, id, opts(t))

      events =
        ReviewRelay.Accounts.AuditLog
        |> Ash.Query.filter(contains(event, "support_integration."))
        |> Ash.read!(opts(t))
        |> Enum.map(& &1.event)
        |> Enum.sort()

      assert events == [
               "support_integration.created",
               "support_integration.deleted",
               "support_integration.updated",
               "support_integration.updated"
             ]
    end

    test "validation: app, name and endpoint are required; private endpoints are refused" do
      t = TestTenants.a()
      actor = admin_actor(t)
      app = app_fixture(t)

      assert {:error, %ReviewRelay.UserError{}} =
               SupportTickets.save(t.id, actor, %{app_id: app.id, name: "", endpoint: @endpoint})

      assert {:error, %ReviewRelay.UserError{}} =
               SupportTickets.save(t.id, actor, %{app_id: app.id, name: "X", endpoint: "https://127.0.0.1/x"})

      assert {:error, %ReviewRelay.UserError{}} =
               SupportTickets.save(t.id, actor, %{app_id: "nope", name: "X", endpoint: @endpoint})
    end

    test "creating a ticket posts the review and stores only http(s) URLs; sync updates the state" do
      t = TestTenants.a()
      actor = admin_actor(t)
      app = app_fixture(t)
      review = review_fixture(t, app, %{title: "Crash"})

      {:ok, id} =
        SupportTickets.save(t.id, actor, %{
          app_id: app.id,
          name: "Desk",
          endpoint: @endpoint,
          token: "tok",
          status_url_template: "https://support.example.com/tickets/{id}",
          enabled: true
        })

      stub_json(fn conn ->
        case conn.method do
          "POST" ->
            {:ok, body, _} = Plug.Conn.read_body(conn)
            payload = Jason.decode!(body)
            assert payload["source"] == "ReviewRelay"
            assert payload["review"]["title"] == "Crash"
            assert ["Bearer tok"] = Plug.Conn.get_req_header(conn, "authorization")
            {201, %{id: "T-9", url: "javascript:alert(1)", status: "open"}}

          "GET" ->
            assert conn.request_path == "/tickets/T-9"
            {200, %{status: "solved", url: "https://support.example.com/t/9"}}
        end
      end)

      assert {:ok, %{external_id: "T-9", url: nil, state: "open"}} =
               Integrations.create_support_ticket(t.id, actor, review, id)

      [ticket] = SupportTickets.for_review(t.id, review.id)
      assert ticket.integration_name == "Desk"

      # Not due before 15 minutes have passed.
      assert %{checked: 0} = SupportTickets.sync(t.id)

      ReviewRelay.Reviews.ReviewExternalTicket
      |> Ash.get!(ticket.id, opts(t))
      |> Ash.Changeset.for_update(:update, %{last_synced_at: DateTime.add(DateTime.utc_now(), -3600, :second)})
      |> Ash.update!(opts(t))

      assert %{checked: 1, changed: 1, failed: 0} = SupportTickets.sync(t.id)
      [ticket] = SupportTickets.for_review(t.id, review.id)
      assert ticket.state == "solved"
      assert ticket.external_url == "https://support.example.com/t/9"
    end
  end

  describe "release gates" do
    test "review-regression: acknowledgement baseline" do
      assert ReleaseGates.state_after_acknowledgement(%{
               existing_state: "acknowledged",
               acknowledged_score: 55,
               previous_score: 64,
               computed_state: "warning",
               score: 64
             }) == "acknowledged"

      assert ReleaseGates.state_after_acknowledgement(%{
               existing_state: "acknowledged",
               acknowledged_score: 55,
               previous_score: 64,
               computed_state: "warning",
               score: 73
             }) == "warning"

      assert ReleaseGates.state_after_acknowledgement(%{
               existing_state: "acknowledged",
               acknowledged_score: 55,
               previous_score: 64,
               computed_state: "hold",
               score: 75
             }) == "hold"
    end

    test "evaluation scores versions with >= 3 recent reviews; acknowledge only from warning/hold" do
      t = TestTenants.a()
      app = app_fixture(t)
      for _ <- 1..4, do: review_fixture(t, app, %{rating: 1, app_version: "2.0"})
      for _ <- 1..2, do: review_fixture(t, app, %{rating: 5, app_version: "1.0"})

      assert %{evaluated: 1, holds: 1} = ReleaseGates.evaluate(t.id)
      [gate] = ReleaseGates.list(t.id)
      assert gate.app_version == "2.0" and gate.state == "hold" and gate.score >= 75
      assert gate.reason =~ "100% 1-star reviews"

      actor = admin_actor(t)
      assert {:ok, acked} = ReleaseGates.acknowledge(t.id, actor, gate.id)
      assert acked.state == "acknowledged" and acked.acknowledged_score == gate.score
      assert {:error, %ReviewRelay.UserError{}} = ReleaseGates.acknowledge(t.id, actor, gate.id)
      # Hold stays hold even when acknowledged.
      assert %{holds: 1} = ReleaseGates.evaluate(t.id)
    end
  end

  describe "issue sync" do
    test "GitHub issue via PAT, title format and state sync with backoff on failure" do
      t = TestTenants.a()
      actor = admin_actor(t)
      app = app_fixture(t)
      review = review_fixture(t, app, %{rating: 2, title: "Login broken"})

      assert {:error, %ReviewRelay.UserError{}} =
               IssueSync.save(t.id, actor, %{app_id: app.id, provider: "github", name: "GH", repo: "../etc", token: "x"})

      assert {:error, %ReviewRelay.UserError{}} =
               IssueSync.save(t.id, actor, %{app_id: app.id, provider: "github", name: "GH", repo: "o/r"})

      {:ok, id} =
        IssueSync.save(t.id, actor, %{app_id: app.id, provider: "github", name: "GH", repo: "octo/app", token: "ghp_x"})

      stub_json(fn conn ->
        assert ["2026-03-10"] = Plug.Conn.get_req_header(conn, "x-github-api-version")

        case conn.method do
          "POST" ->
            {:ok, body, _} = Plug.Conn.read_body(conn)
            assert Jason.decode!(body)["title"] == "[Review 2★] Login broken"
            {201, %{id: 77, number: 12, html_url: "https://github.com/octo/app/issues/12", state: "open"}}

          "GET" ->
            {200, %{state: "closed", html_url: "https://github.com/octo/app/issues/12"}}
        end
      end)

      assert {:ok, link} = Integrations.create_issue(t.id, actor, review.id, id)
      assert link.external_key == "12" and link.state == "open"

      link
      |> Ash.Changeset.for_update(:update, %{last_synced_at: DateTime.add(DateTime.utc_now(), -3600, :second)})
      |> Ash.update!(opts(t))

      assert %{checked: 1, changed: 1, failed: 0} = IssueSync.sync(t.id)

      ReviewRelay.Settings.IssueLink
      |> Ash.get!(link.id, opts(t))
      |> Ash.Changeset.for_update(:update, %{last_synced_at: DateTime.add(DateTime.utc_now(), -3600, :second)})
      |> Ash.update!(opts(t))

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 404, "gone") end)
      assert %{failed: 1} = IssueSync.sync(t.id)
      # Backoff: the failing link got last_synced_at bumped and is not retried right away.
      assert %{checked: 0, failed: 0} = IssueSync.sync(t.id)
    end
  end

  describe "service status" do
    test "statuspage incidents are upserted and missing ones auto-resolved" do
      t = TestTenants.a()
      actor = admin_actor(t)

      {:ok, _} =
        ServiceStatus.save(t.id, actor, %{name: "Vendor", provider: "statuspage", url: "https://status.example.com"})

      stub_json(fn conn ->
        assert conn.request_path == "/api/v2/incidents/unresolved.json"

        {200,
         %{incidents: [%{id: "inc-1", name: "API down", status: "investigating", shortlink: "https://stspg.io/1"}]}}
      end)

      assert %{checked: 1, active: 1, failed: 0} = ServiceStatus.sync(t.id)
      assert [%{title: "API down", integration_name: "Vendor"}] = ServiceStatus.active_events(t.id)

      stub_json(fn _ -> {200, %{incidents: []}} end)
      assert %{checked: 1, active: 0} = ServiceStatus.sync(t.id)
      assert [] = ServiceStatus.active_events(t.id)
    end

    test "generic status object: operational means no event" do
      i = %{id: "x", name: "Svc"}
      assert [] = ServiceStatus.parse(i, %{"status" => %{"indicator" => "none"}}, "https://s")
      assert [%{state: "major"}] = ServiceStatus.parse(i, %{"status" => %{"indicator" => "major"}}, "https://s")
      assert [%{external_id: "a"}] = ServiceStatus.parse(i, [%{"id" => "a", "title" => "T"}], "https://s")
    end
  end

  describe "GitHub App" do
    test "manifest state is signed, bound to tenant + user and expires" do
      state = GithubApp.create_state("t1", "u1")
      assert GithubApp.verify_state(state, "t1", "u1")
      refute GithubApp.verify_state(state, "t2", "u1")
      refute GithubApp.verify_state(state, "t1", "u2")
      refute GithubApp.verify_state(state <> "x", "t1", "u1")
      refute GithubApp.verify_state(state, "t1", "u1", System.system_time(:millisecond) + 61 * 60_000)
      [payload, _sig] = String.split(state, ".")
      refute GithubApp.verify_state(payload <> ".forged", "t1", "u1")
    end

    test "valid_repo? rejects path traversal" do
      assert GithubApp.valid_repo?("octo/app")
      refute GithubApp.valid_repo?("../app")
      refute GithubApp.valid_repo?("octo/..")
      refute GithubApp.valid_repo?("octo")
    end

    test "installation token via RS256 JWT is cached; github_token contract" do
      t = TestTenants.a()
      key = X509.PrivateKey.new_rsa(2048)
      pem = X509.PrivateKey.to_pem(key)

      {:ok, _} =
        GithubApp.save_config(t.id, %{
          app_id: 42,
          client_id: "Iv1.abc",
          slug: "reviewrelay-test",
          name: "ReviewRelay",
          private_key_pem: pem
        })

      counter = :counters.new(1, [])

      stub_json(fn conn ->
        ["Bearer " <> jwt] = Plug.Conn.get_req_header(conn, "authorization")

        cond do
          String.ends_with?(conn.request_path, "/installation") ->
            [h, p, s] = String.split(jwt, ".")
            claims = p |> Base.url_decode64!(padding: false) |> Jason.decode!()
            assert claims["iss"] == "Iv1.abc"
            assert claims["exp"] - claims["iat"] == 600
            public = X509.PublicKey.derive(key)
            assert :public_key.verify(h <> "." <> p, :sha256, Base.url_decode64!(s, padding: false), public)
            {200, %{id: 99}}

          String.ends_with?(conn.request_path, "/access_tokens") ->
            :counters.add(counter, 1, 1)

            {201,
             %{token: "ghs_installation", expires_at: DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()}}
        end
      end)

      assert {:ok, "ghs_installation"} = Integrations.github_token(t.id, "octo", "app")
      assert {:ok, "ghs_installation"} = GithubApp.installation_token(t.id, "octo/app")
      assert :counters.get(counter, 1) == 1

      assert GithubApp.install_url(GithubApp.get_config(t.id)) ==
               "https://github.com/apps/reviewrelay-test/installations/new"
    end

    test "list_repositories merges all installations, pages through them and sorts by name" do
      t = TestTenants.a()
      assert {:error, %ReviewRelay.UserError{}} = GithubApp.list_repositories(t.id)

      pem = X509.PrivateKey.new_rsa(2048) |> X509.PrivateKey.to_pem()
      {:ok, _} = GithubApp.save_config(t.id, %{app_id: 7, client_id: "Iv1.list", slug: "rv-list", private_key_pem: pem})

      page_one = for i <- 1..100, do: %{full_name: "big-org/repo-#{String.pad_leading("#{i}", 3, "0")}", private: false}

      stub_json(fn conn ->
        ["Bearer " <> token] = Plug.Conn.get_req_header(conn, "authorization")
        query = URI.decode_query(conn.query_string)

        case {conn.method, conn.request_path, token} do
          {"GET", "/app/installations", _jwt} ->
            {200, [%{id: 1}, %{id: 2}]}

          {"POST", "/app/installations/1/access_tokens", _jwt} ->
            {201, %{token: "ghs_one"}}

          {"POST", "/app/installations/2/access_tokens", _jwt} ->
            {201, %{token: "ghs_two"}}

          {"GET", "/installation/repositories", "ghs_one"} ->
            {200,
             %{repositories: [%{full_name: "Octo/zeta", private: true}, %{full_name: "octo/alpha", private: false}]}}

          {"GET", "/installation/repositories", "ghs_two"} ->
            if query["page"] == "1",
              do: {200, %{repositories: page_one}},
              else: {200, %{repositories: [%{full_name: "big-org/zz-last", private: true}, %{full_name: "../bad"}]}}
        end
      end)

      assert {:ok, repos} = GithubApp.list_repositories(t.id)
      assert length(repos) == 103
      assert [%{full_name: "big-org/repo-001", owner: "big-org", name: "repo-001", private?: false} | _] = repos
      names = Enum.map(repos, & &1.full_name)
      assert "big-org/zz-last" in names and "octo/alpha" in names
      refute "../bad" in names
      assert List.last(repos) == %{full_name: "Octo/zeta", owner: "Octo", name: "zeta", private?: true}

      stub_json(fn _conn -> {401, %{message: "Bad credentials"}} end)
      assert {:error, %ReviewRelay.UserError{} = error} = GithubApp.list_repositories(t.id)
      assert error.en =~ "401"
    end

    test "PAT fallback and not_configured" do
      t = TestTenants.a()
      assert {:error, :not_configured} = Integrations.github_token(t.id, "octo", "none")

      app_fixture(t, %{
        github_repo: "octo/pat",
        github_token_encrypted: ReviewRelay.Crypto.encrypt_secret(t.id, "ghp_pat")
      })

      assert {:ok, "ghp_pat"} = Integrations.github_token(t.id, "octo", "pat")
    end
  end

  describe "processing clocks (extension-automation.ts)" do
    test "support tickets every pass; periodic steps only when due; clocks are returned" do
      t = TestTenants.a()
      now = 10_000_000_000

      {:ok, first} = Processing.run_tenant(t.id, %{now: now})
      assert Map.has_key?(first, :support_tickets)

      for step <- [:issues, :release_gates, :status, :backup, :restore_test, :restore_drill],
          do: assert(Map.has_key?(first, step))

      assert first.clocks.issues == now

      {:ok, second} = Processing.run_tenant(t.id, Map.put(first.clocks, :now, now + 60_000))
      assert Map.has_key?(second, :support_tickets)
      refute Map.has_key?(second, :issues)
      refute Map.has_key?(second, :backup)

      {:ok, third} = Processing.run_tenant(t.id, Map.put(second.clocks, :now, now + 11 * 60_000))
      assert Map.has_key?(third, :release_gates) and Map.has_key?(third, :status)
      refute Map.has_key?(third, :issues)
    end

    test "the worker pass passes the scheduler's due clocks (scheduler: true): only due steps run" do
      t = TestTenants.a()

      {:ok, none} = Processing.run_tenant(t.id, %{scheduler: true})
      assert Map.has_key?(none, :support_tickets)

      for step <- [:issues, :release_gates, :status, :backup, :restore_test, :restore_drill],
          do: refute(Map.has_key?(none, step))

      {:ok, due} =
        Processing.run_tenant(t.id, %{scheduler: true, release_gates: true, service_status: true, restore_check: true})

      assert Map.has_key?(due, :release_gates) and Map.has_key?(due, :status) and Map.has_key?(due, :restore_drill)
      refute Map.has_key?(due, :issues) or Map.has_key?(due, :backup) or Map.has_key?(due, :restore_test)

      {:ok, test_due} = Processing.run_tenant(t.id, %{scheduler: true, restore_test: true})
      assert Map.has_key?(test_due, :restore_test)
      refute Map.has_key?(test_due, :restore_drill)
    end

    test "extension-automation.ts clocks: restore test checked every 6 h, restore drill hourly (scheduler clocks)" do
      intervals = ReviewRelay.Workers.Scheduler.clock_intervals()
      assert intervals.restore_test == 6 * 3600
      assert intervals.restore_check == 3600
      assert intervals.external_backup == 3600
      assert intervals.release_gates == 600 and intervals.service_status == 600
      assert intervals.issue_links == 900
    end
  end
end
