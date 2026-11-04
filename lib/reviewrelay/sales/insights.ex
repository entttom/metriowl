defmodule ReviewRelay.Sales.Insights do
  @moduledoc """
  Detection and management of sales insights (`SalesInsight`). **Owner: intelligence agent (3). Consumers: UI agent
  (`/sales/insights`), `Sales.Alerts` (reads open insights, never raw data), `Sales.Reports`, `Sales.AISummary`.**
  Not to be confused with the older `ReviewRelay.Insights` area; this module is `ReviewRelay.Sales.Insights`.
  Stub: `run_tenant/1` detects nothing, reads are empty.

  ## Detection rules (implemented by the owner on top of `Sales.Stats`)

  | kind | meaning |
  |---|---|
  | `sales_drop` / `sales_surge` | proceeds or units sold vs. weekday-aware baseline (financial insight when it is about proceeds) |
  | `downloads_drop` / `downloads_surge` | downloads vs. weekday-aware baseline |
  | `conversion_decline` | page view to download rate fell (Analytics) |
  | `rating_drop_after_release` | average rating of reviews after a release is lower than before |
  | `revenue_up_negative_reviews_up` | proceeds up while negative reviews also rise in the same period |
  | `negative_reviews_sales_down` | negative reviews up while sales fall in the same period |
  | `release_effect` | KPIs differ before/after a release (`ReleaseImpact`) |
  | `sync_failure` | a source has failed or lacks permission (operational, not a metric) |

  Binding rules: minimum sample sizes and minimum baselines, incomplete days excluded, `confidence` from
  `Stats.classify_confidence/1`, insights below `:low` suppressed; wording "coincides with", never "caused by"; every
  insight carries `caveats`; `insight_key` is deterministic (kind, app, metric, period) so re-runs upsert instead of
  duplicating; resolved when the metric returns to baseline. Insights created while a source is `backfilling` are
  marked historical (`period_end` old) so `Sales.Alerts` does not notify for them.

  ## Access

  * Reads are restricted to accessible apps (`Sales.Access.scope/1`); workspace-wide insights (`app_id == nil`) need
    access to all apps.
  * Insights with `financial: true` (observed/baseline are money) are invisible to non-financial actors (policy
    `FinancialRows` on the resource; the functions here rely on it and must not leak them via counts).
  * `acknowledge/2` and `resolve/2` need at least editor rights; audited as `sales.insight_acknowledged` /
    `sales.insight_resolved`.

  ## Shape (`t:insight/0`)

  Plain map of the resource with decoded JSON: `observed_value`, `baseline_value` are numbers (`Decimal` for money, in
  `currency`; a count otherwise), `change_pct` is a **ratio** (`-0.25` = -25 %) or `nil`, `caveats` a list of
  `t:caveat/0`, `evidence` a map (series snippet, release, review counts – consumed by `AISummary`).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @kinds ~w(sales_drop sales_surge downloads_drop downloads_surge conversion_decline rating_drop_after_release
    revenue_up_negative_reviews_up negative_reviews_sales_down release_effect sync_failure)
  @severities ~w(info warning critical)
  @states ~w(open acknowledged resolved)

  @typedoc "A reason to treat the insight with care; `code` is stable (see `ReleaseImpact` for examples), the texts are user-facing."
  @type caveat :: %{code: String.t(), de: String.t(), en: String.t()}

  @type insight :: %{
          id: String.t(),
          insight_key: String.t(),
          app_id: String.t() | nil,
          app_name: String.t() | nil,
          kind: String.t(),
          metric: String.t() | nil,
          severity: String.t(),
          state: String.t(),
          period_start: Date.t(),
          period_end: Date.t(),
          observed_value: Decimal.t() | number() | nil,
          baseline_value: Decimal.t() | number() | nil,
          change_pct: float() | nil,
          currency: String.t() | nil,
          sample_size: non_neg_integer() | nil,
          confidence: String.t(),
          caveats: [caveat()],
          evidence: map(),
          financial: boolean(),
          release_version: String.t() | nil,
          ai_summary: String.t() | nil,
          ai_model: String.t() | nil,
          detected_at: DateTime.t(),
          notified_at: DateTime.t() | nil,
          resolved_at: DateTime.t() | nil
        }

  @typedoc """
  Filters of `list/2`/`count/2`: `app_id`, `kind`, `state` (default: open and acknowledged), `severity` (minimum),
  `min_confidence` (`"low"`, `"medium"`, `"high"`), `since` (`Date`, on `period_end`), `limit` (default 50, max 200),
  `offset`.
  """
  @type opts :: [
          app_id: String.t(),
          kind: String.t(),
          state: String.t() | [String.t()],
          severity: String.t(),
          min_confidence: String.t(),
          since: Date.t(),
          limit: pos_integer(),
          offset: non_neg_integer()
        ]

  @doc "All insight kinds."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "Severities, lowest first."
  @spec severities() :: [String.t()]
  def severities, do: @severities

  @doc "Insight states."
  @spec states() :: [String.t()]
  def states, do: @states

  @doc """
  Detects and upserts insights for all apps of the tenant (system actor, `Tenancy.system_opts/1`); resolves insights
  that no longer apply. Never raises; called by `Sales.Sync.run_tenant/2` after an import. Stub: `:ok`.
  """
  @spec run_tenant(String.t()) :: :ok
  def run_tenant(_tenant_id), do: :ok

  @doc "Insights visible to the actor, newest `period_end` first (then severity). Stub: `[]`."
  @doc """
  Records (upserts, deterministic `insight_key` per source) a workspace-wide `sync_failure` insight for a source whose
  import keeps failing; called by `ReviewRelay.Sales.Sync` (apple agent 2) for persistent errors only (permission lost,
  malformed reports, repeated failures), never for "report not yet published". `message` is already sanitised (no
  secrets). Owner: intelligence agent (3).
  """
  @spec report_sync_failure(String.t(), String.t(), String.t()) :: :ok
  def report_sync_failure(_tenant_id, _source_id, _message), do: :ok

  @doc "Resolves the open `sync_failure` insight of the source (called after a successful sync pass)."
  @spec clear_sync_failure(String.t(), String.t()) :: :ok
  def clear_sync_failure(_tenant_id, _source_id), do: :ok

  @spec list(Actor.t(), opts()) :: [insight()]
  def list(_actor, _opts \\ []), do: []

  @doc "Number of insights matching `opts` (ignores `limit`/`offset`), for badges. Stub: `0`."
  @spec count(Actor.t(), opts()) :: non_neg_integer()
  def count(_actor, _opts \\ []), do: 0

  @doc "One insight. `{:error, UserError}` when unknown, inaccessible or financial for a non-financial actor."
  @spec get(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def get(_actor, _id), do: Stub.not_found()

  @doc "Marks an insight as acknowledged (seen). Audited."
  @spec acknowledge(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def acknowledge(_actor, _id), do: Stub.not_available()

  @doc "Marks an insight as resolved manually. Audited."
  @spec resolve(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def resolve(_actor, _id), do: Stub.not_available()
end
