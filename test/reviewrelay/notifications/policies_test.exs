defmodule ReviewRelay.Notifications.PoliciesTest do
  @moduledoc "Ash policies of the Notifications resources, incl. cross-tenant access (tenants A and B)."
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.Notifications

  alias ReviewRelay.Notifications.{
    Notification,
    NotificationPreference,
    PushSubscription,
    SmtpSetting,
    TelegramBot,
    WebhookDelivery
  }

  alias ReviewRelay.Tenancy

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    %{a: a, b: b}
  end

  defp denied?({:ok, []}), do: true
  defp denied?({:error, %Ash.Error.Forbidden{}}), do: true
  defp denied?(_), do: false

  test "a user of tenant B never reads tenant A's notifications, even when passing A's schema", %{a: a, b: b} do
    user_a = user_fixture(a)
    notification_fixture(a, user_a)
    actor_b = actor(b, TestTenants.admin(b))

    assert denied?(Ash.read(Notification, actor: actor_b, tenant: Tenancy.prefix(a.id)))
    assert {:ok, []} = Ash.read(Notification, Tenancy.opts(actor_b))
  end

  test "users read only their own notifications; others' rows cannot be marked read", %{a: a} do
    alice = user_fixture(a)
    bob = user_fixture(a)
    row = notification_fixture(a, alice)
    notification_fixture(a, bob)

    assert {:ok, [%{id: id}]} = Ash.read(Notification, Tenancy.opts(actor(a, alice)))
    assert id == row.id

    assert {:error, %Ash.Error.Forbidden{}} =
             row |> Ash.Changeset.for_update(:mark_read, %{}) |> Ash.update(Tenancy.opts(actor(a, bob)))

    assert {:ok, %{read_at: %DateTime{}}} =
             row |> Ash.Changeset.for_update(:mark_read, %{}) |> Ash.update(Tenancy.opts(actor(a, alice)))

    # Generic create/update actions are reserved for the system.
    assert {:error, %Ash.Error.Forbidden{}} =
             Notification
             |> Ash.Changeset.for_create(:create, %{user_id: alice.id, type: "mention", title: "t", body: "b"})
             |> Ash.create(Tenancy.opts(actor(a, alice)))
  end

  test "preferences and push subscriptions can only be written for oneself", %{a: a} do
    alice = user_fixture(a)
    bob = user_fixture(a)

    assert {:error, %Ash.Error.Forbidden{}} =
             NotificationPreference
             |> Ash.Changeset.for_create(:save_own, %{user_id: bob.id, web_enabled: false})
             |> Ash.create(Tenancy.opts(actor(a, alice)))

    assert {:ok, _} =
             NotificationPreference
             |> Ash.Changeset.for_create(:save_own, %{user_id: alice.id, web_enabled: false})
             |> Ash.create(Tenancy.opts(actor(a, alice)))

    assert {:error, %Ash.Error.Forbidden{}} =
             PushSubscription
             |> Ash.Changeset.for_create(:subscribe, %{
               user_id: bob.id,
               endpoint: "https://push.example.com/x",
               p256dh: String.duplicate("a", 60),
               auth: String.duplicate("b", 20)
             })
             |> Ash.create(Tenancy.opts(actor(a, alice)))

    preferences_fixture(a, bob)

    assert {:ok, []} =
             Ash.read(NotificationPreference |> Ash.Query.new(), Tenancy.opts(actor(a, alice))) |> own_only(alice)
  end

  test "workspace delivery settings, bots and webhook deliveries are admin-only", %{a: a} do
    smtp_fixture(a)
    editor = user_fixture(a, %{role: "editor"})
    admin = TestTenants.admin(a)

    for resource <- [SmtpSetting, TelegramBot, WebhookDelivery] do
      assert denied?(Ash.read(resource, Tenancy.opts(actor(a, editor))))
    end

    assert {:ok, [_]} = Ash.read(SmtpSetting, Tenancy.opts(actor(a, admin)))
  end

  # The own preference row only (another user's row is filtered out).
  defp own_only({:ok, rows}, user), do: {:ok, Enum.reject(rows, &(&1.user_id == user.id))}
end
