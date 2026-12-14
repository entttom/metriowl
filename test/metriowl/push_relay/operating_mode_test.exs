defmodule MetriOwl.PushRelay.OperatingModeTest do
  # add-mobile-app-foundation, task 6.1: "Getrennte Betriebsart". Both supervision trees are started: the instance tree
  # is the running test application, the relay tree is started here for real. This module checks out no database
  # connection (Ecto sandbox in manual mode), so any database access of the relay tree would fail it.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  alias MetriOwl.PushRelayFixtures

  @endpoint MetriOwlWeb.PushRelayEndpoint

  defp ids(children), do: Enum.map(children, &Supervisor.child_spec(&1, []).id)

  test "the relay tree has no database, jobs, scheduler, Telegram, demo, GeoIP or exchange rates" do
    relay = ids(MetriOwl.Application.children(:push_relay))
    assert relay == [MetriOwl.PushRelay.RateLimit, MetriOwlWeb.PushRelayEndpoint]

    app = ids(MetriOwl.Application.children(:app))
    assert MetriOwl.Repo in app
    assert Oban in app
    assert MetriOwl.Workers.Scheduler in app
    assert MetriOwlWeb.Endpoint in app
    refute MetriOwlWeb.PushRelayEndpoint in app
    refute MetriOwl.PushRelay.RateLimit in app

    for forbidden <- [
          MetriOwl.Repo,
          Oban,
          MetriOwl.Workers.Scheduler,
          MetriOwl.Telegram.BotSupervisor,
          MetriOwl.DemoMode.Bootstrap,
          MetriOwl.ProductAnalytics.GeoDB,
          :exchange_rates_on_start,
          MetriOwlWeb.Endpoint
        ] do
      refute forbidden in relay
    end
  end

  test "the instance tree runs as the default operating mode" do
    assert MetriOwl.Application.role() == :app
    running = MetriOwl.Supervisor |> Supervisor.which_children() |> Enum.map(&elem(&1, 0))
    assert MetriOwl.Repo in running
    assert MetriOwlWeb.Endpoint in running
    refute MetriOwlWeb.PushRelayEndpoint in running
  end

  test "the relay tree starts and serves the relay without a database" do
    previous = Application.get_env(:metriowl, MetriOwl.PushRelay)
    Application.put_env(:metriowl, MetriOwl.PushRelay, PushRelayFixtures.relay_config())

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, MetriOwl.PushRelay, previous),
        else: Application.delete_env(:metriowl, MetriOwl.PushRelay)
    end)

    start_supervised!(%{
      id: :push_relay_tree,
      type: :supervisor,
      start: {Supervisor, :start_link, [MetriOwl.Application.children(:push_relay), [strategy: :one_for_one]]}
    })

    assert json_response(get(build_conn(), "/health"), 200)["status"] == "ok"

    Req.Test.stub(MetriOwl.ExternalHTTP, &Plug.Conn.send_resp(&1, 200, ""))
    sender = PushRelayFixtures.sender()
    params = Jason.encode!(PushRelayFixtures.address_params(sender, %{"kind" => "signal"}))

    conn = build_conn() |> Plug.Conn.put_req_header("content-type", "application/json") |> post("/v1/addresses", params)
    assert %{"address" => address} = json_response(conn, 201)

    conn =
      build_conn()
      |> Plug.Conn.put_req_header("authorization", PushRelayFixtures.vapid(sender))
      |> Plug.Conn.put_req_header("ttl", "60")
      |> Plug.Conn.put_req_header("content-type", "application/octet-stream")
      |> post("/v1/push/" <> address, "")

    assert conn.status == 201
    assert get(build_conn(), "/api/health").status == 404
  end

  test "the relay does not start without its configuration" do
    previous_role = Application.get_env(:metriowl, :role)
    previous = Application.get_env(:metriowl, MetriOwl.PushRelay)

    try do
      Application.put_env(:metriowl, :role, :push_relay)
      Application.put_env(:metriowl, MetriOwl.PushRelay, public_url: "https://push.example.test")

      assert_raise RuntimeError, ~r/METRIOWL_RELAY_ADDRESS_KEYS is missing/, fn ->
        MetriOwl.Application.start(:normal, [])
      end
    after
      Application.put_env(:metriowl, :role, previous_role || :app)

      if previous,
        do: Application.put_env(:metriowl, MetriOwl.PushRelay, previous),
        else: Application.delete_env(:metriowl, MetriOwl.PushRelay)
    end
  end

  @tag :tmp_dir
  test "the start script skips the migration in the relay mode", %{tmp_dir: dir} do
    File.cp!(Path.expand("../../../rel/overlays/bin/server", __DIR__), Path.join(dir, "server"))
    fake = Path.join(dir, "metriowl")
    File.write!(fake, "#!/bin/sh\necho \"$@\" >> \"$(dirname \"$0\")/calls.log\"\n")
    File.chmod!(fake, 0o755)

    run = fn role ->
      File.rm(Path.join(dir, "calls.log"))
      {_, 0} = System.cmd("sh", [Path.join(dir, "server")], env: [{"METRIOWL_ROLE", role}])
      dir |> Path.join("calls.log") |> File.read!() |> String.split("\n", trim: true)
    end

    assert run.("push_relay") == ["start"]
    assert run.(" PUSH_RELAY ") == ["start"]
    assert run.("") == ["eval MetriOwl.Release.migrate()", "start"]
    assert run.("app") == ["eval MetriOwl.Release.migrate()", "start"]
  end
end
