defmodule ReviewRelay.Insights.CollaborationChannelsTest do
  @moduledoc "collab_save / collab_link / collab_delete of the former /api/intelligence/analyst route."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Insights.CollaborationChannels

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: admin_actor(tenant)}
  end

  test "save validates name/webhook (HTTPS) and stores secrets encrypted; audit collaboration.channel_saved",
       %{tenant: tenant, admin: admin} do
    assert {:error, %ReviewRelay.UserError{en: "Name and webhook are required."}} =
             CollaborationChannels.save(admin, %{name: " ", webhook: "https://hooks.slack.test/x"})

    assert {:error, %ReviewRelay.UserError{}} =
             CollaborationChannels.save(admin, %{name: "Team", webhook: "http://hooks.slack.test/x"})

    assert {:ok, id} =
             CollaborationChannels.save(admin, %{
               kind: "slack",
               name: " Team ",
               webhook: "https://hooks.slack.test/services/abc",
               signing_secret: "s3cr3t"
             })

    row = hd(sql!(tenant, "SELECT * FROM collaboration_channels WHERE id=$1", [id]))
    assert row["name"] == "Team"
    assert row["kind"] == "slack"
    assert String.starts_with?(row["webhook_encrypted"], "v2t.")
    refute row["webhook_encrypted"] =~ "hooks.slack.test"
    assert ReviewRelay.Crypto.decrypt_secret(tenant.id, row["signing_secret_encrypted"]) == {:ok, "s3cr3t"}

    assert value!(
             tenant,
             "SELECT COUNT(*) FROM audit_logs WHERE event='collaboration.channel_saved' AND entity_id=$1",
             [id]
           ) == 1

    assert {:ok, ^id} =
             CollaborationChannels.save(admin, %{
               id: id,
               kind: "teams",
               name: "Teams",
               webhook: "https://teams.test/hook",
               enabled: false
             })

    row = hd(sql!(tenant, "SELECT * FROM collaboration_channels WHERE id=$1", [id]))
    assert row["kind"] == "teams"
    assert row["enabled"] == false
    assert ReviewRelay.Crypto.decrypt_secret(tenant.id, row["signing_secret_encrypted"]) == {:ok, "s3cr3t"}

    assert :ok = CollaborationChannels.delete(admin, id)
    assert value!(tenant, "SELECT COUNT(*) FROM collaboration_channels") == 0
  end

  test "link_user upserts per channel and external id; disabled users and invalid ids are rejected",
       %{tenant: tenant, admin: admin} do
    {:ok, channel_id} = CollaborationChannels.save(admin, %{name: "C", webhook: "https://hooks.slack.test/c"})
    user = user_fixture(tenant)
    other = user_fixture(tenant)
    disabled = user_fixture(tenant, enabled: false)

    assert :ok = CollaborationChannels.link_user(admin, channel_id, " U123 ", user.id)
    assert :ok = CollaborationChannels.link_user(admin, channel_id, "U123", other.id)
    assert value!(tenant, "SELECT user_id FROM collaboration_user_links WHERE external_user_id='U123'") == other.id
    assert value!(tenant, "SELECT COUNT(*) FROM collaboration_user_links") == 1

    assert {:error, %ReviewRelay.UserError{en: "User not found."}} =
             CollaborationChannels.link_user(admin, channel_id, "U9", disabled.id)

    assert {:error, %ReviewRelay.UserError{en: "External user ID is invalid."}} =
             CollaborationChannels.link_user(admin, channel_id, String.duplicate("x", 201), user.id)
  end

  test "non-admins cannot write channels (resource policy)", %{tenant: tenant} do
    {_user, editor} = restricted_actor(tenant, [], "editor")

    assert {:error, %ReviewRelay.UserError{}} =
             CollaborationChannels.save(editor, %{name: "C", webhook: "https://hooks.slack.test/c"})

    assert value!(tenant, "SELECT COUNT(*) FROM collaboration_channels") == 0
  end
end
