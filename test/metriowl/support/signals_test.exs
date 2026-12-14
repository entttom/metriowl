defmodule MetriOwl.Support.SignalsTest.Probe do
  @moduledoc false
  # Stands in for `MetriOwl.Notifications.Signals` (config key `:signals_module`): reports every call to the caller.
  def touch(tenant_id, topic, opts) do
    send(self(), {:signal, tenant_id, topic, opts})
    :ok
  end
end

defmodule MetriOwl.Support.SignalsTest do
  # Task 8.3 of `add-mobile-app-foundation`, support part: exactly one refresh signal with the topic `support` per new
  # message of an app user and per change of the status; none without a change and none for hidden content.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Storage, Team}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    Application.put_env(:metriowl, :signals_module, MetriOwl.Support.SignalsTest.Probe)

    on_exit(fn ->
      Application.delete_env(:metriowl, :signals_module)
      File.rm_rf(Storage.root(tenant.id))
    end)

    %{tenant: tenant, app: app, key: key, editor: member_actor(tenant, "editor")}
  end

  defp signals, do: receive_all([])

  defp receive_all(acc) do
    receive do
      {:signal, tenant_id, topic, opts} -> receive_all([{tenant_id, topic, opts} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "a new conversation and a new message of the user each signal once", %{tenant: t, app: app, key: key} do
    creds = register(key)
    assert signals() == []

    %{"id" => id} = create_conversation(creds)
    assert [{tenant_id, "support", [app_id: app_id]}] = signals()
    assert tenant_id == t.id and app_id == app.id

    # The message also reopens a waiting conversation: still one event, one signal.
    {:ok, _} = Team.set_status(member_actor(t, "editor"), id, "waiting_for_user")
    assert [_] = signals()

    conn = call(:post, "/api/v0/support/conversations/#{id}/messages", creds, %{body: "more"})
    assert conn.status == 201
    assert [{_, "support", _}] = signals()

    # Reading and rating change nothing the widgets show.
    call(:post, "/api/v0/support/conversations/#{id}/read", creds)
    assert signals() == []
  end

  test "status changes signal once, no change and notes do not", %{tenant: t, app: app, editor: editor} do
    conversation = conversation_fixture(t, app, installation_fixture(t, app))
    message_fixture(t, conversation)

    {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "Please update"})
    assert [{_, "support", _}] = signals()

    {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "And restart"})
    assert signals() == []

    {:ok, _} = Team.reply(editor, conversation.id, %{"body" => "note", "internal" => true})
    assert signals() == []

    {:ok, _} = Team.set_status(editor, conversation.id, "waiting_for_user")
    assert signals() == []

    {:ok, _} = Team.set_status(editor, conversation.id, "resolved")
    assert [{_, "support", _}] = signals()

    {:ok, _} = Team.assign(editor, conversation.id, editor.user_id)
    assert signals() == []
  end

  test "hidden content of a blocked installation signals nothing", %{tenant: t, key: key} do
    creds = register(key)
    %{"id" => _} = create_conversation(creds)
    _ = signals()

    [installation] =
      MetriOwl.Support.SupportInstallation
      |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))
      |> Enum.filter(&(&1.installation_id == creds.id))

    {:ok, _} = Team.block(member_actor(t, "admin"), installation.id)
    _ = signals()

    create_conversation(creds)
    assert signals() == []
  end
end
