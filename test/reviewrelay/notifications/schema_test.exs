defmodule ReviewRelay.Notifications.SchemaTest do
  @moduledoc "Ports of the Notifications checks in src/scripts/db-test.ts and the index guard of review-regression-test.ts."
  use ReviewRelay.DataCase, async: true

  alias ReviewRelay.Notifications.{CollaborationChannel, CollaborationUserLink, NotificationChannelPreference}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, opts: ReviewRelay.Tenancy.system_opts(tenant.id)}
  end

  test "db-test.ts: Notification channel CHECK", %{tenant: tenant, opts: opts} do
    user = user_fixture(tenant)

    assert {:ok, _} =
             NotificationChannelPreference
             |> Ash.Changeset.for_create(:create, %{
               user_id: user.id,
               event_type: "draft_ready",
               channel: "telegram",
               enabled: true
             })
             |> Ash.create(opts)

    assert {:error, _} =
             NotificationChannelPreference
             |> Ash.Changeset.for_create(:create, %{
               user_id: user.id,
               event_type: "draft_ready",
               channel: "sms",
               enabled: true
             })
             |> Ash.create(opts)
  end

  test "db-test.ts: Collaboration FK", %{tenant: tenant, opts: opts} do
    user = user_fixture(tenant)

    channel =
      create!(tenant, CollaborationChannel, %{
        kind: "slack",
        name: "Slack",
        webhook_encrypted: "encrypted",
        enabled: true
      })

    assert {:ok, _} =
             CollaborationUserLink
             |> Ash.Changeset.for_create(:create, %{channel_id: channel.id, external_user_id: "U123", user_id: user.id})
             |> Ash.create(opts)

    assert {:error, _} =
             CollaborationUserLink
             |> Ash.Changeset.for_create(:create, %{channel_id: "missing", external_user_id: "U999", user_id: user.id})
             |> Ash.create(opts)
  end

  test "review-regression-test.ts: notification index guards (new-review dedupe, alert fatigue window)", %{
    tenant: tenant
  } do
    %{rows: rows} =
      ReviewRelay.Repo.query!(
        "SELECT indexname FROM pg_indexes WHERE schemaname = $1 AND tablename = 'notifications'",
        [
          ReviewRelay.Tenancy.prefix(tenant.id)
        ]
      )

    names = List.flatten(rows)
    assert "notifications_review_type_idx" in names
    assert "notifications_created_idx" in names
    assert "notifications_user_idx" in names
  end
end
