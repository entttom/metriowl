defmodule MetriOwl.SalesAPIFixtures do
  @moduledoc """
  Helpers of the sales API tests (`test/metriowl_web/sales/api_*_test.exs`): REST and MCP calls with a bearer token,
  generous machine rate limits for the test (restored afterwards) and the money keys an answer must not contain
  without financial access.
  """
  import Phoenix.ConnTest
  import Plug.Conn

  import MetriOwl.PublicFixtures, only: [api_headers: 3]

  @endpoint MetriOwlWeb.Endpoint

  @doc "Lifts the machine rate limits for the current test (restored on exit)."
  def lift_rate_limits do
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)

    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit,
      ip: 1_000_000,
      credential: 1_000_000,
      write_credential: 1_000_000,
      slack: 1_000_000
    )

    ExUnit.Callbacks.on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous),
        else: Application.delete_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
    end)
  end

  @doc "A REST call under `/api`; returns the conn."
  def rest(method, path, tenant, token, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, @endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(@endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  @doc "Decoded JSON of a REST call with the expected status."
  def rest!(method, path, tenant, token, status, body \\ nil),
    do: method |> rest(path, tenant, token, body) |> json_response(status)

  @doc "MCP `tools/call`; returns the JSON-RPC answer."
  def mcp_call(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  @doc "All keys of a decoded JSON value (any depth)."
  def keys(map) when is_map(map), do: Enum.flat_map(map, fn {k, v} -> [k | keys(v)] end)
  def keys(list) when is_list(list), do: Enum.flat_map(list, &keys/1)
  def keys(_), do: []

  @doc "Money keys as they appear in API answers (camelCase)."
  def money_keys do
    MetriOwl.Sales.APISupport.money_keys() |> Enum.map(&MetriOwl.Public.APIJSON.camel/1)
  end

  @doc "The money keys found in a decoded answer."
  def money_in(value), do: value |> keys() |> Enum.filter(&(&1 in money_keys())) |> Enum.uniq()
end
