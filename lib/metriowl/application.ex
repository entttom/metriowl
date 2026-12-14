defmodule MetriOwl.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc """
  OTP application. Two operating modes, chosen by `config :metriowl, :role` (`METRIOWL_ROLE` in
  `config/runtime.exs`):

  * `:app` (default): the MetriOwl instance with database, jobs, scheduler and `MetriOwlWeb.Endpoint`.
  * `:push_relay`: the push relay (`MetriOwl.PushRelay`), a small tree without `Repo`, Oban, scheduler, Telegram,
    demo mode, GeoIP or exchange rates: only its rate limit counters and `MetriOwlWeb.PushRelayEndpoint`. The start
    fails with a clear message when the relay configuration is incomplete (`MetriOwl.PushRelay.Config.validate!/0`).
  """

  use Application

  @impl true
  def start(_type, _args) do
    role = role()
    if role == :push_relay, do: MetriOwl.PushRelay.Config.validate!()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: MetriOwl.Supervisor]
    Supervisor.start_link(children(role), opts)
  end

  @doc "The configured operating mode: `:app` or `:push_relay`."
  @spec role() :: :app | :push_relay
  def role do
    case Application.get_env(:metriowl, :role, :app) do
      :push_relay -> :push_relay
      _ -> :app
    end
  end

  @doc "The children of the supervision tree of an operating mode."
  @spec children(:app | :push_relay) :: [Supervisor.child_spec() | module() | {module(), term()}]
  def children(:push_relay) do
    [
      {MetriOwl.PushRelay.RateLimit, clean_period: :timer.minutes(5)},
      MetriOwlWeb.PushRelayEndpoint
    ]
  end

  def children(:app) do
    [
      MetriOwlWeb.Telemetry,
      MetriOwl.Repo,
      {Oban, Application.fetch_env!(:metriowl, Oban)},
      {DNSCluster, query: Application.get_env(:metriowl, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: MetriOwl.PubSub},
      {Registry, keys: :unique, name: MetriOwl.Registry},
      {DynamicSupervisor, name: MetriOwl.Telegram.BotSupervisor, strategy: :one_for_one},
      {Task.Supervisor, name: MetriOwl.TaskSupervisor},
      MetriOwl.Settings.TokenCache,
      MetriOwl.Auth.OAuth.DeviceTokenCache,
      {MetriOwl.MachineRateLimit, clean_period: :timer.minutes(5)},
      MetriOwl.Workers.Scheduler,
      # Product analytics: rejection counters (flushed once a minute) and, unless METRIOWL_GEOIP=off, this node's
      # GeoIP database (downloaded and refreshed by the process itself).
      MetriOwl.ProductAnalytics.Rejections,
      MetriOwl.ProductAnalytics.GeoDB.child_spec_if_enabled(),
      # Fetches the ECB exchange rates right after a start when they are missing or stale (not in tests).
      Supervisor.child_spec(
        {Task,
         fn ->
           if Application.get_env(:metriowl, :fx_on_start, true),
             do: MetriOwl.Workers.ExchangeRates.ensure_fresh()
         end},
        id: :exchange_rates_on_start,
        restart: :temporary
      ),
      # Demo mode only: seeds the demo workspace once when it is missing (no-op otherwise).
      MetriOwl.DemoMode.Bootstrap,
      # Start to serve requests, typically the last entry
      MetriOwlWeb.Endpoint
    ]
    |> Enum.reject(&is_nil/1)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    case role() do
      :push_relay -> MetriOwlWeb.PushRelayEndpoint.config_change(changed, removed)
      :app -> MetriOwlWeb.Endpoint.config_change(changed, removed)
    end

    :ok
  end
end
