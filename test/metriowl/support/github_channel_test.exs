defmodule MetriOwl.Support.GitHubChannelTest do
  # Change add-github-issues-inbox, tasks 6.1, 6.2 and 6.4: conversations from issues, comments, edits, deletions,
  # status in both directions, read state, notifications and the feedback hub.
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.SettingsFixtures, only: [github_connection_fixture: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Conversation, Events, GitHubChannel, GitHubIssues, Inbox, Message}
  alias MetriOwl.Tenancy
  alias MetriOwl.Workers.SupportGitHubEvent

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{github_repo: "acme/app-public"})
    github_repo_fixture(tenant, app, %{repo: "acme/app-public", backfill_complete: true})
    %{tenant: tenant, app: app}
  end

  defp issue(attrs \\ %{}) do
    Map.merge(
      %{
        "id" => 501,
        "number" => 7,
        "title" => "Crash on start",
        "body" => "It crashes",
        "state" => "open",
        "labels" => ["bug"],
        "user" => %{"login" => "octo", "id" => 1},
        "created_at" => "2026-12-01T10:00:00Z",
        "updated_at" => "2026-12-01T10:00:00Z"
      },
      attrs
    )
  end

  defp comment(attrs) do
    Map.merge(
      %{
        "id" => 9001,
        "body" => "Still broken",
        "user" => %{"login" => "octo", "id" => 1},
        "created_at" => "2026-12-01T11:00:00Z",
        "updated_at" => "2026-12-01T11:00:00Z"
      },
      attrs
    )
  end

  defp run(tenant, event, action, issue, comment \\ nil, repo \\ "acme/app-public") do
    args = %{
      "tenant_id" => tenant.id,
      "delivery" => Ecto.UUID.generate(),
      "event" => event,
      "action" => action,
      "repo" => repo,
      "issue" => issue,
      "comment" => comment
    }

    perform_job(SupportGitHubEvent, args)
  end

  defp conversation(tenant), do: GitHubChannel.conversation_for(tenant.id, 501)

  defp messages(tenant, conversation) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, Tenancy.system_opts(tenant.id))
    |> Ash.read!()
    |> Enum.filter(&(&1.conversation_id == conversation.id))
    |> Enum.sort_by(& &1.created_at, DateTime)
  end

  defp rows(tenant, sql), do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!(sql) |> SQL.rows() end)
  defp notifications(tenant), do: rows(tenant, "SELECT body FROM notifications WHERE type = 'support_message'")

  defp unread?(actor, conversation) do
    actor |> Inbox.list(%{"unread" => "true"}) |> Enum.any?(&(&1.conversation.id == conversation.id))
  end

  describe "conversation from an issue" do
    test "a new issue with label bug: subject, reference, label, author, category, unread, notification", ctx do
      %{tenant: tenant, app: app} = ctx
      viewer = member_actor(tenant, "viewer")
      Events.subscribe(tenant.id, [app.id])

      assert :ok = run(tenant, "issues", "opened", issue())
      conversation = conversation(tenant)
      assert %Conversation{channel: "github", category: "bug", status: "open", subject: "Crash on start"} = conversation
      assert conversation.github_repo == "acme/app-public"
      assert conversation.github_issue_number == 7
      assert conversation.github_labels == ["bug"]
      assert conversation.github_author == "octo"
      assert is_nil(conversation.installation_ref)

      assert [first] = messages(tenant, conversation)
      assert first.body == "It crashes" and first.author_kind == "user" and first.external_author == "octo"
      assert first.external_id == "issue:501"
      assert first.created_at == ~U[2026-12-01 10:00:00.000000Z]

      id = conversation.id
      assert_receive {:support_event, %{type: :conversation_created, conversation_id: ^id}}
      assert unread?(viewer, conversation)
      assert [%{"body" => body} | _] = notifications(tenant)
      assert body =~ "/support/#{id}"

      # the feedback hub gets an entry in the built-in source support_github
      [item] = rows(tenant, "SELECT f.id, s.kind FROM feedback_items f JOIN feedback_sources s ON s.id = f.source_id")
      assert item["kind"] == "support_github"
      assert conversation.feedback_item_id == item["id"]
    end

    test "categories follow the labels" do
      assert GitHubChannel.category(["enhancement"]) == "idea"
      assert GitHubChannel.category(["Feature"]) == "idea"
      assert GitHubChannel.category(["question"]) == "question"
      assert GitHubChannel.category(["documentation"]) == "problem"
      assert GitHubChannel.category([]) == "problem"
    end

    test "title, text and labels follow edits; an older state changes nothing", %{tenant: tenant} do
      :ok = run(tenant, "issues", "opened", issue())

      :ok =
        run(
          tenant,
          "issues",
          "edited",
          issue(%{
            "title" => "Crash v2",
            "body" => "Edited",
            "labels" => ["question"],
            "updated_at" => "2026-12-01T12:00:00Z"
          })
        )

      conversation = conversation(tenant)
      assert %{subject: "Crash v2", category: "question", github_labels: ["question"]} = conversation
      assert [%{body: "Edited"}] = messages(tenant, conversation)

      :ok = run(tenant, "issues", "edited", issue(%{"title" => "Old", "updated_at" => "2026-12-01T11:00:00Z"}))
      assert conversation(tenant).subject == "Crash v2"
    end

    test "an issue of a team member is a team message and notifies nobody", %{tenant: tenant} do
      editor = user_fixture(tenant, %{role: "editor"})
      github_connection_fixture(tenant, editor, github_user_id: 1, login: "octo")
      :ok = run(tenant, "issues", "opened", issue())
      assert [%{author_kind: "team", author_user_id: user_id}] = messages(tenant, conversation(tenant))
      assert user_id == editor.id
      assert notifications(tenant) == []
    end

    test "events of repositories that are not switched on, gone from the app, or pull requests change nothing", ctx do
      %{tenant: tenant, app: app} = ctx
      :ok = run(tenant, "issues", "opened", issue(), nil, "acme/other")
      assert is_nil(conversation(tenant))

      github_repo_fixture(tenant, app, %{repo: "acme/unlisted"})
      :ok = run(tenant, "issues", "opened", issue(), nil, "acme/unlisted")
      assert is_nil(conversation(tenant))

      :ok = run(tenant, "issue_comment", "created", issue(%{"pull_request" => %{"url" => "x"}}), comment(%{}))
      assert is_nil(conversation(tenant))
      assert notifications(tenant) == []
    end

    test "a deleted issue removes the conversation", %{tenant: tenant} do
      :ok = run(tenant, "issues", "opened", issue())
      :ok = run(tenant, "issues", "deleted", issue())
      assert is_nil(conversation(tenant))
      assert rows(tenant, "SELECT id FROM feedback_items") == []
    end
  end

  describe "comments" do
    test "new, edited, deleted; a duplicate delivery gives one message", %{tenant: tenant} do
      :ok = run(tenant, "issues", "opened", issue())
      :ok = run(tenant, "issue_comment", "created", issue(), comment(%{}))
      :ok = run(tenant, "issue_comment", "created", issue(), comment(%{}))
      conversation = conversation(tenant)
      assert [_, %{body: "Still broken", external_id: "comment:9001"}] = messages(tenant, conversation)

      :ok = run(tenant, "issue_comment", "edited", issue(), comment(%{"body" => "Fixed text"}))
      assert [_, %{body: "Fixed text"}] = messages(tenant, conversation)

      :ok = run(tenant, "issue_comment", "deleted", issue(), comment(%{}))
      assert [_] = messages(tenant, conversation)
    end

    test "a comment on an unknown open issue takes the issue over first", %{tenant: tenant} do
      :ok = run(tenant, "issue_comment", "created", issue(), comment(%{}))
      assert [%{external_id: "issue:501"}, %{external_id: "comment:9001"}] = messages(tenant, conversation(tenant))
    end

    test "a user comment reopens a waiting conversation and notifies", %{tenant: tenant} do
      :ok = run(tenant, "issues", "opened", issue())

      conversation(tenant)
      |> Ash.Changeset.for_update(:update, %{status: "waiting_for_user"})
      |> Ash.update!(Tenancy.system_opts(tenant.id))

      before = length(notifications(tenant))

      :ok = run(tenant, "issue_comment", "created", issue(), comment(%{}))
      assert conversation(tenant).status == "open"
      assert length(notifications(tenant)) > before
    end

    test "a comment of a connected member on github.com is a team message and stays read for others", %{tenant: tenant} do
      editor = user_fixture(tenant, %{role: "editor"})
      other = member_actor(tenant, "admin")
      github_connection_fixture(tenant, editor, github_user_id: 77, login: "tom-gh")
      :ok = run(tenant, "issues", "opened", issue())
      :ok = Inbox.mark_read(other, conversation(tenant).id)
      before = length(notifications(tenant))

      :ok = run(tenant, "issue_comment", "created", issue(), comment(%{"user" => %{"login" => "tom-gh", "id" => 77}}))
      conversation = conversation(tenant)

      assert [_, %{author_kind: "team", author_user_id: user_id, external_author: "tom-gh"}] =
               messages(tenant, conversation)

      assert user_id == editor.id
      assert conversation.status == "waiting_for_user"
      refute unread?(other, conversation)
      refute unread?(actor(tenant, editor), conversation)
      assert length(notifications(tenant)) == before
    end
  end

  describe "comments taken over before the account was connected" do
    setup %{tenant: tenant} do
      run(tenant, "issues", "opened", issue())
      member = user_fixture(tenant, %{role: "editor"})
      mine = %{"id" => 9002, "user" => %{"login" => "team-tom", "id" => 777}}
      %{member: member, mine: Map.put(mine, "created_at", "2026-12-01T12:00:00Z")}
    end

    test "become messages of the team; the conversation waits for the user", ctx do
      %{tenant: tenant, member: member} = ctx
      run(tenant, "issue_comment", "created", issue(), comment(%{}))
      run(tenant, "issue_comment", "created", issue(), comment(ctx.mine))
      before = conversation(tenant)
      assert before.status == "open" and is_nil(before.last_team_message_at)

      assert :ok = GitHubIssues.adopt_member_messages(tenant.id, %{"team-tom" => member.id})

      assert [{"user", nil}, {"user", nil}, {"team", id}] =
               tenant |> messages(conversation(tenant)) |> Enum.map(&{&1.author_kind, &1.author_user_id})

      assert id == member.id
      conversation = conversation(tenant)
      assert conversation.status == "waiting_for_user"
      assert DateTime.compare(conversation.last_team_message_at, ~U[2026-12-01 12:00:00Z]) == :eq
      assert conversation.last_message_at == before.last_message_at

      # The second time nothing changes, not even a status the team has set since.
      conversation
      |> Ash.Changeset.for_update(:update, %{status: "open"})
      |> Ash.update!(Tenancy.system_opts(tenant.id))

      assert :ok = GitHubIssues.adopt_member_messages(tenant.id, %{"team-tom" => member.id})
      assert %{status: "open"} = conversation(tenant)
    end

    test "a later comment of the user keeps the conversation open; other tenants stay untouched", ctx do
      %{tenant: tenant, member: member} = ctx
      run(tenant, "issue_comment", "created", issue(), comment(ctx.mine))
      run(tenant, "issue_comment", "created", issue(), comment(%{"id" => 9003, "created_at" => "2026-12-01T13:00:00Z"}))

      assert :ok = GitHubIssues.adopt_member_messages(TestTenants.b().id, %{"team-tom" => member.id})
      assert Enum.all?(messages(tenant, conversation(tenant)), &(&1.author_kind == "user"))

      assert :ok = GitHubIssues.adopt_member_messages(tenant.id, %{"team-tom" => member.id})
      assert ["user", "team", "user"] = tenant |> messages(conversation(tenant)) |> Enum.map(& &1.author_kind)
      assert %{status: "open"} = conversation(tenant)
    end
  end

  describe "status in both directions" do
    test "closed on GitHub resolves; reopened opens and is unread again", %{tenant: tenant} do
      admin = member_actor(tenant, "admin")
      :ok = run(tenant, "issues", "opened", issue())
      :ok = Inbox.mark_read(admin, conversation(tenant).id)
      refute unread?(admin, conversation(tenant))

      :ok = run(tenant, "issues", "closed", issue(%{"state" => "closed", "updated_at" => "2026-12-02T10:00:00Z"}))
      assert %{status: "resolved", github_state: "closed"} = conversation(tenant)

      :ok = run(tenant, "issues", "reopened", issue(%{"state" => "open", "updated_at" => "2026-12-03T10:00:00Z"}))
      conversation = conversation(tenant)
      assert %{status: "open", github_state: "open"} = conversation
      assert unread?(admin, conversation)
    end

    test "a comment on a closed issue keeps resolved but is unread and notifies", %{tenant: tenant} do
      admin = member_actor(tenant, "admin")
      :ok = run(tenant, "issues", "opened", issue())
      :ok = run(tenant, "issues", "closed", issue(%{"state" => "closed", "updated_at" => "2026-12-02T10:00:00Z"}))
      :ok = Inbox.mark_read(admin, conversation(tenant).id)
      before = length(notifications(tenant))

      :ok =
        run(
          tenant,
          "issue_comment",
          "created",
          issue(%{"state" => "closed"}),
          comment(%{"created_at" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 60, :second))})
        )

      conversation = conversation(tenant)
      assert conversation.status == "resolved"
      assert unread?(admin, conversation)
      assert length(notifications(tenant)) > before
    end

    test "an unknown closed issue is not taken over by a later event", %{tenant: tenant} do
      :ok = run(tenant, "issues", "labeled", issue(%{"state" => "closed"}))
      assert is_nil(conversation(tenant))
    end
  end

  describe "feedback hub" do
    test "a source that already polls the repository keeps the only entry", ctx do
      %{tenant: tenant, app: app} = ctx

      {:ok, source} =
        MetriOwl.Intelligence.FeedbackSource
        |> Ash.Changeset.for_create(:create, %{
          app_id: app.id,
          name: "GitHub",
          kind: "github_discussions",
          enabled: true,
          endpoint_encrypted:
            MetriOwl.Crypto.encrypt_secret(tenant.id, "https://api.github.com/repos/acme/app-public/issues"),
          github_backfill_page: 1,
          github_backfill_complete: false
        })
        |> Ash.create(Tenancy.system_opts(tenant.id))

      {:ok, item} =
        MetriOwl.Intelligence.FeedbackItem
        |> Ash.Changeset.for_create(:create, %{
          source_id: source.id,
          app_id: app.id,
          external_id: "github:501",
          body: "x",
          status: "new"
        })
        |> Ash.create(Tenancy.system_opts(tenant.id))

      :ok = run(tenant, "issues", "opened", issue())
      assert conversation(tenant).feedback_item_id == item.id
      assert [_] = rows(tenant, "SELECT id FROM feedback_items")
    end
  end

  test "enqueue_event keeps only the fields of an event and skips foreign repositories", %{tenant: tenant} do
    payload = %{"action" => "opened", "repository" => %{"full_name" => "acme/app-public"}, "issue" => issue()}
    assert :ok = GitHubIssues.enqueue_event(tenant.id, "issues", "d-1", payload)
    assert :ignored = GitHubIssues.enqueue_event(tenant.id, "push", "d-2", payload)

    assert :ignored =
             GitHubIssues.enqueue_event(tenant.id, "issues", "d-3", put_in(payload, ["repository", "full_name"], "x/y"))

    assert [_] = all_enqueued(worker: SupportGitHubEvent)
  end
end
