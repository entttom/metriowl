defmodule ReviewRelay.Sales.DemoData do
  @moduledoc """
  Synthetic sales, engagement and insight data for the demo workspace. **Owner: intelligence agent (3).** Called by
  `ReviewRelay.DemoSeed.Workspace.insert_configuration/1` (hook line already in place); stub inserts nothing.

  ## Contract for the implementation

  * `seed/1` receives the DemoSeed context map (`tenant`, `tenant_id`, `prefix`, `now`, `users`, `apps`, `reviews`, ...)
    and inserts, for the seeded apps, one `SalesSource` with `demo: true` and status `"ok"`, product rows, about 12
    months of `SalesDaily` + `SalesFact` rows (several currencies, countries, platforms; weekly rhythm, a realistic
    release bump and one dip so that insights fire), engagement rows, subscription rows and a few `SalesInsight`/
    `SalesReport` rows. Facts are inserted first, then `Sales.Aggregates.rebuild/3` builds the daily rows, so both agree.
  * **Synthetic only**: deterministic from `ReviewRelay.DemoSeed.Rand` (seeded), no outbound traffic, no real vendor
    numbers (use an obviously fake vendor number), clearly flagged as sample data in the UI (`source.demo`).
  * Runs inside the seed's normal flow; must be idempotent per fresh tenant and fast (a few thousand rows).
  * Returns `:ok`; raises only on programming errors.
  """

  @doc "Seeds demo sales data into the tenant of `ctx`. Stub: `:ok`."
  @spec seed(map()) :: :ok
  def seed(_ctx), do: :ok
end
