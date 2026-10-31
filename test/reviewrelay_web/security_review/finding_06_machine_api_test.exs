defmodule ReviewRelayWeb.SecurityReview.Finding06MachineApiTest do
  # Security review finding 6: rate limits on the machine API; telemetry ingest authenticates before parsing.
  use ReviewRelayWeb.ConnCase, async: false

  alias ReviewRelay.Public.Telemetry

  setup do
    previous = Application.get_env(:reviewrelay, ReviewRelayWeb.Plugs.MachineRateLimit)
    on_exit(fn -> Application.put_env(:reviewrelay, ReviewRelayWeb.Plugs.MachineRateLimit, previous) end)
    :ok
  end

  defp limits(values), do: Application.put_env(:reviewrelay, ReviewRelayWeb.Plugs.MachineRateLimit, values)

  defp request(method, path, peer, headers, body \\ "") do
    method
    |> build_conn(path, body)
    |> Map.put(:remote_ip, peer)
    |> then(&Enum.reduce(headers, &1, fn {k, v}, conn -> put_req_header(conn, k, v) end))
    |> ReviewRelayWeb.Endpoint.call([])
  end

  test "finding 6: the REST API is limited per client IP" do
    limits(ip: 3, credential: 1000, slack: 1000)
    peer = {198, 51, 100, Enum.random(1..250)}

    statuses =
      for n <- 1..4, do: request(:get, "/api/v1/reviews", peer, [{"authorization", "Bearer rr_fake#{n}"}]).status

    assert Enum.take(statuses, 3) |> Enum.all?(&(&1 == 401))
    response = request(:get, "/api/v1/reviews", peer, [])
    assert response.status == 429
    assert [_] = get_resp_header(response, "retry-after")
    assert Jason.decode!(response.resp_body) == %{"error" => "rate_limited"}
  end

  test "finding 6: one credential is limited across addresses (MCP)" do
    limits(ip: 1000, credential: 2, slack: 1000)
    token = "rr_finding6_#{System.unique_integer([:positive])}"
    headers = [{"authorization", "Bearer " <> token}, {"content-type", "application/json"}]

    statuses =
      for n <- 1..3 do
        request(:post, "/api/mcp", {203, 0, 113, n}, headers, ~s({"jsonrpc":"2.0","id":1,"method":"ping"})).status
      end

    assert List.last(statuses) == 429
  end

  test "finding 6: Slack callbacks are limited per channel path" do
    limits(ip: 1000, credential: 1000, slack: 2)
    path = "/api/collaboration/slack/tenant-a/finding6-#{System.unique_integer([:positive])}"
    statuses = for _ <- 1..3, do: request(:post, path, {10, 0, 0, 9}, [{"content-type", "text/plain"}], "x").status
    assert List.last(statuses) == 429
  end

  test "finding 6: telemetry ingest checks the secret before the body is decoded" do
    tenant = TestTenants.a()
    app = app_fixture(tenant)

    {:ok, %{id: id, ingest_secret: secret}} =
      Telemetry.save_integration(actor(tenant, TestTenants.admin(tenant)), %{
        app_id: app.id,
        provider: "generic",
        name: "Generic"
      })

    path = "/api/telemetry/ingest/tenant-a/#{id}"
    json = [{"content-type", "application/json"}]
    peer = {127, 0, 0, 1}

    wrong = request(:post, path, peer, [{"authorization", "Bearer wrong"} | json], "{not json")
    assert wrong.status == 401
    assert wrong.resp_body == "Unauthorized"

    right = request(:post, path, peer, [{"authorization", "Bearer " <> secret} | json], "{not json")
    assert right.status == 400
    assert right.resp_body == "Bad request"

    ok = request(:post, path, peer, [{"x-reviewrelay-secret", secret} | json], ~s([{"title":"Crash"}]))
    assert ok.status == 200
    assert Jason.decode!(ok.resp_body) == %{"accepted" => 1}
  end
end
