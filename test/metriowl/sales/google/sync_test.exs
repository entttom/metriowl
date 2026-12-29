defmodule MetriOwl.Sales.Google.SyncTest do
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import ExUnit.CaptureLog
  import MetriOwl.SalesGoogleFixtures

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

  alias MetriOwl.Sales.Google.Client
  alias MetriOwl.Workers.SalesSync

  @today ~D[2026-11-04]
  @sep ~D[2026-09-01]
  @oct ~D[2026-10-01]
  @nov ~D[2026-11-01]

  setup do
    tenant = TestTenants.a()
    base = setup_source(tenant)
    Client.invalidate_token(Client.ctx(tenant.id, base.connection, bucket()))
    on_exit(fn -> Client.invalidate_token(Client.ctx(tenant.id, base.connection, bucket())) end)
    Map.put(base, :tenant, tenant)
  end

  defp sys(tenant), do: MetriOwl.Tenancy.system_opts(tenant.id)
  defp rows(tenant, resource), do: Ash.read!(resource, sys(tenant))
  defp reload(tenant, source), do: Ash.get!(SalesSource, source.id, sys(tenant))
  defp run(tenant, opts \\ []), do: Sync.pass(tenant.id, [today: @today, skip_analysis: true] ++ opts)
  defp imports(tenant), do: tenant |> rows(SalesImport) |> Map.new(&{{&1.kind, &1.period_start, &1.discriminator}, &1})

  defp update!(tenant, record, attrs) do
    record = record.__struct__ |> Ash.get!(record.id, sys(tenant))
    record |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(sys(tenant))
  end

  defp sales_file(month, days) do
    rows = Enum.map(days, &sales_row(&1))
    zip("salesreport_#{Calendar.strftime(month, "%Y%m")}.csv", sales_csv(rows))
  end

  defp earnings_file(_month, day), do: zip("earnings.csv", earnings_csv([earnings_row(day)]))

  defp installs_file(day), do: utf16le(installs_overview_csv([installs_overview_row(day)]))
  defp installs_country_file(day), do: utf16le(installs_country_csv([installs_country_row(day, "DE")]))

  defp full_bucket do
    start_bucket(%{
      sales_name(~D[2026-08-01]) => sales_file(~D[2026-08-01], [~D[2026-08-10]]),
      sales_name(@sep) => sales_file(@sep, [~D[2026-09-10]]),
      sales_name(@oct) => sales_file(@oct, [~D[2026-10-10], ~D[2026-10-20]]),
      sales_name(@nov) => sales_file(@nov, [~D[2026-11-02], ~D[2026-11-03]]),
      earnings_name(@sep) => earnings_file(@sep, ~D[2026-09-20]),
      earnings_name(@oct) => earnings_file(@oct, ~D[2026-10-20]),
      installs_name(@oct, "overview") => installs_file(~D[2026-10-05]),
      installs_name(@oct, "country") => installs_country_file(~D[2026-10-05]),
      installs_name(@nov, "overview") => installs_file(~D[2026-11-02]),
      installs_name(@oct, "overview", "com.someone.else") => installs_file(~D[2026-10-05]),
      "stats/installs/readme.txt" => "ignored",
      "sales/not_a_report.txt" => "ignored"
    })
  end

  describe "first pass" do
    test "lists the bucket, imports all report types newest month first and records freshness",
         %{tenant: tenant, source: source} do
      stub_bucket(full_bucket())

      assert %{sources: [%{status: "ok", fetched: 8, more_work?: false}], snooze: nil} = run(tenant)
      requests = requests()

      assert downloads(requests) == [
               sales_name(@nov),
               installs_name(@nov, "overview"),
               sales_name(@oct),
               earnings_name(@oct),
               installs_name(@oct, "country"),
               installs_name(@oct, "overview"),
               sales_name(@sep),
               earnings_name(@sep)
             ]

      # one listing per prefix: sales, earnings and the installs of the single app package; nothing of other packages
      prefixes = for %{kind: :list, prefix: prefix} <- requests, do: prefix
      assert Enum.sort(prefixes) == Enum.sort(["sales/", "earnings/", "stats/installs/installs_#{package()}_"])

      source = reload(tenant, source)
      assert source.status == "ok" and is_nil(source.last_error) and source.last_success_at
      assert source.sales_synced_through == ~D[2026-11-03]
      assert source.finance_synced_through == "2026-10"

      assert %{"sales" => "ok", "finance" => "ok", "analytics" => "ok", "checked_at" => _} =
               Jason.decode!(source.capabilities_json)

      assert tenant |> rows(SalesFact) |> Enum.map(& &1.report_date) |> Enum.sort(Date) ==
               [~D[2026-09-10], ~D[2026-10-10], ~D[2026-10-20], ~D[2026-11-02], ~D[2026-11-03]]

      assert length(rows(tenant, SalesDaily)) == 5
      assert length(rows(tenant, SalesFinanceLine)) == 2

      assert tenant |> rows(SalesEngagement) |> Enum.map(& &1.source_type) |> Enum.frequencies() == %{
               "overview" => 12,
               "country" => 5
             }

      refute Enum.any?(imports(tenant), fn {{_, month, _}, _} -> month == ~D[2026-08-01] end)
    end

    test "history_from limits the months that are listed objects of interest", %{tenant: tenant, source: source} do
      update!(tenant, source, %{history_from: @oct})
      stub_bucket(full_bucket())
      run(tenant)
      assert sales_name(@sep) not in downloads(requests())
      assert tenant |> rows(SalesImport) |> Enum.all?(&(Date.compare(&1.period_start, @oct) != :lt))
    end

    test "the data-through date of a closed month is its last day, of a running month its last order day",
         %{tenant: tenant, source: source} do
      stub_bucket(start_bucket(%{sales_name(@oct) => sales_file(@oct, [~D[2026-10-10]])}))
      run(tenant)
      assert reload(tenant, source).sales_synced_through == ~D[2026-10-31]
    end
  end

  describe "change detection" do
    test "an unchanged bucket costs listings only: no object is downloaded again", %{tenant: tenant} do
      stub_bucket(full_bucket())
      run(tenant)
      requests()

      assert %{sources: [%{status: "ok", fetched: 0}]} = run(tenant)
      requests = requests()
      assert downloads(requests) == []
      assert Enum.count(requests, &(&1.kind == :list)) == 3
    end

    test "a changed object (new md5) is downloaded and replaced as a whole; others are left alone",
         %{tenant: tenant} do
      bucket = full_bucket()
      stub_bucket(bucket)
      run(tenant)
      requests()

      oct_fact_ids =
        tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date.month == 10)) |> Enum.map(& &1.id) |> Enum.sort()

      put_object(bucket, sales_name(@oct), sales_file(@oct, [~D[2026-10-10], ~D[2026-10-20], ~D[2026-10-30]]))

      assert %{sources: [%{fetched: 1, stats: %{corrected: 1}}]} = run(tenant)
      assert downloads(requests()) == [sales_name(@oct)]

      imp = imports(tenant)[{"google_sales", @oct, "salesreport_202610.zip"}]
      assert imp.revision == 2 and imp.status == "complete"
      facts = tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date.month == 10))
      assert length(facts) == 3
      refute Enum.sort(Enum.map(facts, & &1.id)) == oct_fact_ids
      assert length(Enum.filter(rows(tenant, SalesFact), &(&1.report_date.month != 10))) == 3
    end

    test "month rollover: the new month's file is the only download", %{tenant: tenant} do
      bucket = start_bucket(%{sales_name(@oct) => sales_file(@oct, [~D[2026-10-10]])})
      stub_bucket(bucket)
      run(tenant, today: ~D[2026-10-31])
      requests()

      put_object(bucket, sales_name(@nov), sales_file(@nov, [~D[2026-11-01]]))
      run(tenant, today: ~D[2026-11-02])
      assert downloads(requests()) == [sales_name(@nov)]
    end

    test "a md5 hash that does not match the downloaded bytes writes nothing and is retried later",
         %{tenant: tenant, source: source} do
      bucket = start_bucket(%{sales_name(@oct) => sales_file(@oct, [~D[2026-10-10]])})
      stub_bucket(bucket, md5_override: %{sales_name(@oct) => Base.encode64(:crypto.hash(:md5, "other"))})

      run(tenant)
      assert rows(tenant, SalesFact) == []
      assert reload(tenant, source).status == "ok"
    end
  end

  describe "failures" do
    test "a 403 on one report type marks it forbidden, asks for the permission, and imports the rest",
         %{tenant: tenant, source: source} do
      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :list, prefix: "earnings/"} -> {:status, 403}
          _ -> nil
        end
      )

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      source = reload(tenant, source)
      assert source.status == "attention" and source.last_error =~ "gp_forbidden"
      assert %{"finance" => "forbidden", "sales" => "ok", "analytics" => "ok"} = Jason.decode!(source.capabilities_json)
      assert Sources.error_message(source.last_error, "de") =~ "Finanzdaten ansehen"
      assert length(rows(tenant, SalesFact)) == 5
      assert rows(tenant, SalesFinanceLine) == []

      # switching the report type off clears the warning at the next pass
      update!(tenant, source, %{finance_enabled: false})
      assert %{sources: [%{status: "ok"}]} = run(tenant)
      assert reload(tenant, source).last_error == nil
    end

    test "a missing bucket is attention with guidance and stops the pass", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 404}
          _ -> nil
        end
      )

      assert %{sources: [%{status: "attention", fetched: 0}]} = run(tenant)
      assert reload(tenant, source).last_error =~ "gp_bucket_missing"
      assert Enum.count(requests(), &(&1.kind == :list)) == 1
    end

    test "unusable credentials and 401 are attention, never a retry loop", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket(), token_status: 400)
      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert reload(tenant, source).last_error =~ "gp_bad_credentials"
      assert requests() |> Enum.count(&(&1.kind == :token)) == 1

      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 401}
          _ -> nil
        end
      )

      assert %{sources: [%{status: "attention"}]} = run(tenant)
      assert reload(tenant, source).last_error =~ "gp_unauthorized"
    end

    test "429 sets rate_limited_until, stops the pass and the next pass makes no request until it passed",
         %{tenant: tenant, source: source} do
      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 429, [{"retry-after", "600"}]}
          _ -> nil
        end
      )

      assert %{snooze: snooze, sources: [%{status: status, fetched: 0}]} = run(tenant)
      assert status == "ok" and is_integer(snooze) and snooze >= 60

      until = reload(tenant, source).rate_limited_until
      assert DateTime.compare(until, DateTime.utc_now()) == :gt
      requests()

      assert %{sources: [%{skipped: :rate_limited}]} = run(tenant)
      assert requests() == []

      update!(tenant, source, %{rate_limited_until: DateTime.add(DateTime.utc_now(), -5, :second)})
      stub_bucket(full_bucket())
      assert %{sources: [%{status: "ok", fetched: 8}]} = run(tenant)
    end

    test "5xx is a transient error: status error, retried at the next pass", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 503}
          _ -> nil
        end
      )

      assert %{sources: [%{status: "error"}]} = run(tenant)
      assert reload(tenant, source).last_error =~ "HTTP 503"

      stub_bucket(full_bucket())
      assert %{sources: [%{status: "ok", fetched: 8}]} = run(tenant)
      assert reload(tenant, source).last_error == nil
    end

    test "an object that fails to download is retried with back-off and does not block the others",
         %{tenant: tenant} do
      stub_bucket(full_bucket(),
        fail: fn
          %{kind: :download, object: name} -> if name == sales_name(@oct), do: {:status, 500}
          _ -> nil
        end
      )

      assert %{sources: [%{status: "error", fetched: fetched}]} = run(tenant)
      assert fetched >= 1
      imp = imports(tenant)[{"google_sales", @oct, "salesreport_202610.zip"}]
      assert imp.status == "error" and imp.attempts == 1 and imp.next_attempt_at
    end

    test "a report with an unexpected format is recorded per object, the source asks for attention, others import",
         %{tenant: tenant, source: source} do
      bucket = full_bucket()
      put_object(bucket, sales_name(@oct), zip("x.csv", "Order Number\n1\n"))
      stub_bucket(bucket)

      log = capture_log(fn -> assert %{sources: [%{status: "attention"}]} = run(tenant) end)
      refute log =~ "Order Number"

      imp = imports(tenant)[{"google_sales", @oct, "salesreport_202610.zip"}]
      assert imp.status == "error" and imp.last_error =~ "gp_invalid_report"
      assert reload(tenant, source).last_error =~ "gp_invalid_report"
      assert tenant |> rows(SalesFact) |> Enum.any?(&(&1.report_date.month == 11))
      requests()

      # not due again before its back-off, due again with force
      run(tenant)
      refute sales_name(@oct) in downloads(requests())
      run(tenant, force: true)
      assert sales_name(@oct) in downloads(requests())
    end

    test "the request budget makes a pass resumable: backfilling, then the rest", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket())

      assert %{snooze: 120, sources: [%{status: "backfilling", more_work?: true, fetched: fetched}]} =
               run(tenant, request_budget: 6)

      assert fetched in 1..3
      assert reload(tenant, source).status == "backfilling"

      assert %{sources: [%{status: "ok", more_work?: false}]} = run(tenant)
      assert length(rows(tenant, SalesImport)) == 8
      assert reload(tenant, source).status == "ok"
    end

    test "the time budget stops the pass without losing anything", %{tenant: tenant} do
      stub_bucket(full_bucket())
      assert %{sources: [%{more_work?: true}]} = run(tenant, time_budget_ms: 0)
      assert %{sources: [%{status: "ok"}]} = run(tenant)
    end
  end

  describe "lifecycle" do
    test "a deleted Google connection disconnects the source (data kept); a disabled one pauses it",
         %{tenant: tenant, source: source, connection: connection} do
      stub_bucket(full_bucket())
      run(tenant)
      requests()

      update!(tenant, connection, %{enabled: false})
      assert %{sources: [%{status: "paused", skipped: :connection_disabled}]} = run(tenant)
      assert reload(tenant, source).status == "paused"

      Ash.destroy!(Ash.get!(connection.__struct__, connection.id, sys(tenant)), sys(tenant))
      assert is_nil(reload(tenant, source).google_play_connection_id)
      assert %{sources: [%{status: "disconnected"}]} = run(tenant)
      assert requests() == []
      assert tenant |> rows(SalesFact) |> length() == 5
    end

    test "demo sources and disabled sources are not touched; demo mode sends nothing", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket())
      update!(tenant, source, %{enabled: false})
      assert %{sources: []} = run(tenant)
      update!(tenant, source, %{enabled: true, demo: true})
      assert %{sources: []} = run(tenant)
      assert requests() == []

      update!(tenant, source, %{demo: false})
      Application.put_env(:metriowl, :demo_mode, true)
      on_exit(fn -> Application.delete_env(:metriowl, :demo_mode) end)
      assert %{sources: []} = run(tenant)
      assert requests() == []
    end

    test "installs are only listed for apps with a package name on this connection", %{tenant: tenant, source: source} do
      MetriOwl.Fixtures.app_fixture(tenant, %{
        google_package_name: "com.other.listed",
        google_play_connection_id: source.google_play_connection_id
      })

      MetriOwl.Fixtures.app_fixture(tenant, %{google_package_name: "com.unrelated", google_play_connection_id: nil})
      stub_bucket(full_bucket())
      run(tenant)

      prefixes = for %{kind: :list, prefix: "stats/" <> _ = prefix} <- requests(), do: prefix

      assert Enum.sort(prefixes) == [
               "stats/installs/installs_com.example.pulse_",
               "stats/installs/installs_com.other.listed_"
             ]
    end

    test "a deleted app's installs are imported again when the app comes back", %{tenant: tenant, app: app} do
      stub_bucket(full_bucket())
      run(tenant)
      Ash.destroy!(Ash.get!(app.__struct__, app.id, sys(tenant)), sys(tenant))
      assert rows(tenant, SalesEngagement) == []

      MetriOwl.Fixtures.app_fixture(tenant, %{
        google_package_name: package(),
        google_play_connection_id: reload_connection_id(tenant)
      })

      requests()
      run(tenant)
      assert tenant |> rows(SalesEngagement) |> length() == 17
    end

    defp reload_connection_id(tenant), do: tenant |> rows(SalesSource) |> hd() |> Map.fetch!(:google_play_connection_id)

    test "a resync re-imports the months of the range even when Google's file did not change",
         %{tenant: tenant, source: source} do
      admin = actor(tenant, TestTenants.admin(tenant))
      stub_bucket(full_bucket())
      run(tenant)
      requests()
      assert %{sources: [%{fetched: 0}]} = run(tenant)

      assert :ok = Sources.request_resync(admin, source.id, ~D[2026-10-05], ~D[2026-10-20])
      assert_enqueued(worker: SalesSync, args: %{tenant_id: tenant.id})
      requests()
      assert %{sources: [%{fetched: 4}]} = run(tenant, force: true)

      assert Enum.sort(downloads(requests())) ==
               Enum.sort([
                 sales_name(@oct),
                 earnings_name(@oct),
                 installs_name(@oct, "overview"),
                 installs_name(@oct, "country")
               ])
    end
  end

  describe "requests of an admin" do
    test "a request makes the next pass a forced one and is cleared by its success", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket())
      run(tenant)

      [failed | _] = rows(tenant, SalesImport)
      later = DateTime.add(DateTime.utc_now(), 3600, :second)
      update!(tenant, failed, %{status: "pending", checksum: nil, next_attempt_at: later})
      requests()

      run(tenant)
      assert downloads(requests()) == []

      update!(tenant, source, %{resync_requested_at: DateTime.utc_now()})
      assert %{sources: [%{requested_again?: false}]} = run(tenant)
      assert [_] = downloads(requests())
      assert reload(tenant, source).resync_requested_at == nil
    end
  end

  describe "worker and follow-up steps" do
    test "the worker runs a Google pass and the analysis steps once for the tenant", %{tenant: tenant, source: source} do
      stub_bucket(full_bucket())

      assert :ok = perform_job(SalesSync, %{"tenant_id" => tenant.id})
      assert reload(tenant, source).sales_synced_through

      # the follow-up steps (insights, reports, alerts, report delivery) ran without raising for a Google-only tenant
      assert reload(tenant, source).status in ["ok", "backfilling"]
    end

    test "a tenant with an Apple and a Google source syncs both and runs the follow-up once", %{tenant: tenant} do
      apple = MetriOwl.SalesAppleFixtures.setup_source(tenant)
      stub_bucket(full_bucket())
      assert %{sources: summaries} = Sync.pass(tenant.id, today: @today)
      assert length(summaries) == 2
      assert apple.source.id in Enum.map(summaries, & &1.source_id)
    end
  end
end
