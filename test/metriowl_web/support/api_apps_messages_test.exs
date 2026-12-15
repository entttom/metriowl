defmodule MetriOwlWeb.Support.APIAppsMessagesTest do
  @moduledoc """
  `support_conversation_messages_list` and `support_apps_list` (spec `api/rest-v1`, „Support für die Apps“, task 2.9
  of `add-mobile-apps`): messages page by page, newest first, with a cursor to the older ones; the apps with support
  set up; `support_conversation_get` unchanged; tenant B and apps without access see nothing.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.SupportFixtures

  alias MetriOwl.Accounts.UserAppAccess

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Support Paging App")
    installation = installation_fixture(a, app)
    conversation = conversation_fixture(a, app, installation, %{subject: "Long chat"})
    base = DateTime.add(DateTime.utc_now(), -3600)

    messages =
      for i <- 1..120 do
        message_fixture(a, conversation, %{
          body: "Message #{i}",
          author_kind: if(rem(i, 2) == 0, do: "team", else: "user"),
          internal: rem(i, 30) == 0,
          created_at: DateTime.add(base, i, :second)
        })
      end

    viewer = user_fixture(a, role: "viewer")

    %{
      a: a,
      b: TestTenants.b(),
      app: app,
      conversation: conversation,
      messages: messages,
      token: api_token(a, viewer, ["support:read"])
    }
  end

  defp get_json(tenant, token, path), do: build_conn() |> api_headers(tenant, token) |> get("/api" <> path)

  defp bodies(list), do: Enum.map(list, & &1["body"])

  describe "support_conversation_messages_list" do
    test "120 messages: the 50 newest first with a cursor, then the older ones", %{a: a, conversation: c, token: t} do
      path = "/v1/support/conversations/#{c.id}/messages"

      assert %{"data" => first, "nextCursor" => cursor} = a |> get_json(t, path <> "?limit=50") |> json_response(200)
      assert bodies(first) == Enum.map(120..71//-1, &"Message #{&1}")
      assert is_binary(cursor)
      assert %{"internal" => true, "authorKind" => "team"} = Enum.find(first, &(&1["body"] == "Message 90"))

      assert %{"data" => second, "nextCursor" => cursor2} =
               a |> get_json(t, path <> "?limit=50&cursor=#{cursor}") |> json_response(200)

      assert bodies(second) == Enum.map(70..21//-1, &"Message #{&1}")

      assert %{"data" => third, "nextCursor" => nil} =
               a |> get_json(t, path <> "?limit=50&cursor=#{cursor2}") |> json_response(200)

      assert bodies(third) == Enum.map(20..1//-1, &"Message #{&1}")

      # Default page size 50.
      assert %{"data" => default} = a |> get_json(t, path) |> json_response(200)
      assert length(default) == 50

      assert %{"error" => "invalid_cursor"} =
               a |> get_json(t, path <> "?cursor=not-a-cursor") |> json_response(400)
    end

    test "messages carry their images like support_conversation_get", %{a: a, conversation: c, token: t} do
      message = message_fixture(a, c, %{body: "With image", created_at: DateTime.utc_now()})
      attachment = attachment_fixture(a, message)

      assert %{
               "data" => [
                 %{"body" => "With image", "attachments" => [%{"id" => id, "contentType" => "image/jpeg"}]} | _
               ]
             } =
               a |> get_json(t, "/v1/support/conversations/#{c.id}/messages?limit=1") |> json_response(200)

      assert id == attachment.id
    end

    test "support_conversation_get stays unchanged: every message, oldest first", %{a: a, conversation: c, token: t} do
      assert %{"data" => %{"messages" => messages, "subject" => "Long chat"}} =
               a |> get_json(t, "/v1/support/conversations/#{c.id}") |> json_response(200)

      assert length(messages) == 120
      assert hd(messages)["body"] == "Message 1"
      refute Map.has_key?(hd(messages), "nextCursor")
    end

    test "hidden messages of blocked installations stay hidden", %{a: a, conversation: c, token: t} do
      message_fixture(a, c, %{body: "Hidden text", hidden: true, created_at: DateTime.utc_now()})

      conn = get_json(a, t, "/v1/support/conversations/#{c.id}/messages?limit=200")
      assert %{"data" => list} = json_response(conn, 200)
      assert length(list) == 120
      refute conn.resp_body =~ "Hidden text"
    end

    test "an app without access, an unknown conversation and tenant B answer 404", %{
      a: a,
      b: b,
      conversation: c
    } do
      restricted = user_fixture(a, role: "editor", access_all_apps: false)
      token = api_token(a, restricted, ["support:read"])
      assert a |> get_json(token, "/v1/support/conversations/#{c.id}/messages") |> json_response(404)

      viewer = user_fixture(a, role: "viewer")

      assert a
             |> get_json(api_token(a, viewer, ["support:read"]), "/v1/support/conversations/x/messages")
             |> json_response(404)

      conn = get_json(b, full_token(b, TestTenants.admin(b)), "/v1/support/conversations/#{c.id}/messages")
      assert json_response(conn, 404)
      refute conn.resp_body =~ "Message 1"
    end

    test "needs support:read", %{a: a, conversation: c} do
      token = api_token(a, TestTenants.admin(a), ["reviews:read"])

      assert %{"error" => "missing_permission"} =
               a |> get_json(token, "/v1/support/conversations/#{c.id}/messages") |> json_response(403)
    end
  end

  describe "support_apps_list" do
    test "the accessible apps with support set up", %{a: a, app: app, token: token} do
      settings_only = app_fixture(a, name: "Settings Only App")
      setting_fixture(a, settings_only, %{expected_response: "one_day"})
      installs_only = app_fixture(a, name: "Installations Only App")
      installation_fixture(a, installs_only)
      _plain = app_fixture(a, name: "No Support App")

      assert %{"data" => apps} = a |> get_json(token, "/v1/support/apps") |> json_response(200)
      names = Map.new(apps, &{&1["appId"], &1["name"]})

      assert names[app.id] == "Support Paging App"
      assert names[settings_only.id] == "Settings Only App"
      assert names[installs_only.id] == "Installations Only App"
      refute "No Support App" in Map.values(names)

      restricted = user_fixture(a, role: "viewer", access_all_apps: false)
      MetriOwl.Fixtures.create!(a, UserAppAccess, %{user_id: restricted.id, app_id: settings_only.id})

      assert %{"data" => [%{"appId" => only}]} =
               a |> get_json(api_token(a, restricted, ["support:read"]), "/v1/support/apps") |> json_response(200)

      assert only == settings_only.id
    end

    test "no support set up anywhere: an empty list", %{a: a} do
      restricted = user_fixture(a, role: "editor", access_all_apps: false)
      plain = app_fixture(a, name: "Plain App")
      MetriOwl.Fixtures.create!(a, UserAppAccess, %{user_id: restricted.id, app_id: plain.id})

      assert %{"data" => []} =
               a |> get_json(api_token(a, restricted, ["support:read"]), "/v1/support/apps") |> json_response(200)
    end

    test "tenant B sees none of tenant A's apps", %{b: b} do
      conn = get_json(b, full_token(b, TestTenants.admin(b)), "/v1/support/apps")
      assert %{"data" => apps} = json_response(conn, 200)
      refute conn.resp_body =~ "Support Paging App"
      assert is_list(apps)
    end
  end
end
