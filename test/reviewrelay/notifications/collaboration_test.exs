defmodule ReviewRelay.Notifications.CollaborationTest do
  use ReviewRelay.DataCase, async: false

  require Ash.Query

  alias ReviewRelay.Notifications.{Collaboration, CollaborationAction, CollaborationChannel, Ext}
  alias ReviewRelay.Reviews.{Review, ReviewDraft}

  defmodule FailingDrafts do
    @moduledoc false
    def generate(_tenant_id, _review, _opts),
      do: {:error, ReviewRelay.UserError.new("OpenAI fehlt.", "OpenAI missing.")}
  end

  defmodule OkPublishing do
    @moduledoc false
    # Result shape of `ReviewRelay.Reviews.Publishing.publish_draft/5`; writes nothing.
    def publish_draft(_tenant_id, _actor, _review_id, _draft_id, opts) do
      send(self(), {:ok_publishing, opts})
      {:ok, %{state: "published", store_state: "PUBLISHED", response_id: "resp-1"}}
    end
  end

  defmodule FreshDrafts do
    @moduledoc false
    def draft_stale_reason(_tenant_id, _review, _draft), do: nil
    def next_draft_version(_tenant_id, _review_id), do: 1
  end

  setup do
    on_exit(&Ext.clear_overrides/0)
    ReviewRelay.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant)
    review = review_fixture(tenant, app, %{rating: 1, body: "x"})

    channel =
      create!(tenant, CollaborationChannel, %{
        app_id: app.id,
        kind: "teams",
        name: "Teams",
        webhook_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, "https://teams.example.com/hook"),
        enabled: true
      })

    %{tenant: tenant, admin: admin, app: app, review: review, channel: channel}
  end

  defp used?(tenant, raw, action) do
    hash = Collaboration.token_hash(raw, action)

    CollaborationAction
    |> Ash.Query.filter(action_token_hash == ^hash)
    |> Ash.read_one!(ReviewRelay.Tenancy.system_opts(tenant.id))
    |> Map.fetch!(:used_at)
    |> Kernel.!=(nil)
  end

  test "review-regression-test.ts: collaboration token claim/release/replay", ctx do
    %{tenant: tenant, review: review, channel: channel, admin: admin} = ctx
    viewer = user_fixture(tenant, %{role: "viewer"})
    editor = user_fixture(tenant, %{role: "editor"})

    # approve without permission or without an open draft must not consume the token
    approve = Collaboration.issue_token(tenant.id, channel.id, review.id, "approve")

    for user <- [viewer, editor, admin] do
      assert {:error, _} = Collaboration.perform_token_action(tenant.id, approve, "approve", user)
      refute used?(tenant, approve, "approve")
    end

    # a viewer click does not burn the assign token; the editor's click consumes it
    assign = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
    assert {:error, _} = Collaboration.perform_token_action(tenant.id, assign, "assign", viewer)
    refute used?(tenant, assign, "assign")

    assert {:ok, "Review wurde dir zugewiesen."} =
             Collaboration.perform_token_action(tenant.id, assign, "assign", editor)

    assert used?(tenant, assign, "assign")
    assert Ash.get!(Review, review.id, ReviewRelay.Tenancy.system_opts(tenant.id)).assigned_user_id == editor.id

    # replay is rejected
    assert {:error, %{de: "Aktionstoken ungültig, abgelaufen oder bereits verwendet."}} =
             Collaboration.perform_token_action(tenant.id, assign, "assign", editor)

    # a failing external step after the claim releases the token
    Ext.put_override(ReviewRelay.AI.Drafts, FailingDrafts)
    draft = Collaboration.issue_token(tenant.id, channel.id, review.id, "ai_draft")
    assert {:error, %{de: "OpenAI fehlt."}} = Collaboration.perform_token_action(tenant.id, draft, "ai_draft", editor)
    refute used?(tenant, draft, "ai_draft")

    # a token bound to another action is not accepted
    assert {:error, _} = Collaboration.perform_token_action(tenant.id, draft, "assign", editor)
  end

  test "approve publishes the latest open draft through the publish contract", ctx do
    %{tenant: tenant, review: review, channel: channel, admin: admin} = ctx
    Ext.put_override(ReviewRelay.Reviews.Publishing, OkPublishing)
    Ext.put_override(ReviewRelay.Reviews.Collaboration, FreshDrafts)
    draft = create!(tenant, ReviewDraft, %{review_id: review.id, body: "Danke!", status: "awaiting_approval"})
    token = Collaboration.issue_token(tenant.id, channel.id, review.id, "approve")

    assert {:ok, _} = Collaboration.perform_token_action(tenant.id, token, "approve", admin)
    assert_received {:ok_publishing, opts}
    assert opts[:source] == "collaboration" and opts[:user_id] == admin.id
    assert used?(tenant, token, "approve")
    assert Ash.get!(ReviewDraft, draft.id, ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "approve through the real Publishing path (mocked App Store): one update and one audit event", ctx do
    %{tenant: tenant, channel: channel, admin: admin} = ctx
    ReviewRelay.ReviewsFakes.install()
    Ext.put_override(ReviewRelay.Reviews.Collaboration, FreshDrafts)
    ReviewRelay.ReviewsFixtures.stub_apple_publish("PUBLISHED")
    app = ReviewRelay.ReviewsFixtures.apple_app_fixture(tenant)

    channel
    |> Ash.Changeset.for_update(:update, %{app_id: app.id})
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

    review = review_fixture(tenant, app, %{rating: 1, status: "awaiting_approval", snoozed_until: DateTime.utc_now()})
    draft = create!(tenant, ReviewDraft, %{review_id: review.id, body: "Danke!", status: "awaiting_approval"})
    token = Collaboration.issue_token(tenant.id, channel.id, review.id, "approve")

    assert {:ok, _} = Collaboration.perform_token_action(tenant.id, token, "approve", admin)
    assert_received {:apple_publish, _}
    reloaded = Ash.get!(Review, review.id, ReviewRelay.Tenancy.system_opts(tenant.id))
    assert reloaded.status == "published"
    assert reloaded.published_response_state == "PUBLISHED"
    assert reloaded.published_response_id == "apple-resp-1"
    assert reloaded.snoozed_until == nil

    assert %{status: "submitted", approved_by_user_id: approver} =
             Ash.get!(ReviewDraft, draft.id, ReviewRelay.Tenancy.system_opts(tenant.id))

    assert approver == admin.id

    assert [audit] =
             ReviewRelay.Accounts.AuditLog
             |> Ash.Query.filter(event == "review.collaboration_published")
             |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

    assert audit.user_id == admin.id
    assert Jason.decode!(audit.detail)["storeState"] == "PUBLISHED"
  end

  test "sendReviewToCollaboration posts a Teams card with action links and stores hashed tokens", ctx do
    %{tenant: tenant, review: review} = ctx
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:hook, conn.host, Jason.decode!(body)})
      Plug.Conn.send_resp(conn, 200, "1")
    end)

    assert {:ok, %{sent: 1, failed: 0}} = Collaboration.send_review(tenant.id, review.id)
    assert_receive {:hook, "teams.example.com", %{"type" => "message", "attachments" => [%{"content" => card}]}}
    urls = Enum.map(card["actions"], & &1["url"])
    assert Enum.any?(urls, &String.contains?(&1, "/api/collaboration/action?token=rrca_"))
    assert length(Ash.read!(CollaborationAction, ReviewRelay.Tenancy.system_opts(tenant.id))) == 4
  end

  test "processCollaborationNotifications posts each new review once (audit marker)", ctx do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 200, "ok") end)
    assert %{reviews: 1, sent: 1} = Collaboration.process_notifications(ctx.tenant.id)
    assert %{reviews: 0} = Collaboration.process_notifications(ctx.tenant.id)
  end

  describe "Slack interactions" do
    setup ctx do
      slack =
        create!(ctx.tenant, CollaborationChannel, %{
          kind: "slack",
          name: "Slack",
          webhook_encrypted: ReviewRelay.Crypto.encrypt_secret(ctx.tenant.id, "https://hooks.slack.example.com/x"),
          signing_secret_encrypted: ReviewRelay.Crypto.encrypt_secret(ctx.tenant.id, "slack-secret"),
          enabled: true
        })

      editor = user_fixture(ctx.tenant, %{role: "editor"})
      {:ok, _} = Collaboration.link_user(actor(ctx.tenant, ctx.admin), slack.id, "U123", editor.id)
      %{slack: slack, editor: editor}
    end

    defp slack_body(review_id, token, action, user \\ "U123") do
      payload = Jason.encode!(%{user: %{id: user}, actions: [%{action_id: action, value: "#{review_id}|#{token}"}]})
      URI.encode_query(%{payload: payload})
    end

    defp signed(body, secret \\ "slack-secret", ts \\ System.os_time(:second)) do
      [
        {"x-slack-request-timestamp", Integer.to_string(ts)},
        {"x-slack-signature", Collaboration.slack_signature(secret, ts, body)}
      ]
    end

    test "valid signature + linked user + token performs the action (ephemeral answer)", ctx do
      token = Collaboration.issue_token(ctx.tenant.id, ctx.slack.id, ctx.review.id, "assign")
      body = slack_body(ctx.review.id, token, "assign")

      assert {:ok, %{response_type: "ephemeral", text: "Review wurde dir zugewiesen."}} =
               Collaboration.handle_slack(ctx.tenant.id, ctx.slack.id, body, signed(body))
    end

    test "bad signature, stale timestamp, unlinked user and foreign channel tokens are rejected", ctx do
      token = Collaboration.issue_token(ctx.tenant.id, ctx.slack.id, ctx.review.id, "assign")
      body = slack_body(ctx.review.id, token, "assign")

      assert {:error, :invalid_signature} =
               Collaboration.handle_slack(ctx.tenant.id, ctx.slack.id, body, signed(body, "wrong"))

      assert {:error, :expired} =
               Collaboration.handle_slack(
                 ctx.tenant.id,
                 ctx.slack.id,
                 body,
                 signed(body, "slack-secret", System.os_time(:second) - 400)
               )

      unlinked = slack_body(ctx.review.id, token, "assign", "U999")
      assert {:error, :not_linked} = Collaboration.handle_slack(ctx.tenant.id, ctx.slack.id, unlinked, signed(unlinked))

      teams_token = Collaboration.issue_token(ctx.tenant.id, ctx.channel.id, ctx.review.id, "assign")
      foreign = slack_body(ctx.review.id, teams_token, "assign")
      assert {:error, :token} = Collaboration.handle_slack(ctx.tenant.id, ctx.slack.id, foreign, signed(foreign))
      refute used?(ctx.tenant, token, "assign")
    end
  end

  test "saveCollaborationChannel validates name/webhook and encrypts secrets; admin only", ctx do
    actor = actor(ctx.tenant, ctx.admin)

    assert {:error, %{de: "Name und Webhook sind erforderlich."}} =
             Collaboration.save_channel(actor, %{kind: "slack", name: "", webhook: "https://x.example.com"})

    assert {:error, %{en: en}} =
             Collaboration.save_channel(actor, %{kind: "slack", name: "S", webhook: "https://127.0.0.1/hook"})

    assert en =~ "private or reserved"

    assert {:ok, id} =
             Collaboration.save_channel(actor, %{
               kind: "slack",
               name: "S",
               webhook: "https://hooks.slack.example.com/a",
               signing_secret: "sec"
             })

    channel = Ash.get!(CollaborationChannel, id, ReviewRelay.Tenancy.system_opts(ctx.tenant.id))
    assert {:ok, "sec"} = ReviewRelay.Crypto.decrypt_secret(ctx.tenant.id, channel.signing_secret_encrypted)

    # blank signing secret keeps the stored one
    assert {:ok, ^id} =
             Collaboration.save_channel(actor, %{
               id: id,
               kind: "slack",
               name: "S2",
               webhook: "https://hooks.slack.example.com/b"
             })

    channel = Ash.get!(CollaborationChannel, id, ReviewRelay.Tenancy.system_opts(ctx.tenant.id))
    assert {:ok, "sec"} = ReviewRelay.Crypto.decrypt_secret(ctx.tenant.id, channel.signing_secret_encrypted)

    editor = user_fixture(ctx.tenant, %{role: "editor"})

    assert {:error, _} =
             Collaboration.save_channel(actor(ctx.tenant, editor), %{
               kind: "teams",
               name: "T",
               webhook: "https://teams.example.com/x"
             })
  end
end
