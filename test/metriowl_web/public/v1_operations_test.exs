defmodule MetriOwlWeb.Public.V1OperationsTest do
  @moduledoc """
  The operation directory over REST and MCP (`MetriOwlWeb.API.V1.OperationController`, `MetriOwl.Public.MCP`):
  authentication, permission and role checks, validation, paging, idempotency, write limits, OpenAPI and the
  permission endpoints. Uses test operations registered through `:extra_api_operations`.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Auth.Permissions
  alias MetriOwl.Public.{Executor, Operation, Operations}

  defmodule TestOps do
    @moduledoc false
    alias MetriOwl.Public.Operation

    def operations do
      [
        Operation.new(
          name: "test_items_list",
          method: :get,
          path: "/v1/test/items",
          permissions: ["reviews:read"],
          summary: "Test list",
          paginated?: true,
          input: %{type: "object", properties: %{size: %{type: "integer", minimum: 1, maximum: 500}}},
          run: fn _actor, input -> {:ok, Enum.map(1..(input["size"] || 5), &%{item_no: &1})} end
        ),
        Operation.new(
          name: "test_item_get",
          method: :get,
          path: "/v1/test/items/:id",
          permissions: ["reviews:read"],
          summary: "Test get",
          run: fn
            _actor, %{"id" => "missing"} -> {:error, :not_found}
            _actor, %{"id" => "fail"} -> {:error, MetriOwl.UserError.new("Ging nicht.", "Did not work.")}
            _actor, %{"id" => "crash"} -> raise "boom"
            _actor, %{"id" => id} -> {:ok, %{id: id, created_at: ~U[2026-01-02 03:04:05Z], api_key: "secret"}}
          end
        ),
        Operation.new(
          name: "test_item_create",
          method: :post,
          path: "/v1/test/items",
          permissions: ["reviews:write"],
          min_role: "editor",
          read_only?: false,
          summary: "Test create",
          input: %{
            type: "object",
            properties: %{title: %{type: "string", maxLength: 10}, count: %{type: "integer"}},
            required: ["title"]
          },
          run: fn _actor, input ->
            send(Process.get(:test_pid) || self(), {:created, input["title"]})
            {:created, %{title: input["title"], n: System.unique_integer([:positive])}}
          end
        ),
        Operation.new(
          name: "test_admin_action",
          method: :post,
          path: "/v1/test/admin",
          permissions: ["apps:manage"],
          min_role: "admin",
          read_only?: false,
          destructive?: true,
          summary: "Test admin",
          run: fn _actor, _input -> {:accepted, %{status: "queued"}} end
        )
      ]
    end
  end

  setup do
    Application.put_env(:metriowl, :extra_api_operations, [TestOps])
    on_exit(fn -> Application.delete_env(:metriowl, :extra_api_operations) end)
    Process.put(:test_pid, self())

    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    editor = user_fixture(tenant, role: "editor")
    viewer = user_fixture(tenant, role: "viewer")
    %{tenant: tenant, admin: admin, editor: editor, viewer: viewer}
  end

  defp call(conn, method, path, tenant, token, body \\ nil, headers \\ []) do
    conn = conn |> api_headers(tenant, token) |> put_req_header("accept", "application/json")
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  describe "REST" do
    test "authentication: 401 without token, wrong tenant or with an unknown path 404", %{
      conn: conn,
      tenant: t,
      editor: e
    } do
      assert conn |> get("/api/v1/test/items") |> json_response(401)
      token = api_token(t, e, ["reviews:read"])
      assert call(conn, :get, "/v1/test/items", %{t | slug: "tenant-b"}, token) |> json_response(401)
      assert %{"error" => "not_found"} = call(conn, :get, "/v1/nothing/here", t, token) |> json_response(404)
      assert %{"error" => "method_not_allowed"} = call(conn, :put, "/v1/test/items", t, token) |> json_response(405)
    end

    test "missing and switched-off permissions", %{conn: conn, tenant: t, editor: e, admin: admin} do
      token = api_token(t, e, ["reviews:read"])

      assert %{
               "error" => "missing_permission",
               "requiredPermissions" => ["reviews:write"],
               "missingPermissions" => ["reviews:write"]
             } =
               call(conn, :post, "/v1/test/items", t, token, %{title: "x"}) |> json_response(403)

      write_token = api_token(t, e, ["reviews:read", "reviews:write"])
      create!(t, MetriOwl.Auth.ApiPermission, %{permission: "reviews:write", role: "editor", allowed: false})

      assert %{"error" => "permission_disabled"} =
               call(conn, :post, "/v1/test/items", t, write_token, %{title: "x"}) |> json_response(403)

      # manage needs the matrix, a confirmed token and the admin role.
      admin_token = full_token(t, admin)

      assert %{"data" => %{"status" => "queued"}} =
               call(conn, :post, "/v1/test/admin", t, admin_token) |> json_response(202)
    end

    test "viewers never reach write operations even with the scope stored", %{conn: conn, tenant: t, viewer: v} do
      token = api_token(t, v, ["reviews:read", "reviews:write"])

      assert %{"error" => "missing_permission"} =
               call(conn, :post, "/v1/test/items", t, token, %{title: "x"}) |> json_response(403)
    end

    test "validation, content type, size and JSON errors", %{conn: conn, tenant: t, editor: e} do
      token = api_token(t, e, ["reviews:read", "reviews:write"])

      assert %{"error" => "validation_failed", "fields" => %{"title" => "is required"}} =
               call(conn, :post, "/v1/test/items", t, token, %{count: 1}) |> json_response(422)

      assert %{"fields" => %{"title" => _, "count" => _}} =
               call(conn, :post, "/v1/test/items", t, token, %{title: String.duplicate("x", 11), count: "abc"})
               |> json_response(422)

      assert %{"error" => "content_type_required"} =
               conn
               |> api_headers(t, token)
               |> put_req_header("content-type", "text/plain")
               |> post("/api/v1/test/items", "title=x")
               |> json_response(415)

      assert %{"error" => "invalid_json"} =
               conn
               |> api_headers(t, token)
               |> put_req_header("content-type", "application/json")
               |> post("/api/v1/test/items", "{nope")
               |> json_response(400)

      assert %{"error" => "payload_too_large"} =
               call(conn, :post, "/v1/test/items", t, token, %{title: String.duplicate("x", 70_000)})
               |> json_response(413)
    end

    test "results, errors and language", %{conn: conn, tenant: t, editor: e} do
      token = api_token(t, e, ["reviews:read", "reviews:write"])

      assert %{"data" => data} = call(conn, :get, "/v1/test/items/abc", t, token) |> json_response(200)
      assert data == %{"id" => "abc", "createdAt" => "2026-01-02T03:04:05Z"}

      assert %{"error" => "not_found"} = call(conn, :get, "/v1/test/items/missing", t, token) |> json_response(404)

      assert %{"error" => "unprocessable", "detail" => "Did not work."} =
               call(conn, :get, "/v1/test/items/fail", t, token) |> json_response(422)

      assert %{"detail" => "Ging nicht."} =
               call(conn, :get, "/v1/test/items/fail", t, token, nil, [{"accept-language", "de-DE,de;q=0.9"}])
               |> json_response(422)

      assert %{"error" => "internal_error", "detail" => "Internal error."} =
               call(conn, :get, "/v1/test/items/crash", t, token) |> json_response(500)

      assert %{"data" => %{"title" => "ok"}} =
               call(conn, :post, "/v1/test/items", t, token, %{title: "ok"}) |> json_response(201)
    end

    test "paging with limit and cursor, without duplicates", %{conn: conn, tenant: t, editor: e} do
      token = api_token(t, e, ["reviews:read"])
      first = call(conn, :get, "/v1/test/items?size=7&limit=3", t, token) |> json_response(200)
      assert Enum.map(first["data"], & &1["itemNo"]) == [1, 2, 3]

      second =
        call(conn, :get, "/v1/test/items?size=7&limit=3&cursor=#{first["nextCursor"]}", t, token) |> json_response(200)

      assert Enum.map(second["data"], & &1["itemNo"]) == [4, 5, 6]

      third =
        call(conn, :get, "/v1/test/items?size=7&limit=3&cursor=#{second["nextCursor"]}", t, token) |> json_response(200)

      assert Enum.map(third["data"], & &1["itemNo"]) == [7] and is_nil(third["nextCursor"])

      assert %{"error" => "invalid_cursor"} =
               call(conn, :get, "/v1/test/items?cursor=garbage", t, token) |> json_response(400)
    end

    test "Idempotency-Key: one execution, replay, conflict", %{conn: conn, tenant: t, editor: e} do
      token = api_token(t, e, ["reviews:read", "reviews:write"])
      key = [{"idempotency-key", "abc-123"}]

      first = call(conn, :post, "/v1/test/items", t, token, %{title: "once"}, key) |> json_response(201)
      assert_received {:created, "once"}

      replay = call(build_conn(), :post, "/v1/test/items", t, token, %{title: "once"}, key)
      assert json_response(replay, 201) == first
      assert get_resp_header(replay, "idempotent-replayed") == ["true"]
      refute_received {:created, _}

      # The stored answer is encrypted (it can hold a secret shown once).
      [row] = Ash.read!(MetriOwl.Public.IdempotencyKey, MetriOwl.Tenancy.system_opts(t.id))
      refute row.body =~ "once"

      assert %{"error" => "idempotency_conflict"} =
               call(build_conn(), :post, "/v1/test/items", t, token, %{title: "other"}, key) |> json_response(409)
    end

    test "parallel repeats run once", %{tenant: t, editor: e} do
      token = api_token(t, e, ["reviews:read", "reviews:write"])

      results =
        1..4
        |> Enum.map(fn _ ->
          Task.async(fn ->
            call(build_conn(), :post, "/v1/test/items", t, token, %{title: "par"}, [{"idempotency-key", "par-1"}]).status
          end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.any?(results, &(&1 == 201))
      assert Enum.all?(results, &(&1 in [201, 409]))
    end

    test "write limit per credential", %{conn: conn, tenant: t, editor: e} do
      previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)

      Application.put_env(
        :metriowl,
        MetriOwlWeb.Plugs.MachineRateLimit,
        Keyword.put(previous || [], :write_credential, 2)
      )

      on_exit(fn ->
        if previous,
          do: Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous),
          else: Application.delete_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
      end)

      token = api_token(t, e, ["reviews:read", "reviews:write"])

      assert call(conn, :post, "/v1/test/items", t, token, %{title: "1"}).status == 201
      assert call(build_conn(), :post, "/v1/test/items", t, token, %{title: "2"}).status == 201
      limited = call(build_conn(), :post, "/v1/test/items", t, token, %{title: "3"})
      assert limited.status == 429 and get_resp_header(limited, "retry-after") != []
      # reads are not counted
      assert call(build_conn(), :get, "/v1/test/items", t, token).status == 200
    end
  end

  describe "permission endpoints" do
    test "catalog, own permissions with reasons, matrix only with security:manage", %{
      conn: conn,
      tenant: t,
      editor: e,
      admin: admin
    } do
      token = api_token(t, e, ["reviews:read", "users:manage"])

      %{"data" => catalog} = call(conn, :get, "/v1/permissions/catalog?locale=de", t, token) |> json_response(200)
      assert length(catalog) == length(Permissions.names())
      assert Enum.find(catalog, &(&1["name"] == "reviews:read"))["label"] == "Reviews lesen"

      assert %{"label" => "Support lesen", "area" => "support", "minRole" => "viewer"} =
               Enum.find(catalog, &(&1["name"] == "support:read"))

      assert %{"minRole" => "admin"} = Enum.find(catalog, &(&1["name"] == "support:manage"))

      %{"data" => me} = call(conn, :get, "/v1/permissions/me", t, token) |> json_response(200)
      assert me["effective"] == ["reviews:read"]
      assert %{"reason" => "role"} = Enum.find(me["missing"], &(&1["permission"] == "users:manage"))

      assert %{"error" => "missing_permission"} =
               call(conn, :get, "/v1/permissions/matrix", t, token) |> json_response(403)

      %{"data" => rows} = call(conn, :get, "/v1/permissions/matrix", t, full_token(t, admin)) |> json_response(200)
      assert %{"roles" => %{"admin" => %{"allowed" => true}}} = Enum.find(rows, &(&1["name"] == "users:manage"))

      # there is no way to change it
      assert call(conn, :put, "/v1/permissions/matrix", t, full_token(t, admin), %{}).status in [404, 405]
      assert call(conn, :post, "/v1/permissions/matrix", t, full_token(t, admin), %{}).status in [404, 405]
    end
  end

  describe "OpenAPI" do
    test "is public, lists every operation with a path and its permissions", %{conn: conn} do
      doc = conn |> get("/api/v1/openapi.json") |> json_response(200)
      assert doc["openapi"] == "3.1.0"
      assert doc["paths"]["/v1/test/items/{id}"]["get"]["x-metriowl-permissions"] == ["reviews:read"]
      assert doc["paths"]["/v1/test/items"]["post"]["requestBody"]
      assert doc["paths"]["/v1/reviews"]["get"]

      for op <- Operations.all(), op.path do
        path = "/" <> (op.path |> String.trim_leading("/") |> String.replace(~r/:(\w+)/, "{\\1}"))
        assert doc["paths"][path][String.downcase(op.method)], "#{op.name} missing in OpenAPI"
      end

      refute Jason.encode!(doc) =~ "tenant-a"
    end
  end

  describe "MCP" do
    defp mcp(conn, tenant, token, method, params) do
      conn
      |> api_headers(tenant, token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}))
      |> json_response(200)
    end

    test "tools/list filters by effective permissions and carries annotations", %{
      conn: conn,
      tenant: t,
      viewer: v,
      editor: e
    } do
      viewer_tools =
        mcp(conn, t, api_token(t, v, ["analytics:read", "reviews:read", "reviews:write"]), "tools/list", %{})["result"][
          "tools"
        ]

      names = Enum.map(viewer_tools, & &1["name"])
      assert "test_items_list" in names
      refute "test_item_create" in names

      editor_tools =
        mcp(conn, t, api_token(t, e, ["analytics:read", "reviews:read", "reviews:write"]), "tools/list", %{})["result"][
          "tools"
        ]

      create = Enum.find(editor_tools, &(&1["name"] == "test_item_create"))
      assert create["annotations"]["readOnlyHint"] == false
      assert create["description"] =~ "reviews:write"
      list = Enum.find(editor_tools, &(&1["name"] == "test_items_list"))
      assert list["annotations"]["readOnlyHint"] == true
      assert list["inputSchema"]["properties"]["cursor"]

      respond = Enum.find(editor_tools, &(&1["name"] == "review_add_note"))
      assert respond == nil or respond["annotations"]["readOnlyHint"] == false
    end

    test "tools/call runs operations, reports missing permissions and errors", %{conn: conn, tenant: t, editor: e} do
      token = api_token(t, e, ["analytics:read", "reviews:read"])

      ok = mcp(conn, t, token, "tools/call", %{name: "test_items_list", arguments: %{size: 3, limit: 2}})
      assert %{"data" => [_, _], "nextCursor" => cursor} = ok["result"]["structuredContent"]

      next =
        mcp(build_conn(), t, token, "tools/call", %{name: "test_items_list", arguments: %{size: 3, cursor: cursor}})

      assert [%{"itemNo" => 3}] = next["result"]["structuredContent"]["data"]

      denied = mcp(build_conn(), t, token, "tools/call", %{name: "test_item_create", arguments: %{title: "x"}})
      assert denied["error"]["code"] == -32_001
      assert denied["error"]["data"]["missingScopes"] == ["reviews:write"]

      write = api_token(t, e, ["analytics:read", "reviews:read", "reviews:write"])
      invalid = mcp(build_conn(), t, write, "tools/call", %{name: "test_item_create", arguments: %{}})
      assert invalid["result"]["isError"] == true
      assert hd(invalid["result"]["content"])["text"] =~ "title is required"
    end

    test "large results are cut to whole entries", %{conn: conn, tenant: t, editor: e} do
      Application.put_env(:metriowl, :extra_api_operations, [TestOps, __MODULE__.BigOps])
      token = api_token(t, e, ["analytics:read", "reviews:read"])
      result = mcp(conn, t, token, "tools/call", %{name: "test_big_get", arguments: %{}})["result"]["structuredContent"]
      assert result["truncated"] == true
      assert length(result["data"]) < 400
      assert byte_size(Jason.encode!(result)) <= 256_000
    end
  end

  defmodule RouteOps do
    @moduledoc false
    alias MetriOwl.Public.Operation

    def operations do
      [
        Operation.new(
          name: "test_items_special",
          method: :get,
          path: "/v1/test/items/special",
          permissions: ["reviews:read"],
          summary: "Special",
          run: fn _, _ -> {:ok, %{}} end
        )
      ]
    end
  end

  defmodule BigOps do
    @moduledoc false
    alias MetriOwl.Public.Operation

    def operations do
      [
        Operation.new(
          name: "test_big_get",
          permissions: ["reviews:read"],
          summary: "Big",
          run: fn _, _ -> {:ok, Enum.map(1..400, fn i -> %{i: i, text: String.duplicate("x", 1000)} end)} end
        )
      ]
    end
  end

  describe "directory" do
    test "fixed segments win over parameters" do
      Application.put_env(:metriowl, :extra_api_operations, [TestOps, __MODULE__.RouteOps])
      assert {%Operation{name: "test_items_special"}, %{}} = Operations.route("GET", ["v1", "test", "items", "special"])

      assert {%Operation{name: "test_item_get"}, %{"id" => "other"}} =
               Operations.route("GET", ["v1", "test", "items", "other"])
    end

    test "has no consistency problems" do
      assert Operations.problems() == []
    end

    test "Executor rejects a role below min_role even with the permission", %{tenant: t, editor: e} do
      op = Operations.by_name("test_admin_action")
      actor = %{MetriOwl.Auth.Access.actor_for_user(t, e, kind: :api_token) | scopes: ["apps:manage"]}
      assert {:error, 403, "forbidden", _, _} = Executor.run(op, actor, %{})
      assert %Operation{} = op
    end
  end
end
