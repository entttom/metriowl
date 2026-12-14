defmodule MetriOwlWeb.Public.OperationsContractTest do
  @moduledoc """
  Checks that run over the whole operation directory (`MetriOwl.Public.Operations`), so every operation an area
  adds is covered: no permission → 403, viewers never reach write or manage operations, a token of tenant B never
  sees data of tenant A, no secret (`writeOnly`) field in an answer, every REST operation is an MCP tool (unless marked REST-only) and listed in
  the OpenAPI document, and earlier tokens keep working.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Auth.Permissions
  alias MetriOwl.Fixtures.AuthDevices
  alias MetriOwl.Public.{APIJSON, Operation, Operations}

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    app = app_fixture(a, name: "Contract App A")
    review = review_fixture(a, app)
    %{a: a, b: b, app: app, review: review, a_admin: TestTenants.admin(a), b_admin: TestTenants.admin(b)}
  end

  defp request(tenant, token, %Operation{} = op, values) do
    path =
      Enum.reduce(Operation.path_params(op), op.path, fn name, acc ->
        String.replace(acc, ":" <> name, URI.encode_www_form(Map.get(values, name, "x")))
      end)

    conn = build_conn() |> api_headers(tenant, token)

    case op.method do
      "GET" ->
        get(conn, "/api" <> path)

      "DELETE" ->
        delete(conn, "/api" <> path)

      method ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, "{}")
    end
  end

  defp rest_ops, do: Enum.filter(Operations.all(), & &1.path)

  test "the directory is consistent" do
    assert Operations.problems() == []
  end

  test "without the permission every operation answers 403", %{a: a, a_admin: admin} do
    token = api_token(a, admin, ["analytics:read"])

    for op <- rest_ops(), op.permissions -- ["analytics:read"] != [] do
      conn = request(a, token, op, %{})
      assert conn.status == 403, "#{op.name} answered #{conn.status}"
      assert %{"error" => code} = Jason.decode!(conn.resp_body)
      assert code in ["missing_permission", "permission_disabled"]
    end
  end

  test "viewers never reach write or manage operations", %{a: a} do
    open_matrix!(a)
    viewer = user_fixture(a, role: "viewer")
    token = api_token(a, viewer, Permissions.names())

    for op <- rest_ops(),
        op.min_role != "viewer" or Enum.any?(op.permissions, &(not Permissions.eligible?(&1, "viewer"))) do
      assert request(a, token, op, %{}).status == 403, "#{op.name} reachable for a viewer"
    end
  end

  test "a token of tenant B never sees data of tenant A", %{a: a, b: b, app: app, review: review, b_admin: b_admin} do
    token = full_token(b, b_admin)
    values = %{"id" => review.id, "app_id" => app.id, "appId" => app.id, "review_id" => review.id}

    for op <- rest_ops(), op.read_only?, op.response == :json do
      conn = request(b, token, op, values)
      body = conn.resp_body

      refute body =~ app.id, "#{op.name} leaked an app id of tenant A"
      refute body =~ review.id and conn.status == 200, "#{op.name} leaked a review of tenant A"
      refute body =~ "Contract App A", "#{op.name} leaked an app name of tenant A"
    end
  end

  test "answers contain no secret fields", %{a: a, a_admin: admin} do
    token = full_token(a, admin)

    for op <- rest_ops(), op.read_only?, op.response == :json, Operation.path_params(op) == [] do
      conn = request(a, token, op, %{})

      if conn.status == 200 do
        write_only = write_only_fields(op.input)
        keys = conn.resp_body |> Jason.decode!() |> keys()

        assert Enum.filter(keys, &APIJSON.secret_key?/1) == [], "#{op.name} returned a secret field"
        assert Enum.filter(keys, &(&1 in write_only)) == [], "#{op.name} returned a writeOnly field"
      end
    end
  end

  test "every REST operation is an MCP tool (except the REST-only ones)", %{a: a, a_admin: admin} do
    token = full_token(a, admin)

    tools =
      build_conn()
      |> api_headers(a, token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))
      |> json_response(200)
      |> get_in(["result", "tools"])
      |> Enum.map(& &1["name"])

    # REST-only operations (device endpoints, uploads with a raw body) have no tool.
    for op <- rest_ops(),
        op.response == :json,
        not op.rest_only?,
        op.body == :json,
        do: assert(op.name in tools, "#{op.name} is no MCP tool")

    for op <- rest_ops(),
        op.rest_only? or op.body == :binary,
        do: refute(op.name in tools, "#{op.name} is REST-only but listed as an MCP tool")
  end

  describe "device sessions of the MetriOwl apps" do
    defp device_request(token, op, values) do
      path =
        Enum.reduce(Operation.path_params(op), op.path, fn name, acc ->
          String.replace(acc, ":" <> name, URI.encode_www_form(Map.get(values, name, "x")))
        end)

      conn = build_conn() |> AuthDevices.device_headers(token)

      case op.method do
        "GET" ->
          get(conn, "/api" <> path)

        "DELETE" ->
          delete(conn, "/api" <> path)

        method ->
          conn
          |> put_req_header("content-type", "application/json")
          |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, "{}")
      end
    end

    defp permission_error?(conn) do
      conn.status == 403 and
        Jason.decode!(conn.resp_body)["error"] in ["missing_permission", "permission_disabled"]
    end

    test "every manage operation of every area is refused with missing_permission", %{a: a, a_admin: admin} do
      %{access_token: token} = AuthDevices.sign_in_device(a, admin)

      for op <- rest_ops(), Enum.any?(op.permissions, &Permissions.manage?/1) do
        conn = device_request(token, op, %{})
        assert conn.status == 403, "#{op.name} answered #{conn.status} for a device"
        assert Jason.decode!(conn.resp_body)["error"] == "missing_permission", "#{op.name}"
      end
    end

    test "every read and write operation of the role is reachable, also with the matrix switched off",
         %{a: a, app: app, review: review} do
      editor = user_fixture(a, role: "editor")

      # The admin switched every default permission of editors off in the matrix: the app ignores the matrix.
      for p <- Permissions.catalog(), "editor" in p.defaults do
        MetriOwl.Fixtures.create!(a, MetriOwl.Auth.ApiPermission, %{permission: p.name, role: "editor", allowed: false})
      end

      %{access_token: token} = AuthDevices.sign_in_device(a, editor)
      values = %{"id" => review.id, "app_id" => app.id, "appId" => app.id, "review_id" => review.id}

      for op <- rest_ops(),
          op.min_role in [nil, "viewer", "editor"],
          not Enum.any?(op.permissions, &Permissions.manage?/1),
          Enum.all?(op.permissions, &Permissions.eligible?(&1, "editor")),
          "sales:financial" not in op.permissions,
          # Signing out would end the session of this loop.
          op.name not in ["security_token_self_revoke", "devices_self_sign_out"] do
        refute permission_error?(device_request(token, op, values)), "#{op.name} refused a device of an editor"
      end
    end
  end

  test "earlier tokens keep working with the earlier endpoints", %{a: a, review: review} do
    editor = user_fixture(a, role: "editor")
    token = api_token(a, editor, ["reviews:read", "analytics:read", "notes:write"])

    assert build_conn() |> api_headers(a, token) |> get("/api/v1/reviews") |> json_response(200)

    assert build_conn()
           |> api_headers(a, token)
           |> put_req_header("content-type", "application/json")
           |> post("/api/v1/reviews/#{review.id}/notes", Jason.encode!(%{body: "still works"}))
           |> json_response(201)
  end

  defp write_only_fields(schema) do
    props = Map.get(schema, :properties) || Map.get(schema, "properties") || %{}

    Enum.flat_map(props, fn {k, v} ->
      if (Map.get(v, :writeOnly) || Map.get(v, "writeOnly")) == true, do: [APIJSON.camel(k)], else: []
    end)
  end

  defp keys(map) when is_map(map), do: Enum.flat_map(map, fn {k, v} -> [k | keys(v)] end)
  defp keys(list) when is_list(list), do: Enum.flat_map(list, &keys/1)
  defp keys(_), do: []
end
