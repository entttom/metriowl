defmodule ReviewRelay.Sales.Alerts do
  @moduledoc """
  Alert rules and notification production for sales insights. **Owner: notifications agent (6).** Consumers: UI agent
  (`/settings/sales/alerts`), `Sales.Sync` (calls `run_tenant/1`). Stub: no rules, no notifications.

  ## Rules (`t:rule/0`, resource `SalesAlertRule`)

  `kind` is `"revenue_drop"`, `"download_change"`, `"conversion_change"`, `"post_release"`, `"review_revenue_combo"` or
  `"sync_failure"`; `app_id` `nil` = all apps (unique per `[kind, app_id]`). `threshold_pct` is a percent number
  (`20` = 20 %), `min_sample`/`min_history_days` guard against small samples, `cooldown_hours` dedupes, `min_severity`
  is `"info" | "warning" | "critical"`. Defaults are created lazily by `list_rules/1`.

  ## Production (`run_tenant/1`)

  Evaluates enabled rules against **open `SalesInsight`s only** (never against raw data); skips insights from a
  historical import (`period_end` older than 3 days or source `backfilling`); dedupes on `insight_key` + `notified_at`
  + `cooldown_hours`; caps floods (max N per tenant per hour, then one summary); notifies only recipients with access
  to the app; financial insights go only to `financial?` recipients (others get a money-free version or nothing).
  Notification type `sales_alert`; channels and quiet hours come from the existing preference matrix.

  `list_rules/1` is readable by members, `save_rule/2` is admin-only and audited (`sales.alert_rule_saved`).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @kinds ~w(revenue_drop download_change conversion_change post_release review_revenue_combo sync_failure)

  @type rule :: %{
          id: String.t() | nil,
          kind: String.t(),
          app_id: String.t() | nil,
          enabled: boolean(),
          threshold_pct: Decimal.t() | number() | nil,
          min_sample: non_neg_integer() | nil,
          min_history_days: non_neg_integer() | nil,
          cooldown_hours: non_neg_integer() | nil,
          min_severity: String.t()
        }

  @type rule_attrs :: %{
          required(:kind) => String.t(),
          optional(:app_id) => String.t() | nil,
          optional(:enabled) => boolean(),
          optional(:threshold_pct) => number() | String.t(),
          optional(:min_sample) => non_neg_integer(),
          optional(:min_history_days) => non_neg_integer(),
          optional(:cooldown_hours) => non_neg_integer(),
          optional(:min_severity) => String.t()
        }

  @doc "All rule kinds."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "Evaluates the rules of the tenant against open insights and creates notifications. Stub: `:ok`."
  @spec run_tenant(String.t()) :: :ok
  def run_tenant(_tenant_id), do: :ok

  @doc "Rules visible to the actor (defaults included). Stub: `[]`."
  @spec list_rules(Actor.t()) :: [rule()]
  def list_rules(_actor), do: []

  @doc "Creates or updates a rule (admin only, validated, audited)."
  @spec save_rule(Actor.t(), rule_attrs()) :: {:ok, rule()} | {:error, UserError.t()}
  def save_rule(_actor, _attrs), do: Stub.not_available()
end
