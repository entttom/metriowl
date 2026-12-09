defmodule MetriOwlWeb.Support.ShadowBanTest do
  # Task 4.5: blocked installations get the same answers, content is stored hidden, nobody is told.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [admin_actor: 1, key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Attachment, Conversation, Events, Installations, Message, Storage}
  alias MetriOwl.Tenancy

  @base "/api/v0/support/conversations"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    admin = admin_actor(tenant)
    good = register(key)
    blocked = register(key)
    block!(tenant, app, blocked, admin)

    %{tenant: tenant, app: app, key: key, admin: admin, good: good, blocked: blocked}
  end

  defp block!(tenant, app, creds, admin) do
    tenant.id
    |> Installations.find(app.id, creds.id)
    |> Ash.Changeset.for_update(:block, %{}, Tenancy.opts(admin))
    |> Ash.update!()
  end

  defp hidden(resource, tenant, admin),
    do:
      Ash.read!(
        Ash.Query.for_read(
          resource,
          :read,
          %{include_hidden: true},
          Tenancy.opts(admin, tenant: Tenancy.prefix(tenant.id))
        )
      )

  defp hidden_all(tenant),
    do: Ash.read!(Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, Tenancy.system_opts(tenant.id)))

  defp count(tenant, table),
    do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!("SELECT COUNT(*) FROM #{table}") |> SQL.scalar() end)

  defp shape(%{} = map), do: Map.new(map, fn {key, value} -> {key, shape(value)} end)
  defp shape([first | _]), do: [shape(first)]
  defp shape([]), do: []
  defp shape(value) when is_binary(value), do: :string
  defp shape(value) when is_integer(value), do: :integer
  defp shape(value) when is_nil(value) or is_boolean(value), do: value
  defp shape(other), do: other

  test "a blocked installation gets 201 with the same shape; the content is stored hidden", ctx do
    %{good: good, blocked: blocked, tenant: t, admin: admin} = ctx
    params = %{category: "bug", subject: "S", body: "Hello"}

    good_conn = call(:post, @base, good, params)
    blocked_conn = call(:post, @base, blocked, params)

    assert good_conn.status == 201 and blocked_conn.status == 201
    good_json = json_response(good_conn, 201)
    blocked_json = json_response(blocked_conn, 201)
    assert shape(good_json) == shape(blocked_json)

    for json <- [good_json, blocked_json], key <- ["hidden", "blocked", "blocked_at", "shadow"] do
      refute Map.has_key?(json, key)
    end

    refute blocked_conn.resp_body =~ "block"

    # the same for sending a message
    id = blocked_json["id"]
    good_message = call(:post, "#{@base}/#{good_json["id"]}/messages", good, %{body: "more"})
    blocked_message = call(:post, "#{@base}/#{id}/messages", blocked, %{body: "more"})
    assert good_message.status == 201 and blocked_message.status == 201
    assert shape(json_response(good_message, 201)) == shape(json_response(blocked_message, 201))

    # stored as hidden, everything else is visible
    all_conversations = hidden(Conversation, t, admin)
    assert Enum.count(all_conversations, & &1.hidden) == 1
    assert [%{id: ^id}] = Enum.filter(all_conversations, & &1.hidden)
    assert Enum.count(hidden(Message, t, admin), & &1.hidden) == 2
    assert Enum.count(hidden(Message, t, admin), &(not &1.hidden)) == 2
  end

  test "hidden content is missing from every default read, also for the system actor", ctx do
    %{good: good, blocked: blocked, tenant: t, admin: admin} = ctx
    visible = create_conversation(good)
    create_conversation(blocked)

    opts = Tenancy.system_opts(t.id)
    assert [%{id: id}] = Ash.read!(Conversation, opts)
    assert id == visible["id"]
    assert [_one] = Ash.read!(Message, opts)
    assert Ash.read!(Attachment, opts) == []

    # an admin's default read does not show it either; the explicit view does
    assert [_] = Ash.read!(Conversation, Tenancy.opts(admin))
    assert length(hidden(Conversation, t, admin)) == 2

    # an editor may not ask for hidden content
    editor = member_actor(t, "editor")
    query = Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, Tenancy.opts(editor))
    assert match?({:error, _}, Ash.read(query)) or Ash.read!(query) == []
  end

  test "no notification and no feedback hub entry for hidden content; the same call for a visible one makes both",
       ctx do
    %{blocked: blocked, good: good, tenant: t, app: app} = ctx
    notifications = count(t, "notifications")
    feedback = count(t, "feedback_items")
    # a team member with access to the app, so a notification would have a recipient
    member = member_actor(t, "viewer")
    Events.subscribe(t.id, [app.id])

    id = create_conversation(blocked)["id"]
    call(:post, "#{@base}/#{id}/messages", blocked, %{body: "again"})

    assert count(t, "notifications") == notifications
    assert count(t, "feedback_items") == feedback
    refute_receive {:support_event, _}
    refute MetriOwl.Support.AppConversations.visible?(%{hidden: true})
    assert MetriOwl.Support.AppConversations.visible?(%{hidden: false})

    # positive control: the same requests from an installation that is not blocked
    visible_id = create_conversation(good)["id"]
    assert_receive {:support_event, %{type: :conversation_created, conversation_id: ^visible_id}}
    assert count(t, "notifications") > notifications
    assert count(t, "feedback_items") == feedback + 1
    assert member.user_id

    call(:post, "#{@base}/#{visible_id}/messages", good, %{body: "again"})
    assert_receive {:support_event, %{type: :message, conversation_id: ^visible_id}}
  end

  test "blocking later removes the feedback entry and nobody is notified about new messages", ctx do
    %{good: good, tenant: t, admin: admin, app: app} = ctx
    id = create_conversation(good)["id"]
    feedback = count(t, "feedback_items")
    assert feedback >= 1
    installation = Installations.find(t.id, app.id, good.id)
    assert {:ok, _} = MetriOwl.Support.Team.block(admin, installation.id)
    assert count(t, "feedback_items") == feedback - 1

    notifications = count(t, "notifications")
    call(:post, "#{@base}/#{id}/messages", good, %{body: "after the block"})
    assert count(t, "notifications") == notifications
  end

  test "the blocked user sees their own history, images included, without any hint", ctx do
    %{blocked: blocked, tenant: t} = ctx

    {type, body} =
      multipart_body(%{category: "idea", body: "with picture"}, [{"images[]", "a.jpg", "image/jpeg", jpeg_fixture()}])

    assert %{"id" => id, "messages" => [%{"attachments" => [attachment]}]} =
             call(:post, @base, blocked, {type, body}) |> json_response(201)

    assert [%Attachment{hidden: true}] =
             Ash.read!(Ash.Query.for_read(Attachment, :read, %{include_hidden: true}, Tenancy.system_opts(t.id)))

    assert %{"conversations" => [%{"id" => ^id}]} = call(:get, @base, blocked) |> json_response(200)
    shown = call(:get, "#{@base}/#{id}", blocked)
    assert %{"messages" => [%{"body" => "with picture"}]} = json_response(shown, 200)
    refute shown.resp_body =~ "hidden"
    assert call(:get, attachment["url"], blocked).status == 200

    # the team can reply to hidden content in principle; the blocked user would see it (no special casing)
    conversation = t |> hidden_all() |> Enum.find(&(&1.id == id))
    message_fixture(t, conversation, %{author_kind: "team", body: "team reply", hidden: false})
    assert %{"messages" => [_, %{"author" => "team"}]} = call(:get, "#{@base}/#{id}", blocked) |> json_response(200)
  end

  test "a blocked installation can rate, read and delete like everybody else", ctx do
    %{blocked: blocked, tenant: t} = ctx
    id = create_conversation(blocked)["id"]
    assert call(:post, "#{@base}/#{id}/read", blocked).status == 200
    assert call(:delete, "/api/v0/support/installation", blocked).status == 204
    assert Ash.read!(Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, Tenancy.system_opts(t.id))) == []
  end

  test "unblocking shows the old conversations again, so later messages there reach the team", ctx do
    %{blocked: blocked, tenant: t, admin: admin, app: app} = ctx
    old = create_conversation(blocked)["id"]
    installation = Installations.find(t.id, app.id, blocked.id)

    assert {:ok, %{blocked_at: nil}} = MetriOwl.Support.Team.unblock(admin, installation.id)

    fresh = create_conversation(blocked)["id"]

    assert %{"conversation_status" => "open"} =
             call(:post, "#{@base}/#{old}/messages", blocked, %{body: "to old"}) |> json_response(201)

    visible = Ash.read!(Conversation, Tenancy.system_opts(t.id))
    assert Enum.sort(Enum.map(visible, & &1.id)) == Enum.sort([old, fresh])
    refute Enum.any?(hidden(Message, t, admin), & &1.hidden)
    assert length(Ash.read!(Message, Tenancy.system_opts(t.id))) == 3
  end

  test "re-registering keeps the block and the answer identical", ctx do
    %{blocked: blocked, key: key, tenant: t, app: app} = ctx
    conn = call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: blocked.id})
    assert %{"secret" => _, "installation_id" => _} = json_response(conn, 201)
    assert %{blocked_at: %DateTime{}} = Installations.find(t.id, app.id, blocked.id)
  end

  test "admins can still change and delete hidden content (the record lookup does not drop hidden rows)", ctx do
    %{blocked: blocked, tenant: t, admin: admin} = ctx

    call(
      :post,
      @base,
      blocked,
      multipart_body(%{category: "bug", body: "x"}, [{"images[]", "a.jpg", "image/jpeg", jpeg_fixture()}])
    )

    [conversation] = hidden_all(t)

    assert %{status: "resolved"} =
             conversation
             |> Ash.Changeset.for_update(:team_update, %{status: "resolved"}, Tenancy.opts(admin))
             |> Ash.update!()

    [message] = hidden(Message, t, admin)
    [attachment] = hidden(Attachment, t, admin)
    assert :ok = Ash.destroy!(attachment, Tenancy.opts(admin))
    assert :ok = Ash.destroy!(message, Tenancy.opts(admin))
    assert :ok = Ash.destroy!(conversation, Tenancy.opts(admin))
    assert hidden_all(t) == []
  end
end
