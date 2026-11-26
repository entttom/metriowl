defmodule MetriOwl.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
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

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: MetriOwl.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    MetriOwlWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
