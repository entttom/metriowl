defmodule MetriOwlWeb.Public.MCPTest do
  @moduledoc """
  MCP endpoint `POST /api/mcp` (ports the MCP checks of `src/scripts/review-regression-test.ts`: initialize,
  tools/list filtering, per-tool scope denial, knowledge-graph leak at the token boundary) plus the JSON-RPC error
  codes of the Node.js route.
  """
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query
  import MetriOwl.PublicFixtures

  alias MetriOwl.Accounts.UserAppAccess
  alias MetriOwl.PublicFixtures.FakeAnalyst

  setup do
    put_contracts(%{analyst: FakeAnalyst})
    tenant = TestTenants.a()
    app_a = app_fixture(tenant, name: "A app")
    app_b = app_fixture(tenant, name: "B app")
    review_a = review_fixture(tenant, app_a)
    review_b = review_fixture(tenant, app_b)
    viewer = user_fixture(tenant, role: "viewer", access_all_apps: false)
    create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app_a.id})

    FakeAnalyst.put_graph(%{
      root: %{id: "kn-decision", node_type: "decision", entity_id: "d1", app_id: nil},
      nodes: [
        %{id: "kn-decision", node_type: "decision", entity_id: "d1", app_id: nil},
        %{id: "kn-review-a", node_type: "review", entity_id: review_a.id, app_id: app_a.id},
        %{id: "kn-review-b", node_type: "review", entity_id: review_b.id, app_id: app_b.id}
      ],
      edges: [
        %{id: "ke-a", from_node_id: "kn-decision", to_node_id: "kn-review-a", relation: "decision_for"},
        %{id: "ke-b", from_node_id: "kn-decision", to_node_id: "kn-review-b", relation: "decision_for"}
      ]
    })

    %{
      tenant: tenant,
      app_a: app_a,
      app_b: app_b,
      review_a: review_a,
      review_b: review_b,
      viewer: viewer,
      viewer_token: api_token(tenant, viewer, ["reviews:read", "notes:write", "analytics:read"]),
      analytics_only: api_token(tenant, viewer, ["analytics:read"]),
      incidents_token: api_token(tenant, viewer, ["analytics:read", "incidents:read"])
    }
  end

  defp rpc(tenant, token, body) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post("/api/mcp", Jason.encode!(Map.merge(%{jsonrpc: "2.0", id: 1}, body)))
  end

  defp call(tenant, token, body), do: tenant |> rpc(token, body) |> json_response(200)

  # A tool that ran and failed: regular result with isError and the message as the only text content.
  defp tool_error(response) do
    refute Map.has_key?(response, "error"), "expected a tool result, got #{inspect(response)}"
    assert %{"isError" => true, "content" => [%{"type" => "text", "text" => text}]} = response["result"]
    text
  end

  # The tools of the Node.js version (operation-directory tools are tested in v1_operations_test.exs).
  defp tool_names(tenant, token) do
    call(tenant, token, %{method: "tools/list"})["result"]["tools"]
    |> Enum.map(& &1["name"])
    |> Enum.reject(&MetriOwl.Public.Operations.by_name/1)
    |> Enum.sort()
    |> Enum.join(",")
  end

  describe "review-regression: MCP per-tool scopes" do
    test "initialize reports the protocol version and the application version", %{tenant: tenant, analytics_only: token} do
      result = call(tenant, token, %{method: "initialize"})["result"]
      assert result["protocolVersion"] == "2025-06-18"
      assert result["capabilities"] == %{"tools" => %{}}

      assert result["serverInfo"] == %{
               "name" => "MetriOwl",
               "version" => to_string(Application.spec(:metriowl, :vsn))
             }
    end

    test "tools/list shows only tools the token can call",
         %{tenant: tenant, analytics_only: analytics_only, viewer_token: viewer_token} do
      assert tool_names(tenant, analytics_only) == "apps_health,apps_list,executive_briefs,knowledge_graph"

      assert tool_names(tenant, viewer_token) ==
               "apps_health,apps_list,executive_briefs,knowledge_graph,review_add_note,review_get,reviews_list,reviews_search"

      tool =
        call(tenant, viewer_token, %{method: "tools/list"})["result"]["tools"]
        |> Enum.find(&(&1["name"] == "reviews_search"))

      refute Map.has_key?(tool, "scopes")
      assert tool["inputSchema"]["required"] == ["query"]
    end

    test "tools refuse to run without their scopes", %{
      tenant: tenant,
      review_a: review,
      analytics_only: a,
      viewer_token: v,
      incidents_token: i
    } do
      for {token, name} <- [
            {a, "incidents_list"},
            {a, "reviews_search"},
            {a, "product_analyst"},
            {a, "review_add_note"},
            {v, "incidents_list"},
            {v, "product_analyst"},
            {i, "product_analyst"}
          ] do
        response =
          call(tenant, token, %{
            method: "tools/call",
            params: %{name: name, arguments: %{query: "crash", question: "why?", reviewId: review.id, body: "note"}}
          })

        assert response["error"]["code"] == -32_001, "#{name} ran without its scope: #{inspect(response)}"
        refute Map.has_key?(response, "result")
        assert response["error"]["data"]["missingScopes"] != []
      end

      response = call(tenant, a, %{method: "tools/call", params: %{name: "product_analyst", arguments: %{}}})
      assert response["error"]["message"] == "reviews:read and incidents:read scope required"
      assert response["error"]["data"]["requiredScopes"] == ["reviews:read", "incidents:read"]
    end

    test "incidents_list works with incidents:read", %{
      tenant: tenant,
      incidents_token: token,
      app_a: app_a,
      app_b: app_b
    } do
      for {app, key} <- [{app_a, "a"}, {app_b, "b"}] do
        create!(tenant, MetriOwl.Intelligence.Incident, %{
          app_id: app.id,
          incident_key: key,
          title: "I #{key}",
          status: "open",
          severity: "critical"
        })
      end

      response = call(tenant, token, %{method: "tools/call", params: %{name: "incidents_list", arguments: %{}}})
      assert [incident] = response["result"]["structuredContent"]["data"]
      assert incident["app_id"] == app_a.id
      assert incident["app_name"] == "A app"
      assert [%{"type" => "text", "text" => text}] = response["result"]["content"]
      assert Jason.decode!(text) == response["result"]["structuredContent"]["data"]
    end

    test "knowledge graph strips review nodes without reviews:read", %{tenant: tenant, analytics_only: token} do
      response =
        call(tenant, token, %{
          method: "tools/call",
          params: %{name: "knowledge_graph", arguments: %{type: "decision", id: "d1"}}
        })

      graph = response["result"]["structuredContent"]
      assert Enum.any?(graph["nodes"], &(&1["id"] == "kn-decision"))
      refute Enum.any?(graph["nodes"], &(&1["node_type"] == "review"))
      assert graph["edges"] == []
    end

    test "knowledge graph rooted at a review needs reviews:read", %{
      tenant: tenant,
      analytics_only: token,
      review_a: review,
      app_a: app_a
    } do
      FakeAnalyst.put_graph(%{root: %{id: "kn-review-a", node_type: "review", app_id: app_a.id}, nodes: [], edges: []})

      response =
        call(tenant, token, %{
          method: "tools/call",
          params: %{name: "knowledge_graph", arguments: %{type: "review", id: review.id}}
        })

      assert tool_error(response) == "reviews:read scope required"
    end
  end

  test "review-regression: MCP knowledge graph does not leak nodes from an inaccessible app", %{
    tenant: tenant,
    viewer_token: token,
    app_b: app_b
  } do
    response =
      call(tenant, token, %{
        method: "tools/call",
        params: %{name: "knowledge_graph", arguments: %{type: "decision", id: "d1"}}
      })

    nodes = response["result"]["structuredContent"]["nodes"]
    assert Enum.any?(nodes, &(&1["id"] == "kn-review-a"))
    refute Enum.any?(nodes, &(&1["app_id"] == app_b.id))
    assert Enum.map(response["result"]["structuredContent"]["edges"], & &1["id"]) == ["ke-a"]
  end

  test "knowledge graph rooted in an inaccessible app is refused; unknown entity is null", %{
    tenant: tenant,
    viewer_token: token,
    app_b: app_b
  } do
    FakeAnalyst.put_graph(%{root: %{id: "kn-review-b", node_type: "review", app_id: app_b.id}, nodes: [], edges: []})

    response =
      call(tenant, token, %{
        method: "tools/call",
        params: %{name: "knowledge_graph", arguments: %{type: "review", id: "x"}}
      })

    assert tool_error(response) == "Not authorized for this app"

    FakeAnalyst.put_graph(nil)

    response =
      call(tenant, token, %{method: "tools/call", params: %{name: "knowledge_graph", arguments: %{type: "x", id: "y"}}})

    assert response["result"]["structuredContent"] == %{"data" => nil}

    response =
      call(tenant, token, %{method: "tools/call", params: %{name: "knowledge_graph", arguments: %{type: "", id: "y"}}})

    assert tool_error(response) == "Entity type and id are required"
  end

  describe "review_add_note" do
    test "viewers cannot add notes", %{tenant: tenant, viewer_token: token, review_a: review} do
      response =
        call(tenant, token, %{
          method: "tools/call",
          params: %{name: "review_add_note", arguments: %{reviewId: review.id, body: "x"}}
        })

      assert tool_error(response) == "Viewer accounts cannot add notes"
    end

    test "editor adds a note with actor mcp:<tokenId>; other apps are refused", %{
      tenant: tenant,
      app_a: app_a,
      review_a: review,
      review_b: other
    } do
      editor = user_fixture(tenant, role: "editor", access_all_apps: false)
      create!(tenant, UserAppAccess, %{user_id: editor.id, app_id: app_a.id})
      token = api_token(tenant, editor, ["analytics:read", "notes:write"])

      response =
        call(tenant, token, %{
          method: "tools/call",
          params: %{name: "review_add_note", arguments: %{reviewId: review.id, body: " note "}}
        })

      assert %{"ok" => true, "id" => id, "createdAt" => _} = response["result"]["structuredContent"]

      [audit] =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event == "review.note_added")
        |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant.id))

      assert audit.actor =~ ~r/^mcp:/
      assert Jason.decode!(audit.detail) == %{"noteId" => id}

      response =
        call(tenant, token, %{
          method: "tools/call",
          params: %{name: "review_add_note", arguments: %{reviewId: other.id, body: "x"}}
        })

      assert tool_error(response) == "Review not found or not authorized"
    end
  end

  test "reviews_search and apps_health go through the Insights contract and app filter", %{
    tenant: tenant,
    viewer_token: token,
    app_a: app_a,
    app_b: app_b
  } do
    response =
      call(tenant, token, %{
        method: "tools/call",
        params: %{name: "reviews_search", arguments: %{query: " crash ", limit: 500}}
      })

    assert response["result"]["structuredContent"] == %{
             "plan" => %{"query" => "crash"},
             "reviews" => [],
             "limit" => 100
           }

    response =
      call(tenant, token, %{
        method: "tools/call",
        params: %{name: "reviews_search", arguments: %{query: String.duplicate("a", 2001)}}
      })

    assert tool_error(response) == "Search query is too long"

    for app <- [app_a, app_b],
        do: create!(tenant, MetriOwl.Insights.AppHealthScore, %{app_id: app.id, score: 70, components_json: "{}"})

    response = call(tenant, token, %{method: "tools/call", params: %{name: "apps_health", arguments: %{}}})
    assert [%{"app_id" => app_id, "name" => "A app", "score" => 70}] = response["result"]["structuredContent"]["data"]
    assert app_id == app_a.id
  end

  # MCP verlangt ein JSON-Objekt als `structuredContent`; strenge Clients verwerfen Listen und `null`.
  test "list and null results are wrapped as an object; the text keeps the plain result", %{
    tenant: tenant,
    viewer_token: token,
    app_a: app_a
  } do
    result = call(tenant, token, %{method: "tools/call", params: %{name: "apps_list", arguments: %{}}})["result"]

    assert %{"data" => [%{"id" => id}]} = result["structuredContent"]
    assert id == app_a.id
    assert [%{"type" => "text", "text" => text}] = result["content"]
    assert Jason.decode!(text) == result["structuredContent"]["data"]

    FakeAnalyst.put_graph(nil)

    result =
      call(tenant, token, %{method: "tools/call", params: %{name: "knowledge_graph", arguments: %{type: "x", id: "y"}}})[
        "result"
      ]

    assert result["structuredContent"] == %{"data" => nil}
    assert [%{"text" => "null"}] = result["content"]
  end

  defmodule FailingAnalyst do
    @moduledoc false
    def search_reviews(_tenant_id, _actor, _query, _limit), do: {:error, :upstream_failed}
  end

  test "a failing Insights contract surfaces as a tool error", %{tenant: tenant, viewer_token: token} do
    put_contracts(%{analyst: FailingAnalyst})

    response =
      call(tenant, token, %{method: "tools/call", params: %{name: "reviews_search", arguments: %{query: "crash"}}})

    assert tool_error(response) == "upstream_failed"
  end

  describe "JSON-RPC protocol errors" do
    test "content type, size, method and tool errors", %{tenant: tenant, viewer_token: token} do
      conn =
        build_conn()
        |> api_headers(tenant, token)
        |> put_req_header("content-type", "text/plain")
        |> post("/api/mcp", "{}")

      assert json_response(conn, 200) == %{
               "jsonrpc" => "2.0",
               "id" => nil,
               "error" => %{"code" => -32_600, "message" => "Content-Type application/json is required"}
             }

      assert get_resp_header(conn, "cache-control") == ["no-store"]

      big = %{jsonrpc: "2.0", id: 1, method: "tools/list", pad: String.duplicate("a", 128_001)}

      conn =
        build_conn()
        |> api_headers(tenant, token)
        |> put_req_header("content-type", "application/json")
        |> post("/api/mcp", Jason.encode!(big))

      assert json_response(conn, 200)["error"] == %{"code" => -32_002, "message" => "Request payload is too large"}

      assert call(tenant, token, %{method: "resources/list"})["error"] == %{
               "code" => -32_601,
               "message" => "Method not found"
             }

      assert call(tenant, token, %{method: "tools/call", params: %{name: "nope"}})["error"] == %{
               "code" => -32_602,
               "message" => "Unknown tool"
             }
    end

    test "parse error answers -32700 with id null (controller reads the unparsed body)" do
      conn =
        build_conn(:post, "/api/mcp", "{not json")
        |> put_req_header("content-type", "application/json")
        |> Map.put(:params, %{})
        |> MetriOwlWeb.MCPController.call(:handle)

      assert Jason.decode!(conn.resp_body) == %{
               "jsonrpc" => "2.0",
               "id" => nil,
               "error" => %{"code" => -32_700, "message" => "Parse error"}
             }

      assert conn.status == 200
    end

    test "notifications answer 202 without body", %{tenant: tenant, viewer_token: token} do
      for method <- ["notifications/initialized", "notifications/cancelled"] do
        conn =
          build_conn()
          |> api_headers(tenant, token)
          |> put_req_header("content-type", "application/json")
          |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", method: method}))

        assert conn.status == 202
        assert conn.resp_body == ""
      end
    end

    test "ping answers an empty result", %{tenant: tenant, viewer_token: token} do
      assert call(tenant, token, %{method: "ping", id: 7}) == %{"jsonrpc" => "2.0", "id" => 7, "result" => %{}}
    end

    test "GET and DELETE answer 405 with Allow: POST (no server stream, no sessions)", %{
      tenant: tenant,
      viewer_token: token
    } do
      for verb <- [:get, :delete] do
        conn =
          build_conn()
          |> api_headers(tenant, token)
          |> put_req_header("accept", "text/event-stream")
          |> dispatch(@endpoint, verb, "/api/mcp")

        assert conn.status == 405
        assert get_resp_header(conn, "allow") == ["POST"]
      end
    end

    test "authentication happens after parsing and uses the REST 401 shape", %{tenant: tenant} do
      conn = rpc(tenant, "mo_invalid", %{method: "initialize"})
      assert json_response(conn, 401)["detail"] =~ "scope analytics:read"
      assert [~s(Bearer resource_metadata=") <> rest] = get_resp_header(conn, "www-authenticate")
      assert rest =~ "/.well-known/oauth-protected-resource/api/mcp"
    end
  end
end
