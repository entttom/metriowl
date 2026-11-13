defmodule ReviewRelay.Sales.Alerts do
  @moduledoc """
  Alert rules and notification production for sales insights. **Owner: notifications agent (6).** Consumers: UI agent
  (`/settings/sales/alerts`), `Sales.Sync` (calls `run_tenant/1` after every pass).

  ## Rules (`t:rule/0`, resource `SalesAlertRule`)

  `kind` is `"revenue_drop"`, `"download_change"`, `"conversion_change"`, `"post_release"`, `"review_revenue_combo"` or
  `"sync_failure"`; `app_id` `nil` = all apps (unique per `[kind, app_id]`); a rule for one app overrides the
  all-apps rule for that app (also to switch it off). `threshold_pct` is a percent number (`20` = 20 %),
  `min_sample`/`min_history_days` guard against small samples and short histories, `cooldown_hours` dedupes,
  `min_severity` is `"info" | "warning" | "critical"`.

  **Defaults are virtual**: `list_rules/1` returns one all-apps rule per kind and fills it from `defaults/1` when no
  row exists (`id: nil`); nothing is written until an admin saves a rule (so reading never writes, and changed
  defaults reach everyone who did not customise). A stored row with empty (`nil`) numbers falls back to the default.

  | kind | threshold | min sample | min history | cooldown | min severity |
  |---|---|---|---|---|---|
  | `revenue_drop` | 20 % | 10 | 14 days | 48 h | warning |
  | `download_change` | 30 % | 50 | 14 days | 48 h | warning |
  | `conversion_change` | 15 % | 100 | 14 days | 72 h | warning |
  | `post_release` | 10 % | 20 | 14 days | 72 h | warning |
  | `review_revenue_combo` | 15 % | 20 | 14 days | 72 h | warning |
  | `sync_failure` | – | – | – | 24 h | warning |

  ## Production (`run_tenant/1`)

  Evaluates enabled rules against **open `SalesInsight`s only** (never against raw data) and, for `sync_failure`,
  against sources in status `error`/`attention` that have a `last_error`. Insight kind → rule kind: `sales_drop` →
  `revenue_drop`; `downloads_drop`/`downloads_surge` → `download_change`; `conversion_decline` →
  `conversion_change`; `release_effect`/`rating_drop_after_release` → `post_release`;
  `revenue_up_negative_reviews_up`/`negative_reviews_sales_down` → `review_revenue_combo`; `sync_failure` →
  `sync_failure`. `sales_surge` has no rule (a revenue increase is no alarm).

  Hard rules, in the order they are applied:

  1. **No false alarms from history.** Insights whose `period_end` is older than `max_age_days` (3) are skipped, and
     so are insights of apps whose involved source (the sources that have products of the app, else all sources) is
     `new`/`backfilling` or delivered its first report less than `warmup_hours` (48) ago, or has less than
     `min_history_days` of imported days before the insight's period. Demo sources are exempt. `sync_failure` is
     operational and exempt.
  2. **Rule thresholds.** `min_severity`, confidence at least `medium` (config `min_confidence`), `min_sample`
     (`sample_size`), and the change in percent (computed from observed/baseline, else the stored `change_pct` as a
     ratio): drop kinds need a decrease of at least `threshold_pct`, surge/effect kinds a change of that size in
     either direction; a metric insight without a computable change never alerts.
  3. **Dedupe.** One notification per insight until it resolves; `notified_at` marks it. Re-notified only on a
     **severity escalation** (the last notified severity is kept in the audit log, `sales.alert_notified`) or after the
     insight was resolved and the `cooldown_hours` passed (resolved insights are re-armed by clearing `notified_at`).
     Source failures: once per failure episode (until a later `last_success_at`), then after the cooldown.
  4. **Flood control.** At most `flood_cap` (5) alerts per tenant per rolling hour; the rest (most severe first
     is kept) is marked as notified and collapsed into **one summary notification per recipient** (counts only).
  5. **Recipients.** Enabled users with access to the app (all apps for workspace-wide insights). `sync_failure`
     goes to administrators only. **Financial insights (`financial: true`) go only to financial recipients
     (`Actor.financial?/1`: admins and users with a grant); everyone else gets nothing for them** (the insight is
     invisible to them in the UI as well). Non-financial insights contain counts and percentages only, never money.
  6. **Channels.** `Notifications.Core.create/4` applies the per-user toggles and the event x channel matrix; quiet
     hours hold e-mail back in the delivery pass. Type `sales_alert`; failing imports (`sync_failure`) are
     `source_error` (class "action", see `Notifications.Preferences`).

  The notification text is rendered per recipient in their language (`Notifications.UserLocale`: the last UI language
  the user signed in with; German when unknown). Every notification
  ends with an in-app path line (`Notifications.SalesLink`). Each notified insight also emits the webhook event
  `sales.insight.created` (ids, kind, severity, confidence, dates and the `financial` flag; **no figures**).

  `list_rules/1` is readable by members, `save_rule/2` is admin-only and audited (`sales.alert_rule_saved`).
  Never raises: failures are isolated per insight and logged without payload.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  require Logger

  alias ReviewRelay.Accounts.{AuditLog, User}
  alias ReviewRelay.{Actor, Audit, Repo, Tenancy, UserError}
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Notifications.{Core, Data, SalesLink, UserLocale, Webhooks}
  alias ReviewRelay.Reviews.App
  alias ReviewRelay.Sales.{AlertText, SalesAlertRule, SalesInsight, SalesProduct, SalesSource}

  @kinds ~w(revenue_drop download_change conversion_change post_release review_revenue_combo sync_failure)
  @severities ~w(info warning critical)
  @rank %{"info" => 0, "warning" => 1, "critical" => 2}
  @confidence_rank %{"low" => 0, "medium" => 1, "high" => 2}

  @insight_rules %{
    "sales_drop" => "revenue_drop",
    "downloads_drop" => "download_change",
    "downloads_surge" => "download_change",
    "conversion_decline" => "conversion_change",
    "release_effect" => "post_release",
    "rating_drop_after_release" => "post_release",
    "revenue_up_negative_reviews_up" => "review_revenue_combo",
    "negative_reviews_sales_down" => "review_revenue_combo",
    "sync_failure" => "sync_failure"
  }

  # Insight kinds that are a percentage change of a metric (they need a computable change) and the ones that only
  # count when the metric went down.
  @quantified ~w(sales_drop downloads_drop downloads_surge conversion_decline release_effect)
  @drops ~w(sales_drop downloads_drop conversion_decline)

  @defaults %{
    "revenue_drop" => %{threshold_pct: 20, min_sample: 10, min_history_days: 14, cooldown_hours: 48},
    "download_change" => %{threshold_pct: 30, min_sample: 50, min_history_days: 14, cooldown_hours: 48},
    "conversion_change" => %{threshold_pct: 15, min_sample: 100, min_history_days: 14, cooldown_hours: 72},
    "post_release" => %{threshold_pct: 10, min_sample: 20, min_history_days: 14, cooldown_hours: 72},
    "review_revenue_combo" => %{threshold_pct: 15, min_sample: 20, min_history_days: 14, cooldown_hours: 72},
    "sync_failure" => %{threshold_pct: nil, min_sample: nil, min_history_days: nil, cooldown_hours: 24}
  }

  @config [
    max_age_days: 3,
    warmup_hours: 48,
    flood_cap: 5,
    flood_window_minutes: 60,
    min_confidence: "medium",
    # nil: each recipient gets their own language (`Notifications.UserLocale`); "de"/"en" forces one language
    locale: nil
  ]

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

  @doc "Severities, lowest first."
  @spec severities() :: [String.t()]
  def severities, do: @severities

  @doc "The default (virtual) all-apps rule of a kind."
  @spec defaults(String.t()) :: rule() | nil
  def defaults(kind) when kind in @kinds do
    values = Map.fetch!(@defaults, kind)

    %{
      id: nil,
      kind: kind,
      app_id: nil,
      enabled: true,
      threshold_pct: values.threshold_pct && Decimal.new(values.threshold_pct),
      min_sample: values.min_sample,
      min_history_days: values.min_history_days,
      cooldown_hours: values.cooldown_hours,
      min_severity: "warning"
    }
  end

  def defaults(_kind), do: nil

  # ------------------------------------------------------------------------------------------------ rules

  @doc """
  Rules visible to the actor: for every kind the all-apps rule (stored or default) followed by the stored rules of
  single apps the actor can access. Members only; `[]` for everybody else (and on infrastructure errors).
  """
  @spec list_rules(Actor.t()) :: [rule()]
  def list_rules(%Actor{} = actor) do
    if Actor.tenant_member?(actor) do
      rows = SalesAlertRule |> Ash.Query.sort(app_id: :asc) |> Ash.read!(Tenancy.opts(actor))
      Enum.flat_map(@kinds, &rules_of_kind(&1, rows))
    else
      []
    end
  rescue
    error ->
      Logger.warning("[sales:alerts] listing rules failed: #{inspect(error.__struct__)}")
      []
  end

  def list_rules(_actor), do: []

  defp rules_of_kind(kind, rows) do
    {global, scoped} = rows |> Enum.filter(&(&1.kind == kind)) |> Enum.split_with(&is_nil(&1.app_id))

    case global do
      [row | _] -> [to_rule(row)]
      [] -> [defaults(kind)]
    end ++ Enum.map(scoped, &to_rule/1)
  end

  defp to_rule(%SalesAlertRule{} = row) do
    %{
      id: row.id,
      kind: row.kind,
      app_id: row.app_id,
      enabled: row.enabled,
      threshold_pct: row.threshold_pct,
      min_sample: row.min_sample,
      min_history_days: row.min_history_days,
      cooldown_hours: row.cooldown_hours,
      min_severity: row.min_severity
    }
  end

  @doc """
  Creates or updates the rule `[kind, app_id]` (admin only, validated, audited as `sales.alert_rule_saved`). Omitted
  values keep the stored (or default) ones. Keys may be atoms or strings (form params).
  """
  @spec save_rule(Actor.t(), rule_attrs() | map()) :: {:ok, rule()} | {:error, UserError.t()}
  def save_rule(%Actor{} = actor, attrs) when is_map(attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    with :ok <- require_admin(actor),
         {:ok, kind} <- validate_kind(attrs["kind"]),
         {:ok, app_id} <- validate_app(actor, kind, attrs["app_id"]),
         base = base_rule(actor, kind, app_id),
         {:ok, values} <- validate_values(kind, attrs, base),
         {:ok, row} <- persist(actor, kind, app_id, values) do
      audit_saved(actor, row, base)
      {:ok, to_rule(row)}
    end
  end

  def save_rule(_actor, _attrs), do: {:error, forbidden()}

  defp require_admin(%Actor{} = actor) do
    if Actor.admin?(actor), do: :ok, else: {:error, forbidden()}
  end

  defp forbidden do
    UserError.new("Nur Administratoren dürfen Alarmregeln ändern.", "Only administrators can change alert rules.")
  end

  defp validate_kind(kind) when kind in @kinds, do: {:ok, kind}
  defp validate_kind(_kind), do: {:error, UserError.new("Unbekannte Regelart.", "Unknown rule type.")}

  defp validate_app(_actor, _kind, app_id) when app_id in [nil, ""], do: {:ok, nil}

  defp validate_app(_actor, "sync_failure", _app_id) do
    {:error,
     UserError.new(
       "Die Regel für Abruffehler gilt für alle Apps.",
       "The rule for import failures applies to all apps."
     )}
  end

  defp validate_app(actor, _kind, app_id) when is_binary(app_id) do
    opts = Keyword.put(Tenancy.opts(actor), :not_found_error?, false)

    case Ash.get(App, app_id, opts) do
      {:ok, %App{id: id}} -> {:ok, id}
      _ -> {:error, UserError.new("App nicht gefunden.", "App not found.")}
    end
  end

  defp validate_app(_actor, _kind, _app_id), do: {:error, UserError.new("App nicht gefunden.", "App not found.")}

  # The rule the new values are merged into: the stored row, else the default.
  defp base_rule(actor, kind, app_id) do
    case existing_row(actor, kind, app_id) do
      %SalesAlertRule{} = row -> with_defaults(to_rule(row))
      nil -> defaults(kind)
    end
  end

  defp existing_row(actor, kind, app_id) do
    query = Ash.Query.filter(SalesAlertRule, kind == ^kind)
    query = if app_id, do: Ash.Query.filter(query, app_id == ^app_id), else: Ash.Query.filter(query, is_nil(app_id))
    Ash.read_one!(query, Tenancy.opts(actor))
  end

  defp validate_values(kind, attrs, base) do
    with {:ok, enabled} <- parse_bool(attrs, "enabled", base.enabled),
         {:ok, threshold} <- parse_threshold(kind, attrs, base),
         {:ok, min_sample} <- parse_int(attrs, "min_sample", base.min_sample, 0..1_000_000, sample_error()),
         {:ok, history} <- parse_int(attrs, "min_history_days", base.min_history_days, 0..730, history_error()),
         {:ok, cooldown} <- parse_int(attrs, "cooldown_hours", base.cooldown_hours, 0..2160, cooldown_error()),
         {:ok, severity} <- parse_severity(attrs, base.min_severity) do
      {:ok,
       %{
         enabled: enabled,
         threshold_pct: threshold,
         min_sample: min_sample,
         min_history_days: history,
         cooldown_hours: cooldown,
         min_severity: severity
       }}
    end
  end

  defp parse_bool(attrs, key, default) do
    case Map.fetch(attrs, key) do
      :error -> {:ok, default}
      {:ok, value} when value in [true, "true", "1", "on", 1] -> {:ok, true}
      {:ok, value} when value in [false, "false", "0", "off", 0, nil, ""] -> {:ok, false}
      {:ok, _} -> {:error, UserError.new("Ungültiger Wert für „aktiv“.", "Invalid value for “enabled”.")}
    end
  end

  # Percent number: "20", "12,5", 20, 12.5. Drop kinds cannot exceed 100 %.
  defp parse_threshold("sync_failure", _attrs, _base), do: {:ok, nil}

  defp parse_threshold(kind, attrs, base) do
    max = if kind in ["revenue_drop", "conversion_change"], do: 100, else: 1000

    case Map.fetch(attrs, "threshold_pct") do
      :error ->
        {:ok, base.threshold_pct}

      {:ok, value} ->
        case to_decimal(value) do
          %Decimal{} = pct ->
            if Decimal.compare(pct, 0) == :gt and Decimal.compare(pct, max) != :gt,
              do: {:ok, Decimal.round(pct, 2)},
              else: {:error, threshold_error(max)}

          nil ->
            {:error, threshold_error(max)}
        end
    end
  end

  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp to_decimal(value) when is_binary(value) do
    case value |> String.trim() |> String.replace(",", ".") |> Decimal.parse() do
      {%Decimal{} = decimal, ""} -> if Decimal.nan?(decimal) or Decimal.inf?(decimal), do: nil, else: decimal
      _ -> nil
    end
  end

  defp to_decimal(_value), do: nil

  defp parse_int(attrs, key, default, range, error) do
    case Map.fetch(attrs, key) do
      :error ->
        {:ok, default}

      {:ok, value} ->
        case to_int(value) do
          int when is_integer(int) -> if int in range, do: {:ok, int}, else: {:error, error}
          nil -> {:error, error}
        end
    end
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp to_int(_value), do: nil

  defp parse_severity(attrs, default) do
    case Map.fetch(attrs, "min_severity") do
      :error -> {:ok, default}
      {:ok, value} when value in @severities -> {:ok, value}
      {:ok, _} -> {:error, UserError.new("Ungültige Mindest-Schwere.", "Invalid minimum severity.")}
    end
  end

  defp threshold_error(max) do
    UserError.new(
      "Der Schwellenwert muss größer als 0 und höchstens #{max} Prozent sein.",
      "The threshold must be greater than 0 and at most #{max} percent."
    )
  end

  defp sample_error,
    do:
      UserError.new(
        "Die Mindestmenge muss eine ganze Zahl von 0 bis 1.000.000 sein.",
        "The minimum sample must be a whole number from 0 to 1,000,000."
      )

  defp history_error,
    do:
      UserError.new(
        "Die Mindest-Historie muss zwischen 0 und 730 Tagen liegen.",
        "The minimum history must be between 0 and 730 days."
      )

  defp cooldown_error,
    do:
      UserError.new(
        "Die Wartezeit muss zwischen 0 und 2160 Stunden liegen.",
        "The cooldown must be between 0 and 2160 hours."
      )

  defp persist(actor, kind, app_id, values) do
    opts = Tenancy.opts(actor)
    params = Map.merge(values, %{kind: kind, app_id: app_id})

    SalesAlertRule
    |> Ash.Changeset.for_create(:upsert, params, opts)
    |> Ash.create(opts)
    |> case do
      {:ok, row} ->
        {:ok, row}

      {:error, error} ->
        Logger.warning("[sales:alerts] rule not saved: #{inspect(error.__struct__)}")
        {:error, UserError.new("Die Regel konnte nicht gespeichert werden.", "The rule could not be saved.")}
    end
  end

  defp audit_saved(actor, row, base) do
    Audit.log(actor.tenant_id, "sales.alert_rule_saved",
      entity_type: "sales_alert_rule",
      entity_id: row.id,
      actor: actor,
      detail: %{
        kind: row.kind,
        app_id: row.app_id,
        enabled: row.enabled,
        threshold_pct: row.threshold_pct && Decimal.to_string(row.threshold_pct, :normal),
        min_sample: row.min_sample,
        min_history_days: row.min_history_days,
        cooldown_hours: row.cooldown_hours,
        min_severity: row.min_severity,
        was_default: is_nil(base.id)
      }
    )
  end

  # ------------------------------------------------------------------------------------------------ production

  @doc """
  Evaluates the rules of the tenant against open insights and creates `sales_alert` notifications (see the module
  doc). Options (tests): `:now`, and the keys of the `config` (`max_age_days`, `warmup_hours`, `flood_cap`,
  `flood_window_minutes`, `min_confidence`, `locale`), which can also be set in
  `config :reviewrelay, ReviewRelay.Sales.Alerts`. Always `:ok`.
  """
  @spec run_tenant(String.t(), keyword()) :: :ok
  def run_tenant(tenant_id, opts \\ []) when is_binary(tenant_id) do
    if ReviewRelay.Tenants.enabled(tenant_id), do: run(tenant_id, config(opts))
    :ok
  rescue
    error ->
      Logger.warning("[sales:alerts:#{tenant_id}] run failed: #{inspect(error.__struct__)}")
      :ok
  end

  defp config(opts) do
    @config
    |> Keyword.merge(Application.get_env(:reviewrelay, __MODULE__, []))
    |> Keyword.merge(opts)
    |> Keyword.put_new_lazy(:now, &DateTime.utc_now/0)
  end

  defp run(tenant_id, cfg) do
    ctx = %{tenant_id: tenant_id, cfg: cfg, now: cfg[:now], rules: load_rules(tenant_id)}
    rearm_resolved(ctx)

    case insight_candidates(ctx) ++ source_candidates(ctx) do
      [] -> :ok
      candidates -> deliver_all(ctx, candidates)
    end
  end

  # ---- rules in effect

  # %{{kind, app_id} => rule}, only stored rows (effective values are merged in `rule_for/3`).
  defp load_rules(tenant_id) do
    SalesAlertRule
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{{&1.kind, &1.app_id}, to_rule(&1)})
  end

  defp rule_for(rules, kind, app_id) do
    rule = Map.get(rules, {kind, app_id}) || Map.get(rules, {kind, nil}) || defaults(kind)
    with_defaults(rule)
  end

  defp with_defaults(rule) do
    default = defaults(rule.kind)

    Map.merge(rule, %{
      threshold_pct: rule.threshold_pct || default.threshold_pct,
      min_sample: rule.min_sample || default.min_sample,
      min_history_days: rule.min_history_days || default.min_history_days,
      cooldown_hours: rule.cooldown_hours || default.cooldown_hours
    })
  end

  # Resolved insights whose cooldown has passed can alert again if they ever open anew.
  defp rearm_resolved(ctx) do
    SalesInsight
    |> Ash.Query.filter(state == "resolved" and not is_nil(notified_at))
    |> Ash.Query.limit(200)
    |> Ash.read!(Tenancy.system_opts(ctx.tenant_id))
    |> Enum.each(fn insight ->
      rule = rule_for(ctx.rules, Map.get(@insight_rules, insight.kind, "sync_failure"), insight.app_id)

      if cooldown_elapsed?(insight.notified_at, rule.cooldown_hours, ctx.now),
        do: Data.update!(ctx.tenant_id, insight, %{notified_at: nil})
    end)
  rescue
    error -> Logger.warning("[sales:alerts:#{ctx.tenant_id}] re-arming failed: #{inspect(error.__struct__)}")
  end

  # ---- candidates from insights

  defp insight_candidates(ctx) do
    cutoff = Date.add(DateTime.to_date(ctx.now), -ctx.cfg[:max_age_days])

    insights =
      SalesInsight
      |> Ash.Query.filter(state == "open" and (period_end >= ^cutoff or kind == "sync_failure"))
      |> Ash.read!(Tenancy.system_opts(ctx.tenant_id))
      |> Enum.filter(&Map.has_key?(@insight_rules, &1.kind))

    if insights == [] do
      []
    else
      info = data_info(ctx.tenant_id)

      insights
      |> Enum.filter(&eligible?(&1, ctx, info))
      |> then(&due(ctx, "sales_insight", &1))
      |> Enum.map(&insight_candidate(&1, ctx))
    end
  rescue
    error ->
      Logger.warning("[sales:alerts:#{ctx.tenant_id}] insight scan failed: #{inspect(error.__struct__)}")
      []
  end

  defp eligible?(insight, ctx, info) do
    rule = rule_for(ctx.rules, Map.fetch!(@insight_rules, insight.kind), insight.app_id)

    rule.enabled and severity_ok?(insight.severity, rule.min_severity) and confidence_ok?(insight, ctx) and
      sample_ok?(insight, rule) and threshold_ok?(insight, rule) and data_ready?(insight, rule, info, ctx)
  end

  defp severity_ok?(severity, minimum), do: rank(severity) >= rank(minimum)
  defp rank(severity), do: Map.get(@rank, severity, 0)

  defp confidence_ok?(%{kind: "sync_failure"}, _ctx), do: true

  defp confidence_ok?(insight, ctx),
    do: Map.get(@confidence_rank, insight.confidence, 0) >= Map.get(@confidence_rank, ctx.cfg[:min_confidence], 1)

  defp sample_ok?(%{kind: "sync_failure"}, _rule), do: true
  defp sample_ok?(_insight, %{min_sample: nil}), do: true
  defp sample_ok?(insight, rule), do: (insight.sample_size || 0) >= rule.min_sample

  defp threshold_ok?(%{kind: kind} = insight, rule) when kind in @quantified do
    case {AlertText.change_percent(insight), rule.threshold_pct} do
      {nil, _} -> false
      {_change, nil} -> true
      {change, threshold} -> change_reaches?(kind, change, threshold)
    end
  end

  defp threshold_ok?(_insight, _rule), do: true

  defp change_reaches?(kind, change, threshold) when kind in @drops,
    do: Decimal.compare(change, Decimal.negate(threshold)) != :gt

  defp change_reaches?(_kind, change, threshold), do: Decimal.compare(Decimal.abs(change), threshold) != :lt

  # ---- history / warm-up

  # Sources, their first report (fetch time and day) and the sources behind each app, loaded once per run.
  defp data_info(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)
    sources = Ash.read!(SalesSource, opts)

    products =
      SalesProduct |> Ash.Query.filter(not is_nil(app_id)) |> Ash.Query.select([:app_id, :source_id]) |> Ash.read!(opts)

    first = first_reports(tenant_id)

    sources = Map.new(sources, &{&1.id, Map.merge(%{source: &1}, Map.get(first, &1.id, %{}))})

    by_app =
      products
      |> Enum.group_by(& &1.app_id, & &1.source_id)
      |> Map.new(fn {app_id, ids} -> {app_id, Enum.uniq(ids)} end)

    %{sources: sources, by_app: by_app}
  end

  defp first_reports(tenant_id) do
    query =
      from(i in "sales_imports",
        where: i.status in ["complete", "partial"],
        group_by: i.source_id,
        select: {i.source_id, min(i.fetched_at), min(i.period_start)}
      )

    query
    |> Repo.all(prefix: Tenancy.prefix(tenant_id))
    |> Map.new(fn {source_id, fetched_at, day} -> {source_id, %{first_fetched: to_utc(fetched_at), first_day: day}} end)
  end

  defp to_utc(%NaiveDateTime{} = naive), do: DateTime.from_naive!(naive, "Etc/UTC")
  defp to_utc(other), do: other

  # The sources behind an insight: those with products of the app (all sources for workspace-wide insights), limited
  # to the insight's store ("apple", "google_play"; a combination "all" needs every store) - a Google source that is
  # still backfilling must not hold back an App Store insight.
  defp involved_sources(%{app_id: app_id} = insight, info) do
    ids = (app_id && Map.get(info.by_app, app_id)) || Map.keys(info.sources)
    store = insight_store(insight)

    ids
    |> Enum.map(&Map.get(info.sources, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(&(store in [nil, "all"] or &1.source.store == store))
  end

  defp insight_store(%{kind: "sync_failure"}), do: nil

  defp insight_store(insight) do
    case decode(Map.get(insight, :evidence_json)) do
      %{"params" => %{"store" => store}} when is_binary(store) -> store
      _ -> "apple"
    end
  end

  defp data_ready?(%{kind: "sync_failure"}, _rule, _info, _ctx), do: true

  defp data_ready?(insight, rule, info, ctx) do
    sources = insight |> involved_sources(info) |> Enum.reject(& &1.source.demo)

    cond do
      sources == [] -> true
      Enum.any?(sources, &warming_up?(&1, ctx)) -> false
      true -> history_days(insight, sources) >= (rule.min_history_days || 0)
    end
  end

  defp warming_up?(%{source: source} = entry, ctx) do
    started = Map.get(entry, :first_fetched) || source.created_at
    cutoff = DateTime.add(ctx.now, -ctx.cfg[:warmup_hours] * 3600, :second)
    source.status in ["new", "backfilling"] or DateTime.compare(started, cutoff) == :gt
  end

  defp history_days(insight, sources) do
    case sources |> Enum.map(&Map.get(&1, :first_day)) |> Enum.reject(&is_nil/1) do
      [] -> 0
      days -> Date.diff(insight.period_start, Enum.min(days, Date))
    end
  end

  # ---- dedupe

  # Keeps what is due: never notified, escalated since the last notification, or resolved and past the cooldown.
  defp due(_ctx, _entity_type, []), do: []

  defp due(ctx, entity_type, insights) do
    last = last_notified(ctx.tenant_id, entity_type, Enum.map(insights, & &1.id))

    Enum.filter(insights, fn insight ->
      rule = rule_for(ctx.rules, Map.fetch!(@insight_rules, insight.kind), insight.app_id)
      insight_due?(insight, rule, Map.get(last, insight.id), ctx.now)
    end)
  end

  defp insight_due?(%{notified_at: nil}, _rule, _last, _now), do: true

  defp insight_due?(insight, rule, last, now) do
    escalated?(insight.severity, last) or
      (reopened?(insight) and cooldown_elapsed?(insight.notified_at, rule.cooldown_hours, now))
  end

  defp escalated?(_severity, nil), do: false
  defp escalated?(severity, last), do: rank(severity) > rank(last)

  defp reopened?(%{resolved_at: %DateTime{} = resolved_at, notified_at: notified_at}),
    do: DateTime.compare(resolved_at, notified_at) == :gt

  defp reopened?(_insight), do: false

  defp cooldown_elapsed?(%DateTime{} = at, hours, now), do: DateTime.diff(now, at, :second) >= (hours || 0) * 3600
  defp cooldown_elapsed?(_at, _hours, _now), do: true

  # %{entity_id => severity} of the latest alert (or summarized alert) per entity, from the audit log.
  defp last_notified(tenant_id, entity_type, ids) do
    AuditLog
    |> Ash.Query.filter(
      event in ["sales.alert_notified", "sales.alert_summarized", "sales.alert_unaddressed"] and
        entity_type == ^entity_type and entity_id in ^ids
    )
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(fn row -> {row.entity_id, decode(row.detail)["severity"]} end)
  end

  defp last_notified_at(tenant_id, entity_type, ids) do
    AuditLog
    |> Ash.Query.filter(event == "sales.alert_notified" and entity_type == ^entity_type and entity_id in ^ids)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.entity_id, &1.created_at})
  end

  defp decode(json) do
    case Jason.decode(to_string(json)) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp insight_candidate(insight, ctx) do
    rule_kind = Map.fetch!(@insight_rules, insight.kind)

    %{
      ref: {:insight, insight},
      entity_type: "sales_insight",
      entity_id: insight.id,
      kind: insight.kind,
      rule_kind: rule_kind,
      app_id: insight.app_id,
      severity: insight.severity,
      financial: insight.financial == true,
      audience: if(insight.kind == "sync_failure", do: :admins, else: :members),
      link: if(insight.kind == "sync_failure", do: "/stores", else: "/sales/insights"),
      weight: weight(insight, ctx)
    }
  end

  defp weight(insight, _ctx) do
    change = AlertText.change_percent(insight)
    magnitude = if change, do: change |> Decimal.abs() |> Decimal.to_float(), else: 0.0
    {-rank(insight.severity), if(insight.kind == "sync_failure", do: 0, else: 1), -magnitude}
  end

  # ---- candidates from sources (failures without an insight)

  defp source_candidates(ctx) do
    rule = rule_for(ctx.rules, "sync_failure", nil)

    if rule.enabled do
      sources =
        SalesSource
        |> Ash.Query.filter(
          status in ["error", "attention"] and enabled == true and demo == false and not is_nil(last_error)
        )
        |> Ash.read!(Tenancy.system_opts(ctx.tenant_id))
        |> Enum.reject(&covered_by_insight?(&1, ctx))
        |> Enum.filter(&severity_ok?(source_severity(&1), rule.min_severity))

      sources |> due_sources(rule, ctx) |> Enum.map(&source_candidate/1)
    else
      []
    end
  rescue
    error ->
      Logger.warning("[sales:alerts:#{ctx.tenant_id}] source scan failed: #{inspect(error.__struct__)}")
      []
  end

  defp source_severity(%{status: "error"}), do: "critical"
  defp source_severity(_source), do: "warning"

  # A `sync_failure` insight of the source (its key or evidence names the source id) alerts on its own.
  defp covered_by_insight?(source, ctx) do
    SalesInsight
    |> Ash.Query.filter(kind == "sync_failure" and state == "open")
    |> Ash.read!(Tenancy.system_opts(ctx.tenant_id))
    |> Enum.any?(&(String.contains?(&1.insight_key, source.id) or String.contains?(&1.evidence_json || "", source.id)))
  end

  defp due_sources([], _rule, _ctx), do: []

  defp due_sources(sources, rule, ctx) do
    last = last_notified_at(ctx.tenant_id, "sales_source", Enum.map(sources, & &1.id))

    Enum.filter(sources, fn source ->
      case Map.get(last, source.id) do
        nil -> true
        at -> recovered_since?(source, at) and cooldown_elapsed?(at, rule.cooldown_hours, ctx.now)
      end
    end)
  end

  defp recovered_since?(%{last_success_at: %DateTime{} = success}, notified_at),
    do: DateTime.compare(success, notified_at) == :gt

  defp recovered_since?(_source, _notified_at), do: false

  defp source_candidate(source) do
    %{
      ref: {:source, source},
      entity_type: "sales_source",
      entity_id: source.id,
      kind: "sync_failure",
      rule_kind: "sync_failure",
      app_id: nil,
      severity: source_severity(source),
      financial: false,
      audience: :admins,
      link: "/stores",
      weight: {-rank(source_severity(source)), 0, 0.0}
    }
  end

  # ---- delivery

  defp deliver_all(ctx, candidates) do
    recipients = recipients(ctx.tenant_id)
    candidates = Enum.map(candidates, &Map.put(&1, :audience_users, audience(&1, recipients)))
    {with_audience, orphans} = Enum.split_with(candidates, &(&1.audience_users != []))
    {selected, overflow} = with_audience |> Enum.sort_by(& &1.weight) |> Enum.split(budget(ctx))

    apps = app_names(ctx.tenant_id)
    Enum.each(selected, &safely(ctx, fn -> notify(&1, ctx, apps) end))
    Enum.each(orphans, &safely(ctx, fn -> mark(&1, ctx, "sales.alert_unaddressed", 0) end))
    summarize(overflow, recipients, ctx)
    :ok
  end

  defp safely(ctx, fun) do
    fun.()
  rescue
    error -> Logger.warning("[sales:alerts:#{ctx.tenant_id}] alert failed: #{inspect(error.__struct__)}")
  end

  defp budget(ctx) do
    since = DateTime.add(ctx.now, -ctx.cfg[:flood_window_minutes] * 60, :second)

    sent =
      AuditLog
      |> Ash.Query.filter(event == "sales.alert_notified" and created_at >= ^since)
      |> Ash.count!(Tenancy.system_opts(ctx.tenant_id))

    max(ctx.cfg[:flood_cap] - sent, 0)
  end

  defp recipients(tenant_id) do
    tenant = %{id: tenant_id, slug: ""}

    User
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.map(&%{user: &1, actor: Access.actor_for_user(tenant, &1)})
  end

  # Who may receive a candidate: access to the app, financial insights only for financial actors, failures for admins.
  defp audience(candidate, recipients), do: Enum.filter(recipients, &allowed?(candidate, &1.actor))

  defp allowed?(%{audience: :admins}, actor), do: Actor.admin?(actor)

  defp allowed?(%{financial: true} = candidate, actor),
    do: Actor.financial?(actor) and app_access?(candidate.app_id, actor)

  defp allowed?(candidate, actor), do: app_access?(candidate.app_id, actor)

  defp app_access?(nil, actor), do: actor.app_ids == :all
  defp app_access?(app_id, actor), do: Actor.can_access_app?(actor, app_id)

  defp app_names(tenant_id) do
    App |> Ash.Query.select([:id, :name]) |> Ash.read!(Tenancy.system_opts(tenant_id)) |> Map.new(&{&1.id, &1.name})
  end

  defp notify(candidate, ctx, apps) do
    english = UserLocale.english_users(ctx.tenant_id)

    sent =
      Enum.count(candidate.audience_users, fn %{user: user} ->
        {title, body} = text(candidate, locale_for(ctx, english, user), apps)
        body = SalesLink.append(body, candidate.link)

        match?(
          {:ok, _},
          Core.create(ctx.tenant_id, user.id, notification_type(candidate),
            title: title,
            body: body,
            app_id: candidate.app_id
          )
        )
      end)

    mark(candidate, ctx, "sales.alert_notified", sent)
    emit_webhook(candidate, ctx)
  end

  # A failing data source needs an admin to act (`source_error`); everything else is a hint (`sales_alert`).
  defp notification_type(%{kind: "sync_failure"}), do: "source_error"
  defp notification_type(_candidate), do: "sales_alert"

  defp locale_for(ctx, english, user), do: ctx.cfg[:locale] || UserLocale.for_user(english, user.id)

  defp text(%{ref: {:insight, insight}}, locale, apps), do: AlertText.insight(insight, apps[insight.app_id], locale)
  defp text(%{ref: {:source, source}}, locale, _apps), do: AlertText.source_failure(source, locale)

  # Remembers the notification: `notified_at` on insights and an audit entry (severity for escalation, time for
  # sources and the hourly budget). Details contain no figures.
  defp mark(candidate, ctx, event, recipients) do
    with {:insight, insight} <- candidate.ref do
      Data.update!(ctx.tenant_id, insight, %{notified_at: ctx.now})
    end

    Audit.log(ctx.tenant_id, event,
      entity_type: candidate.entity_type,
      entity_id: candidate.entity_id,
      actor: "system",
      detail: %{
        kind: candidate.kind,
        rule: candidate.rule_kind,
        severity: candidate.severity,
        app_id: candidate.app_id,
        financial: candidate.financial,
        recipients: recipients
      }
    )
  end

  defp emit_webhook(%{ref: {:insight, insight}}, ctx) do
    payload = %{
      insightId: insight.id,
      kind: insight.kind,
      severity: insight.severity,
      confidence: insight.confidence,
      appId: insight.app_id,
      periodStart: Date.to_iso8601(insight.period_start),
      periodEnd: Date.to_iso8601(insight.period_end),
      financial: insight.financial == true
    }

    Webhooks.emit(ctx.tenant_id, "sales.insight.created", payload,
      app_id: insight.app_id,
      entity_type: "sales_insight",
      entity_id: insight.id
    )
  end

  defp emit_webhook(_candidate, _ctx), do: :ok

  # Alerts beyond the cap: marked as notified and replaced by one count-only notification per recipient.
  defp summarize([], _recipients, _ctx), do: :ok

  defp summarize(overflow, recipients, ctx) do
    Enum.each(overflow, &safely(ctx, fn -> mark(&1, ctx, "sales.alert_summarized", 0) end))

    english = UserLocale.english_users(ctx.tenant_id)

    for %{user: user} = recipient <- recipients,
        count = Enum.count(overflow, &allowed?(&1, recipient.actor)),
        count > 0 do
      {title, body} = AlertText.flood_summary(count, locale_for(ctx, english, user))
      Core.create(ctx.tenant_id, user.id, "sales_alert", title: title, body: SalesLink.append(body, "/sales/insights"))
    end

    :ok
  rescue
    error -> Logger.warning("[sales:alerts:#{ctx.tenant_id}] summary failed: #{inspect(error.__struct__)}")
  end
end
