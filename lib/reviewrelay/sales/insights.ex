defmodule ReviewRelay.Sales.Insights do
  @moduledoc """
  Detection and management of sales insights (`SalesInsight`). **Owner: intelligence agent (3). Consumers: UI agent
  (`/sales/insights`), `Sales.Alerts` (reads open insights, never raw data), `Sales.Reports`, `Sales.AISummary`.**
  Not to be confused with the older `ReviewRelay.Insights` area; this module is `ReviewRelay.Sales.Insights`.
  Rules and thresholds: `ReviewRelay.Sales.InsightRules`; texts: `ReviewRelay.Sales.InsightText`.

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
  alias ReviewRelay.{Audit, Tenancy}

  alias ReviewRelay.Sales.{
    Filters,
    InsightRules,
    InsightText,
    Metrics,
    Query,
    ReleaseImpact,
    Rollup,
    SalesInsight,
    Stats,
    Stub
  }

  alias ReviewRelay.Insights.SQL

  require Ash.Query
  require Logger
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

  # ------------------------------------------------------------------------------------------------ texts

  @caveats %{
    "correlation" =>
      {"Zeitliche Übereinstimmung, kein Beleg für eine Ursache.", "A coincidence in time, not evidence of a cause."},
    "short_baseline" =>
      {"Die Vergleichsbasis ist kurz: Für das Vorher-Fenster liegen weniger Tage vor als für das Nachher-Fenster.",
       "The baseline is short: fewer days are available before than after."},
    "incomplete_days" =>
      {"Einzelne Tage der Vergleichszeiträume haben keine importierten Berichte.",
       "Some days of the compared periods have no imported reports."},
    "overlapping_release" =>
      {"Ein weiteres Release liegt in oder kurz vor dem Zeitraum; Effekte lassen sich nicht trennen.",
       "Another release falls in or directly before the period; effects cannot be separated."},
    "low_volume" =>
      {"Kleine Mengen: Einzelne Käufe oder Bewertungen verschieben die Prozentwerte stark.",
       "Small volumes: single purchases or reviews move the percentages strongly."},
    "no_analytics" =>
      {"Ohne Analytics-Berichte sind Impressionen und Seitenaufrufe unbekannt.",
       "Without Analytics reports, impressions and page views are unknown."},
    "window_not_complete" =>
      {"Der Nachher-Zeitraum ist noch nicht abgeschlossen.", "The period after the release is not over yet."},
    "rollout_unknown" =>
      {"Wann ein Release im Store bei Nutzern ankam (Rollout), ist unbekannt; der Veröffentlichungstag ist ausgenommen.",
       "When a release actually reached users in the store (rollout) is unknown; the release day is excluded."},
    "seasonality" =>
      {"Es werden ganze Wochen verglichen (gleiche Wochentage); Feiertage, Aktionen und Jahreszeiten sind nicht herausgerechnet.",
       "Whole weeks are compared (same weekdays); holidays, promotions and seasons are not adjusted."},
    "no_data" =>
      {"Für diesen Vergleich liegen keine Verkaufsdaten vor.", "There are no sales data for this comparison."},
    "analytics_counts" =>
      {"Analytics-Zählungen (nicht eindeutige Geräte); nicht identisch mit Apples Konversionsrate.",
       "Analytics counts (not unique devices); not identical to Apple's conversion rate."}
  }

  @doc """
  A caveat by its stable code (`%{code, de, en}`); unknown codes get a generic text.

      iex> ReviewRelay.Sales.Insights.caveat("overlapping_release").code
      "overlapping_release"
      iex> ReviewRelay.Sales.Insights.caveat("seasonality").en =~ "same weekdays"
      true
  """
  @spec caveat(String.t()) :: caveat()
  def caveat(code) do
    {de, en} = Map.get(@caveats, code, {"Hinweis: #{code}", "Note: #{code}"})
    %{code: code, de: de, en: en}
  end

  @doc "Text of an insight map in both languages: `text(insight, :title)` or `text(insight, :summary)` gives `%{de:, en:}`."
  @spec text(insight(), :title | :summary) :: InsightText.text()
  def text(insight, :title), do: InsightText.title(insight)
  def text(insight, :summary), do: InsightText.summary(insight)

  @doc ~S|Localised title (`locale` is "de", "en" or an atom).|
  @spec title(insight(), String.t() | atom()) :: String.t()
  def title(insight, locale), do: pick(InsightText.title(insight), locale)

  @doc ~S|Localised one-paragraph summary: figures, the honest reading ("coincides with"), no causal claim.|
  @spec summary(insight(), String.t() | atom()) :: String.t()
  def summary(insight, locale), do: pick(InsightText.summary(insight), locale)

  defp pick(%{de: de, en: en}, locale), do: if(to_string(locale) in ["en", "en-US", "en_US"], do: en, else: de)

  # ------------------------------------------------------------------------------------------------ detection

  @doc """
  Detects and upserts insights for all apps of the tenant (system actor, `Tenancy.system_opts/1`); resolves insights
  that no longer apply. Never raises; called by `Sales.Sync.run_tenant/2` after an import. `opts`: `today:` (a `Date`,
  the current Pacific day, for tests).

  Nothing is detected or resolved while a source is `backfilling`, when no source exists, or when the data ends more
  than two report days before yesterday (stale): old rows must not suddenly look like news.
  """
  @spec run_tenant(String.t(), keyword()) :: :ok
  def run_tenant(tenant_id, opts \\ []) do
    if Query.valid_tenant?(tenant_id) do
      try do
        do_run(tenant_id, opts)
      rescue
        error -> Logger.error("sales insights failed: #{Exception.message(error)}")
      end
    end

    :ok
  end

  defp do_run(tenant_id, opts) do
    today = Keyword.get_lazy(opts, :today, &Filters.pacific_today/0)
    latest = Filters.latest_report_day(today)
    actor = Query.system_actor(tenant_id)
    ctx = Query.ctx(actor, today: today)
    q = %{apps: nil, country: nil, platform: nil}
    sources = Query.run(ctx, fn -> Query.sources(ctx) end)

    if sources != [] and not Enum.any?(sources, &(&1.status == "backfilling")) do
      range = {Date.add(latest, -100), latest}
      data = Metrics.load(ctx, q, range, nil)
      synced = sources |> Enum.map(& &1.sales_synced_through) |> Enum.reject(&is_nil/1) |> Enum.max(Date, fn -> nil end)
      through = Rollup.max_date(synced, data.presence.sales_max_date)

      if through && Date.diff(latest, through) <= 2 do
        as_of = Rollup.min_date(through, latest)
        detect_and_store(ctx, actor, data, as_of, today)
      end
    end
  end

  defp detect_and_store(ctx, actor, data, as_of, today) do
    from = Date.add(as_of, -100)
    release_from = Date.add(as_of, -75)

    {apps, reviews, releases} =
      Query.run(ctx, fn ->
        {Query.apps(ctx, nil),
         Map.new(["app_store", "google_play"], &{&1, Query.review_rows(ctx, nil, from, as_of, &1)}),
         Query.releases(ctx, nil, release_from, as_of)}
      end)

    sales_by_app =
      data.sales_rows
      |> Enum.group_by(& &1.app_id)
      |> Map.new(fn {app_id, rows} ->
        {app_id, rows |> Enum.group_by(& &1.date) |> Map.new(fn {day, list} -> {day, Rollup.from_rows(list)} end)}
      end)

    eng_by_app = data.eng_rows |> Enum.group_by(& &1.app_id) |> Map.new(fn {id, rows} -> {id, eng_days(rows)} end)

    inputs = %{
      as_of: as_of,
      today: today,
      covered: data.covered,
      reviews: reviews,
      releases: Enum.group_by(releases, & &1.app_id),
      eng_by_app: eng_by_app
    }

    results =
      for app <- apps, accs = Map.get(sales_by_app, app.id), reduce: %{candidates: [], evaluated: []} do
        acc ->
          case app_candidates(actor, app, accs, inputs) do
            :skip -> acc
            list -> %{candidates: acc.candidates ++ list, evaluated: [app.id | acc.evaluated]}
          end
      end

    store(ctx, results.candidates, results.evaluated)
  end

  defp eng_days(rows) do
    Enum.reduce(rows, %{}, fn row, acc ->
      Map.update(acc, row.date, %{row.measure => row.count}, &Rollup.add_eng(&1, row.measure, row.count))
    end)
  end

  # Candidates of one app, or :skip when its observation window is incomplete or the history too short.
  defp app_candidates(actor, app, accs, inputs) do
    as_of = inputs.as_of
    obs = InsightRules.obs_dates(as_of)
    base = InsightRules.base_dates(as_of)
    covered = inputs.covered

    if Enum.all?(obs, &MapSet.member?(covered, &1)) and Enum.count(base, &MapSet.member?(covered, &1)) >= 21 do
      days = Rollup.days(Date.add(as_of, -34), as_of)

      values = fn fun ->
        for day <- days, MapSet.member?(covered, day), into: %{}, do: {day, fun.(Map.get(accs, day))}
      end

      releases = Map.get(inputs.releases, app.id, [])
      release = near_release(releases, as_of)
      ctx = %{app_id: app.id, as_of: as_of, release: release}

      downloads = values.(fn acc -> (acc && acc.first + acc.re) || 0 end)
      units = values.(fn acc -> (acc && acc.sold) || 0 end)
      currencies = accs |> Map.values() |> Rollup.merge_all() |> Rollup.currencies()

      proceeds =
        Map.new(currencies, fn cur ->
          {cur, values.(fn acc -> (acc && Stats.to_float(Map.get(acc.proceeds, cur))) || 0.0 end)}
        end)

      neg_daily = negative_days(inputs.reviews)
      totals = review_totals(inputs.reviews, Date.add(as_of, -34), as_of)

      specs =
        [
          %{
            metric: "downloads",
            values: downloads,
            min_baseline: 20,
            noise: :count,
            drop_kind: "downloads_drop",
            surge_kind: "downloads_surge",
            financial: false,
            currency: nil
          },
          %{
            metric: "units_sold",
            values: units,
            min_baseline: 5,
            noise: :count,
            drop_kind: "sales_drop",
            surge_kind: "sales_surge",
            financial: false,
            currency: nil
          }
        ] ++
          for {cur, vals} <- proceeds do
            %{
              metric: "proceeds",
              values: vals,
              min_baseline: 10,
              noise: :money,
              drop_kind: "sales_drop",
              surge_kind: "sales_surge",
              financial: true,
              currency: cur
            }
          end

      sales = Enum.flat_map(specs, &InsightRules.change_candidates(&1, ctx))

      downloads_change =
        case InsightRules.window_change(downloads, as_of) do
          {:ok, res} -> res.change
          _ -> nil
        end

      neg = InsightRules.negative_rise(Map.get(neg_daily, app.id, %{}), as_of, Map.get(totals, app.id, 0))

      combos = combo_candidates(neg, ctx, downloads, units, proceeds)

      conversion =
        InsightRules.conversion_candidates(Map.get(inputs.eng_by_app, app.id, %{}), as_of, app.id, downloads_change)

      ratings = rating_candidates(app.id, releases, inputs, as_of)
      effects = release_effects(actor, app.id, releases, as_of, inputs.today)

      Enum.map(sales ++ combos ++ conversion ++ ratings ++ effects, &Map.put(&1, :app_name, app.name))
    else
      :skip
    end
  end

  defp near_release(releases, as_of) do
    from = Date.add(as_of, -(InsightRules.obs_days() - 1) - 7)

    near =
      releases
      |> Enum.map(&Map.put(&1, :day, Filters.pacific_date(&1.released_at)))
      |> Enum.filter(&(Date.compare(&1.day, from) != :lt and Date.compare(&1.day, as_of) != :gt))

    case Enum.max_by(near, & &1.day, Date, fn -> nil end) do
      nil -> nil
      latest -> Map.put(latest, :count, near |> Enum.map(& &1.version) |> Enum.uniq() |> length())
    end
  end

  defp negative_days(reviews) do
    reviews
    |> Map.values()
    |> List.flatten()
    |> Enum.group_by(& &1.app_id)
    |> Map.new(fn {app_id, rows} ->
      {app_id, Enum.reduce(rows, %{}, fn row, acc -> Map.update(acc, row.day, row.negative, &(&1 + row.negative)) end)}
    end)
  end

  defp review_totals(reviews, from, to) do
    reviews
    |> Map.values()
    |> List.flatten()
    |> Enum.filter(&(Date.compare(&1.day, from) != :lt and Date.compare(&1.day, to) != :gt))
    |> Enum.group_by(& &1.app_id)
    |> Map.new(fn {app_id, rows} -> {app_id, rows |> Enum.map(& &1.n) |> Enum.sum()} end)
  end

  defp combo_candidates(:skip, _ctx, _downloads, _units, _proceeds), do: []

  defp combo_candidates({:ok, neg}, ctx, downloads, units, proceeds) do
    revenue =
      proceeds
      |> Enum.flat_map(fn {cur, vals} ->
        case InsightRules.window_change(vals, ctx.as_of, noise: :money) do
          {:ok, res} -> [{cur, res}]
          _ -> []
        end
      end)
      |> Enum.max_by(fn {_cur, res} -> res.level end, fn -> nil end)

    revenue_candidates =
      case revenue do
        {cur, res} -> InsightRules.revenue_review_candidates(res, cur, neg, ctx)
        nil -> []
      end

    sales_candidates =
      with {:ok, units_res} <- InsightRules.window_change(units, ctx.as_of),
           true <- units_res.level >= 5 do
        InsightRules.sales_down_review_candidates(units_res, "units_sold", 5, neg, ctx)
      else
        _ ->
          case InsightRules.window_change(downloads, ctx.as_of) do
            {:ok, res} -> InsightRules.sales_down_review_candidates(res, "downloads", 20, neg, ctx)
            _ -> []
          end
      end

    revenue_candidates ++ sales_candidates
  end

  defp rating_candidates(app_id, releases, inputs, as_of) do
    others = Enum.map(releases, &Map.put(&1, :day, Filters.pacific_date(&1.released_at)))

    for release <- others,
        Date.diff(as_of, release.day) >= 7 and Date.diff(as_of, release.day) <= 45,
        rows = Map.get(inputs.reviews, release.source, []) |> Enum.filter(&(&1.app_id == app_id)),
        candidate <-
          InsightRules.rating_candidates(
            release,
            rows,
            as_of,
            Enum.any?(others, &(&1.version != release.version and abs(Date.diff(&1.day, release.day)) <= 14)),
            app_id
          ),
        do: candidate
  end

  defp release_effects(actor, app_id, releases, as_of, today) do
    due? =
      Enum.any?(releases, fn r ->
        days = Date.diff(as_of, Filters.pacific_date(r.released_at))
        r.source == "app_store" and days >= 14 and days <= 60
      end)

    if due? do
      actor
      |> ReleaseImpact.compare(app_id, today: today, window_days: 14, limit: 10)
      |> Enum.filter(fn impact ->
        days = Date.diff(as_of, impact.release_day)
        days >= 14 and days <= 60
      end)
      |> Enum.flat_map(&InsightRules.release_candidates/1)
    else
      []
    end
  end

  # ------------------------------------------------------------------------------------------------ storing

  defp store(ctx, candidates, evaluated_apps) do
    sys = Tenancy.system_opts(ctx.tenant_id)
    now = DateTime.utc_now()
    keyed = Enum.map(candidates, &{key(&1), &1})
    keys = Enum.map(keyed, &elem(&1, 0))

    existing =
      case keys do
        [] -> %{}
        _ -> SalesInsight |> Ash.Query.filter(insight_key in ^keys) |> Ash.read!(sys) |> Map.new(&{&1.insight_key, &1})
      end

    for {key, candidate} <- keyed do
      record = SalesInsight |> Ash.Changeset.for_create(:upsert, attrs(key, candidate), sys) |> Ash.create!(sys)
      reopen_if_auto_resolved(record, Map.get(existing, key), sys)
    end

    resolve_stale(sys, MapSet.new(keys), evaluated_apps, now)
  end

  defp reopen_if_auto_resolved(record, %SalesInsight{state: "resolved"} = previous, sys) do
    if auto_resolved?(previous) do
      record
      |> Ash.Changeset.for_update(:set_state, %{state: "open"}, sys)
      |> Ash.update!(sys)
    end

    :ok
  end

  defp reopen_if_auto_resolved(_record, _previous, _sys), do: :ok

  defp auto_resolved?(%SalesInsight{evidence_json: json}), do: SQL.decode(json, %{})["auto_resolved"] == true

  # Open insights of evaluated apps that the current run did not detect again no longer hold.
  defp resolve_stale(sys, detected, evaluated_apps, now) do
    open =
      SalesInsight
      |> Ash.Query.filter(state in ["open", "acknowledged"] and kind != "sync_failure" and app_id in ^evaluated_apps)
      |> Ash.read!(sys)

    for insight <- open, not MapSet.member?(detected, insight.insight_key) do
      evidence = insight.evidence_json |> SQL.decode(%{}) |> Map.put("auto_resolved", true)

      insight
      |> Ash.Changeset.for_update(
        :update,
        %{state: "resolved", resolved_at: now, evidence_json: Jason.encode!(evidence)},
        sys
      )
      |> Ash.update!(sys)
    end

    :ok
  end

  @doc false
  # Deterministic key: kind, app, metric part and period bucket (the Monday of the week of the newest day for
  # rolling-window rules; release-based rules are keyed by version and store).
  def key(%{kind: kind} = c) when kind in ["rating_drop_after_release", "release_effect"],
    do: Enum.join([kind, c.app_id, c.key_part], "|")

  def key(c) do
    week = c.period_end |> Date.beginning_of_week() |> Date.to_iso8601()
    Enum.join([c.kind, c.app_id, c.metric, c.key_part, week], "|")
  end

  defp attrs(key, c) do
    %{
      insight_key: key,
      app_id: c.app_id,
      kind: c.kind,
      metric: c.metric,
      severity: c.severity,
      period_start: c.period_start,
      period_end: c.period_end,
      observed_value: decimal(c.observed),
      baseline_value: decimal(c.baseline),
      change_pct: decimal(c.change),
      currency: c.currency,
      sample_size: c.sample_size || 0,
      confidence: Atom.to_string(c.confidence),
      caveats_json: c.caveats |> Enum.map(&caveat/1) |> Jason.encode!(),
      evidence_json: c.evidence |> SQL.json_safe() |> Jason.encode!(),
      financial: c.financial,
      release_version: c.release_version
    }
  end

  defp decimal(nil), do: nil
  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_integer(value), do: Decimal.new(value)

  defp decimal(value) when is_float(value) do
    if abs(value) < 1.0e12, do: value |> Decimal.from_float() |> Decimal.round(4), else: nil
  end

  # ------------------------------------------------------------------------------------------------ sync failures

  @doc """
  Records (upserts, deterministic `insight_key` per source) a workspace-wide `sync_failure` insight for a source whose
  import keeps failing; called by `ReviewRelay.Sales.Sync` (apple agent 2) for persistent errors only (permission lost,
  malformed reports, repeated failures), never for "report not yet published". `message` is already sanitised (no
  secrets). Owner: intelligence agent (3). A resolved insight of the same source is reopened.
  """
  @spec report_sync_failure(String.t(), String.t(), String.t()) :: :ok
  def report_sync_failure(tenant_id, source_id, message) do
    if Query.valid_tenant?(tenant_id) do
      sys = Tenancy.system_opts(tenant_id)
      today = Filters.pacific_today()
      key = "sync_failure|#{source_id}"

      evidence = %{"params" => %{"message" => message |> to_string() |> String.slice(0, 300), "source_id" => source_id}}

      attrs = %{
        insight_key: key,
        app_id: nil,
        kind: "sync_failure",
        metric: nil,
        severity: "warning",
        period_start: today,
        period_end: today,
        sample_size: 0,
        confidence: "high",
        caveats_json: "[]",
        evidence_json: Jason.encode!(evidence),
        financial: false
      }

      record = SalesInsight |> Ash.Changeset.for_create(:upsert, attrs, sys) |> Ash.create!(sys)

      if record.state == "resolved",
        do: record |> Ash.Changeset.for_update(:set_state, %{state: "open"}, sys) |> Ash.update!(sys)
    end

    :ok
  rescue
    error ->
      Logger.error("sales sync failure insight failed: #{Exception.message(error)}")
      :ok
  end

  @doc "Resolves the open `sync_failure` insight of the source (called after a successful sync pass)."
  @spec clear_sync_failure(String.t(), String.t()) :: :ok
  def clear_sync_failure(tenant_id, source_id) do
    if Query.valid_tenant?(tenant_id) do
      sys = Tenancy.system_opts(tenant_id)
      key = "sync_failure|#{source_id}"

      SalesInsight
      |> Ash.Query.filter(insight_key == ^key and state in ["open", "acknowledged"])
      |> Ash.read!(sys)
      |> Enum.each(&(&1 |> Ash.Changeset.for_update(:set_state, %{state: "resolved"}, sys) |> Ash.update!(sys)))
    end

    :ok
  rescue
    error ->
      Logger.error("sales sync failure clear failed: #{Exception.message(error)}")
      :ok
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc "Insights visible to the actor, newest `period_end` first (then severity)."
  @spec list(Actor.t(), opts()) :: [insight()]
  def list(actor, opts \\ []) do
    case read(actor, opts) do
      {:ok, records} ->
        limit = opts |> Keyword.get(:limit, 50) |> max(1) |> min(200)
        offset = Keyword.get(opts, :offset, 0)

        records
        |> Enum.sort_by(&{Date.to_gregorian_days(&1.period_end) * -1, -severity_rank(&1.severity), &1.id})
        |> Enum.drop(offset)
        |> Enum.take(limit)
        |> to_maps(actor)

      _ ->
        []
    end
  end

  @doc "Number of insights matching `opts` (ignores `limit`/`offset`), for badges."
  @spec count(Actor.t(), opts()) :: non_neg_integer()
  def count(actor, opts \\ []) do
    case read(actor, opts) do
      {:ok, records} -> length(records)
      _ -> 0
    end
  end

  defp read(%Actor{tenant_id: tenant_id} = actor, opts) do
    if Query.valid_tenant?(tenant_id) do
      states = opts |> Keyword.get(:state, ["open", "acknowledged"]) |> List.wrap()
      severities = severities_from(Keyword.get(opts, :severity))
      confidences = confidences_from(Keyword.get(opts, :min_confidence))

      query =
        SalesInsight
        |> Ash.Query.filter(state in ^states and severity in ^severities and confidence in ^confidences)
        |> filter_opt(:app_id, opts[:app_id])
        |> filter_opt(:kind, opts[:kind])
        |> filter_since(opts[:since])
        |> Ash.Query.limit(1000)

      Ash.read(query, Tenancy.opts(actor))
    else
      {:ok, []}
    end
  end

  defp read(_actor, _opts), do: {:ok, []}

  defp filter_opt(query, _field, nil), do: query
  defp filter_opt(query, :app_id, value), do: Ash.Query.filter(query, app_id == ^value)
  defp filter_opt(query, :kind, value), do: Ash.Query.filter(query, kind == ^value)

  defp filter_since(query, nil), do: query
  defp filter_since(query, %Date{} = since), do: Ash.Query.filter(query, period_end >= ^since)

  defp severities_from(nil), do: @severities
  defp severities_from(min), do: Enum.drop_while(@severities, &(&1 != to_string(min)))

  defp confidences_from(nil), do: ["low", "medium", "high"]
  defp confidences_from(min), do: Enum.drop_while(["low", "medium", "high"], &(&1 != to_string(min)))

  defp severity_rank(severity), do: Enum.find_index(@severities, &(&1 == severity)) || 0

  @doc "One insight. `{:error, UserError}` when unknown, inaccessible or financial for a non-financial actor."
  @spec get(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def get(%Actor{tenant_id: tenant_id} = actor, id) when is_binary(id) do
    with true <- Query.valid_tenant?(tenant_id),
         {:ok, %SalesInsight{} = record} <-
           Ash.get(SalesInsight, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, record |> List.wrap() |> to_maps(actor) |> List.first()}
    else
      _ -> Stub.not_found()
    end
  end

  def get(_actor, _id), do: Stub.not_found()

  @doc "Marks an insight as acknowledged (seen). Audited."
  @spec acknowledge(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def acknowledge(actor, id), do: set_state(actor, id, "acknowledged", "sales.insight_acknowledged")

  @doc "Marks an insight as resolved manually. Audited."
  @spec resolve(Actor.t(), String.t()) :: {:ok, insight()} | {:error, UserError.t()}
  def resolve(actor, id), do: set_state(actor, id, "resolved", "sales.insight_resolved")

  defp set_state(%Actor{tenant_id: tenant_id} = actor, id, state, event) when is_binary(id) do
    with true <- Query.valid_tenant?(tenant_id),
         opts = Tenancy.opts(actor),
         {:ok, %SalesInsight{} = record} <- Ash.get(SalesInsight, id, Keyword.put(opts, :not_found_error?, false)),
         {:ok, updated} <- record |> Ash.Changeset.for_update(:set_state, %{state: state}, opts) |> Ash.update(opts) do
      Audit.log(tenant_id, event,
        entity_type: "sales_insight",
        entity_id: updated.id,
        detail: %{kind: updated.kind, app_id: updated.app_id, insight_key: updated.insight_key},
        actor: actor
      )

      {:ok, updated |> List.wrap() |> to_maps(actor) |> List.first()}
    else
      {:error, %Ash.Error.Forbidden{}} ->
        {:error, UserError.new("Dafür fehlt die Berechtigung.", "You do not have permission for this.")}

      _ ->
        Stub.not_found()
    end
  end

  defp set_state(_actor, _id, _state, _event), do: Stub.not_found()

  # ------------------------------------------------------------------------------------------------ mapping

  defp to_maps([], _actor), do: []

  defp to_maps(records, actor) do
    ids = records |> Enum.map(& &1.app_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    names = app_names(actor, ids)
    Enum.map(records, &to_map(&1, names))
  end

  defp app_names(_actor, []), do: %{}

  defp app_names(%Actor{tenant_id: tenant_id}, ids) do
    ReviewRelay.Reviews.App
    |> Ash.Query.filter(id in ^ids)
    |> Ash.Query.select([:id, :name])
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.id, &1.name})
  end

  @doc false
  def to_map(%SalesInsight{} = r, names) do
    %{
      id: r.id,
      insight_key: r.insight_key,
      app_id: r.app_id,
      app_name: Map.get(names, r.app_id),
      kind: r.kind,
      metric: r.metric,
      severity: r.severity,
      state: r.state,
      period_start: r.period_start,
      period_end: r.period_end,
      observed_value: value(r.observed_value, r.financial),
      baseline_value: value(r.baseline_value, r.financial),
      change_pct: r.change_pct && Decimal.to_float(r.change_pct),
      currency: r.currency,
      sample_size: r.sample_size,
      confidence: r.confidence,
      caveats: r.caveats_json |> SQL.decode([]) |> Enum.map(&atomize_caveat/1),
      evidence: SQL.decode(r.evidence_json, %{}),
      financial: r.financial,
      release_version: r.release_version,
      ai_summary: r.ai_summary,
      ai_model: r.ai_model,
      detected_at: r.detected_at,
      notified_at: r.notified_at,
      resolved_at: r.resolved_at
    }
  end

  defp atomize_caveat(%{"code" => code} = map), do: %{code: code, de: map["de"] || "", en: map["en"] || ""}
  defp atomize_caveat(_), do: %{code: "unknown", de: "", en: ""}

  # Money stays a Decimal; counts become integers when whole, ratings and rates floats.
  defp value(nil, _financial), do: nil
  defp value(%Decimal{} = d, true), do: d
  defp value(%Decimal{} = d, false), do: if(Decimal.integer?(d), do: Decimal.to_integer(d), else: Decimal.to_float(d))
end
