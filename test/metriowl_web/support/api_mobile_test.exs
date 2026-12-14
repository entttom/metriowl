defmodule MetriOwlWeb.Support.APIMobileTest do
  # Group 9 of `add-mobile-app-foundation` over REST and MCP: reply helpers (9.1), images in replies (9.2, 9.3), read
  # state (9.6), search and filters (9.7) and the catalog (9.8); scenarios of `api/rest-v1` "Antworthilfen im
  # Support", "Bilder in Support-Antworten", "Lesestand im Support", "Suche und Filter im Support-Posteingang".
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.AI, only: [configure_openai: 1, stub_openai: 1, budget: 2]
  import MetriOwl.PublicFixtures
  import MetriOwl.SupportFixtures

  alias MetriOwl.AI.AIUsage
  alias MetriOwl.Reviews.ResponseTemplate
  alias MetriOwl.Support.{Attachment, Inbox, Message, Storage, Uploads}
  alias MetriOwl.Tenancy

  @read ["support:read"]
  @write ["support:read", "support:write"]

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    open_matrix!(a)
    open_matrix!(b)
    app = app_fixture(a, name: "Mobile Support App")
    installation = installation_fixture(a, app, %{locale: "de-AT"})
    conversation = conversation_fixture(a, app, installation, %{subject: "Rechnung fehlt"})
    message_fixture(a, conversation, %{body: "Wo ist meine Rechnung?"})
    on_exit(fn -> File.rm_rf(Storage.root(a.id)) end)
    on_exit(fn -> File.rm_rf(Storage.root(b.id)) end)

    editor = user_fixture(a, role: "editor")
    viewer = user_fixture(a, role: "viewer")

    %{
      a: a,
      b: b,
      app: app,
      installation: installation,
      conversation: conversation,
      editor: editor,
      viewer: viewer,
      editor_token: api_token(a, editor, @write),
      viewer_token: api_token(a, viewer, @read)
    }
  end

  defp call(tenant, token, method, path, body \\ nil) do
    conn = api_headers(build_conn(), tenant, token)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      {type, binary} ->
        conn
        |> put_req_header("content-type", type)
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, binary)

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

  defp restricted(tenant, role, apps) do
    user = user_fixture(tenant, %{role: role, access_all_apps: false})
    for app <- apps, do: create!(tenant, MetriOwl.Accounts.UserAppAccess, %{user_id: user.id, app_id: app.id})
    user
  end

  defp messages(tenant, conversation) do
    Message
    |> Ash.read!(Tenancy.system_opts(tenant.id))
    |> Enum.filter(&(&1.conversation_id == conversation.id))
  end

  defp upload(tenant, token, type \\ "image/png", bytes \\ png_fixture()),
    do: call(tenant, token, :post, "/v1/support/attachments", {type, bytes})

  # ------------------------------------------------------------------------------------------------ 9.1

  describe "reply helpers" do
    test "templates are the same as in the web; foreign apps are 404", ctx do
      %{a: a, b: b, app: app, viewer_token: token} = ctx

      create!(a, ResponseTemplate, %{
        name: "Thanks",
        body: "Thanks for writing about {{app}}.",
        kind: "text",
        enabled: true,
        app_id: app.id
      })

      assert %{"data" => [%{"name" => "Thanks", "body" => body, "id" => _}]} =
               call(a, token, :get, "/v1/support/templates?app_id=#{app.id}") |> json_response(200)

      actor = MetriOwl.Fixtures.actor(a, ctx.viewer)
      assert [%{body: ^body}] = MetriOwl.Support.ReplyHelpers.templates(actor, app.id)
      assert body == "Thanks for writing about Mobile Support App."

      other = app_fixture(a)
      only_other = restricted(a, "viewer", [other])
      token2 = api_token(a, only_other, @read)

      assert %{"error" => "not_found"} =
               call(a, token2, :get, "/v1/support/templates?app_id=#{app.id}") |> json_response(404)

      app_b = app_fixture(b)

      assert %{"error" => "not_found"} =
               call(a, token, :get, "/v1/support/templates?app_id=#{app_b.id}") |> json_response(404)
    end

    test "AI draft returns text and writes nothing", ctx do
      %{a: a, conversation: conversation, editor_token: token} = ctx
      configure_openai(a)
      stub_openai("Bitte aktualisiere auf 2.1.")

      assert %{"data" => %{"text" => "Bitte aktualisiere auf 2.1."}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/draft", %{instruction: "kurz"})
               |> json_response(200)

      assert length(messages(a, conversation)) == 1
    end

    test "translation into the user's language or a given one", ctx do
      %{a: a, conversation: conversation, editor_token: token} = ctx
      configure_openai(a)
      stub_openai("Hallo")

      assert %{"data" => %{"text" => "Hallo", "target" => "de"}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/translate", %{text: "Hello"})
               |> json_response(200)

      assert %{"data" => %{"target" => "en"}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/translate", %{
                 text: "Hallo",
                 target: "en"
               })
               |> json_response(200)
    end

    test "without AI the answer is 409 with the reason", ctx do
      %{a: a, conversation: conversation, editor_token: token} = ctx
      path = "/v1/support/conversations/#{conversation.id}/draft"

      assert %{"error" => "ai_unavailable", "reason" => "not_configured", "detail" => detail} =
               call(a, token, :post, path, %{}) |> json_response(409)

      assert detail =~ "AI is not set up"

      configure_openai(a)
      budget(a, 1)

      create!(a, AIUsage, %{
        operation: "draft",
        model: "gpt-5.6-luna",
        input_tokens: 1,
        output_tokens: 1,
        total_tokens: 2,
        estimated_cost_usd: 5.0
      })

      assert %{"error" => "ai_unavailable", "reason" => "budget_exhausted"} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/translate", %{text: "x"})
               |> json_response(409)
    end

    test "conversations of foreign apps are 404; viewers cannot draft", ctx do
      %{a: a, app: app, conversation: conversation} = ctx
      configure_openai(a)
      stub_openai("x")
      other = app_fixture(a)
      user = restricted(a, "editor", [other])
      token = api_token(a, user, @write)

      assert %{"error" => "not_found"} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/draft", %{})
               |> json_response(404)

      _ = app

      assert %{"error" => "missing_permission"} =
               call(a, ctx.viewer_token, :post, "/v1/support/conversations/#{conversation.id}/draft", %{})
               |> json_response(403)

      token_b = api_token(ctx.b, user_fixture(ctx.b, role: "editor"), @write)

      assert %{"error" => "not_found"} =
               call(ctx.b, token_b, :post, "/v1/support/conversations/#{conversation.id}/translate", %{text: "x"})
               |> json_response(404)
    end
  end

  # ------------------------------------------------------------------------------------------------ 9.2, 9.3

  describe "images in replies" do
    test "an upload with Idempotency-Key is answered once and replayed for the same bytes", ctx do
      %{a: a, editor_token: token} = ctx
      bytes = png_fixture()

      send_upload = fn body ->
        build_conn()
        |> api_headers(a, token)
        |> put_req_header("content-type", "image/png")
        |> put_req_header("idempotency-key", "upload-1")
        |> dispatch(MetriOwlWeb.Endpoint, :post, "/api/v1/support/attachments", body)
      end

      first = send_upload.(bytes)
      assert %{"data" => %{"id" => id}} = json_response(first, 201)

      replay = send_upload.(bytes)
      assert %{"data" => %{"id" => ^id}} = json_response(replay, 201)
      assert get_resp_header(replay, "idempotent-replayed") == ["true"]

      # Other bytes under the same key are a conflict, not a second upload.
      assert %{"error" => "idempotency_conflict"} = send_upload.(bytes <> <<0, 255>>) |> json_response(409)
    end

    test "upload a PNG and reply with it: the app shows the reply with the image", ctx do
      %{a: a, app: app, conversation: conversation, editor_token: token} = ctx

      assert %{"data" => %{"id" => id, "contentType" => "image/png", "size" => size, "expiresAt" => expires}} =
               upload(a, token) |> json_response(201)

      assert size > 0 and is_binary(expires)

      assert %{"data" => %{"message" => %{"attachments" => [%{"id" => attachment_id, "contentType" => "image/png"}]}}} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{
                 body: "Siehe Bild",
                 attachmentIds: [id]
               })
               |> json_response(201)

      attachment = Ash.get!(Attachment, attachment_id, Tenancy.system_opts(a.id))
      assert {:ok, stored} = Storage.read(a.id, attachment.path)
      refute stored =~ "secret"

      # The used upload is gone and cannot be sent twice.
      assert %{"error" => "validation_failed"} =
               call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{attachmentIds: [id]})
               |> json_response(422)

      # The app of the user lists the reply with its image.
      _ = app

      {:ok, 200, json} =
        MetriOwl.Support.AppConversations.get(%{tenant_id: a.id, installation: ctx.installation}, conversation.id)

      assert Enum.any?(json.messages, &(&1.author == "team" and length(&1.attachments) == 1))
    end

    test "wrong format: 422 validation_failed and nothing stored", ctx do
      %{a: a, editor_token: token} = ctx

      assert %{"error" => "validation_failed"} = upload(a, token, "image/gif", "GIF89a....") |> json_response(422)
      assert %{"error" => "validation_failed"} = upload(a, token, "image/png", "not a png") |> json_response(422)
      assert %{"error" => "validation_failed"} = upload(a, token, "application/json", "{}") |> json_response(422)
      assert Storage.list_files(a.id) == []
      refute File.exists?(Path.join(Storage.root(a.id), "_uploads"))
    end

    test "too large: 413", ctx do
      %{a: a, editor_token: token} = ctx
      big = png_fixture() <> :binary.copy(<<0>>, MetriOwl.Support.RateLimit.max_image_bytes())
      conn = upload(a, token, "image/png", big)
      assert conn.status == 413
    end

    test "an image of another person or workspace: 422 and nothing is sent", ctx do
      %{a: a, b: b, conversation: conversation, editor_token: token} = ctx
      other_token = api_token(a, user_fixture(a, role: "editor"), @write)
      %{"data" => %{"id" => foreign}} = upload(a, other_token) |> json_response(201)

      token_b = api_token(b, user_fixture(b, role: "editor"), @write)
      %{"data" => %{"id" => foreign_b}} = upload(b, token_b) |> json_response(201)
      %{"data" => %{"id" => mine}} = upload(a, token) |> json_response(201)

      for ids <- [[foreign], [mine, foreign_b], ["../../etc/passwd"]] do
        assert %{"error" => "validation_failed"} =
                 call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{
                   body: "x",
                   attachmentIds: ids
                 })
                 |> json_response(422)
      end

      assert length(messages(a, conversation)) == 1
    end

    test "viewers cannot upload; the upload is REST only", ctx do
      %{a: a, viewer_token: token, editor_token: editor_token} = ctx
      assert upload(a, token).status == 403

      _ = editor_token
      token = api_token(a, ctx.editor, ["analytics:read" | @write])
      %{"result" => %{"tools" => tools}} = mcp(a, token, "tools/list", %{})
      names = Enum.map(tools, & &1["name"])
      refute "support_attachment_upload" in names
      assert "support_draft_create" in names and "support_translate" in names
      assert "support_templates_list" in names and "support_conversation_read" in names
    end

    test "unused uploads expire after an hour and are swept by the maintenance", ctx do
      %{a: a, editor: editor} = ctx
      actor = MetriOwl.Fixtures.actor(a, editor)
      fixed = ~U[2026-12-14 10:00:00Z]
      {:ok, %{id: id, expires_at: expires}} = Uploads.store(actor, png_fixture(), now: fixed)
      assert expires == ~U[2026-12-14 11:00:00Z]

      [{path, _mtime}] = uploads_on_disk(a)
      {:ok, absolute} = Storage.resolve(a.id, path)
      File.touch!(absolute, DateTime.to_unix(fixed))

      assert {:ok, [_]} = Uploads.fetch(actor, [id], now: DateTime.add(fixed, 3599, :second))
      assert {:error, _} = Uploads.fetch(actor, [id], now: DateTime.add(fixed, 3601, :second))

      assert %{uploads: 0} = MetriOwl.Support.Retention.run(a.id, now: DateTime.add(fixed, 3599, :second))
      assert [_] = uploads_on_disk(a)
      assert %{uploads: 1} = MetriOwl.Support.Retention.run(a.id, now: DateTime.add(fixed, 3601, :second))
      assert uploads_on_disk(a) == []
    end
  end

  defp uploads_on_disk(tenant) do
    base = Path.expand(MetriOwl.Env.tenant_files_dir(tenant.id))

    for file <- Path.wildcard(Path.join([Storage.root(tenant.id), "_uploads", "*", "*"])),
        do: {Path.relative_to(file, base), nil}
  end

  # ------------------------------------------------------------------------------------------------ 9.6

  describe "read state" do
    test "unread in list and detail, mark as read, filter, counts; web and API agree", ctx do
      %{a: a, app: app, installation: installation, conversation: conversation, viewer_token: token} = ctx
      second = conversation_fixture(a, app, installation, %{subject: "Zweite"})
      message_fixture(a, second, %{body: "Hallo"})

      assert %{"data" => rows} = call(a, token, :get, "/v1/support/conversations") |> json_response(200)
      assert Enum.all?(rows, & &1["unread"])

      assert %{"data" => %{"unread" => 2, "open" => 2}} =
               call(a, token, :get, "/v1/support/counts") |> json_response(200)

      assert %{"data" => %{"id" => id, "unread" => false}} =
               call(a, token, :put, "/v1/support/conversations/#{conversation.id}/read") |> json_response(200)

      assert id == conversation.id

      assert %{"data" => [%{"id" => unread_id}]} =
               call(a, token, :get, "/v1/support/conversations?unread=true") |> json_response(200)

      assert unread_id == second.id

      assert %{"data" => %{"unread" => false}} =
               call(a, token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(200)

      # The web (Inbox) shows the same state for this person, other persons are unchanged.
      viewer = MetriOwl.Fixtures.actor(a, ctx.viewer)
      editor = MetriOwl.Fixtures.actor(a, ctx.editor)
      refute Enum.find(Inbox.list(viewer, %{}), &(&1.conversation.id == conversation.id)).unread
      assert Enum.find(Inbox.list(editor, %{}), &(&1.conversation.id == conversation.id)).unread

      # Marked in the web, read in the API.
      :ok = Inbox.mark_read(viewer, second.id)
      assert %{"data" => []} = call(a, token, :get, "/v1/support/conversations?unread=true") |> json_response(200)
      assert %{"data" => %{"unread" => 0}} = call(a, token, :get, "/v1/support/counts") |> json_response(200)
    end

    test "marking a foreign or unknown conversation is 404", ctx do
      %{a: a, b: b, conversation: conversation} = ctx
      token_b = api_token(b, user_fixture(b, role: "admin"), @read)
      assert call(b, token_b, :put, "/v1/support/conversations/#{conversation.id}/read").status == 404
      assert call(a, ctx.viewer_token, :put, "/v1/support/conversations/missing/read").status == 404
    end
  end

  # ------------------------------------------------------------------------------------------------ 9.7

  describe "search and filters" do
    test "q finds messages and notes case-insensitively, combines with assigned=me and status", ctx do
      %{a: a, app: app, installation: installation, conversation: conversation, editor: editor} = ctx
      token = ctx.editor_token
      noted = conversation_fixture(a, app, installation, %{subject: "Anderes"})
      message_fixture(a, noted, %{author_kind: "team", internal: true, body: "RECHNUNG nachgeschickt"})
      resolved = conversation_fixture(a, app, installation, %{status: "resolved", subject: "Rechnung alt"})

      assert %{"data" => rows} = call(a, token, :get, "/v1/support/conversations?q=rechnung") |> json_response(200)
      assert Enum.sort(Enum.map(rows, & &1["id"])) == Enum.sort([conversation.id, noted.id, resolved.id])

      actor = MetriOwl.Fixtures.actor(a, editor)
      {:ok, _} = MetriOwl.Support.Team.assign(actor, conversation.id, editor.id)
      {:ok, _} = MetriOwl.Support.Team.assign(actor, resolved.id, editor.id)

      assert %{"data" => [%{"id" => only}]} =
               call(a, token, :get, "/v1/support/conversations?q=Rechnung&assigned=me&status=open")
               |> json_response(200)

      assert only == conversation.id

      assert %{"data" => mine} = call(a, token, :get, "/v1/support/conversations?assigned=me") |> json_response(200)
      assert length(mine) == 2

      assert %{"data" => []} =
               call(a, ctx.viewer_token, :get, "/v1/support/conversations?assigned=me") |> json_response(200)
    end

    test "too short q is 422 validation_failed", ctx do
      %{a: a, viewer_token: token} = ctx

      assert %{"error" => "validation_failed"} =
               call(a, token, :get, "/v1/support/conversations?q=r") |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(a, token, :get, "/v1/support/conversations?q=%20r%20") |> json_response(422)

      assert %{"error" => "validation_failed"} = call(a, token, :get, "/v1/support/counts?q=r") |> json_response(422)
    end

    test "foreign apps, hidden content and the other tenant are never found", ctx do
      %{a: a, b: b, app: app} = ctx
      other = app_fixture(a)
      foreign = conversation_fixture(a, other, installation_fixture(a, other))
      message_fixture(a, foreign, %{body: "zebra im Text"})
      blocked = installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      hidden = conversation_fixture(a, app, blocked, %{hidden: true})
      message_fixture(a, hidden, %{body: "giraffe versteckt", hidden: true})

      token = api_token(a, restricted(a, "viewer", [app]), @read)
      assert %{"data" => []} = call(a, token, :get, "/v1/support/conversations?q=zebra") |> json_response(200)

      admin_token = api_token(a, TestTenants.admin(a), @read)
      assert %{"data" => []} = call(a, admin_token, :get, "/v1/support/conversations?q=giraffe") |> json_response(200)

      token_b = api_token(b, user_fixture(b, role: "admin"), @read)
      assert %{"data" => []} = call(b, token_b, :get, "/v1/support/conversations?q=zebra") |> json_response(200)
    end
  end
end
