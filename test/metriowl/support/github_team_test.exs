defmodule MetriOwl.Support.GitHubTeamTest do
  # Change add-github-issues-inbox, tasks 7.1-7.4: replies under the member's GitHub name, status in both directions,
  # automatic messages as the GitHub App and switched-off repositories.
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3]
  import MetriOwl.SettingsFixtures, only: [github_app_fixture: 1, github_connection_fixture: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{GitHubChannel, GitHubIssues, KnownIssues, Message, Team}
  alias MetriOwl.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{github_repo: "acme/app-public"})
    github_app_fixture(tenant)
    github_repo_fixture(tenant, app, %{repo: "acme/app-public", backfill_complete: true})
    editor = user_fixture(tenant, %{role: "editor"})
    github_connection_fixture(tenant, editor, github_user_id: 4242, login: "tom-gh")

    conversation =
      github_conversation_fixture(tenant, app, %{github_issue_id: 501, github_issue_number: 7, status: "open"})

    message_fixture(tenant, conversation, %{external_id: "issue:501", body: "It crashes"})
    %{tenant: tenant, app: app, editor: actor(tenant, editor), conversation: conversation}
  end

  # GitHub stub recording every call; `fail` maps {method, path} to a status.
  defp stub(fail \\ %{}) do
    test_pid = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      auth = conn |> Plug.Conn.get_req_header("authorization") |> List.first()
      send(test_pid, {:github, conn.method, conn.request_path, body == "" || Jason.decode!(body), auth})

      case {Map.get(fail, {conn.method, conn.request_path}), conn.method, conn.request_path} do
        {status, _, _} when is_integer(status) ->
          Plug.Conn.send_resp(conn, status, ~s({"message":"upstream secret wording"}))

        {_, "GET", "/repos/acme/app-public/installation"} ->
          Req.Test.json(conn, %{"id" => 1})

        {_, "POST", "/app/installations/1/access_tokens"} ->
          Req.Test.json(conn, %{"token" => "ghs_install", "expires_at" => "2099-01-01T00:00:00Z"})

        {_, "POST", "/repos/acme/app-public/issues/7/comments"} ->
          json = Jason.decode!(body)

          Req.Test.json(conn, %{
            "id" => 7777,
            "body" => json["body"],
            "user" => %{"login" => if(auth == "Bearer ghs_install", do: "metriowl[bot]", else: "tom-gh"), "id" => 4242},
            "created_at" => DateTime.to_iso8601(DateTime.utc_now()),
            "updated_at" => DateTime.to_iso8601(DateTime.utc_now())
          })

        {_, "PATCH", "/repos/acme/app-public/issues/7"} ->
          Req.Test.json(conn, %{"id" => 501, "number" => 7, "state" => Jason.decode!(body)["state"]})
      end
    end)
  end

  defp messages(tenant, conversation) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, Tenancy.system_opts(tenant.id))
    |> Ash.read!()
    |> Enum.filter(&(&1.conversation_id == conversation.id))
    |> Enum.sort_by(& &1.created_at, DateTime)
  end

  defp reload(tenant, conversation), do: GitHubChannel.conversation_for(tenant.id, conversation.github_issue_id)

  describe "reply" do
    test "posts under the member's account, then stores the team message; status waits for the user", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub()

      assert {:ok, %{message: message}} = Team.reply(editor, conversation.id, %{"body" => "Thanks, looking into it"})

      assert_received {:github, "POST", "/repos/acme/app-public/issues/7/comments",
                       %{"body" => "Thanks, looking into it"}, "Bearer ghu_access"}

      assert %{author_kind: "team", external_id: "comment:7777", external_author: "tom-gh"} = message
      assert message.author_user_id == editor.user_id
      assert reload(tenant, conversation).status == "waiting_for_user"
      refute_enqueued(worker: MetriOwl.Workers.SupportPush)
    end

    test "the webhook echo arriving first gives still one message", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub()
      row = GitHubChannel.enabled_repo(tenant.id, "acme/app-public")

      echo = %{
        "id" => 7777,
        "body" => "Same",
        "user" => %{"login" => "tom-gh", "id" => 4242},
        "created_at" => DateTime.to_iso8601(DateTime.utc_now())
      }

      {:ok, _} =
        GitHubChannel.upsert_comment(
          tenant.id,
          row,
          GitHubChannel.issue(%{"id" => 501, "number" => 7}),
          GitHubChannel.comment(echo)
        )

      assert {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "Same"})
      assert [_, %{external_id: "comment:7777"}] = messages(tenant, conversation)
    end

    test "with resolved: comment, then close; a refused close keeps the reply and waits", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub()
      assert {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "Fixed in 2.1", "status" => "resolved"})

      assert_received {:github, "PATCH", "/repos/acme/app-public/issues/7",
                       %{"state" => "closed", "state_reason" => "completed"}, _}

      assert %{status: "resolved", github_state: "closed"} = reload(tenant, conversation)

      other =
        github_conversation_fixture(tenant, ctx.app, %{github_issue_id: 502, github_issue_number: 7, status: "open"})

      stub(%{{"PATCH", "/repos/acme/app-public/issues/7"} => 403})
      assert {:error, %UserError{en: en}} = Team.reply(editor, other.id, %{"body" => "Done", "status" => "resolved"})
      assert en =~ "stays open"
      refute en =~ "upstream"
      assert %{status: "waiting_for_user", github_state: "open"} = reload(tenant, other)
      assert [%{external_id: "comment:7777"}] = messages(tenant, other)
    end

    test "GitHub refuses: no message, the reason in the user's words", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub(%{{"POST", "/repos/acme/app-public/issues/7/comments"} => 403})
      assert {:error, %UserError{en: en}} = Team.reply(editor, conversation.id, %{"body" => "Hello"})
      assert en =~ "locked"
      refute en =~ "upstream"
      assert [_] = messages(tenant, conversation)
    end

    test "without a connection, with images, or for a viewer it is refused; notes stay local", ctx do
      %{tenant: tenant, conversation: conversation} = ctx
      stub()
      unconnected = member_actor(tenant, "editor")
      assert {:error, %UserError{en: en}} = Team.reply(unconnected, conversation.id, %{"body" => "Hi"})
      assert en =~ "Connect your GitHub account"

      assert {:error, %UserError{}} =
               Team.reply(ctx.editor, conversation.id, %{"body" => "Hi"}, [%{data: jpeg_fixture()}])

      assert {:error, %UserError{}} = Team.reply(member_actor(tenant, "viewer"), conversation.id, %{"body" => "Hi"})

      assert {:ok, %{message: %{internal: true}}} =
               Team.reply(unconnected, conversation.id, %{"body" => "note", "internal" => "true"})

      refute_received {:github, "POST", _, _, _}
    end
  end

  describe "status" do
    test "resolved closes the issue under the member's name, reopening opens it, open/waiting stays local", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub()

      assert {:ok, %{status: "waiting_for_user"}} = Team.set_status(editor, conversation.id, "waiting_for_user")
      refute_received {:github, "PATCH", _, _, _}

      assert {:ok, %{status: "resolved", github_state: "closed"}} = Team.set_status(editor, conversation.id, "resolved")
      assert_received {:github, "PATCH", "/repos/acme/app-public/issues/7", %{"state" => "closed"}, "Bearer ghu_access"}

      assert {:ok, %{status: "open", github_state: "open"}} = Team.set_status(editor, conversation.id, "open")

      assert_received {:github, "PATCH", "/repos/acme/app-public/issues/7",
                       %{"state" => "open", "state_reason" => "reopened"}, _}

      assert reload(tenant, conversation).status == "open"
    end

    test "a refused close keeps the status", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation} = ctx
      stub(%{{"PATCH", "/repos/acme/app-public/issues/7"} => 404})
      assert {:error, %UserError{}} = Team.set_status(editor, conversation.id, "resolved")
      assert reload(tenant, conversation).status == "open"
    end
  end

  describe "switched-off repository" do
    test "replies and status changes are refused with the reason; the conversation stays readable", ctx do
      %{tenant: tenant, editor: editor, conversation: conversation, app: app} = ctx
      stub()
      admin = member_actor(tenant, "admin")
      {:ok, _} = GitHubIssues.set_repo(admin, app.id, "acme/app-public", false)

      assert {:error, %UserError{en: en}} = Team.reply(editor, conversation.id, %{"body" => "Hi"})
      assert en =~ "no longer connected"
      assert {:error, %UserError{}} = Team.set_status(editor, conversation.id, "resolved")
      assert {:ok, %{messages: [_]}} = MetriOwl.Support.Inbox.get(editor, conversation.id)
      assert {:error, :repo_off} = GitHubIssues.writable(tenant.id, reload(tenant, conversation))
    end
  end

  describe "automatic messages" do
    test "a known issue posts as the GitHub App exactly once and closes the issue", ctx do
      %{tenant: tenant, app: app, conversation: conversation} = ctx
      stub()
      issue = known_issue_fixture(tenant, app, %{status: "fixed", resolved_text: "Fixed in 2.1"})

      conversation
      |> Ash.Changeset.for_update(:update, %{known_issue_id: issue.id, close_message_on_resolve: true})
      |> Ash.update!(Tenancy.system_opts(tenant.id))

      assert %{closed: 1} = KnownIssues.reconcile(tenant.id)
      assert %{closed: 0} = KnownIssues.reconcile(tenant.id)

      assert_received {:github, "POST", "/repos/acme/app-public/issues/7/comments", %{"body" => "Fixed in 2.1"},
                       "Bearer ghs_install"}

      refute_received {:github, "POST", "/repos/acme/app-public/issues/7/comments", _, _}

      assert_received {:github, "PATCH", "/repos/acme/app-public/issues/7", %{"state" => "closed"},
                       "Bearer ghs_install"}

      assert [_, %{author_kind: "system", external_id: "comment:7777"}] = messages(tenant, conversation)
      assert %{status: "resolved", github_state: "closed"} = reload(tenant, conversation)

      # the webhook echo of the app's own comment adds nothing
      row = GitHubChannel.enabled_repo(tenant.id, "acme/app-public")

      echo = %{
        "id" => 7778,
        "body" => "Fixed in 2.1",
        "user" => %{"login" => "metriowl-test[bot]", "id" => 99, "type" => "Bot"},
        "performed_via_github_app" => %{"id" => 4711},
        "created_at" => DateTime.to_iso8601(DateTime.utc_now())
      }

      assert {:ok, :skipped} =
               GitHubChannel.upsert_comment(
                 tenant.id,
                 row,
                 GitHubChannel.issue(%{"id" => 501, "number" => 7}),
                 GitHubChannel.comment(echo)
               )
    end

    test "GitHub refusing writes nothing, so the next pass tries again", ctx do
      %{tenant: tenant, app: app, conversation: conversation} = ctx
      stub(%{{"POST", "/repos/acme/app-public/issues/7/comments"} => 500})
      issue = known_issue_fixture(tenant, app, %{status: "fixed", resolved_text: "Fixed"})

      conversation
      |> Ash.Changeset.for_update(:update, %{known_issue_id: issue.id, close_message_on_resolve: true})
      |> Ash.update!(Tenancy.system_opts(tenant.id))

      assert %{closed: 0} = KnownIssues.reconcile(tenant.id)
      assert [_] = messages(tenant, conversation)
    end
  end
end
