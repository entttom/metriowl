defmodule MetriOwl.Support.PoliciesTest do
  # Task 1.3: members with app access read, editors reply, admins manage, the system actor serves the app endpoints;
  # `hidden` rows are filtered unless an admin or the system asks for them; two tenants never see each other.
  use MetriOwl.DataCase, async: false

  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Attachment, Conversation, Message, SupportInstallation, SupportSetting}
  alias MetriOwl.Tenancy

  setup do
    a = TestTenants.a()
    app1 = app_fixture(a)
    app2 = app_fixture(a)
    inst1 = installation_fixture(a, app1)
    inst2 = installation_fixture(a, app2)
    conv1 = conversation_fixture(a, app1, inst1)
    conv2 = conversation_fixture(a, app2, inst2)
    msg1 = message_fixture(a, conv1)
    msg2 = message_fixture(a, conv2)
    att1 = attachment_fixture(a, msg1)
    att2 = attachment_fixture(a, msg2)
    s1 = setting_fixture(a, app1)
    s2 = setting_fixture(a, app2)
    workspace = setting_fixture(a, nil)

    %{
      a: a,
      app1: app1,
      app2: app2,
      inst1: inst1,
      inst2: inst2,
      conv1: conv1,
      conv2: conv2,
      msg1: msg1,
      msg2: msg2,
      att1: att1,
      att2: att2,
      s1: s1,
      s2: s2,
      workspace: workspace
    }
  end

  defp ids(rows), do: rows |> Enum.map(& &1.id) |> Enum.sort()

  defp read(resource, actor, opts \\ []),
    do: Ash.read(resource, [actor: actor, tenant: Tenancy.prefix(actor.tenant_id)] ++ opts)

  describe "reading" do
    test "members with access to all apps read everything of their tenant", %{a: a} = ctx do
      viewer = member_actor(a, "viewer")
      assert {:ok, rows} = read(Conversation, viewer)
      assert ids(rows) == ids([ctx.conv1, ctx.conv2])
      assert {:ok, [_, _]} = read(Message, viewer)
      assert {:ok, [_, _]} = read(Attachment, viewer)
      assert {:ok, [_, _]} = read(SupportInstallation, viewer)
      assert {:ok, [_, _, _]} = read(SupportSetting, viewer)
    end

    test "a member restricted to app 1 never sees app 2, also not by id", %{a: a} = ctx do
      viewer = restricted_actor(a, "viewer", [ctx.app1])

      assert {:ok, [%{id: id}]} = read(Conversation, viewer)
      assert id == ctx.conv1.id
      assert {:ok, [%{app_id: app_id}]} = read(Message, viewer)
      assert app_id == ctx.app1.id
      assert {:ok, [%{}]} = read(Attachment, viewer)
      assert {:ok, [%{}]} = read(SupportInstallation, viewer)

      assert {:error, _} = Ash.get(Conversation, ctx.conv2.id, actor: viewer, tenant: Tenancy.prefix(a.id))
      assert {:error, _} = Ash.get(Message, ctx.msg2.id, actor: viewer, tenant: Tenancy.prefix(a.id))

      # app 1 and the workspace row, not app 2
      {:ok, settings} = read(SupportSetting, viewer)
      assert ids(settings) == ids([ctx.s1, ctx.workspace])
    end

    test "the secret hash of an installation is only readable by the system", %{a: a} = ctx do
      admin = member_actor(a, "admin")
      {:ok, [row | _]} = read(SupportInstallation, admin)
      assert %Ash.ForbiddenField{} = row.secret_hash

      system = Ash.get!(SupportInstallation, ctx.inst1.id, Tenancy.system_opts(a.id))
      assert system.secret_hash == ctx.inst1.secret_hash
    end

    test "an actor of tenant A reads nothing of tenant B, with either tenant's schema", %{a: a} = ctx do
      b = TestTenants.b()
      app_b = app_fixture(b)
      inst_b = installation_fixture(b, app_b)
      conv_b = conversation_fixture(b, app_b, inst_b)
      msg_b = message_fixture(b, conv_b)
      att_b = attachment_fixture(b, msg_b)
      setting_fixture(b, app_b)

      admin_a = member_actor(a, "admin")
      editor_a = member_actor(a, "editor")

      for resource <- [Conversation, Message, Attachment, SupportInstallation, SupportSetting],
          actor <- [admin_a, editor_a] do
        assert no_rows?(Ash.read(resource, actor: actor, tenant: Tenancy.prefix(b.id))),
               "#{inspect(resource)} leaked to #{actor.role} of A"

        # own schema: only the rows of A
        {:ok, rows} = read(resource, actor)
        refute Enum.any?(rows, &(Map.get(&1, :app_id) == app_b.id))
      end

      assert {:error, _} = Ash.get(Conversation, conv_b.id, actor: admin_a, tenant: Tenancy.prefix(a.id))
      assert {:error, _} = Ash.get(Message, msg_b.id, actor: admin_a, tenant: Tenancy.prefix(a.id))
      assert {:error, _} = Ash.get(Attachment, att_b.id, actor: admin_a, tenant: Tenancy.prefix(a.id))
      _ = ctx
    end

    test "server administrators and nobody without an actor read anything", %{a: a} do
      server = %MetriOwl.Actor{kind: :server_admin, server_admin_id: Ash.UUID.generate()}
      assert no_rows?(Ash.read(Conversation, actor: server, tenant: Tenancy.prefix(a.id)))
      assert no_rows?(Ash.read(Message, actor: nil, tenant: Tenancy.prefix(a.id)))
    end
  end

  describe "hidden rows (shadow-ban)" do
    setup %{a: a, app1: app1, inst1: inst1, conv1: conv1} do
      blocked = installation_fixture(a, app1, %{blocked_at: DateTime.utc_now()})
      hidden_conv = conversation_fixture(a, app1, blocked, %{hidden: true})
      hidden_msg = message_fixture(a, hidden_conv, %{hidden: true})
      hidden_att = attachment_fixture(a, hidden_msg)
      hidden_in_visible = message_fixture(a, conv1, %{hidden: true})
      _ = inst1
      %{hidden_conv: hidden_conv, hidden_msg: hidden_msg, hidden_att: hidden_att, hidden_in_visible: hidden_in_visible}
    end

    test "the default read excludes them for every actor, also the system actor and with filters", %{a: a} = ctx do
      for actor <- [member_actor(a, "viewer"), member_actor(a, "editor"), member_actor(a, "admin")] do
        {:ok, convs} = read(Conversation, actor)
        refute ctx.hidden_conv.id in Enum.map(convs, & &1.id)
        {:ok, msgs} = read(Message, actor)
        refute ctx.hidden_msg.id in Enum.map(msgs, & &1.id)
        refute ctx.hidden_in_visible.id in Enum.map(msgs, & &1.id)
        {:ok, atts} = read(Attachment, actor)
        refute ctx.hidden_att.id in Enum.map(atts, & &1.id)
      end

      system = Tenancy.system_opts(a.id)
      refute ctx.hidden_conv.id in Enum.map(Ash.read!(Conversation, system), & &1.id)

      require Ash.Query
      id = ctx.hidden_conv.id
      assert [] = Conversation |> Ash.Query.filter(id == ^id) |> Ash.read!(system)
      assert {:error, _} = Ash.get(Conversation, id, system)
    end

    test "an explicit request includes them for admins and the system, never for editors and viewers", %{a: a} = ctx do
      admin = member_actor(a, "admin")
      opts = [actor: admin, tenant: Tenancy.prefix(a.id)]

      query = Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, opts)
      assert {:ok, convs} = Ash.read(query, opts)
      assert ctx.hidden_conv.id in Enum.map(convs, & &1.id)

      query = Ash.Query.for_read(Message, :read, %{include_hidden: true}, opts)
      assert {:ok, msgs} = Ash.read(query, opts)
      assert ctx.hidden_msg.id in Enum.map(msgs, & &1.id)

      query = Ash.Query.for_read(Attachment, :read, %{include_hidden: true}, opts)
      assert {:ok, atts} = Ash.read(query, opts)
      assert ctx.hidden_att.id in Enum.map(atts, & &1.id)

      system = Tenancy.system_opts(a.id)
      query = Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, system)
      assert ctx.hidden_conv.id in Enum.map(Ash.read!(query, system), & &1.id)

      for role <- ["editor", "viewer"] do
        actor = member_actor(a, role)
        opts = [actor: actor, tenant: Tenancy.prefix(a.id)]
        query = Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, opts)
        assert no_hidden_rows?(Ash.read(query, opts), ctx.hidden_conv.id)
        query = Ash.Query.for_read(Message, :read, %{include_hidden: true}, opts)
        assert no_hidden_rows?(Ash.read(query, opts), ctx.hidden_msg.id)
      end
    end

    test "an admin without access to the app does not get its hidden rows either", %{a: a, app2: app2} = ctx do
      # restricted editors cannot ask at all; a restricted admin does not exist (admins reach every app), so the
      # app filter is checked with a token-like actor limited to app 2
      admin = %{member_actor(a, "admin") | app_ids: [app2.id]}
      opts = [actor: admin, tenant: Tenancy.prefix(a.id)]
      query = Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, opts)
      {:ok, convs} = Ash.read(query, opts)
      refute ctx.hidden_conv.id in Enum.map(convs, & &1.id)
    end

    test "the blocked-installation view finds the blocked installation", %{a: a, app1: app1} do
      admin = member_actor(a, "admin")
      {:ok, rows} = read(SupportInstallation, admin)
      assert [blocked] = Enum.filter(rows, & &1.blocked_at)
      assert blocked.app_id == app1.id
    end
  end

  describe "writing" do
    test "block and unblock: admins only, recording the admin", %{a: a, inst1: inst} do
      admin = member_actor(a, "admin")
      editor = member_actor(a, "editor")
      viewer = member_actor(a, "viewer")
      opts = fn actor -> [actor: actor, tenant: Tenancy.prefix(a.id)] end

      for actor <- [editor, viewer] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 inst |> Ash.Changeset.for_update(:block, %{}, opts.(actor)) |> Ash.update(opts.(actor))
      end

      assert {:ok, blocked} = inst |> Ash.Changeset.for_update(:block, %{}, opts.(admin)) |> Ash.update(opts.(admin))
      assert %DateTime{} = blocked.blocked_at
      assert blocked.blocked_by == admin.user_id

      assert {:error, %Ash.Error.Forbidden{}} =
               blocked |> Ash.Changeset.for_update(:unblock, %{}, opts.(editor)) |> Ash.update(opts.(editor))

      assert {:ok, free} = blocked |> Ash.Changeset.for_update(:unblock, %{}, opts.(admin)) |> Ash.update(opts.(admin))
      assert free.blocked_at == nil and free.blocked_by == nil
    end

    test "an admin restricted to another app cannot block", %{a: a, app2: app2, inst1: inst} do
      admin = %{member_actor(a, "admin") | app_ids: [app2.id]}
      opts = [actor: admin, tenant: Tenancy.prefix(a.id)]
      assert {:error, _} = inst |> Ash.Changeset.for_update(:block, %{}, opts) |> Ash.update(opts)
    end

    test "nobody but the system registers installations, changes secrets or creates conversations", %{a: a} = ctx do
      admin = member_actor(a, "admin")
      opts = [actor: admin, tenant: Tenancy.prefix(a.id)]

      assert {:error, %Ash.Error.Forbidden{}} =
               SupportInstallation
               |> Ash.Changeset.for_create(
                 :create,
                 %{app_id: ctx.app1.id, installation_id: "new-installation", secret_hash: "x"},
                 opts
               )
               |> Ash.create(opts)

      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.inst1 |> Ash.Changeset.for_update(:update, %{secret_hash: "y"}, opts) |> Ash.update(opts)

      assert {:error, %Ash.Error.Forbidden{}} =
               Conversation
               |> Ash.Changeset.for_create(
                 :create,
                 %{app_id: ctx.app1.id, installation_ref: ctx.inst1.id, category: "bug"},
                 opts
               )
               |> Ash.create(opts)

      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.conv1 |> Ash.Changeset.for_update(:update, %{rating: "helpful"}, opts) |> Ash.update(opts)

      assert {:error, %Ash.Error.Forbidden{}} =
               Message
               |> Ash.Changeset.for_create(
                 :create,
                 %{app_id: ctx.app1.id, conversation_id: ctx.conv1.id, author_kind: "user", body: "x"},
                 opts
               )
               |> Ash.create(opts)
    end

    test "editors and admins reply with Message :reply, viewers do not", %{a: a, app1: app1, conv1: conv} do
      reply = fn actor, attrs ->
        opts = [actor: actor, tenant: Tenancy.prefix(a.id)]

        Message
        |> Ash.Changeset.for_create(
          :reply,
          Map.merge(%{conversation_id: conv.id, app_id: app1.id, body: "Hi"}, attrs),
          opts
        )
        |> Ash.create(opts)
      end

      editor = member_actor(a, "editor")
      assert {:ok, message} = reply.(editor, %{})
      assert message.author_kind == "team" and message.author_user_id == editor.user_id
      assert message.internal == false and message.hidden == false

      assert {:ok, %{internal: true}} = reply.(member_actor(a, "admin"), %{internal: true})
      assert {:error, %Ash.Error.Forbidden{}} = reply.(member_actor(a, "viewer"), %{})
    end

    test "a reply cannot be attached to a conversation of another app or another tenant", %{a: a} = ctx do
      b = TestTenants.b()
      editor = restricted_actor(a, "editor", [ctx.app1])
      opts = [actor: editor, tenant: Tenancy.prefix(a.id)]

      attempt = fn conversation_id, app_id ->
        Message
        |> Ash.Changeset.for_create(:reply, %{conversation_id: conversation_id, app_id: app_id, body: "x"}, opts)
        |> Ash.create(opts)
      end

      # editor reaches app 1 only: conversation of app 2, claiming either app
      assert {:error, %Ash.Error.Forbidden{}} = attempt.(ctx.conv2.id, ctx.app2.id)
      assert {:error, %Ash.Error.Forbidden{}} = attempt.(ctx.conv2.id, ctx.app1.id)
      # conversation of app 1 but claiming app 2
      assert {:error, %Ash.Error.Forbidden{}} = attempt.(ctx.conv1.id, ctx.app2.id)
      # unknown conversation
      assert {:error, %Ash.Error.Forbidden{}} = attempt.(Ash.UUID.generate(), ctx.app1.id)

      # conversation of tenant B: unknown in tenant A
      app_b = app_fixture(b)
      conv_b = conversation_fixture(b, app_b, installation_fixture(b, app_b))
      assert {:error, _} = attempt.(conv_b.id, app_b.id)

      # an editor of A acting in tenant B's schema
      opts_b = [actor: editor, tenant: Tenancy.prefix(b.id)]

      assert {:error, _} =
               Message
               |> Ash.Changeset.for_create(:reply, %{conversation_id: conv_b.id, app_id: app_b.id, body: "x"}, opts_b)
               |> Ash.create(opts_b)

      assert [] = Ash.read!(Message, Tenancy.system_opts(b.id))
    end

    test "attachments of a reply: editors create them below an accessible message only", %{a: a} = ctx do
      editor = restricted_actor(a, "editor", [ctx.app1])
      opts = [actor: editor, tenant: Tenancy.prefix(a.id)]

      create = fn message, app_id ->
        Attachment
        |> Ash.Changeset.for_create(
          :create,
          %{app_id: app_id, message_id: message.id, path: "support/x.png", content_type: "image/png", bytes: 10},
          opts
        )
        |> Ash.create(opts)
      end

      assert {:ok, _} = create.(ctx.msg1, ctx.app1.id)
      assert {:error, %Ash.Error.Forbidden{}} = create.(ctx.msg2, ctx.app2.id)
      assert {:error, %Ash.Error.Forbidden{}} = create.(ctx.msg2, ctx.app1.id)
      assert {:error, %Ash.Error.Forbidden{}} = create.(ctx.msg1, ctx.app2.id)

      viewer = member_actor(a, "viewer")
      vopts = [actor: viewer, tenant: Tenancy.prefix(a.id)]

      assert {:error, %Ash.Error.Forbidden{}} =
               Attachment
               |> Ash.Changeset.for_create(
                 :create,
                 %{app_id: ctx.app1.id, message_id: ctx.msg1.id, path: "p", content_type: "image/png", bytes: 1},
                 vopts
               )
               |> Ash.create(vopts)
    end

    test "team_update: editors change status, assignee and known issue link, viewers and other apps cannot",
         %{a: a} = ctx do
      editor = member_actor(a, "editor")
      opts = fn actor -> [actor: actor, tenant: Tenancy.prefix(a.id)] end

      update = fn actor, conv, attrs ->
        conv |> Ash.Changeset.for_update(:team_update, attrs, opts.(actor)) |> Ash.update(opts.(actor))
      end

      assert {:ok, %{status: "resolved", assignee_id: assignee}} =
               update.(editor, ctx.conv1, %{status: "resolved", assignee_id: editor.user_id})

      assert assignee == editor.user_id
      assert {:error, %Ash.Error.Forbidden{}} = update.(member_actor(a, "viewer"), ctx.conv1, %{status: "resolved"})

      assert {:error, %Ash.Error.Forbidden{}} =
               update.(restricted_actor(a, "editor", [ctx.app2]), ctx.conv1, %{status: "resolved"})

      # the rating, hidden flag and the read marker are not accepted by team_update
      assert {:error, %Ash.Error.Invalid{}} = update.(editor, ctx.conv1, %{rating: "helpful"})
      assert {:error, %Ash.Error.Invalid{}} = update.(editor, ctx.conv1, %{hidden: true})
      assert {:error, %Ash.Error.Invalid{}} = update.(editor, ctx.conv1, %{status: "wontfix"})
    end

    test "deleting conversations and messages: admins of the app only", %{a: a} = ctx do
      editor = member_actor(a, "editor")
      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(ctx.conv1, actor: editor, tenant: Tenancy.prefix(a.id))
      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(ctx.msg1, actor: editor, tenant: Tenancy.prefix(a.id))

      admin = member_actor(a, "admin")
      assert :ok = Ash.destroy(ctx.conv1, actor: admin, tenant: Tenancy.prefix(a.id))
      assert {:error, _} = Ash.get(Message, ctx.msg1.id, Tenancy.system_opts(a.id))

      b = TestTenants.b()
      assert {:error, _} = Ash.destroy(ctx.conv2, actor: member_actor(b, "admin"), tenant: Tenancy.prefix(a.id))
    end

    test "settings: admins write, others do not; the workspace row is part of it", %{a: a} = ctx do
      admin = member_actor(a, "admin")
      editor = member_actor(a, "editor")
      opts = fn actor -> [actor: actor, tenant: Tenancy.prefix(a.id)] end

      assert {:ok, %{retention_days: 90}} =
               ctx.workspace
               |> Ash.Changeset.for_update(:update, %{retention_days: 90}, opts.(admin))
               |> Ash.update(opts.(admin))

      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.s1
               |> Ash.Changeset.for_update(:update, %{expected_response: "x"}, opts.(editor))
               |> Ash.update(opts.(editor))

      app3 = app_fixture(a)

      assert {:ok, _} =
               SupportSetting
               |> Ash.Changeset.for_create(:create, %{app_id: app3.id, expected_response: "hours"}, opts.(admin))
               |> Ash.create(opts.(admin))

      assert {:error, %Ash.Error.Forbidden{}} =
               SupportSetting
               |> Ash.Changeset.for_create(:create, %{app_id: app3.id}, opts.(editor))
               |> Ash.create(opts.(editor))
    end

    test "an API token actor is limited like its role", %{a: a} = ctx do
      viewer = %{member_actor(a, "viewer") | kind: :api_token, scopes: ["support:read"]}
      assert {:ok, [_ | _]} = read(Conversation, viewer)

      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.conv1
               |> Ash.Changeset.for_update(:team_update, %{status: "resolved"},
                 actor: viewer,
                 tenant: Tenancy.prefix(a.id)
               )
               |> Ash.update(actor: viewer, tenant: Tenancy.prefix(a.id))
    end
  end

  # A non-admin asking for hidden rows gets an error or nothing, never the hidden row.
  defp no_hidden_rows?({:error, %Ash.Error.Forbidden{}}, _id), do: true
  defp no_hidden_rows?({:ok, rows}, id), do: id not in Enum.map(rows, & &1.id)

  # Forbidden reads are filtered to nothing or rejected – either way no row of the other tenant comes back.
  defp no_rows?({:ok, []}), do: true
  defp no_rows?({:error, %Ash.Error.Forbidden{}}), do: true
  defp no_rows?(_), do: false
end
