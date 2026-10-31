defmodule Mix.Tasks.Reviewrelay.DemoSeed do
  @shortdoc "Seeds the demo workspace with realistic sample data"
  @moduledoc """
  Seeds the demo workspace (see `ReviewRelay.DemoSeed`).

      mix reviewrelay.demo_seed           # fails if the demo tenant exists
      mix reviewrelay.demo_seed --force   # replaces the demo tenant

  Accounts: server-admin@demo.test (server), admin@demo.test, editor@demo.test, viewer@demo.test. Password:
  DEMO_PASSWORD or the local default documented in `ReviewRelay.DemoSeed`; it is not printed.
  In demo mode (`REVIEWRELAY_DEMO_MODE=1`, `ReviewRelay.DemoMode`) the server seeds and resets the demo itself.
  """
  use Mix.Task

  @requirements ["app.start"]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [force: :boolean])
    result = ReviewRelay.DemoSeed.run(force: opts[:force] || false)

    counts =
      result.counts
      |> Enum.filter(fn {_table, count} -> count > 0 end)
      |> Enum.sort()
      |> Enum.map_join(", ", fn {table, count} -> "#{table}=#{count}" end)

    Mix.shell().info(
      "[demo:seed] tenant #{result.tenant.slug}: #{result.apps} apps, #{result.reviews} reviews · " <>
        "accounts: server-admin@demo.test, admin@demo.test, editor@demo.test, viewer@demo.test · " <>
        "password: #{if System.get_env("DEMO_PASSWORD"), do: "from DEMO_PASSWORD", else: "local default (see ReviewRelay.DemoSeed)"}"
    )

    Mix.shell().info("[demo:seed] table counts: #{counts}")
  end
end
