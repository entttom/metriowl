defmodule ReviewRelay.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      ReviewRelayWeb.Telemetry,
      ReviewRelay.Repo,
      {Oban, Application.fetch_env!(:reviewrelay, Oban)},
      {DNSCluster, query: Application.get_env(:reviewrelay, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: ReviewRelay.PubSub},
      {Registry, keys: :unique, name: ReviewRelay.Registry},
      # At most two scrypt derivations (imported Node.js password hashes) at once.
      ReviewRelay.Auth.Scrypt.Limiter,
      {DynamicSupervisor, name: ReviewRelay.Telegram.BotSupervisor, strategy: :one_for_one},
      {Task.Supervisor, name: ReviewRelay.TaskSupervisor},
      ReviewRelay.Settings.TokenCache,
      {ReviewRelay.MachineRateLimit, clean_period: :timer.minutes(5)},
      ReviewRelay.Workers.Scheduler,
      # Fetches the ECB exchange rates right after a start when they are missing or stale (not in tests).
      Supervisor.child_spec(
        {Task,
         fn ->
           if Application.get_env(:reviewrelay, :fx_on_start, true),
             do: ReviewRelay.Workers.ExchangeRates.ensure_fresh()
         end},
        id: :exchange_rates_on_start,
        restart: :temporary
      ),
      # Demo mode only: seeds the demo workspace once when it is missing (no-op otherwise).
      ReviewRelay.DemoMode.Bootstrap,
      # Start to serve requests, typically the last entry
      ReviewRelayWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: ReviewRelay.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ReviewRelayWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
