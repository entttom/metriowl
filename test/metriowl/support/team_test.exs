defmodule MetriOwl.Support.TeamTest do
  # Tasks 5.2-5.6, 5.8, 6.1, 6.2: what the team does with conversations, who may do it, and which side effects
  # (notification, feedback hub entry, live update) a new conversation has.
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.AI, only: [audit_events: 2]
  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Conversation, Events, Inbox, KnownIssues, Message, Settings, Storage, Team}
  alias MetriOwl.{Tenancy, UserError}

  setup do
    a = TestTenants.a()
    app = app_fixture(a)
    other_app = app_fixture(a)
    installation = installation_fixture(a, app)
    conversation = conversation_fixture(a, app, installation, %{subject: "Crash on start"})
    message_fixture(a, conversation, %{body: "The app crashes"})
    on_exit(fn -> File.rm_rf(Storage.root(a.id)) end)

    %{
      a: a,
      app: app,
      other_app: other_app,
      installation: installation,
      conversation: conversation,
      editor: member_actor(a, "editor"),
      viewer: member_actor(a, "viewer"),
      admin: member_actor(a, "admin")
    }
  end

  defp rows(tenant, sql), do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!(sql) |> SQL.rows() end)
  defp count(tenant, table), do: tenant |> rows("SELECT COUNT(*) AS n FROM #{table}") |> hd() |> Map.fetch!("n")

  defp messages(tenant, conversation) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, Tenancy.system_opts(tenant.id))
    |> Ash.read!()
    |> Enum.filter(&(&1.conversation_id == conversation.id))
    |> Enum.sort_by(& &1.created_at, DateTime)
  end

  defp reload(tenant, conversation),
    do: Ash.get!(Conversation, conversation.id, Tenancy.system_opts(tenant.id))

  describe "reply/4" do
    test "an editor replies; the status waits for the user and the timestamps move", ctx do
      %{a: a, editor: editor, conversation: conversation} = ctx
      assert {:ok, %{message: message}} = Team.reply(editor, conversation.id, %{"body" => "  Please update  "})
      assert message.author_kind == "team" and message.body == "Please update" and not message.internal

      reloaded = reload(a, conversation)
      assert reloaded.status == "waiting_for_user"
      assert %DateTime{} = reloaded.last_team_message_at
      assert [%{audit: audit}] = [%{audit: audit_events(a, "support.reply_sent")}]
      assert [_] = audit
      refute inspect(audit) =~ "Please update"
    end

    test "an internal note changes nothing else and is audited without its text", ctx do
      %{a: a, editor: editor, conversation: conversation} = ctx

      assert {:ok, %{message: %{internal: true}}} =
               Team.reply(editor, conversation.id, %{"body" => "secret thought", "internal" => "true"})

      reloaded = reload(a, conversation)
      assert reloaded.status == conversation.status
      assert is_nil(reloaded.last_team_message_at)
      assert [log] = audit_events(a, "support.note_added")
      refute inspect(log) =~ "secret thought"
    end

    test "a reply may resolve the conversation", ctx do
      assert {:ok, _} = Team.reply(ctx.editor, ctx.conversation.id, %{"body" => "Done", "status" => "resolved"})
      assert reload(ctx.a, ctx.conversation).status == "resolved"
    end

    test "a viewer cannot reply, empty and oversized texts are refused", ctx do
      assert {:error, %UserError{}} = Team.reply(ctx.viewer, ctx.conversation.id, %{"body" => "x"})
      assert {:error, %UserError{}} = Team.reply(ctx.editor, ctx.conversation.id, %{"body" => "  "})

      assert {:error, %UserError{}} =
               Team.reply(ctx.editor, ctx.conversation.id, %{"body" => String.duplicate("a", 8001)})

      assert length(messages(ctx.a, ctx.conversation)) == 1
    end

    test "images are cleaned and stored; notes cannot carry images", ctx do
      %{a: a, editor: editor, conversation: conversation} = ctx

      assert {:error, %UserError{}} =
               Team.reply(editor, conversation.id, %{"body" => "n", "internal" => "true"}, [%{data: jpeg_fixture()}])

      assert {:ok, %{message: message}} =
               Team.reply(editor, conversation.id, %{"body" => ""}, [%{data: jpeg_fixture()}, %{data: png_fixture()}])

      assert 2 = count(a, "support_attachments")
      stored = Ash.load!(message, :attachments, Tenancy.system_opts(a.id)).attachments
      for attachment <- stored, do: refute(File.read!(Storage.resolve(a.id, attachment.path) |> elem(1)) =~ "secret")
      assert {:error, %UserError{}} = Team.reply(editor, conversation.id, %{"body" => ""}, [%{data: "no image"}])
    end

    test "another tenant or an app without access is not found", ctx do
      %{a: a, conversation: conversation, app: app} = ctx
      b = TestTenants.b()
      assert {:error, %UserError{}} = Team.reply(member_actor(b, "editor"), conversation.id, %{"body" => "x"})
      limited = restricted_actor(a, "editor", [app_fixture(a)])
      assert {:error, %UserError{}} = Team.reply(limited, conversation.id, %{"body" => "x"})
      assert {:ok, _} = Team.reply(restricted_actor(a, "editor", [app]), conversation.id, %{"body" => "x"})
    end
  end

  describe "status, assignee" do
    test "set_status audits the change; viewers and invalid values fail", ctx do
      assert {:ok, %{status: "resolved"}} = Team.set_status(ctx.editor, ctx.conversation.id, "resolved")
      assert [log] = audit_events(ctx.a, "support.status_changed")
      assert inspect(log) =~ "resolved"
      assert {:error, %UserError{}} = Team.set_status(ctx.viewer, ctx.conversation.id, "open")
      assert {:error, %UserError{}} = Team.set_status(ctx.editor, ctx.conversation.id, "nonsense")
    end

    test "assign: editors with access are fine, viewers cannot be assignees", ctx do
      assert {:ok, %{assignee_id: id}} = Team.assign(ctx.editor, ctx.conversation.id, ctx.editor.user_id)
      assert id == ctx.editor.user_id
      assert {:error, %UserError{}} = Team.assign(ctx.editor, ctx.conversation.id, ctx.viewer.user_id)
      assert {:ok, %{assignee_id: nil}} = Team.assign(ctx.editor, ctx.conversation.id, "")
      assert [_, _] = audit_events(ctx.a, "support.assigned")
    end
  end

  describe "block, unblock, delete" do
    test "only admins block; blocking hides existing content and removes the feedback entry", ctx do
      %{a: a, installation: installation, conversation: conversation, editor: editor, admin: admin} = ctx
      Events.conversation_created(a.id, conversation, hd(messages(a, conversation)))
      assert 1 = count(a, "feedback_items")

      assert {:error, %UserError{}} = Team.block(editor, installation.id)
      assert {:ok, %{blocked_at: %DateTime{}}} = Team.block(admin, installation.id)

      assert Ash.read!(Conversation, Tenancy.system_opts(a.id)) == []
      assert 0 = count(a, "feedback_items")
      assert [%{installation: %{id: id}}] = Inbox.blocked(admin)
      assert id == installation.id
      assert {:error, _} = Inbox.get(admin, conversation.id)
      assert [log] = audit_events(a, "support.installation_blocked")
      refute inspect(log) =~ "crashes"

      assert {:ok, %{blocked_at: nil}} = Team.unblock(admin, installation.id)
      assert [_] = audit_events(a, "support.installation_unblocked")
      assert [%{id: id}] = Ash.read!(Conversation, Tenancy.system_opts(a.id)), "old content is visible again"
      assert id == conversation.id
      assert Inbox.blocked(admin) == []
    end

    test "delete removes messages, files and the feedback entry; only admins", ctx do
      %{a: a, conversation: conversation, editor: editor, admin: admin} = ctx
      {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "see"}, [%{data: png_fixture()}])
      Events.conversation_created(a.id, conversation, hd(messages(a, conversation)))
      conversation = reload(a, conversation)
      assert is_binary(conversation.feedback_item_id)

      assert {:error, %UserError{}} = Team.delete_conversation(editor, conversation.id)
      assert :ok = Team.delete_conversation(admin, conversation.id)
      assert 0 = count(a, "support_conversations")
      assert 0 = count(a, "support_messages")
      assert 0 = count(a, "support_attachments")
      assert 0 = count(a, "feedback_items")
      assert [_] = audit_events(a, "support.conversation_deleted")
    end
  end

  describe "events" do
    test "a visible conversation notifies members with access, creates a feedback entry and broadcasts", ctx do
      %{a: a, app: app, conversation: conversation} = ctx
      with_access = restricted_actor(a, "viewer", [app])
      without_access = restricted_actor(a, "editor", [ctx.other_app])
      Events.subscribe(a.id, [app.id])

      Events.conversation_created(a.id, conversation, hd(messages(a, conversation)))

      conversation_id = conversation.id
      assert_receive {:support_event, %{type: :conversation_created, conversation_id: ^conversation_id}}

      recipients =
        a |> rows("SELECT user_id, title, body, type FROM notifications WHERE type = 'support_message'")

      user_ids = Enum.map(recipients, & &1["user_id"])
      assert with_access.user_id in user_ids
      refute without_access.user_id in user_ids
      assert Enum.all?(recipients, &(&1["body"] =~ "/support/#{conversation.id}"))
      assert Enum.all?(recipients, &(&1["title"] =~ "Neue Support-Konversation"))

      assert [item] = rows(a, "SELECT source_id, title, metadata_json FROM feedback_items")
      assert item["title"] == "Crash on start"
      assert inspect(item["metadata_json"]) =~ "/support/#{conversation.id}"
      assert is_binary(reload(a, conversation).feedback_item_id)

      # a second run is idempotent for the group key
      before = count(a, "notifications")
      Events.conversation_created(a.id, conversation, hd(messages(a, conversation)))
      assert count(a, "notifications") == before
    end

    test "hidden content creates nothing", ctx do
      %{a: a, app: app, installation: installation} = ctx
      hidden = conversation_fixture(a, app, installation, %{hidden: true})
      message = message_fixture(a, hidden, %{hidden: true})
      Events.subscribe(a.id, [app.id])
      before = {count(a, "notifications"), count(a, "feedback_items")}

      Events.conversation_created(a.id, hidden, message)
      Events.message_received(a.id, hidden, message)
      Events.changed(a.id, hidden)

      assert before == {count(a, "notifications"), count(a, "feedback_items")}
      refute_receive {:support_event, _}
    end
  end

  describe "settings" do
    test "admins change them, the app reads them, retention is validated", ctx do
      %{a: a, app: app, admin: admin, editor: editor} = ctx

      assert :ok =
               Settings.update(admin, app.id, %{
                 "expected_response" => "few_hours",
                 "away_text_de" => "Urlaub",
                 "retention_days" => "90"
               })

      state = Settings.for_app(a.id, app.id)
      assert state.expected_response == "few_hours"
      assert Settings.retention_days(a.id) == 90
      assert {:error, %UserError{}} = Settings.update(editor, app.id, %{"expected_response" => "one_day"})
      assert {:error, %UserError{}} = Settings.update(admin, app.id, %{"retention_days" => "2"})
      assert {:error, %UserError{}} = Settings.update(admin, app.id, %{"expected_response" => "bogus"})
      assert [log] = audit_events(a, "support.settings_changed")
      refute inspect(log) =~ "Urlaub"
    end
  end

  describe "known issues" do
    test "link sends the public text once, close message on fixed, exactly once, reconcile catches missed events",
         ctx do
      %{a: a, app: app, editor: editor, conversation: conversation} = ctx

      issue =
        known_issue_fixture(a, app, %{
          public_text: "We are on it",
          resolved_text: "Fixed for you",
          status: "investigating"
        })

      assert {:ok, %{replied?: true}} =
               KnownIssues.link(editor, conversation.id, issue.id, auto_reply: true, close_message: true)

      assert {:ok, %{replied?: false}} =
               KnownIssues.link(editor, conversation.id, issue.id, auto_reply: true, close_message: true)

      assert Enum.count(messages(a, conversation), &(&1.author_kind == "system" and &1.body == "We are on it")) == 1
      assert reload(a, conversation).status == "waiting_for_user"

      assert %{closed: 0} = KnownIssues.reconcile(a.id)

      issue |> Ash.Changeset.for_update(:update, %{status: "fixed"}, Tenancy.system_opts(a.id)) |> Ash.update!()
      assert %{closed: 1} = KnownIssues.reconcile(a.id)
      assert %{closed: 0} = KnownIssues.reconcile(a.id)
      assert Enum.count(messages(a, conversation), &(&1.body == "Fixed for you")) == 1
      assert reload(a, conversation).status == "resolved"
      assert [_, _] = audit_events(a, "support.known_issue_linked")
    end

    test "without own texts the standard text in the language of the installation is used", ctx do
      %{a: a, app: app, editor: editor, conversation: conversation} = ctx
      issue = known_issue_fixture(a, app, %{status: "fixed", title: "Login loop"})
      assert {:ok, _} = KnownIssues.link(editor, conversation.id, issue.id, close_message: true)
      assert %{closed: 1} = KnownIssues.reconcile(a.id)
      assert %{body: body} = messages(a, conversation) |> List.last()
      assert body =~ "Login loop"
    end

    test "other apps, viewers and hidden conversations get nothing", ctx do
      %{a: a, app: app, other_app: other_app, editor: editor, viewer: viewer, installation: installation} = ctx
      conversation = reload(a, ctx.conversation)
      foreign = known_issue_fixture(a, other_app, %{public_text: "x"})
      assert {:error, %UserError{}} = KnownIssues.link(editor, conversation.id, foreign.id)
      own = known_issue_fixture(a, app, %{public_text: "x", status: "fixed"})
      assert {:error, %UserError{}} = KnownIssues.link(viewer, conversation.id, own.id)

      hidden =
        conversation_fixture(a, app, installation, %{
          hidden: true,
          known_issue_id: own.id,
          close_message_on_resolve: true
        })

      assert %{closed: 0} = KnownIssues.reconcile(a.id)
      assert messages(a, hidden) == []
    end

    test "the Oban job closes linked conversations of fixed issues", ctx do
      %{a: a, app: app, editor: editor, conversation: conversation} = ctx
      issue = known_issue_fixture(a, app, %{public_text: "t", resolved_text: "All good now"})
      {:ok, _} = KnownIssues.link(editor, conversation.id, issue.id, close_message: true)
      issue |> Ash.Changeset.for_update(:update, %{status: "fixed"}, Tenancy.system_opts(a.id)) |> Ash.update!()

      assert :ok = MetriOwl.Workers.SupportKnownIssues.perform(%Oban.Job{args: %{"tenant_id" => a.id}})
      assert Enum.count(messages(a, conversation), &(&1.body == "All good now")) == 1
      assert :ok = MetriOwl.Workers.SupportKnownIssues.perform(%Oban.Job{args: %{"tenant_id" => a.id}})
      assert Enum.count(messages(a, conversation), &(&1.body == "All good now")) == 1
    end

    test "unlink removes the link", ctx do
      %{a: a, app: app, editor: editor, conversation: conversation} = ctx
      issue = known_issue_fixture(a, app, %{public_text: "t"})
      {:ok, _} = KnownIssues.link(editor, conversation.id, issue.id)
      assert {:ok, %{known_issue_id: nil}} = KnownIssues.unlink(editor, conversation.id)
      assert [_] = audit_events(a, "support.known_issue_unlinked")
    end
  end

  test "inbox lists only apps the actor reaches and filters by status", ctx do
    %{a: a, app: app, installation: installation} = ctx
    conversation_fixture(a, app, installation, %{status: "resolved"})
    foreign_app = app_fixture(a)
    conversation_fixture(a, foreign_app, installation_fixture(a, foreign_app))

    limited = restricted_actor(a, "viewer", [app])
    assert length(Inbox.list(limited, %{})) == 2
    assert length(Inbox.list(limited, %{"status" => "resolved"})) == 1
    assert length(Inbox.list(ctx.admin, %{})) == 3

    assert %{"open" => 1, "resolved" => 1} =
             Map.take(Inbox.counts(limited, %{}) |> Map.new(fn {k, v} -> {to_string(k), v} end), ["open", "resolved"])

    assert Inbox.list(member_actor(TestTenants.b(), "admin"), %{}) == []
  end
end
