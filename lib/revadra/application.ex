defmodule Revadra.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      RevadraWeb.Telemetry,
      Revadra.Repo,
      {Oban, Application.fetch_env!(:revadra, Oban)},
      {DNSCluster, query: Application.get_env(:revadra, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Revadra.PubSub},
      {Registry, keys: :unique, name: Revadra.Registry},
      {DynamicSupervisor, name: Revadra.Telegram.BotSupervisor, strategy: :one_for_one},
      {Task.Supervisor, name: Revadra.TaskSupervisor},
      Revadra.Settings.TokenCache,
      Revadra.Workers.Scheduler,
      # Start to serve requests, typically the last entry
      RevadraWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Revadra.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    RevadraWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
