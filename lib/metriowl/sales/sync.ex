defmodule MetriOwl.Sales.Sync do
  @moduledoc """
  One import pass for a tenant: sales/subscription/finance/analytics reports of all enabled sources, then
  `Sales.Insights.run_tenant/1`, `Sales.Reports.generate_due/2`, `Sales.Alerts.run_tenant/1` and
  `Sales.ReportDelivery.deliver_due/1`. **Owner: Apple agent (2).** Called by `MetriOwl.Workers.SalesSync`
  (queue `sales`).

  ## Guarantees

  * Runs as the system actor with `Tenancy.system_opts/1`; every source and every follow-up step is isolated with
    `Workers.TenantJob.step/3`, so one failing source/step never stops the rest.
  * Every report is an idempotent unit (unique `SalesImport`, see `Sales.Importer`). Per-pass **time budget** (4
    minutes) and **request budget** (400); the pass is **resumable**: whatever is left is picked up by the next pass.
  * `rate_limited_until` and `Retry-After` are respected (a 429, or `user-hour-rem` below the safety margin, stops the
    source for this pass and sets `rate_limited_until`); a node-global lock per source prevents concurrent passes.
  * Demo mode (`DemoMode.enabled?/0`, source `demo: true`) and `DemoMode.outbound_allowed?() == false`: no request.
  * Errors never escape as exceptions or raw upstream text; they land (sanitised, `"code: text"`) in
    `SalesSource.last_error`. Always returns `:ok`; the outcome is visible through `Sales.Sources.status/1`.

  ## Google Play sources

  Sources with `store: "google_play"` are handed to `Sales.Google.Sync` (monthly report files from the Play Console
  bucket, change detection by MD5 from the object listing, see its moduledoc); the request budget, locking, snoozing and
  the follow-up steps below are shared: insights, reports, alerts and report delivery run **once per tenant pass** after
  all sources of both stores.

  ## Phases per Apple source

  1. **Sales** (`SALES`/`SUMMARY`/`DAILY`, version `1_0`): the days `history_from..yesterday (PT)`, **newest first**.
     Missing days and failed/pending days whose retry time arrived are due; the last 7 days are re-fetched every 6
     hours to catch Apple's corrections (changed checksum: the day is replaced, `revision` bumped). Apple publishes a
     day's report the next morning ("generally by 8 a.m. PT"): it is first requested at 5 a.m. PT of the following day
     (`force` asks at once). A `404` means "no sales or not published yet": for yesterday the import stays `pending` and
     is retried on the next pass (every 30 minutes), for the day before after 2 hours, for older days it becomes
     `not_available` (final, retried only by a resync). A 404 is never an error and never a zero. The same applies to
     the daily subscription reports.
  2. **Subscriptions** (`SUBSCRIPTION_EVENT` and `SUBSCRIPTION`, version `1_3`, daily), only when the sales reports
     showed a subscription product and the key may read them.
  3. **Finance** (`FINANCIAL`, Apple fiscal months, regions from `config :metriowl, :sales_finance_regions`, default
     `["ZZ"]`) when `finance_enabled` and the permission probe did not say `forbidden`.
  4. **Analytics** when `analytics_enabled`: apps of the source's connection that have no request yet are taken on
     automatically (an existing live `ONGOING` request is adopted, otherwise one is created, which needs the Admin
     role; without it the app is marked `needs_admin` and checked again after a day, the settings offer a one-off
     admin key). Requests that Apple stopped are only reported. New instances are downloaded, MD5-verified and
     imported; a newer `processingDate` replaces older data for the same days.

  Then `sales_synced_through` advances over the **contiguous** run of `complete` / final `not_available` days that
  starts at the first day of the history window (so it stays behind while an older day is still missing), the source
  `status` becomes `"backfilling"`, `"ok"`, `"attention"` (permission or format problem, needs a person) or `"error"`
  (transient), and `last_success_at` / `last_error` are updated. Persistent failures call
  `Sales.Insights.report_sync_failure/3`, a healthy pass `clear_sync_failure/2`, but only once no report of the source
  is failing any more (`Importer.failing?/2`).

  ## Options

  * `force: true` – also re-fetch the last 7 days and failed days whose back-off has not elapsed (resync, "sync now")
  * `source_id: id` – only this source
  * `skip_analysis: true` – import only, do not run insights/reports/alerts afterwards
  * `today: Date` – the current Pacific day (tests)
  * `now: DateTime` – the current time (tests)
  * `time_budget_ms`, `request_budget`, `rate_margin` – budgets (tests)
  """

  require Ash.Query

  alias MetriOwl.{DemoMode, Tenancy, Tenants}
  alias MetriOwl.Reviews.AppStoreConnection

  alias MetriOwl.Sales.{
    Alerts,
    Filters,
    Importer,
    Insights,
    ReportDelivery,
    Reports,
    SalesProduct,
    SalesSource,
    SyncRequest
  }

  alias MetriOwl.Sales.Apple.{AnalyticsReports, Client, Errors}
  alias MetriOwl.Sales.Google
  alias MetriOwl.Workers.TenantJob

  @type opts :: [
          force: boolean(),
          source_id: String.t(),
          skip_analysis: boolean(),
          today: Date.t(),
          now: DateTime.t(),
          time_budget_ms: pos_integer(),
          request_budget: pos_integer(),
          rate_margin: non_neg_integer()
        ]

  @time_budget_ms 240_000
  @request_budget 400
  @rate_margin 25
  @recheck_days 7
  @recheck_after_seconds 6 * 3600
  @max_instances 100
  @upstream_stop 3
  @invalid_stop 3
  # Pacific hour of the following day from which a daily report is requested; a little before Apple's "by 8 a.m.".
  @report_ready_hour 5
  # Below the 30 minutes between two passes, so the next pass asks again.
  @yesterday_retry_seconds 25 * 60
  # An admin asked for a sync while the pass was running: once more, right away.
  @requested_again_seconds 1
  @analytics_recheck_seconds 24 * 3600
  @reports_recheck_seconds 6 * 3600

  @doc "Runs one import pass for the tenant (see the module doc). Always `:ok`."
  @spec run_tenant(String.t(), opts()) :: :ok
  def run_tenant(tenant_id, opts \\ []) do
    _summary = pass(tenant_id, opts)
    :ok
  end

  @doc """
  Like `run_tenant/2`, but returns what the worker needs to schedule itself: `%{snooze: seconds | nil, sources:
  [summary]}`. `snooze` is set while a source is rate limited (until `rate_limited_until`, 1 minute at least), while
  a backfill made progress but is not finished (2 minutes) or when an admin requested a sync during the pass (1
  second, once per request, see `Sales.SyncRequest`); never a tight loop.
  """
  @spec pass(String.t(), opts()) :: %{snooze: pos_integer() | nil, sources: [map()]}
  def pass(tenant_id, opts \\ []) do
    with true <- valid_tenant_id?(tenant_id),
         false <- DemoMode.enabled?() or not DemoMode.outbound_allowed?(),
         %{} = tenant <- Tenants.enabled(tenant_id) do
      run_pass(tenant, opts)
    else
      _ -> %{snooze: nil, sources: []}
    end
  end

  defp valid_tenant_id?(tenant_id) when is_binary(tenant_id) do
    Tenancy.prefix(tenant_id)
    true
  rescue
    ArgumentError -> false
  end

  defp valid_tenant_id?(_), do: false

  defp run_pass(tenant, opts) do
    sources = load_sources(tenant.id, opts)

    summaries =
      Enum.flat_map(sources, fn source ->
        case TenantJob.step(tenant, "sales sync #{source.id}", fn -> lock_and_sync(tenant.id, source, opts) end) do
          %{} = summary -> [summary]
          _ -> []
        end
      end)

    unless opts[:skip_analysis] || sources == [], do: analysis(tenant, opts)
    signal(tenant.id, summaries)

    %{snooze: snooze(summaries), sources: summaries}
  end

  # One refresh signal (`sales`) for the MetriOwl apps after a pass that stored new or corrected reports; a pass
  # without changes signals nothing. The receiving module is configurable (`config :metriowl, :signals_module`).
  defp signal(tenant_id, summaries) do
    changed =
      Enum.any?(summaries, fn summary ->
        stats = Map.get(summary, :stats) || %{}
        Map.get(stats, :imported, 0) + Map.get(stats, :corrected, 0) > 0
      end)

    if changed,
      do: Application.get_env(:metriowl, :signals_module, MetriOwl.Notifications.Signals).touch(tenant_id, "sales", [])

    :ok
  end

  defp load_sources(tenant_id, opts) do
    query =
      SalesSource
      |> Ash.Query.filter(enabled == true and demo == false and store in ["apple", "google_play"])
      |> Ash.Query.sort(created_at: :asc)

    query =
      case opts[:source_id] do
        nil -> query
        id -> Ash.Query.filter(query, id == ^id)
      end

    Ash.read!(query, Tenancy.system_opts(tenant_id))
  end

  defp analysis(tenant, _opts) do
    TenantJob.step(tenant, "sales insights", fn -> Insights.run_tenant(tenant.id) end)
    TenantJob.step(tenant, "sales reports", fn -> Reports.generate_due(tenant.id, DateTime.utc_now()) end)
    TenantJob.step(tenant, "sales alerts", fn -> Alerts.run_tenant(tenant.id) end)
    TenantJob.step(tenant, "sales report delivery", fn -> ReportDelivery.deliver_due(tenant.id) end)
    :ok
  end

  defp snooze(summaries) do
    now = DateTime.utc_now()

    limited =
      summaries
      |> Enum.flat_map(fn
        %{rate_limited_until: %DateTime{} = until} -> [DateTime.diff(until, now, :second)]
        _ -> []
      end)
      |> Enum.filter(&(&1 > 0))

    requested_again? = Enum.any?(summaries, &(Map.get(&1, :requested_again?, false) and is_nil(&1.rate_limited_until)))

    cond do
      requested_again? -> @requested_again_seconds
      limited != [] -> limited |> Enum.min() |> max(60) |> min(3600)
      Enum.any?(summaries, &(&1.more_work? and &1.fetched > 0 and &1.status in ["backfilling", "ok"])) -> 120
      true -> nil
    end
  end

  defp lock_and_sync(tenant_id, source, opts) do
    case :global.trans(
           {"sales-sync:" <> source.id, self()},
           fn -> sync_source(tenant_id, source, opts) end,
           [node()],
           0
         ) do
      :aborted -> nil
      summary -> summary
    end
  end

  # ------------------------------------------------------------------------------------------------ one source

  # Google Play sources have their own pass (monthly bucket files instead of daily API reports).
  defp sync_source(tenant_id, %{store: "google_play"} = source, opts),
    do: Google.Sync.sync_source(tenant_id, source, opts)

  defp sync_source(tenant_id, source, opts) do
    now = DateTime.utc_now()

    case usable_connection(tenant_id, source, now) do
      {:ok, connection} ->
        Client.reset_rate()
        {source, requested?} = SyncRequest.start(tenant_id, source, now)
        opts = if requested?, do: Keyword.put(opts, :force, true), else: opts
        pass = new_pass(tenant_id, source, connection, now, opts)

        TenantJob.step(%{slug: tenant_id}, "sales relink", fn -> Importer.relink(tenant_id, source) end)

        pass
        |> daily_phase(sales_cfg(pass))
        |> subscription_phases()
        |> finance_phase()
        |> analytics_phase()
        |> finish()

      {:skip, status, reason} ->
        skip(tenant_id, source, status, reason)
    end
  end

  defp usable_connection(tenant_id, source, now) do
    connection = source.connection_id && get_connection(tenant_id, source.connection_id)

    cond do
      is_nil(source.vendor_number) ->
        {:skip, "attention", :bad_request}

      is_nil(connection) ->
        {:skip, "disconnected", :no_connection}

      connection.enabled == false ->
        {:skip, "paused", :connection_disabled}

      rate_limited?(source, now) ->
        {:skip, source.status, :rate_limited}

      true ->
        {:ok, connection}
    end
  end

  defp rate_limited?(%{rate_limited_until: %DateTime{} = until}, now), do: DateTime.compare(until, now) == :gt
  defp rate_limited?(_, _), do: false

  defp get_connection(tenant_id, id) do
    Ash.get!(AppStoreConnection, id, Tenancy.system_opts(tenant_id, not_found_error?: false))
  rescue
    _ -> nil
  end

  defp skip(tenant_id, source, status, reason) do
    if reason in [:no_connection, :connection_disabled] and source.status != status do
      update_source(tenant_id, source, %{status: status})
    end

    %{
      source_id: source.id,
      status: status,
      skipped: reason,
      fetched: 0,
      more_work?: false,
      rate_limited_until: if(reason == :rate_limited, do: source.rate_limited_until)
    }
  end

  defp new_pass(tenant_id, source, connection, now, opts) do
    now = opts[:now] || now
    today = opts[:today] || Filters.pacific_date(now)

    %{
      tenant_id: tenant_id,
      source: source,
      ctx: Client.ctx(tenant_id, connection),
      now: now,
      today: today,
      force?: opts[:force] == true,
      deadline: System.monotonic_time(:millisecond) + (opts[:time_budget_ms] || @time_budget_ms),
      requests_left: opts[:request_budget] || @request_budget,
      phase_left: 0,
      rate_margin: opts[:rate_margin] || @rate_margin,
      halted: nil,
      problems: [],
      disabled: MapSet.new(),
      caps: decode_map(source.capabilities_json),
      analytics: decode_map(source.analytics_json),
      analytics_created: 0,
      versions: %{},
      upstream_errors: 0,
      invalid: %{},
      stats: %{fetched: 0, imported: 0, corrected: 0, unchanged: 0, not_available: 0, failed: 0},
      more_work: false,
      finance_through: source.finance_synced_through
    }
  end

  # ------------------------------------------------------------------------------------------------ budgets

  defp can_continue?(pass) do
    pass.halted == nil and pass.requests_left > 0 and pass.phase_left > 0 and
      System.monotonic_time(:millisecond) < pass.deadline
  end

  defp halted?(pass), do: pass.halted != nil

  defp start_phase(pass, share), do: %{pass | phase_left: ceil(pass.requests_left * share)}

  defp spend(pass), do: %{pass | requests_left: pass.requests_left - 1, phase_left: pass.phase_left - 1}

  defp request(pass, fun) do
    pass = spend(pass)
    result = fun.()
    {absorb_rate(pass), result}
  end

  defp absorb_rate(pass) do
    case Client.last_rate() do
      %{remaining: remaining} when is_integer(remaining) and remaining < pass.rate_margin ->
        halt(pass, {:rate_limited, DateTime.add(DateTime.utc_now(), 900, :second)})

      _ ->
        pass
    end
  end

  defp halt(%{halted: nil} = pass, reason), do: %{pass | halted: reason}
  defp halt(pass, _reason), do: pass

  defp bump(pass, key), do: update_in(pass.stats[key], &(&1 + 1))

  defp problem(pass, reason) do
    code = Errors.classify(reason)

    if Enum.any?(pass.problems, &(Errors.classify(&1) == code)),
      do: pass,
      else: %{pass | problems: pass.problems ++ [reason]}
  end

  # ------------------------------------------------------------------------------------------------ daily reports

  # The sales phase keeps 40 % of the budget for the phases after it, but only when there is something to run there.
  defp sales_cfg(pass) do
    source = pass.source
    later? = subscription_phase?(pass) or source.finance_enabled or source.analytics_enabled

    %{
      kind: "sales",
      report_type: "SALES",
      cap: "sales",
      enabled?: source.sales_enabled,
      share: if(later?, do: 0.6, else: 1.0),
      import: &Importer.import_sales/4
    }
  end

  defp subscription_phase?(pass), do: pass.source.subscriptions_enabled and subscription_product?(pass)

  defp subscription_phases(pass) do
    if not halted?(pass) and subscription_phase?(pass) do
      pass
      |> daily_phase(%{
        kind: "subscription_event",
        report_type: "SUBSCRIPTION_EVENT",
        cap: "subscriptions",
        enabled?: true,
        share: 0.5,
        import: &Importer.import_subscription_events/4
      })
      |> daily_phase(%{
        kind: "subscription_state",
        report_type: "SUBSCRIPTION",
        cap: "subscriptions",
        enabled?: true,
        share: 0.5,
        import: &Importer.import_subscription_states/4
      })
    else
      pass
    end
  end

  defp subscription_product?(pass) do
    SalesProduct
    |> Ash.Query.filter(source_id == ^pass.source.id and kind == "subscription")
    |> Ash.exists?(Tenancy.system_opts(pass.tenant_id))
  end

  defp daily_phase(pass, cfg) do
    cond do
      halted?(pass) -> pass
      not cfg.enabled? -> pass
      cfg.cap in pass.disabled -> pass
      Map.get(pass.caps, cfg.cap) == "forbidden" and cfg.kind != "sales" -> problem(pass, :forbidden)
      true -> run_daily(pass, cfg)
    end
  end

  defp run_daily(pass, cfg) do
    imports =
      pass.tenant_id
      |> Importer.list_imports(pass.source.id, [cfg.kind], window_from(pass))
      |> Map.new(&{&1.period_start, &1})

    days = due_days(pass, imports)
    {pass, rest} = pass |> start_phase(cfg.share) |> process_days(cfg, days)

    if Enum.any?(rest, fn {_day, reason} -> reason == :backlog end), do: %{pass | more_work: true}, else: pass
  end

  defp window_from(pass) do
    oldest = Date.add(pass.today, -364)
    from = pass.source.history_from || oldest
    if Date.compare(from, oldest) == :lt, do: oldest, else: from
  end

  defp due_days(pass, imports) do
    latest = Date.add(pass.today, -1)
    from = window_from(pass)

    if Date.compare(from, latest) == :gt do
      []
    else
      latest
      |> Date.range(from, -1)
      |> Enum.flat_map(fn day -> due(pass, day, Map.get(imports, day)) end)
    end
  end

  defp due(pass, day, nil), do: if(requestable?(pass, day), do: [{day, :backlog}], else: [])

  defp due(pass, day, %{status: status} = imp) when status in ["pending", "error", "partial"] do
    if pass.force? or (requestable?(pass, day) and retry_due?(imp, pass.now)), do: [{day, :backlog}], else: []
  end

  defp due(pass, day, %{status: "complete"} = imp) do
    if recheck?(pass, day, imp), do: [{day, :recheck}], else: []
  end

  defp due(_pass, _day, _imp), do: []

  # Asking before Apple can have published the report only yields a 404 and postpones the next try.
  defp requestable?(pass, day) do
    pass.force? or
      Date.compare(day, Filters.pacific_date(DateTime.add(pass.now, -@report_ready_hour * 3600, :second))) == :lt
  end

  defp retry_due?(%{next_attempt_at: nil}, _now), do: true
  defp retry_due?(%{next_attempt_at: at}, now), do: DateTime.compare(at, now) != :gt

  defp recheck?(pass, day, imp) do
    Date.diff(pass.today, day) <= @recheck_days and
      (pass.force? or is_nil(imp.fetched_at) or
         DateTime.diff(pass.now, imp.fetched_at, :second) >= @recheck_after_seconds)
  end

  defp process_days(pass, _cfg, []), do: {pass, []}

  defp process_days(pass, cfg, [{day, _reason} | tail] = days) do
    cond do
      cfg.cap in pass.disabled -> {pass, []}
      not can_continue?(pass) -> {pass, days}
      true -> pass |> process_day(cfg, day) |> process_days(cfg, tail)
    end
  end

  defp process_day(pass, cfg, day) do
    {pass, result} = fetch_day(pass, cfg, day, true)
    apply_result(pass, cfg, day, result)
  end

  defp fetch_day(pass, cfg, day, retry?) do
    version = Map.get(pass.versions, cfg.kind, Client.default_version(cfg.report_type))

    params = [
      vendor_number: pass.source.vendor_number,
      report_type: cfg.report_type,
      report_date: day,
      version: version
    ]

    {pass, result} = request(pass, fn -> Client.sales_report(pass.ctx, params) end)

    with {:error, {:bad_request, detail}} <- result,
         true <- retry? and can_continue?(pass),
         new when is_binary(new) <- latest_version(detail, version) do
      fetch_day(%{pass | versions: Map.put(pass.versions, cfg.kind, new)}, cfg, day, false)
    else
      _ -> {pass, result}
    end
  end

  # Apple answers an unsupported version with a message naming the latest one ("... latest version is 1_1").
  defp latest_version(detail, used) do
    ~r/\b\d+_\d+\b/
    |> Regex.scan(detail || "")
    |> List.flatten()
    |> Enum.reject(&(&1 == used))
    |> List.last()
  end

  defp apply_result(pass, cfg, day, {:ok, %{body: body}}) do
    pass = bump(pass, :fetched)

    case cfg.import.(pass.tenant_id, pass.source, day, body) do
      {:ok, %{outcome: outcome}} ->
        %{pass | upstream_errors: 0, invalid: Map.delete(pass.invalid, cfg.kind)}
        |> bump(outcome)

      {:error, reason} ->
        invalid(pass, cfg, reason)
    end
  end

  defp apply_result(pass, cfg, day, {:error, :not_found}) do
    spec = Importer.daily_spec(cfg.kind, day)
    retry = if Date.diff(pass.today, day) == 1, do: [retry_in: @yesterday_retry_seconds], else: []
    Importer.mark_not_available(pass.tenant_id, pass.source, spec, [final: final_day?(pass, day)] ++ retry)
    %{pass | upstream_errors: 0} |> bump(:not_available)
  end

  defp apply_result(pass, _cfg, _day, {:error, {:rate_limited, _until} = reason}), do: halt(pass, reason)
  defp apply_result(pass, _cfg, _day, {:error, :unauthorized}), do: halt(pass, {:fatal, :unauthorized})
  defp apply_result(pass, _cfg, _day, {:error, :bad_credentials}), do: halt(pass, {:fatal, :bad_credentials})

  defp apply_result(pass, %{kind: "sales"}, _day, {:error, :forbidden}), do: halt(pass, {:fatal, :forbidden})

  defp apply_result(pass, cfg, _day, {:error, :forbidden}) do
    pass |> forbid(cfg.cap) |> problem(:forbidden)
  end

  defp apply_result(pass, cfg, day, {:error, {:upstream, _} = reason}) do
    Importer.mark_failed(pass.tenant_id, pass.source, Importer.daily_spec(cfg.kind, day), reason, retry_in: 900)
    transient(pass, reason)
  end

  defp apply_result(pass, cfg, day, {:error, reason}) do
    Importer.mark_failed(pass.tenant_id, pass.source, Importer.daily_spec(cfg.kind, day), reason)
    invalid(pass, cfg, reason)
  end

  defp forbid(pass, capability) do
    %{pass | disabled: MapSet.put(pass.disabled, capability), caps: Map.put(pass.caps, capability, "forbidden")}
  end

  defp transient(pass, reason) do
    pass = bump(%{pass | upstream_errors: pass.upstream_errors + 1}, :failed)
    if pass.upstream_errors >= @upstream_stop, do: halt(pass, {:upstream, reason}), else: pass
  end

  defp invalid(pass, cfg, reason) do
    count = Map.get(pass.invalid, cfg.kind, 0) + 1
    pass = bump(%{pass | invalid: Map.put(pass.invalid, cfg.kind, count)}, :failed)
    pass = problem(pass, reason)
    if count >= @invalid_stop, do: halt(pass, {:fatal, reason}), else: pass
  end

  # Days up to two days back may still be unpublished; anything older with a 404 simply has no data.
  defp final_day?(pass, day), do: Date.diff(pass.today, day) > 2

  # ------------------------------------------------------------------------------------------------ finance

  defp finance_phase(pass) do
    source = pass.source

    cond do
      halted?(pass) or not source.finance_enabled -> pass
      "finance" in pass.disabled or Map.get(pass.caps, "finance") == "forbidden" -> problem(pass, :forbidden)
      true -> run_finance(pass)
    end
  end

  defp run_finance(pass) do
    regions = Application.get_env(:metriowl, :sales_finance_regions, ["ZZ"])

    case finance_months(pass) do
      [] ->
        pass

      months ->
        imports = finance_imports(pass, months)

        todo =
          for month <- Enum.reverse(months),
              region <- regions,
              finance_due?(pass, Map.get(imports, {month, region})),
              do: {month, region}

        {pass, rest} = pass |> start_phase(0.5) |> process_months(todo)
        pass = if rest == [], do: pass, else: %{pass | more_work: true}
        advance_finance(pass, months, regions)
    end
  end

  defp finance_imports(pass, [first | _] = months) do
    from = Date.from_iso8601!(first <> "-01")

    pass.tenant_id
    |> Importer.list_imports(pass.source.id, ["finance"], from)
    |> Enum.filter(&(Calendar.strftime(&1.period_start, "%Y-%m") in months))
    |> Map.new(&{{Calendar.strftime(&1.period_start, "%Y-%m"), &1.discriminator}, &1})
  end

  # Fiscal months from the history window up to the last full calendar month, oldest first (at most 14).
  defp finance_months(pass) do
    last = pass.today |> Date.beginning_of_month() |> Date.add(-1)
    first = window_from(pass) |> Date.beginning_of_month()
    first = max_date(first, last |> Date.beginning_of_month() |> shift_months(-13))

    first
    |> Stream.iterate(&shift_months(&1, 1))
    |> Enum.take_while(&(Date.compare(&1, last) != :gt))
    |> Enum.map(&Calendar.strftime(&1, "%Y-%m"))
  end

  defp max_date(a, b), do: if(Date.compare(a, b) == :lt, do: b, else: a)

  defp shift_months(date, n) do
    total = date.year * 12 + date.month - 1 + n
    Date.new!(div(total, 12), rem(total, 12) + 1, 1)
  end

  defp finance_due?(_pass, nil), do: true

  defp finance_due?(pass, %{status: status} = imp) when status in ["pending", "error", "partial"],
    do: pass.force? or retry_due?(imp, pass.now)

  defp finance_due?(_pass, _imp), do: false

  defp process_months(pass, []), do: {pass, []}

  defp process_months(pass, [{month, region} | tail] = todo) do
    cond do
      "finance" in pass.disabled -> {pass, []}
      not can_continue?(pass) -> {pass, todo}
      true -> pass |> process_month(month, region) |> process_months(tail)
    end
  end

  defp process_month(pass, month, region) do
    {pass, result} = request(pass, fn -> Client.finance_report(pass.ctx, pass.source.vendor_number, region, month) end)
    spec = Importer.finance_spec(month, region)

    case result do
      {:ok, %{body: body}} ->
        pass = bump(pass, :fetched)

        case Importer.import_finance(pass.tenant_id, pass.source, month, region, body) do
          {:ok, %{outcome: outcome}} -> bump(pass, outcome)
          {:error, reason} -> invalid(pass, %{kind: "finance"}, reason)
        end

      {:error, :not_found} ->
        # The fiscal month report appears after the month closed; give it two months, then it is final.
        final? = Date.diff(pass.today, Date.end_of_month(spec.period_start)) > 62
        Importer.mark_not_available(pass.tenant_id, pass.source, spec, final: final?, retry_in: 86_400)
        bump(pass, :not_available)

      {:error, :forbidden} ->
        pass |> forbid("finance") |> problem(:forbidden)

      {:error, {:upstream, _} = reason} ->
        Importer.mark_failed(pass.tenant_id, pass.source, spec, reason, retry_in: 900)
        transient(pass, reason)

      {:error, {:rate_limited, _} = reason} ->
        halt(pass, reason)

      {:error, reason} when reason in [:unauthorized, :bad_credentials] ->
        halt(pass, {:fatal, reason})

      {:error, reason} ->
        Importer.mark_failed(pass.tenant_id, pass.source, spec, reason)
        invalid(pass, %{kind: "finance"}, reason)
    end
  end

  defp advance_finance(pass, months, regions) do
    imports = pass |> finance_imports(months) |> Map.new(fn {key, imp} -> {key, imp.status} end)

    through =
      months
      |> Enum.take_while(fn month ->
        Enum.all?(regions, &(Map.get(imports, {month, &1}) in ["complete", "not_available"]))
      end)
      |> List.last()

    if through, do: %{pass | finance_through: through}, else: pass
  end

  # ------------------------------------------------------------------------------------------------ analytics

  defp analytics_phase(pass) do
    cond do
      halted?(pass) or not pass.source.analytics_enabled -> pass
      "analytics" in pass.disabled or Map.get(pass.caps, "analytics") == "forbidden" -> problem(pass, :forbidden)
      true -> run_analytics(pass)
    end
  end

  defp run_analytics(pass) do
    pass = pass |> start_phase(1.0) |> adopt_new_apps()
    apps = Importer.app_ids_by_apple_id(pass.tenant_id, pass.source)

    pass.analytics
    |> Enum.sort_by(fn {apple_id, _state} -> apple_id end)
    |> Enum.reduce(pass, fn {apple_id, state}, pass ->
      app_id = Map.get(apps, apple_id)

      if halted?(pass) or is_nil(app_id) or not is_binary(state["request_id"]),
        do: pass,
        else: analytics_app(pass, %{id: app_id, apple_id: apple_id}, state)
    end)
  end

  # Apps of the connection without a request: adopt the live request or create one. One request budget unit per app.
  defp adopt_new_apps(pass) do
    pending =
      pass
      |> connection_apps()
      |> Enum.filter(&adoption_due?(Map.get(pass.analytics, &1.apple_id), pass.now))

    pass = Enum.reduce(pending, pass, &adopt_app/2)
    audit_created(pass)
    pass
  end

  defp connection_apps(%{source: %{connection_id: nil}}), do: []

  defp connection_apps(pass) do
    connection_id = pass.source.connection_id

    MetriOwl.Reviews.App
    |> Ash.Query.filter(connection_id == ^connection_id and not is_nil(apple_id) and apple_id != "")
    |> Ash.Query.sort(apple_id: :asc)
    |> Ash.read!(Tenancy.system_opts(pass.tenant_id))
    |> Enum.map(&%{id: &1.id, apple_id: &1.apple_id})
  end

  defp adoption_due?(%{"request_id" => id}, _now) when is_binary(id), do: false

  defp adoption_due?(%{"state" => "needs_admin", "checked_at" => at}, now) when is_binary(at),
    do: older_than?(at, now, @analytics_recheck_seconds)

  defp adoption_due?(_state, _now), do: true

  defp adopt_app(app, pass) do
    if halted?(pass) or not can_continue?(pass) do
      pass
    else
      {pass, result} = request(pass, fn -> AnalyticsReports.ensure_request(pass.ctx, app.apple_id) end)
      previous = Map.get(pass.analytics, app.apple_id, %{})
      checked = %{"app_id" => app.id, "checked_at" => DateTime.to_iso8601(pass.now)}

      case result do
        {:ok, kind, request_id} ->
          entry =
            previous
            |> Map.drop(["reports", "reports_checked_at"])
            |> Map.merge(checked)
            |> Map.merge(%{"request_id" => request_id, "state" => "waiting"})

          entry = if kind == :created, do: Map.put(entry, "requested_at", checked["checked_at"]), else: entry
          pass = store_analytics(pass, app, entry)
          if kind == :created, do: %{pass | analytics_created: pass.analytics_created + 1}, else: pass

        {:error, :admin_required} ->
          store_analytics(pass, app, previous |> Map.merge(checked) |> Map.put("state", "needs_admin"))

        {:error, reason} ->
          analytics_error(pass, reason)
      end
    end
  end

  defp audit_created(%{analytics_created: 0}), do: :ok

  defp audit_created(pass) do
    MetriOwl.Audit.log(pass.tenant_id, "sales.analytics_requested",
      entity_type: "sales_source",
      entity_id: pass.source.id,
      detail: %{automatic: true, created: pass.analytics_created},
      actor: MetriOwl.Actor.system("sales sync")
    )

    :ok
  end

  defp analytics_app(pass, app, state) do
    {pass, state} = verify_request(pass, app, state)

    if halted?(pass) or state["state"] in ["stopped", "missing"] do
      store_analytics(pass, app, state)
    else
      {pass, state} = ensure_reports(pass, state)
      fetch_families(pass, app, state)
    end
  end

  # Once a day: is the ONGOING request still alive (Apple stops it after long inactivity)?
  defp verify_request(pass, app, state) do
    due? = is_nil(state["checked_at"]) or older_than?(state["checked_at"], pass.now, @analytics_recheck_seconds)

    if due? and can_continue?(pass) do
      {pass, result} = request(pass, fn -> AnalyticsReports.list_requests(pass.ctx, app.apple_id) end)

      case result do
        {:ok, requests} ->
          current = Enum.find(requests, &(&1.id == state["request_id"]))
          checked = Map.put(state, "checked_at", DateTime.to_iso8601(pass.now))

          cond do
            is_nil(current) -> {problem(pass, :analytics_missing), Map.put(checked, "state", "missing")}
            current.stopped? -> {problem(pass, :analytics_stopped), Map.put(checked, "state", "stopped")}
            true -> {pass, Map.put(checked, "state", "active")}
          end

        {:error, reason} ->
          {analytics_error(pass, reason), state}
      end
    else
      {pass, state}
    end
  end

  defp ensure_reports(pass, state) do
    reports = state["reports"] || %{}
    complete? = is_binary(reports["discovery"]) and is_binary(reports["downloads"])
    checked = state["reports_checked_at"]
    fresh? = is_binary(checked) and not older_than?(checked, pass.now, @reports_recheck_seconds)

    if halted?(pass) or complete? or fresh? or not can_continue?(pass) do
      {pass, state}
    else
      {pass, result} = request(pass, fn -> AnalyticsReports.find_reports(pass.ctx, state["request_id"]) end)

      case result do
        {:ok, found} ->
          merged = Map.merge(reports, Map.reject(found, fn {_family, id} -> is_nil(id) end))

          state =
            state
            |> Map.put("reports", merged)
            |> Map.put("reports_checked_at", DateTime.to_iso8601(pass.now))
            |> Map.put("state", if(merged == %{}, do: "waiting", else: "active"))

          {pass, state}

        {:error, reason} ->
          {analytics_error(pass, reason), state}
      end
    end
  end

  defp fetch_families(pass, app, state) do
    reports = state["reports"] || %{}

    {pass, state} =
      Enum.reduce(AnalyticsReports.families(), {pass, state}, fn family, {pass, state} ->
        report_id = reports[family]

        if is_binary(report_id) and not halted?(pass),
          do: fetch_family(pass, app, state, family, report_id),
          else: {pass, state}
      end)

    store_analytics(pass, app, Map.put(state, "last_run_at", DateTime.to_iso8601(pass.now)))
  end

  defp fetch_family(pass, app, state, family, report_id) do
    if can_continue?(pass) do
      {pass, result} = request(pass, fn -> AnalyticsReports.list_instances(pass.ctx, report_id) end)

      case result do
        {:ok, instances} ->
          imports = analytics_imports(pass, app)
          due = Enum.filter(instances, &instance_due?(pass, imports, app, family, &1))
          todo = Enum.take(due, -@max_instances)
          pass = if length(todo) < length(due), do: %{pass | more_work: true}, else: pass
          pass = Enum.reduce(todo, pass, fn instance, pass -> fetch_instance(pass, app, family, instance) end)
          {pass, last_instance(state, instances)}

        {:error, reason} ->
          {analytics_error(pass, reason), state}
      end
    else
      {%{pass | more_work: true}, state}
    end
  end

  defp last_instance(state, []), do: state

  defp last_instance(state, instances) do
    Map.put(state, "last_instance_on", instances |> List.last() |> Map.fetch!(:processing_date) |> Date.to_iso8601())
  end

  defp analytics_imports(pass, app) do
    prefix = app.apple_id <> ":"

    pass.tenant_id
    |> Importer.list_imports(pass.source.id, ["analytics"], Date.add(pass.today, -400))
    |> Enum.filter(&String.starts_with?(&1.discriminator, prefix))
    |> Map.new(&{&1.discriminator, &1})
  end

  defp instance_due?(pass, imports, app, family, instance) do
    spec = Importer.analytics_spec(app.apple_id, family, instance.id, instance.processing_date)

    case Map.get(imports, spec.discriminator) do
      nil -> true
      %{status: "complete"} -> false
      imp -> pass.force? or retry_due?(imp, pass.now)
    end
  end

  defp fetch_instance(pass, app, family, instance) do
    spec = Importer.analytics_spec(app.apple_id, family, instance.id, instance.processing_date)

    if can_continue?(pass) do
      {pass, result} = request(pass, fn -> AnalyticsReports.fetch_instance(pass.ctx, instance.id, family) end)
      extra = segment_requests(result)
      pass = %{pass | requests_left: pass.requests_left - extra, phase_left: pass.phase_left - extra}
      apply_instance(pass, app, family, instance, spec, result)
    else
      %{pass | more_work: true}
    end
  end

  defp segment_requests({:ok, %{segments: n}}), do: n
  defp segment_requests(_), do: 0

  defp apply_instance(pass, app, family, instance, spec, {:ok, fetched}) do
    pass = bump(pass, :fetched)

    case Importer.import_engagement(pass.tenant_id, pass.source, app, family, instance, fetched) do
      {:ok, %{outcome: outcome}} -> bump(pass, outcome)
      {:error, reason} -> analytics_failure(pass, spec, reason)
    end
  end

  defp apply_instance(pass, _app, _family, _instance, _spec, {:error, :not_ready}), do: pass

  defp apply_instance(pass, _app, _family, _instance, spec, {:error, {tag, _} = reason})
       when tag in [:checksum_mismatch, :invalid_report],
       do: analytics_failure(pass, spec, reason)

  defp apply_instance(pass, _app, _family, _instance, spec, {:error, {:partial, _, _} = reason}),
    do: analytics_failure(pass, spec, reason)

  defp apply_instance(pass, _app, _family, _instance, _spec, {:error, reason}), do: analytics_error(pass, reason)

  defp analytics_failure(pass, spec, reason) do
    Importer.mark_failed(pass.tenant_id, pass.source, spec, reason)
    pass |> bump(:failed) |> problem(reason)
  end

  defp analytics_error(pass, {:rate_limited, _} = reason), do: halt(pass, reason)
  defp analytics_error(pass, reason) when reason in [:unauthorized, :bad_credentials], do: halt(pass, {:fatal, reason})

  defp analytics_error(pass, :forbidden) do
    pass |> forbid("analytics") |> problem(:forbidden)
  end

  defp analytics_error(pass, {:upstream, _} = reason), do: transient(pass, reason)
  defp analytics_error(pass, reason), do: problem(pass, reason)

  defp store_analytics(pass, app, state), do: %{pass | analytics: Map.put(pass.analytics, app.apple_id, state)}

  defp older_than?(iso, now, seconds) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> DateTime.diff(now, at, :second) >= seconds
      _ -> true
    end
  end

  # ------------------------------------------------------------------------------------------------ finish

  defp finish(pass) do
    source = pass.source
    tenant_id = pass.tenant_id
    window = window_from(pass)

    sales_imports =
      tenant_id
      |> Importer.list_imports(source.id, ["sales"], window)
      |> Map.new(&{&1.period_start, &1.status})

    latest = Date.add(pass.today, -1)
    {through, missing} = if source.sales_enabled, do: contiguity(sales_imports, window, latest), else: {nil, []}
    outcome = outcome(pass, missing)
    now = DateTime.utc_now()

    attrs =
      %{
        status: outcome.status,
        sales_synced_through: through,
        finance_synced_through: pass.finance_through,
        rate_limited_until: outcome.rate_limited_until
      }
      |> Map.merge(changed_json(:capabilities_json, pass.caps, source.capabilities_json))
      |> Map.merge(changed_json(:analytics_json, pass.analytics, source.analytics_json))
      |> Map.merge(outcome.error_attrs)
      |> Map.merge(if outcome.success?, do: %{last_success_at: now}, else: %{})

    update_source(tenant_id, source, attrs)
    notify_health(pass, outcome)

    %{
      source_id: source.id,
      status: outcome.status,
      fetched: pass.stats.fetched,
      stats: pass.stats,
      more_work?: pass.more_work,
      rate_limited_until: outcome.rate_limited_until,
      requested_again?: SyncRequest.settle(tenant_id, source, outcome.success?),
      synced_through: through
    }
  end

  # A JSON column is only written when this pass changed it, so a probe or request made by an admin meanwhile survives.
  defp changed_json(column, map, stored) do
    if map == decode_map(stored), do: %{}, else: %{column => Jason.encode!(map)}
  end

  # The first day of the window upwards; stops at the first day that is not final. `missing`: days without any import.
  defp contiguity(imports, from, latest) do
    days = if Date.compare(from, latest) == :gt, do: [], else: Enum.to_list(Date.range(from, latest))
    through = days |> Enum.take_while(&(Map.get(imports, &1) in ["complete", "not_available"])) |> List.last()
    missing = Enum.reject(days, &Map.has_key?(imports, &1))
    {through, missing}
  end

  defp outcome(pass, missing) do
    base = %{success?: false, rate_limited_until: nil, error_attrs: %{}, status: "ok", reason: nil}
    now = DateTime.utc_now()
    backlog? = pass.more_work or length(missing) > 2

    cond do
      match?({:fatal, _}, pass.halted) ->
        {:fatal, reason} = pass.halted
        failure(base, "attention", reason, now)

      match?({:upstream, _}, pass.halted) ->
        {:upstream, reason} = pass.halted
        failure(base, "error", reason, now)

      pass.problems != [] ->
        failure(%{base | rate_limited_until: limited(pass)}, "attention", hd(pass.problems), now)

      true ->
        success = pass.halted == nil or (match?({:rate_limited, _}, pass.halted) and pass.stats.fetched > 0)
        status = if backlog?, do: "backfilling", else: "ok"

        %{
          base
          | success?: success,
            rate_limited_until: limited(pass),
            status: status,
            error_attrs: if(success, do: %{last_error: nil}, else: %{})
        }
    end
  end

  defp failure(base, status, reason, now) do
    %{
      base
      | status: status,
        reason: reason,
        error_attrs: %{last_error: Errors.store_text(reason), last_error_at: now},
        rate_limited_until: base.rate_limited_until
    }
  end

  defp limited(%{halted: {:rate_limited, until}}), do: until
  defp limited(_), do: nil

  defp notify_health(pass, %{status: status, reason: reason}) do
    previous = pass.source.status
    text = reason && Errors.store_text(reason)

    cond do
      status == "attention" ->
        Insights.report_sync_failure(pass.tenant_id, pass.source.id, text)

      status == "error" and previous == "error" ->
        Insights.report_sync_failure(pass.tenant_id, pass.source.id, text)

      # A healthy pass clears the failure only once no report is failing any more: a pass that merely did not
      # retry the failing report yet is no recovery (otherwise every retry would announce the failure anew). Not
      # tied to the previous status, so a failure kept open by such a pass is cleared by a later healthy one.
      status in ["ok", "backfilling"] ->
        unless Importer.failing?(pass.tenant_id, pass.source.id),
          do: Insights.clear_sync_failure(pass.tenant_id, pass.source.id)

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp update_source(tenant_id, source, attrs) do
    opts = Tenancy.system_opts(tenant_id)

    case Ash.get(SalesSource, source.id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %SalesSource{} = current} ->
        current |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update!(opts)

      _ ->
        nil
    end
  end

  defp decode_map(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_map(_), do: %{}
end
