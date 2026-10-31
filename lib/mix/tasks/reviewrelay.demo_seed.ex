defmodule Mix.Tasks.ReviewRelay.DemoSeed do
  @shortdoc "Seeds a demo tenant with sample reviews (local evaluation only)"
  @moduledoc """
  Seeds the demo workspace (see `ReviewRelay.DemoSeed`).

      mix reviewrelay.demo_seed           # fails if the demo tenant exists
      mix reviewrelay.demo_seed --force   # replaces the demo tenant

  Accounts: server-admin@demo.test (server), admin@demo.test, editor@demo.test, viewer@demo.test. Password:
  DEMO_PASSWORD or the local default documented in `ReviewRelay.DemoSeed`; it is not printed.
  """
  use Mix.Task

  @requirements ["app.start"]

  @impl Mix.Task
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [force: :boolean])
    result = ReviewRelay.DemoSeed.run(force: opts[:force] || false)

    Mix.shell().info(
      "[demo:seed] tenant #{result.tenant.slug}: #{result.apps} apps, #{result.reviews} reviews · " <>
        "accounts: server-admin@demo.test, admin@demo.test, editor@demo.test, viewer@demo.test"
    )
  end
end
