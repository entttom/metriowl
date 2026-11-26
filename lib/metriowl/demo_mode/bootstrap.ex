defmodule MetriOwl.DemoMode.Bootstrap do
  @moduledoc """
  Started with the application. In demo mode it enqueues `MetriOwl.Workers.DemoReset` with `if_missing`, so a
  fresh demo server seeds its demo workspace once (the job skips when the demo tenant already exists), and
  `MetriOwl.Workers.DemoSandboxes`, which fills the sandbox pool. Outside demo mode it does nothing.
  """
  use Task, restart: :temporary

  require Logger

  def start_link(_opts), do: Task.start_link(&run/0)

  def run do
    if MetriOwl.DemoMode.enabled?() and not MetriOwl.DemoSeed.exists?() do
      {:ok, _} = %{if_missing: true} |> MetriOwl.Workers.DemoReset.new() |> Oban.insert()
      Logger.info("[demo] demo mode is on and the demo workspace is missing; seeding it in the background")
    end

    if MetriOwl.DemoMode.enabled?() do
      {:ok, _} = %{} |> MetriOwl.Workers.DemoSandboxes.new() |> Oban.insert()
    end

    :ok
  rescue
    error -> Logger.error("[demo] demo bootstrap failed: #{Exception.message(error)}")
  end
end
