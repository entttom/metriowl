defmodule MetriOwl.Notifications.SupportMessageTest do
  # Task 2.4: notification type `support_message`.
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications
  import MetriOwl.SupportFixtures, only: [restricted_actor: 3]
  require Ash.Query

  alias MetriOwl.Notifications.{Core, Notification, Preferences}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), other_app: app_fixture(tenant)}
  end

  defp notifications(tenant, user_id) do
    Notification |> Ash.Query.filter(user_id == ^user_id) |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant.id))
  end

  test "the type exists, is a hint (not critical) and every channel default is on for web and email" do
    assert "support_message" in Preferences.types()
    assert Preferences.class("support_message") == :info
    refute Preferences.critical?("support_message")
    assert Preferences.default_cell("support_message", "web")
    assert Preferences.default_cell("support_message", "email")
    refute Preferences.default_cell("support_message", "push")
    refute Preferences.default_cell("support_message", "telegram")
  end

  test "members with access to the app are notified, members without access get nothing", ctx do
    %{tenant: t, app: app, other_app: other_app} = ctx
    all = user_fixture(t, %{role: "viewer"})
    editor_for_app = restricted_actor(t, "editor", [app])
    editor_for_other = restricted_actor(t, "editor", [other_app])
    disabled = user_fixture(t, %{enabled: false})

    ids = Core.notify_support_message(t.id, app.id, title: "Neue Konversation", body: "\"App stürzt ab\"")

    assert length(ids) >= 2

    assert [%{type: "support_message", title: "Neue Konversation", body: "\"App stürzt ab\"", app_id: app_id}] =
             notifications(t, all.id)

    assert app_id == app.id
    assert [%{type: "support_message"}] = notifications(t, editor_for_app.user_id)
    assert [] = notifications(t, editor_for_other.user_id)
    assert [] = notifications(t, disabled.id)
  end

  test "a default title names the app; unknown apps and apps of another tenant notify nobody", ctx do
    %{tenant: t, app: app} = ctx
    user = user_fixture(t)
    Core.notify_support_message(t.id, app.id)
    assert [%{title: "Neue Support-Nachricht: " <> name}] = notifications(t, user.id)
    assert name == app.name

    assert [] = Core.notify_support_message(t.id, Ash.UUID.generate())
    b = TestTenants.b()
    assert [] = Core.notify_support_message(b.id, app.id)
    assert [] = notifications(b, user.id)
  end

  test "personal settings win: event matrix, master switch and muted apps", ctx do
    %{tenant: t, app: app} = ctx
    muted = user_fixture(t)
    preferences_fixture(t, muted, %{muted_app_ids_json: Jason.encode!([app.id])})

    switched_off = user_fixture(t)
    preferences_fixture(t, switched_off, %{web_enabled: false})

    off_in_matrix = user_fixture(t)
    :ok = Preferences.save_matrix(t.id, :system, off_in_matrix.id, %{"assigned:web" => true})

    on = user_fixture(t)

    Core.notify_support_message(t.id, app.id, body: "x")

    assert [] = notifications(t, muted.id)
    assert [] = notifications(t, switched_off.id)
    assert [] = notifications(t, off_in_matrix.id)
    assert [%{type: "support_message"}] = notifications(t, on.id)
  end

  test "a group key creates one notification per user", ctx do
    %{tenant: t, app: app} = ctx
    user = user_fixture(t)
    Core.notify_support_message(t.id, app.id, group_key: "support:message:1")
    Core.notify_support_message(t.id, app.id, group_key: "support:message:1")
    Core.notify_support_message(t.id, app.id, group_key: "support:message:2")
    assert length(notifications(t, user.id)) == 2
  end

  test "the matrix stores the new type and the check constraint accepts it", ctx do
    %{tenant: t} = ctx
    user = user_fixture(t)
    :ok = Preferences.save_matrix(t.id, :system, user.id, %{"support_message:web" => true})
    assert Preferences.matrix(t.id, user.id)["support_message:web"]
    refute Preferences.matrix(t.id, user.id)["support_message:email"]
  end
end
