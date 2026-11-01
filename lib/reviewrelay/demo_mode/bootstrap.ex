defmodule ReviewRelay.DemoMode.Bootstrap do
  @moduledoc """
  Started with the application. In demo mode it enqueues `ReviewRelay.Workers.DemoReset` with `if_missing`, so a
  fresh demo server seeds its demo workspace once (the job skips when the demo tenant already exists), and
  `ReviewRelay.Workers.DemoSandboxes`, which fills the sandbox pool. Outside demo mode it does nothing.
  """
  use Task, restart: :temporary

  require Logger

  def start_link(_opts), do: Task.start_link(&run/0)

  def run do
    if ReviewRelay.DemoMode.enabled?() and not ReviewRelay.DemoSeed.exists?() do
      {:ok, _} = %{if_missing: true} |> ReviewRelay.Workers.DemoReset.new() |> Oban.insert()
      Logger.info("[demo] demo mode is on and the demo workspace is missing; seeding it in the background")
    end

    if ReviewRelay.DemoMode.enabled?() do
      {:ok, _} = %{} |> ReviewRelay.Workers.DemoSandboxes.new() |> Oban.insert()
    end

    :ok
  rescue
    error -> Logger.error("[demo] demo bootstrap failed: #{Exception.message(error)}")
  end
end
