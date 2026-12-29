defmodule MetriOwl.Support.GitHubSyncTest do
  # Change add-github-issues-inbox, task 6.3: backfill on switching on and catching up on missed events (polling).
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.SettingsFixtures, only: [github_app_fixture: 1, github_connection_fixture: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{GitHubIssues, GithubRepo}
  alias MetriOwl.Tenancy
  alias MetriOwl.Workers.SupportGitHubSync

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{github_repo: "acme/app-public"})
    github_app_fixture(tenant)
    %{tenant: tenant, app: app}
  end

  defp raw_issue(id, attrs \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "number" => id - 1000,
        "title" => "Issue #{id}",
        "body" => "Body #{id}",
        "state" => "open",
        "labels" => [],
        "user" => %{"login" => "user#{id}", "id" => id},
        "created_at" => "2026-12-01T10:00:00Z",
        "updated_at" => "2026-12-01T10:00:00Z"
      },
      attrs
    )
  end

  defp raw_comment(id, issue_number, created \\ "2026-12-01T11:00:00Z") do
    %{
      "id" => id,
      "body" => "Comment #{id}",
      "user" => %{"login" => "someone", "id" => 5},
      "created_at" => created,
      "updated_at" => created,
      "issue_url" => "https://api.github.com/repos/acme/app-public/issues/#{issue_number}"
    }
  end

  # GitHub stub: installation token plus the given routes (`{path, query_matcher} => body`).
  defp stub(test_pid, routes) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      query = URI.decode_query(conn.query_string)
      send(test_pid, {:github, conn.method, conn.request_path, query})

      case {conn.method, conn.request_path} do
        {"GET", "/repos/acme/app-public/installation"} ->
          Req.Test.json(conn, %{"id" => 1})

        {"POST", "/app/installations/1/access_tokens"} ->
          Req.Test.json(conn, %{"token" => "ghs_install", "expires_at" => "2099-01-01T00:00:00Z"})

        {"GET", path} ->
          Req.Test.json(conn, routes.(path, query))
      end
    end)
  end

  defp count(tenant, sql), do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!(sql) |> SQL.rows() end) |> length()

  defp repo_row(tenant),
    do: GithubRepo |> Ash.read!(Tenancy.system_opts(tenant.id)) |> hd()

  test "switching on takes over the 3 open issues with their comments, no pull requests, no notifications", ctx do
    %{tenant: tenant, app: app} = ctx
    admin = member_actor(tenant, "admin")

    issues = [
      raw_issue(1001),
      raw_issue(1002),
      raw_issue(1003),
      raw_issue(1004, %{"pull_request" => %{}}),
      raw_issue(1005, %{"pull_request" => %{}})
    ]

    stub(self(), fn
      "/repos/acme/app-public/issues", %{"state" => "open"} -> issues
      "/repos/acme/app-public/issues/1/comments", _ -> [raw_comment(1, 1), raw_comment(2, 1, "2026-12-01T12:00:00Z")]
      "/repos/acme/app-public/issues/" <> _, _ -> []
    end)

    assert {:ok, _} = GitHubIssues.set_repo(admin, app.id, "acme/app-public", true)
    assert_enqueued(worker: SupportGitHubSync, args: %{tenant_id: tenant.id})
    assert %{more: false} = GitHubIssues.sync_tenant(tenant.id)

    assert count(tenant, "SELECT id FROM support_conversations WHERE channel = 'github'") == 3
    assert count(tenant, "SELECT id FROM support_messages") == 5
    assert count(tenant, "SELECT id FROM notifications WHERE type = 'support_message'") == 0
    assert %{backfill_complete: true, synced_at: %DateTime{}} = repo_row(tenant)

    # all taken over conversations are unread
    assert length(MetriOwl.Support.Inbox.list(admin, %{"unread" => "true"})) == 3

    assert [_] =
             MetriOwl.Support.Inbox.list(admin, %{"channel" => "github"})
             |> Enum.filter(&(&1.conversation.github_issue_number == 1))
  end

  test "switching off and on again creates no duplicates", ctx do
    %{tenant: tenant, app: app} = ctx
    admin = member_actor(tenant, "admin")

    stub(self(), fn
      "/repos/acme/app-public/issues", %{"state" => "open"} -> [raw_issue(1001)]
      _, _ -> []
    end)

    {:ok, _} = GitHubIssues.set_repo(admin, app.id, "acme/app-public", true)
    GitHubIssues.sync_tenant(tenant.id)
    {:ok, _} = GitHubIssues.set_repo(admin, app.id, "acme/app-public", false)

    repo_row(tenant)
    |> Ash.Changeset.for_update(:update, %{backfill_complete: false, backfill_page: 1})
    |> Ash.update!(Tenancy.system_opts(tenant.id))

    {:ok, _} = GitHubIssues.set_repo(admin, app.id, "acme/app-public", true)
    GitHubIssues.sync_tenant(tenant.id)

    assert count(tenant, "SELECT id FROM support_conversations") == 1
    assert count(tenant, "SELECT id FROM support_messages") == 1
  end

  test "a missed comment is caught up; unknown closed issues are skipped; the cursor overlaps 5 minutes", ctx do
    %{tenant: tenant, app: app} = ctx
    synced = ~U[2026-12-05 10:00:00.000000Z]
    github_repo_fixture(tenant, app, %{repo: "acme/app-public", backfill_complete: true, synced_at: synced})
    conversation = github_conversation_fixture(tenant, app, %{github_issue_id: 1001, github_issue_number: 1})
    message_fixture(tenant, conversation, %{external_id: "issue:1001", created_at: ~U[2026-12-01 10:00:00Z]})

    stub(self(), fn
      "/repos/acme/app-public/issues", %{"state" => "all"} -> [raw_issue(1009, %{"state" => "closed"})]
      "/repos/acme/app-public/issues/comments", _ -> [raw_comment(77, 1, "2026-12-05T10:30:00Z"), raw_comment(78, 9)]
    end)

    assert %{more: false} = GitHubIssues.sync_tenant(tenant.id)
    assert_received {:github, "GET", "/repos/acme/app-public/issues", %{"since" => "2026-12-05T09:55:00.000000Z"}}
    assert count(tenant, "SELECT id FROM support_messages WHERE external_id = 'comment:77'") == 1
    assert count(tenant, "SELECT id FROM support_conversations") == 1
    assert count(tenant, "SELECT id FROM notifications WHERE type = 'support_message'") > 0
    assert DateTime.compare(repo_row(tenant).synced_at, synced) == :gt

    # a second run over the same span adds nothing
    GitHubIssues.sync_tenant(tenant.id)
    assert count(tenant, "SELECT id FROM support_messages") == 2
  end

  test "a pass turns comments a member wrote before connecting the account into team messages", ctx do
    %{tenant: tenant, app: app} = ctx
    github_repo_fixture(tenant, app, %{repo: "acme/app-public"})

    stub(self(), fn
      "/repos/acme/app-public/issues", %{"state" => "open"} -> [raw_issue(1001)]
      "/repos/acme/app-public/issues/1/comments", _ -> [raw_comment(9001, 1)]
      _path, _query -> []
    end)

    kinds = "SELECT author_kind FROM support_messages WHERE external_id = 'comment:9001' AND author_kind = 'team'"
    GitHubIssues.sync_tenant(tenant.id)
    assert count(tenant, kinds) == 0

    github_connection_fixture(tenant, user_fixture(tenant, %{role: "editor"}), %{login: "someone", github_user_id: 5})
    GitHubIssues.sync_tenant(tenant.id)
    assert count(tenant, kinds) == 1
    assert count(tenant, "SELECT id FROM support_conversations WHERE status = 'waiting_for_user'") == 1
    assert count(tenant, "SELECT id FROM notifications") == 0
  end

  test "a GitHub error is kept on the repository in both languages", ctx do
    %{tenant: tenant, app: app} = ctx
    github_repo_fixture(tenant, app, %{repo: "acme/app-public", backfill_complete: true})
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 404, "secret upstream") end)

    GitHubIssues.sync_tenant(tenant.id)
    [entry] = GitHubIssues.repos(member_actor(tenant, "admin"), app.id)
    assert %MetriOwl.UserError{de: de, en: en} = entry.last_error
    refute en =~ "secret upstream"
    assert de != en
  end

  test "the worker snoozes while a backfill has more pages", ctx do
    %{tenant: tenant, app: app} = ctx
    github_repo_fixture(tenant, app, %{repo: "acme/app-public"})
    page = for id <- 1..100, do: raw_issue(10_000 + id, %{"number" => id})

    stub(self(), fn
      "/repos/acme/app-public/issues", %{"page" => p} when p in ["1", "2", "3"] -> page
      "/repos/acme/app-public/issues", _ -> []
      _, _ -> []
    end)

    assert {:snooze, 15} = perform_job(SupportGitHubSync, %{tenant_id: tenant.id})
    assert %{backfill_complete: false, backfill_page: 4} = repo_row(tenant)
    assert :ok = perform_job(SupportGitHubSync, %{tenant_id: tenant.id})
    assert %{backfill_complete: true} = repo_row(tenant)
    assert count(tenant, "SELECT id FROM support_conversations") == 100
  end

  test "a repository switched on while a pass runs gets its own pass right after", ctx do
    %{tenant: tenant, app: app} = ctx
    github_repo_fixture(tenant, app, %{repo: "acme/app-public"})
    other = app_fixture(tenant, %{github_repo: "acme/other-public"})
    test_pid = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/repos/" <> rest} when rest in ["acme/app-public/installation", "acme/other-public/installation"] ->
          Req.Test.json(conn, %{"id" => 1})

        {"POST", "/app/installations/1/access_tokens"} ->
          Req.Test.json(conn, %{"token" => "ghs_install", "expires_at" => "2099-01-01T00:00:00Z"})

        {"GET", "/repos/acme/app-public/issues"} ->
          # the other repository is switched on while this pass is busy with the first one
          if Process.get(:switched) != true do
            Process.put(:switched, true)
            github_repo_fixture(tenant, other, %{repo: "acme/other-public"})
          end

          Req.Test.json(conn, [])

        {"GET", path} ->
          send(test_pid, {:github, path})
          Req.Test.json(conn, [])
      end
    end)

    assert %{repos: 1, more: true} = GitHubIssues.sync_tenant(tenant.id)
    refute_received {:github, "/repos/acme/other-public/issues"}

    assert %{repos: 2, more: false} = GitHubIssues.sync_tenant(tenant.id)
    assert_received {:github, "/repos/acme/other-public/issues"}

    assert GithubRepo |> Ash.read!(Tenancy.system_opts(tenant.id)) |> Enum.all?(& &1.backfill_complete)
  end
end
