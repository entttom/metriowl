defmodule ReviewRelay.Sales.Sync do
  @moduledoc """
  One import pass for a tenant: sales/subscription/finance/analytics reports of all enabled sources, then
  `Sales.Insights.run_tenant/1` and `Sales.Alerts.run_tenant/1`. **Owner: Apple agent (2).** Called by
  `ReviewRelay.Workers.SalesSync` (queue `sales`); stub does nothing.

  ## Contract for the implementation

  * Runs as the system actor with `ReviewRelay.Tenancy.system_opts(tenant_id)`; steps are isolated with
    `ReviewRelay.Workers.TenantJob.step/3` so one failing source/step never stops the rest.
  * Every report is an idempotent unit (unique `SalesImport`); per-pass time (about 4 minutes) and request budgets;
    `rate_limited_until` and `Retry-After` are respected; a node-global lock per source prevents concurrent passes.
  * Demo mode (`ReviewRelay.DemoMode.enabled?/0`, source `demo: true`) and `DemoMode.outbound_allowed?() == false`:
    no request is made.
  * Errors never escape as exceptions or raw upstream text; they land (sanitised) in `SalesSource.last_error`.
  * Always returns `:ok`; the outcome is visible through `Sales.Sources.status/1`.

  ## Options

  * `force: true` – also process sources whose next-due time has not arrived (resync requests, "sync now")
  * `source_id: id` – only this source
  * `skip_analysis: true` – import only, do not run insights/alerts afterwards (backfills in tests)
  * `today: Date` – the current Pacific day (tests)
  """

  @type opts :: [force: boolean(), source_id: String.t(), skip_analysis: boolean(), today: Date.t()]

  @doc "Runs one import pass for the tenant. Stub: `:ok` without doing anything."
  @spec run_tenant(String.t(), opts()) :: :ok
  def run_tenant(_tenant_id, _opts \\ []), do: :ok
end
