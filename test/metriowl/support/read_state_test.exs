defmodule MetriOwl.Support.ReadStateTest do
  # Tasks 9.4, 9.7 of `add-mobile-app-foundation` (and the support part of 10.1/10.2): the read state per team member
  # (`ConversationRead`, policies across two tenants, starting state without a data migration), search and filters of
  # `Inbox.list/3`, and `Inbox.home_summary/2`.
  use MetriOwl.DataCase, async: false

  import MetriOwl.SupportFixtures

  alias MetriOwl.Accounts.UserAppAccess
  alias MetriOwl.Support.{ConversationRead, Inbox, Storage, Team}
  alias MetriOwl.Tenancy

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    app = app_fixture(a, name: "Read App")
    other = app_fixture(a, name: "Other App")
    installation = installation_fixture(a, app)
    conversation = conversation_fixture(a, app, installation, %{subject: "Crash on start"})
    message_fixture(a, conversation, %{body: "The app crashes"})
    on_exit(fn -> File.rm_rf(Storage.root(a.id)) end)

    %{
      a: a,
      b: b,
      app: app,
      other: other,
      installation: installation,
      conversation: conversation,
      editor: member_actor(a, "editor"),
      viewer: member_actor(a, "viewer")
    }
  end

  defp unread?(actor, id), do: actor |> Inbox.get(id) |> elem(1) |> Map.fetch!(:conversation) |> Map.get(:unread)
  defp past(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)
  defp list_ids(actor, filters), do: actor |> Inbox.list(filters, 500) |> Enum.map(& &1.conversation.id)

  defp read(resource, actor, tenant),
    do: Ash.read(resource, actor: actor, tenant: Tenancy.prefix(tenant.id))

  describe "starting state (no row yet)" do
    test "open with the user writing last is unread, resolved is read, a team reply last is read", ctx do
      %{a: a, app: app, installation: installation, viewer: viewer} = ctx
      assert unread?(viewer, ctx.conversation.id)

      resolved = conversation_fixture(a, app, installation, %{status: "resolved"})
      message_fixture(a, resolved, %{body: "Thanks"})
      refute unread?(viewer, resolved.id)

      answered = conversation_fixture(a, app, installation, %{status: "waiting_for_user"})
      message_fixture(a, answered, %{created_at: past(60)})

      answered
      |> Ash.Changeset.for_update(:update, %{last_team_message_at: DateTime.utc_now()}, Tenancy.system_opts(a.id))
      |> Ash.update!()

      refute unread?(viewer, answered.id)

      # A conversation without any user message (only a note) is never unread.
      empty = conversation_fixture(a, app, installation)
      message_fixture(a, empty, %{author_kind: "team", internal: true, body: "note"})
      refute unread?(viewer, empty.id)
    end
  end

  describe "read state per member" do
    test "opening marks it read for this member only", ctx do
      %{conversation: conversation, viewer: viewer, editor: editor} = ctx
      assert :ok = Inbox.mark_read(viewer, conversation.id)
      refute unread?(viewer, conversation.id)
      assert unread?(editor, conversation.id)
    end

    test "a new message of the user makes it unread again", %{a: a} = ctx do
      %{conversation: conversation, viewer: viewer} = ctx
      assert :ok = Inbox.mark_read(viewer, conversation.id)
      refute unread?(viewer, conversation.id)

      message_fixture(a, conversation, %{body: "Still broken", created_at: DateTime.add(DateTime.utc_now(), 1, :second)})

      assert unread?(viewer, conversation.id)
    end

    test "a reply marks it read for the author and does not make it unread for others", %{a: a} = ctx do
      %{conversation: conversation, viewer: viewer, editor: editor} = ctx
      assert :ok = Inbox.mark_read(viewer, conversation.id)
      assert {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "Please update"})
      refute unread?(editor, conversation.id)
      refute unread?(viewer, conversation.id)

      # An internal note marks it read for its author as well.
      other_editor = member_actor(a, "editor")
      assert unread?(other_editor, conversation.id) == false
      second = conversation_fixture(a, ctx.app, ctx.installation)
      message_fixture(a, second)
      assert {:ok, _} = Team.reply(other_editor, second.id, %{"body" => "note", "internal" => true})
      refute unread?(other_editor, second.id)
      assert unread?(viewer, second.id)
    end

    test "marking again keeps one row per member and moves read_at", %{a: a} = ctx do
      %{conversation: conversation, viewer: viewer} = ctx
      assert :ok = Inbox.mark_read(viewer, conversation.id, at: past(100))
      assert :ok = Inbox.mark_read(viewer, conversation.id)
      rows = Ash.read!(ConversationRead, Tenancy.system_opts(a.id))
      assert [%{user_id: user_id, read_at: read_at}] = rows
      assert user_id == viewer.user_id
      assert DateTime.diff(DateTime.utc_now(), read_at) < 5
    end

    test "unknown, hidden and foreign conversations are not found", ctx do
      %{a: a, app: app, other: other, viewer: viewer} = ctx
      assert {:error, :not_found} = Inbox.mark_read(viewer, "missing")

      blocked = installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      hidden = conversation_fixture(a, app, blocked, %{hidden: true})
      assert {:error, :not_found} = Inbox.mark_read(viewer, hidden.id)

      foreign = conversation_fixture(a, other, installation_fixture(a, other))
      restricted = restricted_actor(a, "viewer", [app])
      assert {:error, :not_found} = Inbox.mark_read(restricted, foreign.id)
      assert {:error, :not_found} = Inbox.mark_read(MetriOwl.Actor.system(), ctx.conversation.id)
    end
  end

  describe "policies of ConversationRead" do
    test "members read only their own rows; another tenant reads nothing and cannot mark", ctx do
      %{a: a, b: b, conversation: conversation, viewer: viewer, editor: editor} = ctx
      :ok = Inbox.mark_read(viewer, conversation.id)
      :ok = Inbox.mark_read(editor, conversation.id)

      assert {:ok, [%{user_id: user_id}]} = read(ConversationRead, viewer, a)
      assert user_id == viewer.user_id

      foreign = member_actor(b, "admin")

      # The tenant check of the policy filters everything out.
      assert {:ok, []} = read(ConversationRead, foreign, a)

      assert {:error, _} =
               ConversationRead
               |> Ash.Changeset.for_create(
                 :mark,
                 %{conversation_id: conversation.id, app_id: conversation.app_id},
                 actor: foreign,
                 tenant: Tenancy.prefix(a.id)
               )
               |> Ash.create()

      # Tenant B has its own schema: the rows of A are not there.
      assert {:ok, []} = read(ConversationRead, foreign, b)
    end

    test "a member without access to the app can neither mark nor read", ctx do
      %{a: a, other: other, conversation: conversation} = ctx
      restricted = restricted_actor(a, "viewer", [other])

      assert {:error, %Ash.Error.Forbidden{}} =
               ConversationRead
               |> Ash.Changeset.for_create(
                 :mark,
                 %{conversation_id: conversation.id, app_id: conversation.app_id},
                 Tenancy.opts(restricted)
               )
               |> Ash.create()

      # A row claiming another app than its conversation is refused as well.
      viewer = ctx.viewer

      assert {:error, %Ash.Error.Forbidden{}} =
               ConversationRead
               |> Ash.Changeset.for_create(
                 :mark,
                 %{conversation_id: conversation.id, app_id: other.id},
                 Tenancy.opts(viewer)
               )
               |> Ash.create()

      :ok = Inbox.mark_read(viewer, conversation.id)
      create!(a, UserAppAccess, %{user_id: restricted.user_id, app_id: ctx.app.id})
      assert {:ok, []} = read(ConversationRead, restricted, a)
    end

    test "the user of a row comes from the actor, never from the input", ctx do
      %{a: a, conversation: conversation, viewer: viewer, editor: editor} = ctx

      assert {:error, _} =
               ConversationRead
               |> Ash.Changeset.for_create(
                 :mark,
                 %{conversation_id: conversation.id, app_id: conversation.app_id, user_id: editor.user_id},
                 Tenancy.opts(viewer)
               )
               |> Ash.create()

      {:ok, row} =
        ConversationRead
        |> Ash.Changeset.for_create(
          :mark,
          %{conversation_id: conversation.id, app_id: conversation.app_id},
          Tenancy.opts(viewer)
        )
        |> Ash.create()

      assert row.user_id == viewer.user_id
      assert unread?(editor, conversation.id)
      assert [_] = Ash.read!(ConversationRead, Tenancy.system_opts(a.id))
    end
  end

  describe "list filters" do
    test "unread filter and counts", %{a: a} = ctx do
      %{app: app, installation: installation, conversation: conversation, viewer: viewer} = ctx
      read_one = conversation_fixture(a, app, installation)
      message_fixture(a, read_one)
      :ok = Inbox.mark_read(viewer, read_one.id)

      rows = Inbox.list(viewer, %{}, 50)
      assert Enum.find(rows, &(&1.conversation.id == conversation.id)).unread
      refute Enum.find(rows, &(&1.conversation.id == read_one.id)).unread

      assert list_ids(viewer, %{"unread" => "true"}) == [conversation.id]
      assert %{unread: 1, open: 2} = Inbox.counts(viewer, %{})
      assert %{unread: 0} = Inbox.counts(viewer, %{"app" => ctx.other.id})
    end

    test "text search is case-insensitive over subject, messages and notes", %{a: a} = ctx do
      %{app: app, installation: installation, conversation: conversation, viewer: viewer} = ctx
      with_note = conversation_fixture(a, app, installation, %{subject: "Other"})
      message_fixture(a, with_note, %{author_kind: "team", internal: true, body: "Customer asked for a RECHNUNG"})
      in_body = conversation_fixture(a, app, installation, %{subject: nil})
      message_fixture(a, in_body, %{body: "wo ist meine Rechnung?"})

      assert Enum.sort(list_ids(viewer, %{"q" => "rechnung"})) == Enum.sort([with_note.id, in_body.id])
      assert list_ids(viewer, %{"q" => "CRASH"}) == [conversation.id]
      assert list_ids(viewer, %{"q" => "100%"}) == []
      # Shorter than two characters: ignored by the inbox (the API refuses it).
      assert length(list_ids(viewer, %{"q" => " r "})) == 3
    end

    test "search never finds foreign apps, hidden content or the other tenant", ctx do
      %{a: a, b: b, app: app, other: other} = ctx
      foreign = conversation_fixture(a, other, installation_fixture(a, other))
      message_fixture(a, foreign, %{body: "secret word zebra"})
      blocked = installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      hidden = conversation_fixture(a, app, blocked, %{hidden: true})
      message_fixture(a, hidden, %{body: "hidden giraffe", hidden: true})

      restricted = restricted_actor(a, "viewer", [app])
      assert list_ids(restricted, %{"q" => "zebra"}) == []
      assert list_ids(member_actor(a, "admin"), %{"q" => "giraffe"}) == []

      app_b = app_fixture(b)
      conversation_b = conversation_fixture(b, app_b, installation_fixture(b, app_b))
      message_fixture(b, conversation_b, %{body: "tenant b zebra"})
      assert list_ids(ctx.viewer, %{"q" => "zebra"}) == [foreign.id]
      assert list_ids(member_actor(b, "viewer"), %{"q" => "zebra"}) == [conversation_b.id]
    end

    test "assigned=me combines with search and status", %{a: a} = ctx do
      %{app: app, installation: installation, conversation: conversation, editor: editor} = ctx
      {:ok, _} = Team.assign(editor, conversation.id, editor.user_id)
      mine_resolved = conversation_fixture(a, app, installation, %{status: "resolved", subject: "Crash again"})
      {:ok, _} = Team.assign(editor, mine_resolved.id, editor.user_id)
      _not_mine = conversation_fixture(a, app, installation, %{subject: "Crash elsewhere"})

      assert Enum.sort(list_ids(editor, %{"assigned" => "me"})) == Enum.sort([conversation.id, mine_resolved.id])

      assert list_ids(editor, %{"assigned" => "me", "q" => "crash", "status" => "open"}) == [conversation.id]
      assert list_ids(ctx.viewer, %{"assigned" => "me"}) == []
    end

    test "search over 5000 messages needs a fixed number of queries", %{a: a} = ctx do
      %{app: app, installation: installation, viewer: viewer} = ctx

      conversations =
        for i <- 1..50, do: conversation_fixture(a, app, installation, %{subject: "Bulk #{i}"})

      now = DateTime.utc_now()

      rows =
        for {conversation, i} <- Enum.with_index(conversations), j <- 1..100 do
          %{
            id: Ash.UUID.generate(),
            app_id: app.id,
            conversation_id: conversation.id,
            author_kind: if(rem(j, 2) == 0, do: "team", else: "user"),
            body: if(i == 7 and j == 50, do: "needle in the haystack", else: "message #{i}-#{j}"),
            internal: false,
            hidden: false,
            diagnostics: %{},
            app_state: %{},
            created_at: DateTime.add(now, -j, :second)
          }
        end

      MetriOwl.Insights.SQL.run(a.id, fn ->
        rows
        |> Enum.chunk_every(1000)
        |> Enum.each(&MetriOwl.Repo.insert_all("support_messages", &1))
      end)

      {result, queries} = count_queries(fn -> Inbox.list(viewer, %{"q" => "NEEDLE"}, 50) end)
      assert [%{conversation: %{subject: "Bulk 8"}}] = result
      assert queries <= 8, "#{queries} queries"

      {_, count_queries} = count_queries(fn -> Inbox.counts(viewer, %{"q" => "needle", "unread" => "true"}) end)
      assert count_queries <= 8, "#{count_queries} queries"
    end
  end

  describe "home_summary/2" do
    test "counts and the three newest unread, only accessible apps, never hidden content", %{a: a, b: b} = ctx do
      %{app: app, other: other, installation: installation, viewer: viewer} = ctx

      newest =
        for i <- 1..4 do
          conversation = conversation_fixture(a, app, installation)

          message_fixture(a, conversation, %{
            body: "Newer #{i} " <> String.duplicate("x", 200),
            created_at: past(10 - i)
          })

          conversation
        end

      foreign = conversation_fixture(a, other, installation_fixture(a, other))
      message_fixture(a, foreign, %{body: "foreign"})
      blocked = installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      hidden = conversation_fixture(a, app, blocked, %{hidden: true})
      message_fixture(a, hidden, %{body: "hidden", hidden: true})

      restricted = restricted_actor(a, "viewer", [app])
      :ok = Inbox.mark_read(restricted, ctx.conversation.id)
      summary = Inbox.home_summary(restricted, nil)
      assert summary.open == 5 and summary.unread == 4
      assert Enum.map(summary.top, & &1.id) == newest |> Enum.reverse() |> Enum.take(3) |> Enum.map(& &1.id)

      assert [%{appId: app_id, preview: preview, at: %DateTime{}} | _] = summary.top
      assert app_id == app.id and String.length(preview) == 140 and preview =~ "Newer 4"

      :ok = Inbox.mark_read(restricted, List.last(newest).id)
      assert %{unread: 3, open: 5} = Inbox.home_summary(restricted, app.id)
      assert %{open: 0, unread: 0, top: []} = Inbox.home_summary(restricted, other.id)
      assert %{open: 6, unread: 6} = Inbox.home_summary(viewer, nil)

      assert %{open: 0, unread: 0, top: []} = Inbox.home_summary(member_actor(b, "admin"), nil)
    end
  end

  defp count_queries(fun) do
    ref = make_ref()
    me = self()
    handler = "support-query-count-#{inspect(ref)}"

    :telemetry.attach(handler, [:metriowl, :repo, :query], fn _, _, _, _ -> send(me, {:query, ref}) end, nil)

    try do
      result = fun.()
      {result, drain(ref, 0)}
    after
      :telemetry.detach(handler)
    end
  end

  defp drain(ref, n) do
    receive do
      {:query, ^ref} -> drain(ref, n + 1)
    after
      0 -> n
    end
  end
end
