defmodule MetriOwlWeb.Support.GitHubAPITest do
  # Change add-github-issues-inbox, tasks 9.1 and 9.2: GitHub conversations over REST and MCP, the repository switch
  # and the caller's own GitHub connection.
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query
  import MetriOwl.PublicFixtures
  import MetriOwl.SettingsFixtures, only: [github_app_fixture: 1, github_connection_fixture: 3]
  import MetriOwl.SupportFixtures

  @read ["support:read"]
  @write ["support:read", "support:write"]
  @manage ["support:read", "support:write", "support:manage"]

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    open_matrix!(a)
    open_matrix!(b)
    app = app_fixture(a, %{name: "GH App", github_repo: "acme/app-public"})
    github_app_fixture(a)
    github_repo_fixture(a, app, %{repo: "acme/app-public", backfill_complete: true})

    conversation =
      github_conversation_fixture(a, app, %{
        github_issue_id: 900,
        github_issue_number: 12,
        github_labels: ["bug"],
        github_author: "octo",
        status: "open"
      })

    message_fixture(a, conversation, %{external_id: "issue:900", body: "Broken", external_author: "octo"})
    editor = user_fixture(a, role: "editor")

    %{a: a, b: b, app: app, conversation: conversation, editor: editor, admin: TestTenants.admin(a)}
  end

  defp token(tenant, user, scopes),
    do: api_token(tenant, user, scopes, %{expires_at: DateTime.add(DateTime.utc_now(), 30 * 86_400, :second)})

  defp call(tenant, token, method, path, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp stub_github do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case {conn.method, conn.request_path} do
        {"POST", "/repos/acme/app-public/issues/12/comments"} ->
          Req.Test.json(conn, %{
            "id" => 5150,
            "body" => Jason.decode!(body)["body"],
            "user" => %{"login" => "tom-gh", "id" => 4242},
            "created_at" => DateTime.to_iso8601(DateTime.utc_now())
          })

        {"PATCH", "/repos/acme/app-public/issues/12"} ->
          Req.Test.json(conn, %{"id" => 900, "number" => 12, "state" => Jason.decode!(body)["state"]})

        {"GET", "/repos/acme/app-public/installation"} ->
          Req.Test.json(conn, %{"id" => 1})

        {"POST", "/app/installations/1/access_tokens"} ->
          Req.Test.json(conn, %{"token" => "ghs", "expires_at" => "2099-01-01T00:00:00Z"})
      end
    end)
  end

  test "conversations carry channel and github, messages the GitHub author (REST and MCP)", ctx do
    %{a: a, conversation: conversation, editor: editor} = ctx
    token = token(a, editor, @read)

    %{"data" => [row]} = a |> call(token, :get, "/v1/support/conversations") |> json_response(200)
    assert row["channel"] == "github"

    assert row["github"] == %{
             "repository" => "acme/app-public",
             "number" => 12,
             "url" => "https://github.com/acme/app-public/issues/12",
             "state" => "open",
             "labels" => ["bug"],
             "author" => "octo"
           }

    %{"data" => detail} = a |> call(token, :get, "/v1/support/conversations/#{conversation.id}") |> json_response(200)
    assert [%{"externalAuthor" => "octo", "authorKind" => "user"}] = detail["messages"]
    assert detail["installation"] == nil

    ok = mcp(a, token(a, editor, ["analytics:read" | @read]), "support_conversation_get", %{id: conversation.id})
    assert %{"data" => %{"channel" => "github", "github" => %{"number" => 12}}} = ok["result"]["structuredContent"]
  end

  test "in-app conversations say channel in_app and github null", ctx do
    %{a: a, app: app, editor: editor} = ctx
    in_app = conversation_fixture(a, app, installation_fixture(a, app))
    token = token(a, editor, @read)
    %{"data" => data} = a |> call(token, :get, "/v1/support/conversations/#{in_app.id}") |> json_response(200)
    assert data["channel"] == "in_app"
    assert data["github"] == nil
  end

  test "a reply runs under the token user's GitHub connection", ctx do
    %{a: a, conversation: conversation, editor: editor} = ctx
    github_connection_fixture(a, editor, github_user_id: 4242, login: "tom-gh")
    stub_github()
    token = token(a, editor, @write)

    body =
      a
      |> call(token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{body: "Fix is coming"})
      |> json_response(201)

    assert %{"message" => %{"externalAuthor" => "tom-gh", "authorKind" => "team"}} = body["data"]
    assert body["data"]["conversation"]["status"] == "waiting_for_user"

    status =
      a
      |> call(token, :put, "/v1/support/conversations/#{conversation.id}/status", %{status: "resolved"})
      |> json_response(200)

    assert %{"status" => "resolved", "github" => %{"state" => "closed"}} = status["data"]
  end

  test "without a connection: 422 with the reason, nothing on GitHub (REST and MCP)", ctx do
    %{a: a, conversation: conversation, editor: editor} = ctx

    Req.Test.stub(MetriOwl.ExternalHTTP, fn _conn -> flunk("no call to GitHub expected") end)
    token = token(a, editor, @write)

    conn = call(a, token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{body: "Hi"})
    assert %{"error" => "unprocessable", "detail" => message} = json_response(conn, 422)
    assert message =~ "GitHub"

    assert a
           |> call(token, :put, "/v1/support/conversations/#{conversation.id}/status", %{status: "resolved"})
           |> json_response(422)

    result =
      mcp(a, token(a, editor, ["analytics:read" | @write]), "support_reply_send", %{id: conversation.id, body: "Hi"})

    assert result["result"]["isError"] == true
  end

  test "images are refused in GitHub conversations", ctx do
    %{a: a, conversation: conversation, editor: editor} = ctx
    github_connection_fixture(a, editor, github_user_id: 4242, login: "tom-gh")
    stub_github()
    token = token(a, editor, @write)

    %{"data" => %{"id" => upload}} =
      build_conn()
      |> api_headers(a, token)
      |> put_req_header("content-type", "image/jpeg")
      |> post("/api/v1/support/attachments", jpeg_fixture())
      |> json_response(201)

    assert a
           |> call(token, :post, "/v1/support/conversations/#{conversation.id}/replies", %{
             body: "See",
             attachmentIds: [upload]
           })
           |> json_response(422)
  end

  describe "repositories" do
    test "list for readers, switch for admins only; another tenant sees nothing", ctx do
      %{a: a, b: b, app: app, editor: editor, admin: admin} = ctx
      stub_github()

      %{"data" => [entry]} =
        a |> call(token(a, editor, @read), :get, "/v1/support/github-repos?app_id=#{app.id}") |> json_response(200)

      assert %{"repository" => "acme/app-public", "enabled" => true, "backfillComplete" => true} = entry

      assert a
             |> call(token(a, editor, @write), :put, "/v1/support/github-repos", %{
               app_id: app.id,
               repository: "acme/app-public",
               enabled: false
             })
             |> json_response(403)

      %{"data" => off} =
        a
        |> call(token(a, admin, @manage), :put, "/v1/support/github-repos", %{
          app_id: app.id,
          repository: "acme/app-public",
          enabled: false
        })
        |> json_response(200)

      assert off["enabled"] == false

      other = token(b, TestTenants.admin(b), @manage)
      assert b |> call(other, :get, "/v1/support/github-repos?app_id=#{app.id}") |> json_response(404)

      assert b
             |> call(other, :put, "/v1/support/github-repos", %{
               app_id: app.id,
               repository: "acme/app-public",
               enabled: true
             })
             |> json_response(404)
    end

    test "unknown repository: 422; over MCP the same operation", ctx do
      %{a: a, app: app, admin: admin} = ctx
      token = token(a, admin, @manage)

      assert a
             |> call(token, :put, "/v1/support/github-repos", %{app_id: app.id, repository: "x/y", enabled: true})
             |> json_response(422)

      listed = mcp(a, token(a, admin, ["analytics:read" | @read]), "support_github_repos_list", %{app_id: app.id})
      assert %{"data" => [%{"repository" => "acme/app-public"}]} = listed["result"]["structuredContent"]
    end
  end

  describe "own GitHub connection" do
    test "read and disconnect, only one's own, tokens never leave", ctx do
      %{a: a, editor: editor, admin: admin} = ctx
      github_connection_fixture(a, editor, github_user_id: 4242, login: "tom-gh")
      github_connection_fixture(a, admin, github_user_id: 5151, login: "boss-gh")
      token = token(a, editor, @read)

      conn = call(a, token, :get, "/v1/me/github-connection")
      body = json_response(conn, 200)
      assert %{"connected" => true, "login" => "tom-gh", "githubUserId" => 4242} = body["data"]
      refute conn.resp_body =~ "ghu_"
      refute conn.resp_body =~ "ghr_"

      assert %{"data" => %{"connected" => false}} =
               a |> call(token, :delete, "/v1/me/github-connection") |> json_response(200)

      assert %{"data" => %{"connected" => false}} =
               a |> call(token, :get, "/v1/me/github-connection") |> json_response(200)

      # the admin's connection stays
      assert %{"data" => %{"connected" => true, "login" => "boss-gh"}} =
               a |> call(token(a, admin, @read), :get, "/v1/me/github-connection") |> json_response(200)

      assert [_] =
               MetriOwl.Accounts.AuditLog
               |> Ash.Query.filter(event == "settings.github_account_disconnected")
               |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id))

      ok = mcp(a, token(a, admin, ["analytics:read" | @read]), "me_github_connection_get", %{})
      assert %{"data" => %{"login" => "boss-gh"}} = ok["result"]["structuredContent"]
    end

    test "needs support:read", ctx do
      %{a: a, editor: editor} = ctx
      assert a |> call(token(a, editor, ["reviews:read"]), :get, "/v1/me/github-connection") |> json_response(403)
    end
  end
end
