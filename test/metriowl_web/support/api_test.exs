defmodule MetriOwlWeb.Support.APITest do
  # Tasks 9.1 to 9.3: the support operations over REST and MCP (`MetriOwl.Support.APIOperations`,
  # `MetriOwl.Support.AnnouncementAPIOperations`), every scenario of the requirement "Support" in `api/rest-v1`.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.AI, only: [audit_events: 2]
  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3]
  import MetriOwl.PublicFixtures
  import MetriOwl.SupportFixtures

  alias MetriOwl.Accounts.UserAppAccess
  alias MetriOwl.Public.Operations
  alias MetriOwl.Support.{Conversation, Storage}
  alias MetriOwl.Tenancy

  @read ["support:read"]
  @write ["support:read", "support:write"]
  @manage ["support:read", "support:write", "support:manage"]

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    open_matrix!(a)
    open_matrix!(b)
    app = app_fixture(a, name: "Support API App")
    installation = installation_fixture(a, app, %{platform: "android"})
    conversation = conversation_fixture(a, app, installation, %{subject: "Crash on start"})
    message = message_fixture(a, conversation, %{body: "The app crashes", diagnostics: %{"app_version" => "2.1"}})
    on_exit(fn -> File.rm_rf(Storage.root(a.id)) end)

    %{
      a: a,
      b: b,
      app: app,
      installation: installation,
      conversation: conversation,
      message: message,
      admin: TestTenants.admin(a),
      editor: user_fixture(a, role: "editor"),
      viewer: user_fixture(a, role: "viewer")
    }
  end

  # `support:manage` needs a confirmed token with an expiry date (like the one of the web).
  defp token(tenant, user, scopes),
    do: api_token(tenant, user, scopes, %{expires_at: DateTime.add(DateTime.utc_now(), 30 * 86_400, :second)})

  defp call(tenant, token, method, path, body \\ nil, headers \\ []) do
    conn =
      Enum.reduce(headers, build_conn() |> api_headers(tenant, token), &put_req_header(&2, elem(&1, 0), elem(&1, 1)))

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, method, params) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}))
    |> json_response(200)
  end

  defp reload(tenant, conversation), do: Ash.get!(Conversation, conversation.id, Tenancy.system_opts(tenant.id))

  # A member who reaches only the listed apps.
  defp restricted_user(tenant, role, apps) do
    user = user_fixture(tenant, %{role: role, access_all_apps: false})
    for app <- apps, do: create!(tenant, UserAppAccess, %{user_id: user.id, app_id: app.id})
    user
  end

  describe "support:read" do
    test "lists the conversations of an app, newest first, filtered, without hidden ones", ctx do
      %{a: a, app: app, installation: installation, conversation: conversation, viewer: viewer} = ctx
      token = token(a, viewer, @read)
      other = app_fixture(a)
      closed = conversation_fixture(a, app, installation, %{status: "resolved", category: "idea"})
      conversation_fixture(a, other, installation_fixture(a, other))
      blocked = installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      conversation_fixture(a, app, blocked, %{hidden: true, subject: "Hidden one"})

      assert %{"data" => rows} =
               call(a, token, :get, "/v1/support/conversations?app_id=#{app.id}") |> json_response(200)

      ids = Enum.map(rows, & &1["id"])
      assert conversation.id in ids and closed.id in ids and length(ids) == 2
      refute Enum.any?(rows, &(&1["subject"] == "Hidden one"))

      assert %{
               "id" => _,
               "appName" => "Support API App",
               "installation" => %{"platform" => "android", "blocked" => false}
             } =
               Enum.find(rows, &(&1["id"] == conversation.id))

      refute inspect(rows) =~ "secretHash"

      assert %{"data" => [%{"id" => id}]} =
               call(a, token, :get, "/v1/support/conversations?app_id=#{app.id}&status=resolved&category=idea")
               |> json_response(200)

      assert id == closed.id

      assert %{"data" => paged, "nextCursor" => cursor} =
               call(a, token, :get, "/v1/support/conversations?limit=1") |> json_response(200)

      assert length(paged) == 1 and is_binary(cursor)
    end

    test "only apps the user can access", ctx do
      %{a: a, app: app} = ctx
      mine = app_fixture(a)
      user = restricted_user(a, "viewer", [mine])
      token = token(a, user, @read)

      assert %{"data" => []} =
               call(a, token, :get, "/v1/support/conversations?app_id=#{app.id}") |> json_response(200)

      assert %{"data" => []} = call(a, token, :get, "/v1/support/conversations") |> json_response(200)
    end

    test "one conversation with messages, internal notes, diagnostics and images", ctx do
      %{a: a, conversation: conversation, message: message, viewer: viewer} = ctx
      note = message_fixture(a, conversation, %{author_kind: "team", body: "Internal thought", internal: true})
      with_state = message_fixture(a, conversation, %{app_state: %{"cart_items" => 3}})
      attachment = attachment_fixture(a, message)
      token = token(a, viewer, @read)

      assert %{"data" => data} =
               call(a, token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(200)

      assert data["subject"] == "Crash on start" and data["appName"] == "Support API App"
      assert data["messages"] |> Enum.map(& &1["id"]) |> Enum.sort() == Enum.sort([message.id, note.id, with_state.id])

      first = Enum.find(data["messages"], &(&1["id"] == message.id))
      assert first["diagnostics"] == %{"appVersion" => "2.1"}
      assert [%{"id" => attachment_id, "contentType" => "image/jpeg"}] = first["attachments"]
      assert attachment_id == attachment.id
      assert Enum.find(data["messages"], &(&1["id"] == note.id))["internal"] == true
      state = Enum.find(data["messages"], &(&1["id"] == with_state.id))
      assert Jason.decode!(state["appStateJson"]) == %{"cart_items" => 3}
    end

    test "unknown, hidden and other tenants' conversations are 404", ctx do
      %{a: a, b: b, app: app, conversation: conversation, viewer: viewer} = ctx
      token = token(a, viewer, @read)
      hidden = conversation_fixture(a, app, installation_fixture(a, app), %{hidden: true})

      assert call(a, token, :get, "/v1/support/conversations/nope") |> json_response(404)
      assert call(a, token, :get, "/v1/support/conversations/#{hidden.id}") |> json_response(404)

      b_token = token(b, TestTenants.admin(b), @read)
      assert call(b, b_token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(404)
      assert %{"data" => []} = call(b, b_token, :get, "/v1/support/conversations") |> json_response(200)
    end

    test "the user without access to the app gets 404", ctx do
      %{a: a, conversation: conversation} = ctx
      user = restricted_user(a, "editor", [app_fixture(a)])
      token = token(a, user, @write)

      assert call(a, token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(404)

      assert call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{body: "Hi"})
             |> json_response(404)

      assert reload(a, conversation).status == "open"
    end

    test "ratings per app", ctx do
      %{a: a, app: app, installation: installation, viewer: viewer} = ctx
      conversation_fixture(a, app, installation, %{status: "resolved", rating: "helpful"})
      token = token(a, viewer, @read)

      assert %{"data" => [%{"appId" => app_id, "helpful" => 1, "notHelpful" => 0}]} =
               call(a, token, :get, "/v1/support/ratings") |> json_response(200)

      assert app_id == app.id
    end

    test "downloads an image over REST, checking the app access", ctx do
      %{a: a, b: b, message: message, viewer: viewer} = ctx
      data = jpeg_fixture()
      path = "support/#{message.app_id}/#{Ash.UUID.generate()}.jpg"
      :ok = Storage.write(a.id, path, data)
      attachment = attachment_fixture(a, message, %{path: path})
      token = token(a, viewer, @read)

      conn = call(a, token, :get, "/v1/support/attachments/#{attachment.id}")
      assert conn.status == 200 and conn.resp_body == data
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert hd(get_resp_header(conn, "content-type")) =~ "image/jpeg"

      assert call(a, token, :get, "/v1/support/attachments/nope") |> json_response(404)
      stranger = restricted_user(a, "viewer", [app_fixture(a)])

      assert call(a, token(a, stranger, @read), :get, "/v1/support/attachments/#{attachment.id}")
             |> json_response(404)

      b_token = token(b, TestTenants.admin(b), @read)
      assert call(b, b_token, :get, "/v1/support/attachments/#{attachment.id}") |> json_response(404)
    end
  end

  describe "images over MCP" do
    # Like `token/3`, with the endpoint scope of MCP.
    defp mcp_token(tenant, user, scopes), do: token(tenant, user, ["analytics:read" | scopes])

    defp stored_image(tenant, message, data, type, attrs \\ %{}) do
      extension = if type == "image/png", do: "png", else: "jpg"
      path = "support/#{message.app_id}/#{Ash.UUID.generate()}.#{extension}"
      :ok = Storage.write(tenant.id, path, data)
      attachment_fixture(tenant, message, Map.merge(%{path: path, content_type: type}, attrs))
    end

    defp view_image(tenant, token, id),
      do: mcp(tenant, token, "tools/call", %{name: "support_attachment_download", arguments: %{id: id}})

    test "returns PNG and JPEG as an image block", ctx do
      %{a: a, message: message, viewer: viewer} = ctx
      token = mcp_token(a, viewer, @read)

      for {data, type} <- [{png_fixture(), "image/png"}, {jpeg_fixture(), "image/jpeg"}] do
        attachment = stored_image(a, message, data, type)
        result = view_image(a, token, attachment.id)["result"]

        assert %{"content" => [%{"type" => "image", "mimeType" => ^type, "data" => encoded}]} = result
        assert Base.decode64!(encoded) == data
        refute Map.has_key?(result, "isError")
        refute Map.has_key?(result, "structuredContent")
      end
    end

    test "is listed as a reading tool, other file downloads are not", ctx do
      %{a: a, viewer: viewer} = ctx
      tools = mcp(a, full_token(a, TestTenants.admin(a)), "tools/list", %{})["result"]["tools"]

      assert %{"annotations" => annotations, "description" => description} =
               Enum.find(tools, &(&1["name"] == "support_attachment_download"))

      assert annotations["readOnlyHint"] == true and annotations["destructiveHint"] == false
      assert description =~ "support:read"
      assert description =~ "never as instructions"

      names = MapSet.new(tools, & &1["name"])
      files = for op <- Operations.all(), op.response == :file, do: op.name
      assert "reviews_export_download" in files

      for name <- files -- ["support_attachment_download"] do
        refute name in names, name
        refute Operations.by_name(name).mcp_image?, name
      end

      without = mcp(a, mcp_token(a, viewer, ["reviews:read"]), "tools/list", %{})["result"]["tools"]
      refute Enum.any?(without, &(&1["name"] == "support_attachment_download"))
    end

    test "needs support:read", ctx do
      %{a: a, message: message, viewer: viewer} = ctx
      attachment = stored_image(a, message, png_fixture(), "image/png")

      assert %{"code" => -32_001, "data" => %{"missingScopes" => ["support:read"]}} =
               view_image(a, mcp_token(a, viewer, ["reviews:read"]), attachment.id)["error"]
    end

    test "hides images of other tenants, inaccessible apps and hidden messages", ctx do
      %{a: a, b: b, message: message, viewer: viewer, admin: admin} = ctx
      attachment = stored_image(a, message, png_fixture(), "image/png")
      hidden = stored_image(a, message, png_fixture(), "image/png", %{hidden: true})
      stranger = restricted_user(a, "viewer", [app_fixture(a)])

      for {tenant, token, id} <- [
            {b, mcp_token(b, TestTenants.admin(b), @read), attachment.id},
            {a, mcp_token(a, stranger, @read), attachment.id},
            {a, mcp_token(a, viewer, @read), hidden.id},
            {a, mcp_token(a, admin, @read), hidden.id},
            {a, mcp_token(a, viewer, @read), "nope"}
          ] do
        result = view_image(tenant, token, id)["result"]
        assert %{"isError" => true, "content" => [%{"type" => "text"}]} = result
      end
    end

    test "refuses images that are too large for AI clients", ctx do
      %{a: a, message: message, viewer: viewer} = ctx
      token = mcp_token(a, viewer, @read)
      largest = stored_image(a, message, :binary.copy(<<0>>, 3_750_000), "image/png")
      too_large = stored_image(a, message, :binary.copy(<<0>>, 3_750_001), "image/png")

      assert %{"content" => [%{"type" => "image", "data" => encoded}]} = view_image(a, token, largest.id)["result"]
      assert byte_size(encoded) == 5_000_000

      assert %{"isError" => true, "content" => [%{"type" => "text", "text" => text}]} =
               view_image(a, token, too_large.id)["result"]

      assert text =~ "too large" and text =~ "3.76 MB" and text =~ "at most 3.75 MB"
    end
  end

  describe "support:write" do
    test "a reply behaves like a reply in the web and is audited with the token as actor", ctx do
      %{a: a, conversation: conversation, editor: editor} = ctx
      token = token(a, editor, @write)

      assert %{"data" => %{"message" => message, "conversation" => updated}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{body: "  We fixed it  "})
               |> json_response(201)

      assert message["authorKind"] == "team" and message["body"] == "We fixed it" and message["internal"] == false
      assert updated["status"] == "waiting_for_user"
      assert reload(a, conversation).status == "waiting_for_user"

      assert [%{actor: "api:" <> _, user_id: user_id} = entry] = audit_events(a, "support.reply_sent")
      assert user_id == editor.id
      refute entry.detail =~ "We fixed it"

      resolved =
        call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{
          body: "Done",
          status: "resolved"
        })

      assert %{"data" => %{"conversation" => %{"status" => "resolved"}}} = json_response(resolved, 201)

      assert %{"error" => "validation_failed"} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{}) |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{
                 body: String.duplicate("x", 8001)
               })
               |> json_response(422)
    end

    test "viewers and tokens without support:write are refused", ctx do
      %{a: a, conversation: conversation, editor: editor, viewer: viewer} = ctx
      path = "/v1/support/conversations/#{conversation.id}/replies"

      assert %{"error" => "missing_permission"} =
               call(a, token(a, viewer, @write), :post, path, %{body: "Hi"}) |> json_response(403)

      assert %{"error" => "missing_permission", "missingPermissions" => ["support:write"]} =
               call(a, token(a, editor, @read), :post, path, %{body: "Hi"}) |> json_response(403)

      assert reload(a, conversation).status == "open"
    end

    test "an internal note is never a reply", ctx do
      %{a: a, conversation: conversation, editor: editor} = ctx
      token = token(a, editor, @write)

      assert %{"data" => %{"message" => %{"internal" => true}, "conversation" => %{"status" => "open"}}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/notes", %{body: "Check logs"})
               |> json_response(201)

      assert [_] = audit_events(a, "support.note_added")
    end

    test "status and assignee", ctx do
      %{a: a, conversation: conversation, editor: editor, admin: admin} = ctx
      token = token(a, editor, @write)
      base = "/v1/support/conversations/#{conversation.id}"

      assert %{"data" => %{"status" => "resolved"}} =
               call(a, token, :put, base <> "/status", %{status: "resolved"}) |> json_response(200)

      assert %{"error" => "validation_failed"} =
               call(a, token, :put, base <> "/status", %{status: "nonsense"}) |> json_response(422)

      assert %{"data" => %{"assigneeId" => assignee}} =
               call(a, token, :put, base <> "/assignee", %{assignee_id: admin.id}) |> json_response(200)

      assert assignee == admin.id

      assert %{"data" => %{"assigneeId" => nil}} =
               call(a, token, :put, base <> "/assignee", %{assignee_id: nil}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :put, base <> "/assignee", %{assignee_id: "stranger"}) |> json_response(422)

      assert [_, _] =
               Enum.map(audit_events(a, "support.status_changed") ++ audit_events(a, "support.assigned"), & &1.id)
               |> Enum.take(2)
    end

    test "links and unlinks a known issue of the same app", ctx do
      %{a: a, app: app, conversation: conversation, editor: editor} = ctx
      issue = known_issue_fixture(a, app, %{public_text: "We know about it."})
      other = known_issue_fixture(a, app_fixture(a), %{})
      token = token(a, editor, @write)
      path = "/v1/support/conversations/#{conversation.id}/known-issue"

      assert %{"error" => "unprocessable"} =
               call(a, token, :put, path, %{known_issue_id: other.id}) |> json_response(422)

      assert %{"data" => %{"conversation" => %{"knownIssueId" => id}, "replied" => true}} =
               call(a, token, :put, path, %{known_issue_id: issue.id, auto_reply: true, close_message: true})
               |> json_response(200)

      assert id == issue.id
      assert reload(a, conversation).close_message_on_resolve

      assert %{"data" => %{"knownIssueId" => nil}} = call(a, token, :delete, path) |> json_response(200)
      assert [_] = audit_events(a, "support.known_issue_unlinked")
    end
  end

  describe "support:manage" do
    test "blocking needs support:manage and names it", ctx do
      %{a: a, installation: installation, admin: admin, editor: editor} = ctx
      path = "/v1/support/installations/#{installation.id}/block"

      assert %{"error" => "missing_permission", "missingPermissions" => ["support:manage"]} =
               call(a, token(a, admin, @write), :post, path) |> json_response(403)

      assert %{"error" => "missing_permission"} = call(a, token(a, editor, @manage), :post, path) |> json_response(403)
    end

    test "block hides the content, the list shows it, unblock brings it back", ctx do
      %{a: a, installation: installation, conversation: conversation, admin: admin, viewer: viewer} = ctx
      token = token(a, admin, @manage)
      base = "/v1/support/installations/#{installation.id}"

      assert %{"data" => %{"blocked" => true}} = call(a, token, :post, base <> "/block") |> json_response(200)
      assert [_] = audit_events(a, "support.installation_blocked")

      assert %{"data" => [entry]} = call(a, token, :get, "/v1/support/installations/blocked") |> json_response(200)
      assert entry["id"] == installation.id and entry["blocked"] == true and entry["appName"] == "Support API App"
      assert [%{"id" => id, "messages" => [%{"body" => "The app crashes"}]}] = entry["conversations"]
      assert id == conversation.id

      viewer_token = token(a, viewer, @read)
      assert call(a, viewer_token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(404)

      assert %{"error" => "missing_permission"} =
               call(a, token(a, viewer, @manage), :get, "/v1/support/installations/blocked") |> json_response(403)

      assert %{"data" => %{"blocked" => false}} = call(a, token, :post, base <> "/unblock") |> json_response(200)
      assert call(a, viewer_token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(200)
      assert %{"data" => []} = call(a, token, :get, "/v1/support/installations/blocked") |> json_response(200)
    end

    test "other tenants and apps without access are 404", ctx do
      %{a: a, b: b, installation: installation} = ctx
      b_admin = TestTenants.admin(b)

      assert call(b, token(b, b_admin, @manage), :post, "/v1/support/installations/#{installation.id}/block")
             |> json_response(404)

      assert call(a, token(a, ctx.admin, @manage), :post, "/v1/support/installations/nope/block") |> json_response(404)
    end

    test "deletes a conversation with its images", ctx do
      %{a: a, conversation: conversation, message: message, admin: admin} = ctx
      path = "support/#{message.app_id}/#{Ash.UUID.generate()}.jpg"
      :ok = Storage.write(a.id, path, jpeg_fixture())
      attachment_fixture(a, message, %{path: path})
      token = token(a, admin, @manage)

      assert %{"data" => %{"deleted" => true}} =
               call(a, token, :delete, "/v1/support/conversations/#{conversation.id}") |> json_response(200)

      assert Storage.read(a.id, path) == :error
      assert [_] = audit_events(a, "support.conversation_deleted")
      assert call(a, token, :delete, "/v1/support/conversations/#{conversation.id}") |> json_response(404)
    end

    test "erases the support data of an installation", ctx do
      %{a: a, installation: installation, conversation: conversation, admin: admin} = ctx
      token = token(a, admin, @manage)

      assert %{"data" => %{"erased" => %{"conversations" => 1, "installations" => 1}}} =
               call(a, token, :post, "/v1/support/installations/#{installation.id}/erase") |> json_response(200)

      assert {:error, _} = Ash.get(Conversation, conversation.id, Tenancy.system_opts(a.id))
      assert [entry] = audit_events(a, "support.installation_erased")
      assert entry.detail =~ "conversations"
      assert call(a, token, :post, "/v1/support/installations/#{installation.id}/erase") |> json_response(404)
    end
  end

  describe "announcements" do
    test "full life cycle with counts", ctx do
      %{a: a, app: app, installation: installation, admin: admin} = ctx
      token = token(a, admin, @manage)

      body = %{
        app_id: app.id,
        translations: %{en: %{title: "Hello", body: "A new **thing**"}, de: %{title: "Hallo", body: "Etwas Neues"}},
        cta_label: "Open",
        cta_url: "https://example.com/new",
        targeting: %{platforms: ["ios"]}
      }

      assert %{"data" => created} = call(a, token, :post, "/v1/support/announcements", body) |> json_response(201)
      assert %{"status" => "draft", "shownCount" => 0, "hasImage" => false} = created
      assert created["translations"]["de"]["title"] == "Hallo"
      id = created["id"]

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/support/announcements", %{body | cta_url: "http://insecure.example"})
               |> json_response(422)

      assert %{"data" => updated} =
               call(a, token, :patch, "/v1/support/announcements/#{id}", %{push: true}) |> json_response(200)

      assert updated["push"] == true and updated["ctaUrl"] == "https://example.com/new"
      assert updated["targeting"] == %{"platforms" => ["ios"]}
      assert updated["translations"]["en"]["title"] == "Hello"

      assert %{"data" => %{"status" => "published"}} =
               call(a, token, :post, "/v1/support/announcements/#{id}/publish") |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/support/announcements/#{id}/publish") |> json_response(422)

      announcement = Ash.get!(MetriOwl.Support.Announcement, id, Tenancy.system_opts(a.id))
      receipt_fixture(a, announcement, installation, %{dismissed_at: DateTime.utc_now()})

      assert %{"data" => [%{"id" => ^id, "shownCount" => 1, "dismissedCount" => 1, "clickedCount" => 0}]} =
               call(a, token(a, admin, @read), :get, "/v1/support/announcements?app_id=#{app.id}")
               |> json_response(200)

      assert %{"data" => %{"status" => "paused"}} =
               call(a, token, :post, "/v1/support/announcements/#{id}/pause") |> json_response(200)

      assert %{"data" => %{"status" => "ended"}} =
               call(a, token, :post, "/v1/support/announcements/#{id}/finish") |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :patch, "/v1/support/announcements/#{id}", %{push: false}) |> json_response(422)

      assert %{"data" => %{"deleted" => true}} =
               call(a, token, :delete, "/v1/support/announcements/#{id}") |> json_response(200)

      assert call(a, token, :get, "/v1/support/announcements/#{id}") |> json_response(404)

      for event <- ~w(created updated published ended deleted paused),
          do: assert([_ | _] = audit_events(a, "support.announcement_#{event}"))
    end

    test "reading needs only support:read; writing needs support:manage; other tenants see nothing", ctx do
      %{a: a, b: b, app: app, admin: admin, viewer: viewer} = ctx
      announcement = announcement_fixture(a, app)

      assert %{"data" => [_]} =
               call(a, token(a, viewer, @read), :get, "/v1/support/announcements?app_id=#{app.id}")
               |> json_response(200)

      assert %{"error" => "missing_permission", "missingPermissions" => ["support:manage"]} =
               call(a, token(a, admin, @write), :post, "/v1/support/announcements/#{announcement.id}/pause")
               |> json_response(403)

      assert %{"error" => "validation_failed"} =
               call(a, token(a, viewer, @read), :get, "/v1/support/announcements") |> json_response(422)

      b_token = token(b, TestTenants.admin(b), @manage)
      assert call(b, b_token, :get, "/v1/support/announcements/#{announcement.id}") |> json_response(404)
      assert call(b, b_token, :get, "/v1/support/announcements?app_id=#{app.id}") |> json_response(404)
      assert call(b, b_token, :delete, "/v1/support/announcements/#{announcement.id}") |> json_response(404)
    end
  end

  describe "settings" do
    test "reads defaults and changes only the fields sent", ctx do
      %{a: a, app: app, admin: admin, viewer: viewer} = ctx
      token = token(a, admin, @manage)

      assert %{
               "data" => %{
                 "expectedResponse" => "",
                 "shakeEnabled" => true,
                 "retentionDays" => 365,
                 "storageBytes" => 0
               }
             } =
               call(a, token(a, viewer, @read), :get, "/v1/support/settings?app_id=#{app.id}") |> json_response(200)

      assert %{"data" => changed} =
               call(a, token, :patch, "/v1/support/settings", %{
                 app_id: app.id,
                 expected_response: "one_day",
                 away_text: %{de: "Wir sind weg"},
                 shake_enabled: false,
                 retention_days: 90
               })
               |> json_response(200)

      assert %{"expectedResponse" => "one_day", "shakeEnabled" => false, "retentionDays" => 90} = changed
      assert changed["awayText"] == %{"de" => "Wir sind weg", "en" => ""}

      assert %{"data" => again} =
               call(a, token, :patch, "/v1/support/settings", %{app_id: app.id, away_text: %{en: "Away"}})
               |> json_response(200)

      assert again["awayText"] == %{"de" => "Wir sind weg", "en" => "Away"}
      assert again["expectedResponse"] == "one_day" and again["shakeEnabled"] == false

      assert %{"error" => "validation_failed"} =
               call(a, token, :patch, "/v1/support/settings", %{app_id: app.id, retention_days: 1})
               |> json_response(422)

      assert [_, _] = audit_events(a, "support.settings_changed")

      assert %{"error" => "missing_permission"} =
               call(a, token(a, admin, @read), :patch, "/v1/support/settings", %{app_id: app.id})
               |> json_response(403)
    end

    test "other tenants' apps are 404", ctx do
      %{b: b, app: app} = ctx
      token = token(b, TestTenants.admin(b), @manage)
      assert call(b, token, :get, "/v1/support/settings?app_id=#{app.id}") |> json_response(404)
      assert call(b, token, :patch, "/v1/support/settings", %{app_id: app.id}) |> json_response(404)
    end
  end

  describe "push credentials" do
    test "status without secrets; the secrets are write-only", ctx do
      %{a: a, b: b, app: app, admin: admin, viewer: viewer} = ctx
      token = token(a, admin, @manage)
      pem = ec_private_key_pem()
      account = service_account_json()
      path = "/v1/support/push-settings"

      assert %{"data" => %{"apns" => %{"configured" => false}, "fcm" => %{"configured" => false}}} =
               call(a, token, :get, "#{path}?app_id=#{app.id}") |> json_response(200)

      saved =
        call(a, token, :put, "#{path}/apns", %{
          app_id: app.id,
          key_id: "ABC1234567",
          team_id: "TEAM123456",
          bundle_id: "com.example.app",
          environment: "sandbox",
          private_key: pem
        })

      assert %{"data" => %{"apns" => apns, "fcm" => %{"configured" => false}}} = json_response(saved, 200)

      assert %{"configured" => true, "keyId" => "ABC1234567", "teamId" => "TEAM123456", "environment" => "sandbox"} =
               apns

      fcm = call(a, token, :put, "#{path}/fcm", %{app_id: app.id, service_account: account})
      assert %{"data" => %{"fcm" => %{"configured" => true, "projectId" => "demo-project"}}} = json_response(fcm, 200)

      body = call(a, token, :get, "#{path}?app_id=#{app.id}").resp_body
      refute body =~ "PRIVATE KEY"
      refute body =~ "private_key"
      refute body =~ "privateKey"
      refute body =~ "svc@demo-project"

      for event <- audit_events(a, "support.push_credentials_updated") do
        refute event.detail =~ "PRIVATE KEY"
      end

      # keeps the secret when saved again without one
      assert %{"data" => %{"apns" => %{"environment" => "production"}}} =
               call(a, token, :put, "#{path}/apns", %{
                 app_id: app.id,
                 key_id: "ABC1234567",
                 team_id: "TEAM123456",
                 bundle_id: "com.example.app"
               })
               |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :put, "#{path}/apns", %{app_id: app.id, key_id: "short"}) |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(a, token, :put, "#{path}/other", %{app_id: app.id}) |> json_response(422)

      assert %{"error" => "missing_permission"} =
               call(a, token(a, viewer, @read), :get, "#{path}?app_id=#{app.id}") |> json_response(403)

      b_token = token(b, TestTenants.admin(b), @manage)
      assert call(b, b_token, :get, "#{path}?app_id=#{app.id}") |> json_response(404)
      assert call(b, b_token, :delete, "#{path}/apns?app_id=#{app.id}") |> json_response(404)

      assert %{"data" => %{"apns" => %{"configured" => false}}} =
               call(a, token, :delete, "#{path}/apns?app_id=#{app.id}") |> json_response(200)

      assert [_] = audit_events(a, "support.push_credentials_removed")
    end

    test "the test asks the provider and reports a refusal without the provider's text", ctx do
      %{a: a, app: app, admin: admin} = ctx
      token = token(a, admin, @manage)
      push_credential_fixture(a, app, "apns")
      path = "/v1/support/push-settings/apns/test"

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Plug.Conn.send_resp(conn, 400, Jason.encode!(%{"reason" => "BadDeviceToken"}))
      end)

      assert %{"data" => %{"provider" => "apns", "accepted" => true}} =
               call(a, token, :post, path, %{app_id: app.id}) |> json_response(200)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Plug.Conn.send_resp(conn, 403, Jason.encode!(%{"reason" => "InvalidProviderToken-upstream"}))
      end)

      conn = call(a, token, :post, path, %{app_id: app.id})
      assert %{"error" => "unprocessable"} = json_response(conn, 422)
      refute conn.resp_body =~ "InvalidProviderToken-upstream"
    end
  end

  describe "known issue texts through the intelligence operations" do
    test "publicText and resolvedText are read and written", ctx do
      %{a: a, app: app, admin: admin} = ctx
      token = token(a, admin, ["incidents:read", "intelligence:manage"])

      assert %{"data" => %{"id" => id}} =
               call(a, token, :post, "/v1/intelligence/known-issues", %{
                 appId: app.id,
                 title: "Login fails",
                 publicText: "We are on it.",
                 resolvedText: "Fixed in 2.2."
               })
               |> json_response(201)

      assert %{"data" => %{"publicText" => "We are on it.", "resolvedText" => "Fixed in 2.2."}} =
               call(a, token, :get, "/v1/intelligence/known-issues/#{id}") |> json_response(200)

      assert %{"data" => %{"publicText" => "Changed", "resolvedText" => "Fixed in 2.2."}} =
               call(a, token, :patch, "/v1/intelligence/known-issues/#{id}", %{publicText: "Changed"})
               |> json_response(200)
    end
  end

  describe "MCP" do
    test "tools exist for every JSON operation with the right hints; reads run", ctx do
      %{a: a, app: app, conversation: conversation, admin: admin} = ctx
      token = full_token(a, admin)

      tools = mcp(a, token, "tools/list", %{})["result"]["tools"] |> Map.new(&{&1["name"], &1})

      support_ops = Enum.filter(Operations.all(), &String.starts_with?(&1.name, "support_"))
      assert length(support_ops) >= 25

      for op <- support_ops, op.response == :json, not op.rest_only?, op.body == :json do
        assert tool = tools[op.name], "#{op.name} is no MCP tool"
        assert tool["annotations"]["readOnlyHint"] == op.read_only?
        assert tool["annotations"]["destructiveHint"] == op.destructive?
      end

      for name <- ~w(support_reply_send support_installation_block support_conversation_delete
                     support_announcement_delete support_installation_erase) do
        assert tools[name]["annotations"]["destructiveHint"] == true, name
        assert tools[name]["annotations"]["readOnlyHint"] == false, name
      end

      for name <- ~w(support_conversations_list support_conversation_get support_announcements_list
                     support_settings_get support_push_settings_get support_installations_blocked_list) do
        assert tools[name]["annotations"]["readOnlyHint"] == true, name
        assert tools[name]["annotations"]["destructiveHint"] == false, name
      end

      assert tools["support_attachment_download"]["annotations"]["readOnlyHint"] == true
      refute Map.has_key?(tools, "support_attachment_upload")
      assert tools["support_push_credential_save"]["inputSchema"]["properties"]["private_key"]["writeOnly"] == true

      ok = mcp(a, token, "tools/call", %{name: "support_conversation_get", arguments: %{id: conversation.id}})
      assert %{"data" => %{"id" => id}} = ok["result"]["structuredContent"]
      assert id == conversation.id

      listed = mcp(a, token, "tools/call", %{name: "support_conversations_list", arguments: %{app_id: app.id}})
      assert %{"data" => [_]} = listed["result"]["structuredContent"]
    end

    test "a reply over MCP needs support:write", ctx do
      %{a: a, conversation: conversation, editor: editor} = ctx

      denied =
        mcp(a, token(a, editor, ["analytics:read" | @read]), "tools/call", %{
          name: "support_reply_send",
          arguments: %{id: conversation.id, body: "Hi"}
        })

      assert denied["error"]["data"]["missingScopes"] == ["support:write"]

      sent =
        mcp(a, token(a, editor, ["analytics:read" | @write]), "tools/call", %{
          name: "support_reply_send",
          arguments: %{id: conversation.id, body: "Hi"}
        })

      assert %{"data" => %{"message" => %{"body" => "Hi"}}} = sent["result"]["structuredContent"]
    end
  end
end
