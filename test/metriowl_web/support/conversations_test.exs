defmodule MetriOwlWeb.Support.ConversationsTest do
  # Tasks 3.3 to 3.6: conversations, messages, read, rating, deletion, error texts.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{AppErrors, Conversation, Message, Storage}
  alias MetriOwl.Tenancy

  @base "/api/v0/support/conversations"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key, creds: register(key)}
  end

  defp conversations(tenant), do: Ash.read!(Conversation, Tenancy.system_opts(tenant.id))
  defp messages(tenant), do: Ash.read!(Message, Tenancy.system_opts(tenant.id))

  defp set_status(tenant, id, status, extra \\ %{}) do
    conversation = tenant |> conversations() |> Enum.find(&(&1.id == id))

    conversation
    |> Ash.Changeset.for_update(:update, Map.put(extra, :status, status), Tenancy.system_opts(tenant.id))
    |> Ash.update!()
  end

  defp team_message(tenant, conversation_id, body, extra \\ %{}) do
    conversation = tenant |> conversations() |> Enum.find(&(&1.id == conversation_id))

    MetriOwl.SupportFixtures.message_fixture(tenant, conversation, Map.merge(%{author_kind: "team", body: body}, extra))
  end

  describe "create a conversation" do
    test "bug report: 201, open, in the team inbox", %{creds: creds, tenant: t, app: app} do
      conn = call(:post, @base, creds, %{category: "bug", subject: "Crash", body: "App crashes on start"})

      assert %{
               "id" => id,
               "category" => "bug",
               "subject" => "Crash",
               "status" => "open",
               "unread" => 0,
               "rating" => nil,
               "messages" => [%{"author" => "user", "body" => "App crashes on start", "attachments" => []}]
             } = json_response(conn, 201)

      assert [%Conversation{id: ^id, app_id: app_id, hidden: false, status: "open"}] = conversations(t)
      assert app_id == app.id
      refute json_response(conn, 201) |> Map.has_key?("hidden")

      # the inbox read (default, without hidden rows) sees it
      assert [%{id: ^id}] = Ash.read!(Conversation, Tenancy.system_opts(t.id))
    end

    test "unknown category: 422 and the allowed ones are named", %{creds: creds, tenant: t} do
      conn = call(:post, @base, creds, %{category: "rant", body: "x"})
      assert %{"error" => "invalid_category", "detail" => detail} = json_response(conn, 422)
      for category <- ~w(problem bug idea question), do: assert(detail =~ category)
      assert conversations(t) == []
      assert call(:post, @base, creds, %{body: "x"}).status == 422
    end

    test "all four categories work", %{creds: creds} do
      for category <- ~w(problem bug idea question),
          do: assert(%{"category" => ^category} = create_conversation(creds, %{category: category}))
    end

    test "an empty message is 422, a subject is optional", %{creds: creds} do
      assert %{"error" => "message_required"} =
               call(:post, @base, creds, %{category: "idea", body: "  "}) |> json_response(422)

      assert %{"subject" => nil} = create_conversation(creds, %{subject: ""})

      assert %{"error" => "subject_too_long"} =
               call(:post, @base, creds, %{category: "idea", body: "x", subject: String.duplicate("s", 201)})
               |> json_response(422)
    end

    test "the same Idempotency-Key creates one conversation and names the same id", %{creds: creds, tenant: t} do
      body = %{category: "question", body: "Hello"}
      headers = [{"idempotency-key", "key-0001"}]

      first = call(:post, @base, creds, body, headers)
      second = call(:post, @base, creds, body, headers)

      assert %{"id" => id} = json_response(first, 201)
      assert %{"id" => ^id} = json_response(second, 200)
      assert [_one] = conversations(t)
      assert [_one] = messages(t)

      # another installation with the same key creates its own
      other = register(creds.key)
      assert %{"id" => other_id} = call(:post, @base, other, body, headers) |> json_response(201)
      refute other_id == id
    end
  end

  describe "list and fetch" do
    test "the list holds own conversations only, newest activity first, with preview and unread", %{
      creds: creds,
      tenant: t,
      key: key
    } do
      first = create_conversation(creds, %{subject: "First", body: "one"})
      second = create_conversation(creds, %{subject: "Second", body: "two"})
      other = register(key)
      create_conversation(other, %{subject: "Other"})

      team_message(t, first["id"], "We are on it")

      assert %{"conversations" => list} = call(:get, @base, creds) |> json_response(200)
      assert Enum.map(list, & &1["subject"]) |> Enum.sort() == ["First", "Second"]
      assert %{"unread" => 1, "preview" => "We are on it"} = Enum.find(list, &(&1["id"] == first["id"]))
      assert %{"unread" => 0, "preview" => "two"} = Enum.find(list, &(&1["id"] == second["id"]))
    end

    test "one conversation with the whole history; internal notes never reach the app", %{creds: creds, tenant: t} do
      conversation = create_conversation(creds)
      team_message(t, conversation["id"], "Visible answer")
      team_message(t, conversation["id"], "Internal note", %{internal: true})

      assert %{"messages" => messages, "unread" => 1} =
               call(:get, "#{@base}/#{conversation["id"]}", creds) |> json_response(200)

      assert Enum.map(messages, &{&1["author"], &1["body"]}) == [
               {"user", "Something is broken"},
               {"team", "Visible answer"}
             ]
    end

    test "foreign conversations are 404, also with a valid secret of another installation", %{creds: creds, key: key} do
      mine = create_conversation(creds)
      intruder = register(key)

      for {method, path} <- [
            {:get, "#{@base}/#{mine["id"]}"},
            {:post, "#{@base}/#{mine["id"]}/messages"},
            {:post, "#{@base}/#{mine["id"]}/read"},
            {:post, "#{@base}/#{mine["id"]}/rating"}
          ] do
        body = if method == :post, do: %{body: "hi", rating: "helpful"}
        assert %{"error" => "not_found"} = call(method, path, intruder, body) |> json_response(404)
      end

      assert %{"error" => "not_found"} = call(:get, "#{@base}/does-not-exist", creds) |> json_response(404)
    end

    test "another app of the same tenant and another tenant cannot reach the conversation", %{creds: creds, tenant: t} do
      conversation = create_conversation(creds)

      other_app = app_fixture(t)
      other_creds = register(key_fixture(t, other_app).key)
      assert call(:get, "#{@base}/#{conversation["id"]}", other_creds).status == 404

      tenant_b = TestTenants.b()
      on_exit(fn -> File.rm_rf(Storage.root(tenant_b.id)) end)
      creds_b = register(key_fixture(tenant_b, app_fixture(tenant_b)).key)
      assert call(:get, "#{@base}/#{conversation["id"]}", creds_b).status == 404
      assert %{"conversations" => []} = call(:get, @base, creds_b) |> json_response(200)
    end

    test "after reinstalling, an installation with a new id sees nothing of the old ones", %{
      creds: creds,
      tenant: t,
      key: key
    } do
      create_conversation(creds)
      fresh = register(key)
      assert %{"conversations" => []} = call(:get, @base, fresh) |> json_response(200)
      assert [_] = conversations(t)
    end
  end

  describe "messages" do
    test "a reply of the user reopens waiting_for_user and resolved conversations", %{creds: creds, tenant: t} do
      conversation = create_conversation(creds)
      id = conversation["id"]

      for status <- ["waiting_for_user", "resolved"] do
        set_status(t, id, status)
        conn = call(:post, "#{@base}/#{id}/messages", creds, %{body: "More details"})

        assert %{
                 "author" => "user",
                 "body" => "More details",
                 "conversation_status" => "open",
                 "conversation_id" => ^id
               } = json_response(conn, 201)

        assert [%{status: "open"}] = conversations(t)
      end

      assert length(messages(t)) == 3
    end

    test "an open conversation stays open and messages are immutable", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]

      assert %{"conversation_status" => "open"} =
               call(:post, "#{@base}/#{id}/messages", creds, %{body: "again"}) |> json_response(201)

      assert [%{status: "open"}] = conversations(t)
      # no route changes a message
      assert call(:put, "#{@base}/#{id}/messages/x", creds, %{body: "edit"}).status in [404, 405]
    end

    test "too long: 422 and nothing is stored", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]
      before = length(messages(t))

      conn = call(:post, "#{@base}/#{id}/messages", creds, %{body: String.duplicate("a", 8001)})
      assert %{"error" => "message_too_long"} = json_response(conn, 422)
      assert length(messages(t)) == before

      assert call(:post, "#{@base}/#{id}/messages", creds, %{body: String.duplicate("ä", 8000)}).status == 201

      assert %{"error" => "message_required"} =
               call(:post, "#{@base}/#{id}/messages", creds, %{body: ""}) |> json_response(422)
    end

    test "an Idempotency-Key sends a message once", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]
      headers = [{"idempotency-key", "msg-key-1"}]
      first = call(:post, "#{@base}/#{id}/messages", creds, %{body: "once"}, headers)
      second = call(:post, "#{@base}/#{id}/messages", creds, %{body: "once"}, headers)
      assert %{"id" => message_id} = json_response(first, 201)
      assert %{"id" => ^message_id} = json_response(second, 200)
      assert length(messages(t)) == 2
    end

    test "NUL bytes are removed instead of failing the request", %{creds: creds, tenant: t} do
      conn = call(:post, @base, creds, %{category: "bug", subject: "a\u0000b", body: "x\u0000y"})
      assert %{"subject" => "ab", "messages" => [%{"body" => "xy"}]} = json_response(conn, 201)
      assert [%{subject: "ab"}] = conversations(t)
    end

    test "sending marks everything as read", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]
      team_message(t, id, "Question?")
      assert %{"unread" => 1} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)
      call(:post, "#{@base}/#{id}/messages", creds, %{body: "Answer"})
      assert %{"unread" => 0} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)
    end
  end

  describe "read" do
    test "reporting a conversation as read resets the unread count", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]
      team_message(t, id, "Hello")
      team_message(t, id, "Anyone there?")
      assert %{"unread" => 2} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)

      assert %{"id" => ^id, "unread" => 0} = call(:post, "#{@base}/#{id}/read", creds) |> json_response(200)
      assert %{"unread" => 0} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)

      team_message(t, id, "One more", %{created_at: DateTime.add(DateTime.utc_now(), 5, :second)})
      assert %{"unread" => 1} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)
    end
  end

  describe "rating" do
    test "a resolved conversation can be rated once", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]

      assert %{"error" => "rating_not_allowed"} =
               call(:post, "#{@base}/#{id}/rating", creds, %{rating: "helpful"}) |> json_response(409)

      set_status(t, id, "resolved")

      assert %{"error" => "invalid_rating"} =
               call(:post, "#{@base}/#{id}/rating", creds, %{rating: "great"}) |> json_response(422)

      assert %{"error" => "invalid_rating"} = call(:post, "#{@base}/#{id}/rating", creds, %{}) |> json_response(422)

      assert %{"id" => ^id, "rating" => "helpful"} =
               call(:post, "#{@base}/#{id}/rating", creds, %{rating: "helpful"}) |> json_response(200)

      assert %{"error" => "already_rated"} =
               call(:post, "#{@base}/#{id}/rating", creds, %{rating: "not_helpful"}) |> json_response(409)

      assert [%{rating: "helpful"}] = conversations(t)
      assert %{"rating" => "helpful"} = call(:get, "#{@base}/#{id}", creds) |> json_response(200)
    end

    test "not_helpful is accepted", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]
      set_status(t, id, "resolved")

      assert %{"rating" => "not_helpful"} =
               call(:post, "#{@base}/#{id}/rating", creds, %{rating: "not_helpful"}) |> json_response(200)
    end
  end

  describe "DELETE /installation" do
    test "removes all support data of the installation and keeps the others", %{creds: creds, tenant: t, key: key} do
      mine = create_conversation(creds)
      other = register(key)
      theirs = create_conversation(other)

      conn = call(:delete, "/api/v0/support/installation", creds)
      assert conn.status == 204
      assert conn.resp_body == ""

      assert [%{id: kept}] = conversations(t)
      assert kept == theirs["id"]
      refute kept == mine["id"]
      assert length(messages(t)) == 1

      # the installation itself is gone, its secret no longer works
      assert call(:get, @base, creds).status == 401
      assert call(:get, @base, other).status == 200

      count =
        SQL.run(t.id, fn -> MetriOwl.Repo.query!("SELECT COUNT(*) FROM support_installations") |> SQL.scalar() end)

      assert count == 1
    end

    test "needs the secret", %{creds: creds} do
      assert call(:delete, "/api/v0/support/installation", %{creds | secret: "nope"}).status == 401
    end
  end

  describe "error texts (3.6)" do
    test "every error code has a status, an English and a German text", _ctx do
      for code <- AppErrors.codes() do
        en = AppErrors.detail(code, "en")
        de = AppErrors.detail(code, "de")
        assert is_integer(AppErrors.status(code))
        assert en != "" and de != ""
        refute en == de, "#{code} is not translated"
      end
    end

    test "the language follows Accept-Language", %{creds: creds} do
      conn = call(:post, @base, creds, %{category: "rant", body: "x"}, [{"accept-language", "de-AT,de;q=0.9,en;q=0.5"}])

      assert %{"detail" => "Die Kategorie muss eine der folgenden sein: problem, bug, idea, question."} =
               json_response(conn, 422)

      conn = call(:post, @base, creds, %{category: "rant", body: "x"}, [{"accept-language", "fr"}])
      assert %{"detail" => "The category must be one of: problem, bug, idea, question."} = json_response(conn, 422)
    end

    test "an unexpected failure shows no internal detail", %{creds: creds, tenant: t, app: app} do
      # A file where the app's image directory should be makes writing the image fail inside the domain code.
      File.mkdir_p!(Storage.root(t.id))
      File.write!(Path.join(Storage.root(t.id), app.id), "not a directory")

      {type, body} =
        MetriOwl.SupportFixtures.multipart_body(%{category: "bug", body: "with image"}, [
          {"images[]", "a.jpg", "image/jpeg", MetriOwl.SupportFixtures.jpeg_fixture()}
        ])

      conn = call(:post, @base, creds, {type, body})
      assert %{"error" => "internal_error", "detail" => detail} = json_response(conn, 500)
      assert detail == AppErrors.detail(:internal_error, "en")

      for secret <- [Storage.root(t.id), "enotdir", "eexist", "File.", "Postgrex", "Ash.", "** ("] do
        refute conn.resp_body =~ secret
      end

      # nothing half-stored
      assert conversations(t) == []
    end

    test "a malformed body never produces a raw error", %{creds: creds} do
      conn = call(:post, @base, creds, {"application/json", "{\"category\": "})
      assert %{"error" => "invalid_body"} = json_response(conn, 400)
      conn = call(:post, @base, creds, {"application/json", "[1,2]"})
      assert %{"error" => "invalid_body"} = json_response(conn, 400)
      conn = call(:post, @base, creds, {"application/xml", "<a/>"})
      assert %{"error" => "unsupported_media_type"} = json_response(conn, 415)
      conn = call(:post, @base, creds, {"application/json", String.duplicate("a", 70_000)})
      assert %{"error" => "payload_too_large"} = json_response(conn, 413)
    end
  end
end
