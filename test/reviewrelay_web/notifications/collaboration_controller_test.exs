defmodule ReviewRelayWeb.CollaborationControllerTest do
  # Port of src/app/api/collaboration/action/route.ts, src/app/api/collaboration/slack/[tenant](/[channelId])/route.ts
  # and the "Slack callback exempt from CSRF/origin/session" check of src/scripts/web-security-test.ts.
  use ReviewRelayWeb.ConnCase, async: true

  alias ReviewRelay.Notifications.{
    Collaboration,
    CollaborationAction,
    CollaborationChannel,
    CollaborationUserLink,
    Data
  }

  setup do
    tenant = TestTenants.a()
    editor = user_fixture(tenant, %{role: "editor"})
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)

    channel =
      create!(tenant, CollaborationChannel, %{
        kind: "slack",
        name: "Slack",
        webhook_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, "https://hooks.slack.com/services/x"),
        signing_secret_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, "slack-signing-secret"),
        enabled: true
      })

    %{tenant: tenant, editor: editor, review: review, channel: channel}
  end

  defp used?(tenant, raw, action) do
    hash = Collaboration.token_hash(raw, action)

    CollaborationAction
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    |> Enum.find(&(&1.action_token_hash == hash))
    |> Map.get(:used_at)
    |> Kernel.!=(nil)
  end

  describe "action links (Teams)" do
    test "signed-out visitors are redirected to the login", %{conn: conn} do
      conn = conn |> init_test_session(%{}) |> get("/api/collaboration/action?token=rrca_x&action=assign")
      assert redirected_to(conn) == "/login"
    end

    test "GET only renders a confirmation and never consumes the token", %{
      conn: conn,
      tenant: tenant,
      editor: editor,
      review: review,
      channel: channel
    } do
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      conn = log_in_user(conn, tenant, editor)
      response = get(conn, "/api/collaboration/action?token=#{URI.encode_www_form(token)}&action=assign")
      html = html_response(response, 200)
      assert html =~ "Aktion bestätigen"
      assert html =~ "Review mir zuweisen?"
      assert get_resp_header(response, "cache-control") == ["no-store"]
      assert get_resp_header(response, "referrer-policy") == ["no-referrer"]
      refute used?(tenant, token, "assign")
      assert is_nil(Data.reload(tenant.id, review).assigned_user_id)

      assert html_response(get(conn, "/api/collaboration/action?token=x&action=delete_all"), 400) =~
               "Aktionstoken ungültig"
    end

    test "POST performs the action once; a replay fails", %{
      conn: conn,
      tenant: tenant,
      editor: editor,
      review: review,
      channel: channel
    } do
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      conn = log_in_user(conn, tenant, editor)

      html = html_response(post(conn, "/api/collaboration/action", %{"token" => token, "action" => "assign"}), 200)
      assert html =~ "Aktion ausgeführt"
      assert html =~ "Review wurde dir zugewiesen."
      assert Data.reload(tenant.id, review).assigned_user_id == editor.id

      assert html_response(post(conn, "/api/collaboration/action", %{"token" => token, "action" => "assign"}), 400) =~
               "bereits verwendet"
    end

    test "a viewer's click does not consume the token", %{conn: conn, tenant: tenant, review: review, channel: channel} do
      viewer = user_fixture(tenant, %{role: "viewer"})
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      conn = log_in_user(conn, tenant, viewer)

      assert html_response(post(conn, "/api/collaboration/action", %{"token" => token, "action" => "assign"}), 400) =~
               "Bearbeitungsrecht erforderlich."

      refute used?(tenant, token, "assign")
    end

    test "a user of tenant B cannot use tenant A's token", %{
      conn: conn,
      tenant: tenant,
      review: review,
      channel: channel
    } do
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      other = TestTenants.b()
      conn = log_in_user(conn, other, TestTenants.admin(other))

      assert html_response(post(conn, "/api/collaboration/action", %{"token" => token, "action" => "assign"}), 400) =~
               "Aktionstoken ungültig"

      refute used?(tenant, token, "assign")
    end
  end

  describe "Slack callback" do
    defp slack_body(review_id, token, user_id \\ "U123") do
      payload = %{
        "user" => %{"id" => user_id},
        "actions" => [%{"action_id" => "assign", "value" => "#{review_id}|#{token}"}]
      }

      "payload=" <> URI.encode_www_form(Jason.encode!(payload))
    end

    defp slack_post(conn, path, body, signature \\ nil) do
      ts = Integer.to_string(System.os_time(:second))
      signature = signature || Collaboration.slack_signature("slack-signing-secret", ts, body)

      conn
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> put_req_header("x-slack-request-timestamp", ts)
      |> put_req_header("x-slack-signature", signature)
      |> post(path, body)
    end

    test "Slack callback exempt from CSRF/origin/session: a cross-site POST reaches the signature check", %{
      conn: conn,
      tenant: tenant,
      review: review,
      channel: channel
    } do
      conn =
        conn
        |> put_req_header("origin", "https://evil.example")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> slack_post(
          "/api/collaboration/slack/#{tenant.slug}/#{channel.id}",
          slack_body(review.id, "x"),
          "v0=" <> String.duplicate("0", 64)
        )

      assert json_response(conn, 403) == %{
               "response_type" => "ephemeral",
               "text" => "Die Aktion konnte nicht verifiziert oder ausgeführt werden."
             }
    end

    test "valid signature, linked user and token → ephemeral answer", %{
      conn: conn,
      tenant: tenant,
      editor: editor,
      review: review,
      channel: channel
    } do
      create!(tenant, CollaborationUserLink, %{channel_id: channel.id, external_user_id: "U123", user_id: editor.id})
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      body = slack_body(review.id, token)

      conn = slack_post(conn, "/api/collaboration/slack/#{tenant.slug}/#{channel.id}", body)
      assert json_response(conn, 200) == %{"response_type" => "ephemeral", "text" => "Review wurde dir zugewiesen."}
      assert Data.reload(tenant.id, review).assigned_user_id == editor.id
    end

    test "unlinked Slack users and unknown tenants are rejected", %{
      conn: conn,
      tenant: tenant,
      review: review,
      channel: channel
    } do
      token = Collaboration.issue_token(tenant.id, channel.id, review.id, "assign")
      body = slack_body(review.id, token, "U999")
      assert json_response(slack_post(conn, "/api/collaboration/slack/#{tenant.slug}/#{channel.id}", body), 403)
      refute used?(tenant, token, "assign")

      assert %{"text" => "Not found"} =
               json_response(
                 slack_post(build_conn(), "/api/collaboration/slack/no-such-tenant/#{channel.id}", body),
                 404
               )
    end

    test "the tenant-less Slack route always answers 404", %{conn: conn, tenant: tenant} do
      assert json_response(post(conn, "/api/collaboration/slack/#{tenant.slug}", %{}), 404) == %{
               "response_type" => "ephemeral",
               "text" => "Tenant-scoped Slack callback required."
             }
    end
  end
end
