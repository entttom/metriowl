defmodule MetriOwl.Sales.SyncTest do
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  require Ash.Query

  import ExUnit.CaptureLog
  import MetriOwl.SalesAppleFixtures

  alias MetriOwl.Sales.Apple.Client

  alias MetriOwl.Sales.{
    SalesDaily,
    SalesEngagement,
    SalesFact,
    SalesFinanceLine,
    SalesImport,
    SalesSource,
    Sources,
    Sync
  }

  alias MetriOwl.Workers.SalesSync

  @today ~D[2026-11-04]

  setup do
    tenant = TestTenants.a()
    Client.reset_rate()
    base = setup_source(tenant, %{history_from: ~D[2026-10-30], subscriptions_enabled: false})
    Map.put(base, :tenant, tenant)
  end

  defp sys(tenant), do: MetriOwl.Tenancy.system_opts(tenant.id)
  defp rows(tenant, resource), do: Ash.read!(resource, sys(tenant))
  defp reload(tenant, source), do: Ash.get!(SalesSource, source.id, sys(tenant))
  defp run(tenant, opts \\ []), do: Sync.pass(tenant.id, [today: @today, skip_analysis: true] ++ opts)

  defp imports(tenant), do: tenant |> rows(SalesImport) |> Map.new(&{&1.period_start, &1})

  defp days(list), do: Map.new(list, fn {day, rows} -> {day, sales_tsv(rows)} end)
  defp one_sale(day), do: [sales_row(day)]

  defp report_dates(requests) do
    for %{path: "/v1/salesReports", query: %{"filter[reportType]" => "SALES", "filter[reportDate]" => date}} <- requests,
        do: date
  end

  test "backfills newest first; 404 days older than two days are final, synced-through advances contiguously",
       %{tenant: tenant, source: source} do
    data =
      days([
        {~D[2026-11-03], one_sale(~D[2026-11-03])},
        {~D[2026-11-02], one_sale(~D[2026-11-02])},
        {~D[2026-10-30], one_sale(~D[2026-10-30])}
      ])

    stub_apple(sales_handler(data))

    assert %{sources: [%{status: "ok", fetched: 3}], snooze: nil} = run(tenant)
    assert report_dates(requests()) == ["2026-11-03", "2026-11-02", "2026-11-01", "2026-10-31", "2026-10-30"]

    imp = imports(tenant)
    assert imp[~D[2026-11-03]].status == "complete" and imp[~D[2026-11-02]].status == "complete"
    assert imp[~D[2026-11-01]].status == "not_available" and imp[~D[2026-10-31]].status == "not_available"
    assert imp[~D[2026-10-30]].status == "complete"
    assert Enum.all?(Map.values(imp), &(&1.revision == 1))

    source = reload(tenant, source)
    assert source.sales_synced_through == ~D[2026-11-03] and source.status == "ok"
    assert source.last_success_at && is_nil(source.last_error) && source.last_sync_started_at
    assert tenant |> rows(SalesFact) |> length() == 3
    assert tenant |> rows(SalesDaily) |> length() == 3
  end

  test "a pass with new or corrected reports sends one sales refresh signal, a quiet pass none", %{tenant: tenant} do
    MetriOwl.SignalProbe.install()

    stub_apple(
      sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}, {~D[2026-11-02], one_sale(~D[2026-11-02])}]))
    )

    run(tenant)
    tenant_id = String.downcase(tenant.id)
    assert [{^tenant_id, "sales", []}] = MetriOwl.SignalProbe.take()

    run(tenant)
    assert MetriOwl.SignalProbe.take() == []
  end

  test "a second pass is quiet: nothing is due, no request is made", %{tenant: tenant} do
    stub_apple(sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}])))
    run(tenant)
    requests()
    assert %{sources: [%{status: "ok", fetched: 0}]} = run(tenant)
    assert requests() == []
  end

  test "yesterday's report is first requested at 5 a.m. Pacific and then on the next pass", %{
    tenant: tenant,
    source: source
  } do
    update!(tenant, source, %{history_from: ~D[2026-11-02]})
    stub_apple(sales_handler(days([{~D[2026-11-02], one_sale(~D[2026-11-02])}])))

    # 04:59 PST on 2026-11-04: only the older day is requested.
    Sync.pass(tenant.id, now: ~U[2026-11-04 12:59:00Z], skip_analysis: true)
    assert report_dates(requests()) == ["2026-11-02"]
    refute imports(tenant)[~D[2026-11-03]]

    Sync.pass(tenant.id, now: ~U[2026-11-04 13:00:00Z], skip_analysis: true)
    assert report_dates(requests()) == ["2026-11-03"]
    pending = imports(tenant)[~D[2026-11-03]]
    assert pending.status == "pending"
    assert_in_delta DateTime.diff(pending.next_attempt_at, DateTime.utc_now()), 25 * 60, 60
  end

  test "a forced pass asks for yesterday's report at once", %{tenant: tenant, source: source} do
    update!(tenant, source, %{history_from: ~D[2026-11-03]})
    stub_apple(sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}])))

    Sync.pass(tenant.id, now: ~U[2026-11-04 08:30:00Z], force: true, skip_analysis: true)
    assert report_dates(requests()) == ["2026-11-03"]
  end

  test "yesterday's 404 is retried later, never an error; the pointer waits for it", %{tenant: tenant, source: source} do
    update!(tenant, source, %{history_from: ~D[2026-11-02]})
    stub_apple(sales_handler(days([{~D[2026-11-02], one_sale(~D[2026-11-02])}])))

    run(tenant)
    assert reload(tenant, source).sales_synced_through == ~D[2026-11-02]
    pending = imports(tenant)[~D[2026-11-03]]
    assert pending.status == "pending" and pending.attempts == 1 and pending.next_attempt_at
    assert reload(tenant, source).status == "ok" and is_nil(reload(tenant, source).last_error)

    requests()
    run(tenant)
    assert requests() == []

    pending
    |> Ash.Changeset.for_update(:update, %{next_attempt_at: DateTime.add(DateTime.utc_now(), -60, :second)})
    |> Ash.update!(sys(tenant))

    stub_apple(
      sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}, {~D[2026-11-02], one_sale(~D[2026-11-02])}]))
    )

    run(tenant)
    assert report_dates(requests()) == ["2026-11-03"]
    assert imports(tenant)[~D[2026-11-03]].status == "complete"
    assert reload(tenant, source).sales_synced_through == ~D[2026-11-03]
  end

  test "the last days are re-fetched every six hours: a corrected report replaces the day (revision bump)",
       %{tenant: tenant, source: source} do
    day = ~D[2026-11-03]
    update!(tenant, source, %{history_from: day})
    stub_apple(sales_handler(%{day => sales_tsv([sales_row(day, %{"Units" => "2"})])}))
    run(tenant)
    assert [%{units: 2}] = rows(tenant, SalesFact)

    # fresh fetch: not due; old fetch: due again, same data changes nothing
    requests()
    run(tenant)
    assert requests() == []
    age_imports(tenant, 7 * 3600)
    assert %{sources: [%{stats: %{unchanged: 1}}]} = run(tenant)
    assert [%{revision: 1}] = rows(tenant, SalesImport)

    age_imports(tenant, 7 * 3600)

    stub_apple(
      sales_handler(%{
        day =>
          sales_tsv([
            sales_row(day, %{"Units" => "5"}),
            sales_row(day, %{"Product Type Identifier" => "3", "Units" => "1"})
          ])
      })
    )

    assert %{sources: [%{stats: %{corrected: 1}}]} = run(tenant)
    assert [%{revision: 2, row_count: 2}] = rows(tenant, SalesImport)
    assert tenant |> rows(SalesFact) |> Enum.map(& &1.units) |> Enum.sort() == [1, 5]
    assert tenant |> rows(SalesDaily) |> Enum.map(& &1.units) |> Enum.sort() == [1, 5]
  end

  test "days older than the re-check window are not fetched again", %{tenant: tenant, source: source} do
    day = ~D[2026-10-20]
    update!(tenant, source, %{history_from: day})
    import_day(tenant, source, day)
    age_imports(tenant, 30 * 3600)

    stub_apple(fn %{query: %{"filter[reportDate]" => date}} ->
      if date == "2026-10-20", do: flunk("must not be requested"), else: {:status, 404}
    end)

    run(tenant, today: ~D[2026-11-04])
    refute "2026-10-20" in report_dates(requests())
  end

  test "a 429 stops the pass, sets rate_limited_until and snoozes; the source stays idle until then",
       %{tenant: tenant, source: source} do
    stub_apple(fn _ -> {:status, 429, [{"retry-after", "600"}]} end)
    assert %{snooze: snooze, sources: [%{rate_limited_until: until}]} = run(tenant)
    assert snooze in 590..600 and DateTime.diff(until, DateTime.utc_now()) in 590..600
    assert length(requests()) == 1
    assert reload(tenant, source).rate_limited_until
    assert reload(tenant, source).status == "backfilling" and is_nil(reload(tenant, source).last_error)

    assert %{snooze: again} = run(tenant)
    assert again > 0 and requests() == []

    update!(tenant, source, %{rate_limited_until: DateTime.add(DateTime.utc_now(), -5, :second)})
    stub_apple(sales_handler(%{}))
    assert %{snooze: nil} = run(tenant)
    assert report_dates(requests()) != []
    assert is_nil(reload(tenant, source).rate_limited_until)
  end

  test "a low X-Rate-Limit remainder pauses the source before Apple answers 429", %{tenant: tenant, source: source} do
    stub_apple(fn _ -> {:raw, 404, "", [{"x-rate-limit", "user-hour-lim:3500;user-hour-rem:3;"}]} end)
    assert %{snooze: snooze} = run(tenant)
    assert snooze >= 60
    assert length(requests()) == 1
    assert reload(tenant, source).rate_limited_until
  end

  test "403 sets the source to attention with a friendly code, once per pass, never a loop", %{
    tenant: tenant,
    source: source
  } do
    stub_apple(fn _ -> {:status, 403} end)
    assert %{sources: [%{status: "attention"}], snooze: nil} = run(tenant)
    assert length(requests()) == 1

    source = reload(tenant, source)
    assert source.status == "attention" and source.last_error =~ ~r/\Aforbidden: /
    assert source.last_error_at
    assert MetriOwl.Sales.Sources.error_message(source.last_error, "de") =~ "Berechtigung"
    assert MetriOwl.Sales.Sources.error_message(source.last_error, "en") =~ "lacks permission"

    run(tenant)
    assert length(requests()) == 1
  end

  test "401 signs a fresh token once, then marks the source as needing attention", %{tenant: tenant, source: source} do
    stub_apple(fn _ -> {:status, 401} end)
    assert %{sources: [%{status: "attention"}]} = run(tenant)
    assert length(requests()) == 2
    assert reload(tenant, source).last_error =~ ~r/\Aunauthorized: /
  end

  test "malformed reports write nothing; three in a row stop the pass with attention", %{tenant: tenant, source: source} do
    broken = String.replace(sales_tsv(one_sale(~D[2026-11-03])), "Units", "Qty")
    stub_apple(fn _ -> {:plain, broken} end)

    assert %{sources: [%{status: "attention"}]} = run(tenant)
    assert length(requests()) == 3
    assert rows(tenant, SalesFact) == []
    assert rows(tenant, SalesDaily) == []
    assert tenant |> rows(SalesImport) |> Enum.all?(&(&1.status == "error" and &1.last_error =~ "invalid_report: "))
    assert reload(tenant, source).last_error =~ "missing column units"
  end

  test "unexpected headers do not touch what was imported before", %{tenant: tenant, source: source} do
    day = ~D[2026-11-03]
    update!(tenant, source, %{history_from: day})
    stub_apple(sales_handler(%{day => sales_tsv(one_sale(day))}))
    run(tenant)
    age_imports(tenant, 7 * 3600)

    stub_apple(fn _ -> {:plain, "Foo\tBar\n1\t2\n"} end)
    assert %{sources: [%{status: "attention"}]} = run(tenant)
    assert [%{units: 2}] = rows(tenant, SalesFact)
    assert [%{status: "complete", revision: 1}] = rows(tenant, SalesImport)
  end

  test "server errors retry with a back-off and mark the source as error after three in a row", %{
    tenant: tenant,
    source: source
  } do
    stub_apple(fn _ -> {:status, 503} end)
    assert %{sources: [%{status: "error"}]} = run(tenant)
    assert length(requests()) == 3
    assert reload(tenant, source).last_error =~ ~r/\Aupstream: .*HTTP 503/
    assert tenant |> rows(SalesImport) |> Enum.all?(&(&1.status == "error" and &1.next_attempt_at))

    # back-off: the three failed days are not due yet; only the two days never tried are requested
    run(tenant)
    assert report_dates(requests()) == ["2026-10-31", "2026-10-30"]
  end

  test "a failed day blocks the pointer; the next pass (force) fills the gap", %{tenant: tenant, source: source} do
    data = days(for d <- Date.range(~D[2026-10-30], ~D[2026-11-03]), do: {d, one_sale(d)})

    stub_apple(fn
      %{query: %{"filter[reportDate]" => "2026-11-01"}} -> {:status, 503}
      request -> sales_handler(data).(request)
    end)

    assert %{sources: [%{status: "ok"}]} = run(tenant)
    assert reload(tenant, source).sales_synced_through == ~D[2026-10-31]
    assert imports(tenant)[~D[2026-11-01]].status == "error"

    stub_apple(sales_handler(data))
    run(tenant, force: true)
    assert reload(tenant, source).sales_synced_through == ~D[2026-11-03]
    assert imports(tenant)[~D[2026-11-01]].status == "complete"
  end

  test "a backfill is resumable: several passes with a tiny request budget, then done", %{
    tenant: tenant,
    source: source
  } do
    update!(tenant, source, %{history_from: ~D[2026-10-26]})
    data = days(for d <- Date.range(~D[2026-10-26], ~D[2026-11-03]), do: {d, one_sale(d)})
    stub_apple(sales_handler(data))

    assert %{snooze: 120, sources: [%{status: "backfilling", more_work?: true}]} = run(tenant, request_budget: 4)
    assert report_dates(requests()) == ["2026-11-03", "2026-11-02", "2026-11-01", "2026-10-31"]
    assert is_nil(reload(tenant, source).sales_synced_through)

    assert %{snooze: 120} = run(tenant, request_budget: 4)
    assert report_dates(requests()) == ["2026-10-30", "2026-10-29", "2026-10-28", "2026-10-27"]

    assert %{snooze: nil, sources: [%{status: "ok"}]} = run(tenant, request_budget: 4)
    assert report_dates(requests()) == ["2026-10-26"]
    assert reload(tenant, source).sales_synced_through == ~D[2026-11-03]
    assert tenant |> rows(SalesFact) |> length() == 9
  end

  test "the time budget stops the pass before the first request", %{tenant: tenant} do
    stub_apple(sales_handler(%{}))
    assert %{sources: [%{more_work?: true, fetched: 0}]} = run(tenant, time_budget_ms: 0)
    assert requests() == []
  end

  test "an unsupported report version is retried once with the version Apple names", %{tenant: tenant} do
    day = ~D[2026-11-03]

    stub_apple(fn
      %{query: %{"filter[version]" => "1_0"}} ->
        {:json, 400, %{errors: [%{detail: "Version 1_0 is not supported, latest version is 1_1"}]}}

      %{query: %{"filter[reportDate]" => date}} ->
        if date == "2026-11-03", do: {:report, sales_tsv(one_sale(day))}, else: {:status, 404}
    end)

    assert %{sources: [%{status: "ok"}]} = run(tenant)
    versions = for %{query: %{"filter[version]" => version}} <- requests(), do: version
    assert versions == ["1_0", "1_1", "1_1", "1_1", "1_1", "1_1"]
    assert [%{units: 2}] = rows(tenant, SalesFact)
  end

  test "other 400 answers are persistent problems, not retried in a loop", %{tenant: tenant, source: source} do
    stub_apple(fn _ -> {:json, 400, %{errors: [%{detail: "Vendor number is invalid"}]}} end)
    assert %{sources: [%{status: "attention"}]} = run(tenant)
    assert length(requests()) == 3
    assert reload(tenant, source).last_error =~ "bad_request: "
  end

  test "subscription reports are fetched when the sales reports showed a subscription product", %{
    tenant: tenant,
    source: source
  } do
    update!(tenant, source, %{subscriptions_enabled: true, history_from: ~D[2026-11-03]})
    day = ~D[2026-11-03]

    stub_apple(fn
      %{query: %{"filter[reportType]" => "SALES"}} -> {:report, sales_tsv(sales_day_rows(day))}
      %{query: %{"filter[reportType]" => "SUBSCRIPTION_EVENT"}} -> {:report, sub_event_tsv([sub_event_row(day)])}
      %{query: %{"filter[reportType]" => "SUBSCRIPTION"}} -> {:report, sub_state_tsv([sub_state_row()])}
    end)

    run(tenant)
    types = for %{query: %{"filter[reportType]" => type}} <- requests(), do: type
    assert types == ["SALES", "SUBSCRIPTION_EVENT", "SUBSCRIPTION"]
    assert tenant |> rows(MetriOwl.Sales.SalesSubscriptionEvent) |> length() == 1
    assert [%{subscribers: 13}] = rows(tenant, MetriOwl.Sales.SalesSubscriptionState)
  end

  test "a subscription report the key may not read disables only that phase", %{tenant: tenant, source: source} do
    update!(tenant, source, %{subscriptions_enabled: true, history_from: ~D[2026-11-03]})
    day = ~D[2026-11-03]

    stub_apple(fn
      %{query: %{"filter[reportType]" => "SALES"}} -> {:report, sales_tsv(sales_day_rows(day))}
      _ -> {:status, 403}
    end)

    assert %{sources: [%{status: "attention"}]} = run(tenant)
    types = for %{query: %{"filter[reportType]" => type}} <- requests(), do: type
    assert types == ["SALES", "SUBSCRIPTION_EVENT"]
    assert reload(tenant, source).capabilities_json =~ ~s("subscriptions":"forbidden")
    assert tenant |> rows(SalesFact) |> length() == 10
  end

  describe "finance" do
    test "fiscal months are imported when enabled; a month not yet published stays pending", %{
      tenant: tenant,
      source: source
    } do
      update!(tenant, source, %{finance_enabled: true, history_from: ~D[2026-09-20]})

      stub_apple(fn
        %{path: "/v1/financeReports", query: %{"filter[reportDate]" => "2026-10"}} ->
          {:report, finance_tsv([finance_row()])}

        %{path: "/v1/financeReports"} ->
          {:status, 404}

        _ ->
          {:status, 404}
      end)

      assert %{sources: [%{status: "ok"}]} = run(tenant, request_budget: 400)
      lines = rows(tenant, SalesFinanceLine)
      assert [%{fiscal_month: "2026-10", region_code: "ZZ"}] = lines

      finance =
        tenant
        |> rows(SalesImport)
        |> Enum.filter(&(&1.kind == "finance"))
        |> Map.new(&{Calendar.strftime(&1.period_start, "%Y-%m"), &1})

      assert finance["2026-10"].status == "complete" and finance["2026-09"].status == "pending"
      assert reload(tenant, source).finance_synced_through == nil

      requests()
      run(tenant)
      refute Enum.any?(requests(), &(&1.path == "/v1/financeReports"))
    end

    test "a failing report keeps the failure open until it imports; a pass that does not retry it clears nothing", %{
      tenant: tenant,
      source: source
    } do
      update!(tenant, source, %{finance_enabled: true, history_from: ~D[2026-10-01]})
      failure = fn -> tenant |> rows(MetriOwl.Sales.SalesInsight) |> Enum.filter(&(&1.kind == "sync_failure")) end
      broken = finance_tsv([finance_row()], total_rows: 5)

      stub_apple(fn
        %{path: "/v1/financeReports"} -> {:report, broken}
        _ -> {:status, 404}
      end)

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert [%{state: "open"} = open] = failure.()

      # The next pass does not retry the report yet (back-off): the source looks healthy, the failure stays open.
      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert [%{state: "open", id: id}] = failure.()
      assert id == open.id

      # Once the report imports, the failure is resolved.
      stub_apple(fn
        %{path: "/v1/financeReports"} -> {:report, finance_tsv([finance_row()])}
        _ -> {:status, 404}
      end)

      assert %{sources: [%{status: "ok"}]} = run(tenant, force: true)
      assert [%{state: "resolved"}] = failure.()
    end

    test "403 on finance marks the capability and keeps the sales import", %{tenant: tenant, source: source} do
      update!(tenant, source, %{finance_enabled: true})

      stub_apple(fn
        %{path: "/v1/financeReports"} -> {:status, 403}
        request -> sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}])).(request)
      end)

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert reload(tenant, source).capabilities_json =~ ~s("finance":"forbidden")
      assert [_] = rows(tenant, SalesFact)

      requests()
      run(tenant)
      refute Enum.any?(requests(), &(&1.path == "/v1/financeReports"))
    end
  end

  describe "analytics" do
    @processed ~D[2026-11-03]

    defp analytics_state(tenant, source, app, extra \\ %{}) do
      state = %{
        apple_id() =>
          Map.merge(
            %{
              "request_id" => "req-1",
              "app_id" => app.id,
              "state" => "waiting",
              "checked_at" => DateTime.to_iso8601(DateTime.utc_now())
            },
            extra
          )
      }

      update!(tenant, source, %{analytics_enabled: true, analytics_json: Jason.encode!(state)})
    end

    defp analytics_handler(instances, files, opts \\ []) do
      fn
        %{path: "/v1/apps/" <> _} ->
          {:json, 200,
           %{
             data: [
               %{id: "req-1", attributes: %{accessType: "ONGOING", stoppedDueToInactivity: opts[:stopped] == true}}
             ]
           }}

        %{path: "/v1/analyticsReportRequests/req-1/reports", query: %{"filter[category]" => "APP_STORE_ENGAGEMENT"}} ->
          {:json, 200, %{data: [%{id: "rep-d", attributes: %{name: "App Store Discovery and Engagement Standard"}}]}}

        %{path: "/v1/analyticsReportRequests/req-1/reports"} ->
          {:json, 200, %{data: []}}

        %{path: "/v1/analyticsReports/rep-d/instances"} ->
          {:json, 200,
           %{
             data:
               Enum.map(instances, fn {id, date} ->
                 %{id: id, attributes: %{processingDate: Date.to_iso8601(date), granularity: "DAILY"}}
               end)
           }}

        %{path: "/v1/analyticsReportInstances/" <> rest} ->
          id = String.replace_suffix(rest, "/segments", "")
          raw = Map.fetch!(files, id)

          {:json, 200,
           %{
             data: [
               %{
                 id: "seg-#{id}",
                 attributes: %{
                   url: "https://bucket.s3.amazonaws.com/#{id}.gz",
                   checksum: Keyword.get(opts, :checksum, Client.md5(raw)),
                   sizeInBytes: byte_size(raw)
                 }
               }
             ]
           }}

        %{host: "bucket.s3.amazonaws.com", path: "/" <> name} ->
          {:raw, 200, Map.fetch!(files, String.replace_suffix(name, ".gz", "")), []}

        _ ->
          {:status, 404}
      end
    end

    defp gz_discovery(date, counts), do: :zlib.gzip(discovery_tsv([discovery_row(date, %{"Counts" => counts})]))

    setup %{tenant: tenant, source: source, app: app} do
      update!(tenant, source, %{history_from: ~D[2026-11-03]})
      analytics_state(tenant, source, app)
      :ok
    end

    test "new instances are downloaded, verified and imported once", %{tenant: tenant, source: source} do
      files = %{"i1" => gz_discovery(~D[2026-11-02], "100")}
      stub_apple(analytics_handler([{"i1", @processed}], files))

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert [%{metric_date: ~D[2026-11-02], measure: "impression", count: 100}] = rows(tenant, SalesEngagement)
      analytics = reload(tenant, source).analytics_json |> Jason.decode!() |> Map.fetch!(apple_id())
      assert analytics["reports"] == %{"discovery" => "rep-d"} and analytics["state"] == "active"
      assert analytics["last_instance_on"] == "2026-11-03"

      requests()
      run(tenant)
      refute Enum.any?(requests(), &String.starts_with?(&1.path, "/v1/analyticsReportInstances"))
      assert length(rows(tenant, SalesEngagement)) == 1
    end

    test "a newer processing date replaces the data of the same day", %{tenant: tenant} do
      files = %{"i1" => gz_discovery(~D[2026-11-02], "100"), "i2" => gz_discovery(~D[2026-11-02], "130")}
      stub_apple(analytics_handler([{"i1", @processed}], files))
      run(tenant)

      stub_apple(analytics_handler([{"i1", @processed}, {"i2", ~D[2026-11-05]}], files))
      run(tenant)
      assert [%{count: 130}] = rows(tenant, SalesEngagement)
    end

    test "an MD5 mismatch writes nothing and needs attention", %{tenant: tenant, source: source} do
      files = %{"i1" => gz_discovery(~D[2026-11-02], "100")}
      stub_apple(analytics_handler([{"i1", @processed}], files, checksum: String.duplicate("a", 32)))

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert rows(tenant, SalesEngagement) == []
      failed = tenant |> rows(SalesImport) |> Enum.find(&(&1.kind == "analytics"))
      assert failed.status == "error" and failed.last_error =~ "checksum_mismatch: "
      assert reload(tenant, source).last_error =~ "checksum_mismatch: "
    end

    test "a request that Apple stopped for inactivity is reported, not silently recreated", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      analytics_state(tenant, source, app, %{"checked_at" => nil})
      files = %{"i1" => gz_discovery(~D[2026-11-02], "100")}
      stub_apple(analytics_handler([{"i1", @processed}], files, stopped: true))

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert reload(tenant, source).last_error =~ "analytics_stopped: "
      assert rows(tenant, SalesEngagement) == []
      refute Enum.any?(requests(), &(&1.method == "POST"))
    end

    test "instances without segments yet are skipped without an error", %{tenant: tenant, source: source} do
      stub_apple(fn
        %{path: "/v1/analyticsReportInstances/" <> _} -> {:json, 200, %{data: []}}
        request -> analytics_handler([{"i1", @processed}], %{}).(request)
      end)

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert rows(tenant, SalesEngagement) == []
      assert is_nil(reload(tenant, source).last_error)
    end
  end

  describe "analytics for new apps" do
    setup %{tenant: tenant, source: source} do
      update!(tenant, source, %{history_from: ~D[2026-11-03], analytics_enabled: true, analytics_json: "{}"})
      :ok
    end

    defp app_entry(tenant, source), do: reload(tenant, source).analytics_json |> Jason.decode!() |> Map.get(apple_id())
    defp posts(requests), do: Enum.filter(requests, &(&1.method == "POST"))

    defp no_request_handler(post_response) do
      fallback = analytics_handler([], %{})

      fn
        %{method: "GET", path: "/v1/apps/" <> _} -> {:json, 200, %{data: []}}
        %{method: "POST", path: "/v1/analyticsReportRequests"} -> post_response
        request -> fallback.(request)
      end
    end

    test "an app with a live request at Apple is adopted without creating one", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      stub_apple(analytics_handler([], %{}))

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert %{"request_id" => "req-1", "app_id" => app_id} = app_entry(tenant, source)
      assert app_id == app.id
      assert posts(requests()) == []
      refute MetriOwl.ReviewsFixtures.audit_exists?(tenant, "sales.analytics_requested", source.id)
    end

    test "an app without a request gets one created and audited as automatic, once", %{
      tenant: tenant,
      source: source
    } do
      stub_apple(no_request_handler({:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}))

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert %{"request_id" => "req-1", "requested_at" => _} = app_entry(tenant, source)

      assert [%{path: "/v1/analyticsReportRequests", body: %{"data" => data}}] = posts(requests())
      assert data["attributes"] == %{"accessType" => "ONGOING"}
      assert data["relationships"]["app"]["data"]["id"] == apple_id()

      [audit] =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event == "sales.analytics_requested" and entity_id == ^source.id)
        |> Ash.read!(sys(tenant))

      assert audit.detail =~ "automatic" and audit.actor =~ "sales sync"

      run(tenant)
      assert posts(requests()) == []
    end

    test "without the Admin role the app is marked needs_admin, the source stays healthy, a day later it is retried", %{
      tenant: tenant,
      source: source
    } do
      stub_apple(no_request_handler({:json, 403, %{errors: [%{detail: "FORBIDDEN_ERROR"}]}}))

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert %{"state" => "needs_admin"} = entry = app_entry(tenant, source)
      refute Map.has_key?(entry, "request_id")
      assert length(posts(requests())) == 1
      assert is_nil(reload(tenant, source).last_error)

      run(tenant)
      assert posts(requests()) == []

      old = Map.put(entry, "checked_at", "2026-01-01T00:00:00Z")
      update!(tenant, source, %{analytics_json: Jason.encode!(%{apple_id() => old})})
      run(tenant)
      assert length(posts(requests())) == 1
    end

    test "only apps of the source's connection are taken on", %{tenant: tenant, source: source} do
      other = MetriOwl.ReviewsFixtures.asc_connection_fixture(tenant)
      MetriOwl.Fixtures.app_fixture(tenant, %{connection_id: other.id, apple_id: "1500000099", name: "Other"})
      stub_apple(analytics_handler([], %{}))

      run(tenant)
      paths = Enum.map(requests(), & &1.path)
      assert "/v1/apps/#{apple_id()}/analyticsReportRequests" in paths
      refute "/v1/apps/1500000099/analyticsReportRequests" in paths
      refute Map.has_key?(Jason.decode!(reload(tenant, source).analytics_json), "1500000099")
    end

    test "with analytics switched off no request is listed or created", %{tenant: tenant, source: source} do
      update!(tenant, source, %{analytics_enabled: false})
      stub_apple(no_request_handler({:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}))

      run(tenant)
      refute Enum.any?(requests(), &String.contains?(&1.path, "analyticsReport"))
    end
  end

  describe "lifecycle and safety" do
    test "a disabled connection pauses the source, a deleted one disconnects it; data is kept", %{
      tenant: tenant,
      source: source,
      connection: connection,
      app: app
    } do
      day = ~D[2026-11-03]
      update!(tenant, source, %{history_from: day})
      stub_apple(sales_handler(%{day => sales_tsv(one_sale(day))}))
      run(tenant)
      requests()

      connection |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update!(sys(tenant))
      assert %{sources: [%{status: "paused", skipped: :connection_disabled}]} = run(tenant, force: true)
      assert reload(tenant, source).status == "paused"
      assert requests() == []

      app |> Ash.Changeset.for_update(:update, %{connection_id: nil}) |> Ash.update!(sys(tenant))
      Ash.destroy!(connection, sys(tenant))
      assert %{sources: [%{status: "disconnected"}]} = run(tenant, force: true)
      source = reload(tenant, source)
      assert source.connection_id == nil and source.status == "disconnected"
      assert requests() == []
      assert tenant |> rows(SalesFact) |> length() == 1
    end

    test "demo mode sends no request at all, demo sources are skipped", %{tenant: tenant, source: source} do
      stub_apple(sales_handler(%{}))
      update!(tenant, source, %{demo: true})
      assert %{sources: []} = run(tenant)
      assert requests() == []
      update!(tenant, source, %{demo: false})

      Application.put_env(:metriowl, :demo_mode, true)
      on_exit(fn -> Application.put_env(:metriowl, :demo_mode, false) end)
      assert %{sources: [], snooze: nil} = run(tenant)
      assert requests() == []
    end

    test "tenants are isolated: a pass for A never reads or writes B", %{tenant: tenant} do
      other = TestTenants.b()
      %{source: other_source} = setup_source(other, %{history_from: ~D[2026-11-03], subscriptions_enabled: false})
      stub_apple(sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}])))

      run(tenant)
      assert rows(other, SalesFact) == [] and rows(other, SalesImport) == []
      assert reload(other, other_source).status == "new"

      run(other)
      assert length(rows(other, SalesFact)) == 1
      assert length(rows(tenant, SalesFact)) == 1
    end

    test "the source_id option limits the pass", %{tenant: tenant, source: source} do
      stub_apple(sales_handler(%{}))

      second =
        MetriOwl.SalesFixtures.source_fixture(tenant, %{
          connection_id: source.connection_id,
          history_from: ~D[2026-11-03],
          subscriptions_enabled: false
        })

      assert %{sources: [%{source_id: id}]} = run(tenant, source_id: second.id)
      assert id == second.id
    end

    test "tokens and keys never appear in errors, imports, logs or the audit log", %{tenant: tenant, source: source} do
      stub_apple(fn _ -> {:status, 403} end)
      log = capture_log(fn -> run(tenant) end)
      [request | _] = requests()
      "Bearer " <> token = request.auth

      texts =
        [log, reload(tenant, source).last_error] ++
          Enum.map(rows(tenant, SalesImport), & &1.last_error) ++
          Enum.map(rows(tenant, MetriOwl.Accounts.AuditLog), &"#{&1.detail} #{&1.event}")

      for text <- texts, is_binary(text) do
        refute text =~ token
        refute text =~ "PRIVATE KEY"
      end
    end

    test "a source with an unusable key does not stop the next source", %{tenant: tenant, connection: connection} do
      broken = MetriOwl.Crypto.encrypt_secret(tenant.id, "not a pem")
      connection |> Ash.Changeset.for_update(:update, %{private_key_encrypted: broken}) |> Ash.update!(sys(tenant))
      %{source: second} = setup_source(tenant, %{history_from: ~D[2026-11-03], subscriptions_enabled: false})
      stub_apple(sales_handler(days([{~D[2026-11-03], one_sale(~D[2026-11-03])}])))

      assert %{sources: [%{status: "attention"}, %{status: "ok"}]} = run(tenant)
      assert [%{source_id: id}] = tenant |> rows(SalesFact) |> Enum.take(1)
      assert id == second.id
      assert requests() |> Enum.all?(&(&1.host == "api.appstoreconnect.apple.com"))
    end
  end

  describe "Workers.SalesSync" do
    test "snoozes while a source is rate limited instead of looping", %{tenant: tenant, source: source} do
      stub_apple(fn _ -> {:status, 429, [{"retry-after", "300"}]} end)
      assert {:snooze, seconds} = perform_job(SalesSync, %{"tenant_id" => tenant.id})
      assert seconds in 290..300
      assert reload(tenant, source).rate_limited_until
      requests()
      assert {:snooze, _} = perform_job(SalesSync, %{"tenant_id" => tenant.id})
      assert requests() == []
    end

    test "completes with :ok when nothing is left to do", %{tenant: tenant} do
      stub_apple(sales_handler(%{}))
      assert :ok = perform_job(SalesSync, %{"tenant_id" => tenant.id, "force" => true})
    end
  end

  describe "requests of an admin (sync now, resync)" do
    setup %{tenant: tenant, source: source} do
      update!(tenant, source, %{finance_enabled: true, history_from: ~D[2026-10-01]})
      stub_finance(finance_tsv([finance_row()], total_rows: 5))
      assert %{sources: [%{status: "attention"}]} = run(tenant)
      requests()
      %{admin: MetriOwl.Fixtures.actor(tenant, TestTenants.admin(tenant))}
    end

    test "a request made while a job is already waiting is served by that job", %{
      tenant: tenant,
      source: source,
      admin: admin
    } do
      stub_finance(finance_tsv([finance_row()]))
      {:ok, _} = SalesSync.new(%{tenant_id: tenant.id}) |> Oban.insert()

      # without a request the back-off holds
      run(tenant)
      refute finance_requested?()

      assert :ok = Sources.sync_now(admin, source.id)
      assert [%{args: args}] = all_enqueued(worker: SalesSync)
      refute args["force"]

      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert finance_requested?()
      assert [_] = rows(tenant, SalesFinanceLine)
      assert reload(tenant, source).resync_requested_at == nil
    end

    test "a request made during a pass is kept and leads to exactly one more pass", %{
      tenant: tenant,
      source: source,
      admin: admin
    } do
      asked = :counters.new(1, [])

      stub_apple(fn
        %{path: "/v1/financeReports"} ->
          {:report, finance_tsv([finance_row()])}

        _ ->
          if :counters.get(asked, 1) == 0 do
            :counters.add(asked, 1, 1)
            :ok = Sources.sync_now(admin, source.id)
          end

          {:status, 404}
      end)

      # a resync request from before the pass must not take the newer one with it
      update!(tenant, source, %{resync_requested_at: DateTime.utc_now()})

      assert %{snooze: 1, sources: [%{requested_again?: true}]} = run(tenant)
      assert reload(tenant, source).resync_requested_at
      requests()

      assert %{snooze: nil, sources: [%{requested_again?: false}]} = run(tenant)
      assert Enum.any?(requests(), &(&1.path == "/v1/salesReports"))
      assert reload(tenant, source).resync_requested_at == nil
    end

    test "a request is served once, also when the pass fails", %{tenant: tenant, source: source, admin: admin} do
      assert :ok = Sources.sync_now(admin, source.id)
      assert %{snooze: nil, sources: [%{status: "attention"}]} = run(tenant)
      assert finance_requested?()

      run(tenant)
      refute finance_requested?()
    end

    defp stub_finance(body) do
      stub_apple(fn
        %{path: "/v1/financeReports"} -> {:report, body}
        _ -> {:status, 404}
      end)
    end

    defp finance_requested?, do: Enum.any?(requests(), &(&1.path == "/v1/financeReports"))
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp update!(tenant, record, attrs) do
    record = record.__struct__ |> Ash.get!(record.id, sys(tenant))
    record |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(sys(tenant))
  end

  defp age_imports(tenant, seconds) do
    at = DateTime.add(DateTime.utc_now(), -seconds, :second)

    for imp <- rows(tenant, SalesImport) do
      imp |> Ash.Changeset.for_update(:update, %{fetched_at: at}) |> Ash.update!(sys(tenant))
    end
  end

  defp import_day(tenant, source, day) do
    {:ok, _} = MetriOwl.Sales.Importer.import_sales(tenant.id, reload(tenant, source), day, sales_tsv(one_sale(day)))
  end
end
