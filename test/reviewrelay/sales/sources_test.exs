defmodule ReviewRelay.Sales.SourcesTest do
  use ReviewRelay.DataCase, async: false
  use Oban.Testing, repo: ReviewRelay.Repo

  require Ash.Query

  import ReviewRelay.ReviewsFixtures, only: [asc_connection_fixture: 1, asc_connection_fixture: 2, audit_exists?: 3]
  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.Sales.{
    Filters,
    Importer,
    SalesDaily,
    SalesFact,
    SalesImport,
    SalesProduct,
    SalesSource,
    Sources,
    Sync
  }

  alias ReviewRelay.{SalesFixtures, UserError}
  alias ReviewRelay.Workers.SalesSync

  setup do
    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    connection = asc_connection_fixture(tenant)
    ReviewRelay.Sales.Apple.Client.reset_rate()
    %{tenant: tenant, admin: admin, connection: connection, today: Filters.pacific_today()}
  end

  defp sys(tenant), do: ReviewRelay.Tenancy.system_opts(tenant.id)
  defp rows(tenant, resource), do: Ash.read!(resource, sys(tenant))

  defp connect!(admin, connection, attrs \\ %{}),
    do: elem(Sources.connect(admin, Map.merge(%{connection_id: connection.id, vendor_number: "88123456"}, attrs)), 1)

  describe "connect/2" do
    test "creates a new source with defaults, audits it and queues a first sync", %{
      tenant: tenant,
      admin: admin,
      connection: connection,
      today: today
    } do
      assert {:ok, source} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: " 88123456 "})
      assert source.status == "new" and source.vendor_number == "88123456" and source.store == "apple"
      assert source.name == "#{connection.name} (88123456)"
      assert source.history_from == Date.add(today, -364)
      assert source.enabled and source.sales_enabled and source.subscriptions_enabled
      refute source.finance_enabled or source.analytics_enabled or source.demo
      assert source.capabilities == %{} and source.analytics == %{} and source.last_error == nil
      assert audit_exists?(tenant, "sales.source_connected", source.id)
      assert_enqueued(worker: SalesSync, args: %{tenant_id: tenant.id})
      refute inspect(source) =~ "PRIVATE"
    end

    test "honours name, flags and history_from; clamps what Apple no longer keeps", %{
      admin: admin,
      connection: connection,
      today: today
    } do
      from = Date.add(today, -30)

      assert {:ok, source} =
               Sources.connect(admin, %{
                 connection_id: connection.id,
                 vendor_number: "88000001",
                 name: "  Main  ",
                 finance_enabled: true,
                 subscriptions_enabled: false,
                 history_from: Date.to_iso8601(from)
               })

      assert source.name == "Main" and source.finance_enabled and not source.subscriptions_enabled and
               source.history_from == from

      assert {:ok, old} =
               Sources.connect(admin, %{
                 connection_id: connection.id,
                 vendor_number: "88000002",
                 history_from: ~D[2020-01-01]
               })

      assert old.history_from == Date.add(today, -364)
    end

    test "validates connection, vendor number, uniqueness and dates", %{
      admin: admin,
      connection: connection,
      today: today,
      tenant: tenant
    } do
      assert {:error, %UserError{}} = Sources.connect(admin, %{vendor_number: "1234"})
      assert {:error, %UserError{}} = Sources.connect(admin, %{connection_id: "missing", vendor_number: "1234"})

      assert {:error, %UserError{en: en}} =
               Sources.connect(admin, %{connection_id: connection.id, vendor_number: "12ab"})

      assert en =~ "digits only"
      assert {:error, %UserError{}} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: ""})

      assert {:error, %UserError{en: "The start date must not be in the future."}} =
               Sources.connect(admin, %{
                 connection_id: connection.id,
                 vendor_number: "1234",
                 history_from: Date.add(today, 3)
               })

      assert {:error, %UserError{}} =
               Sources.connect(admin, %{connection_id: connection.id, vendor_number: "1234", history_from: "garbage"})

      disabled = asc_connection_fixture(tenant, %{enabled: false})

      assert {:error, %UserError{en: "The App Store Connect connection is disabled."}} =
               Sources.connect(admin, %{connection_id: disabled.id, vendor_number: "1234"})

      assert {:ok, _} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: "88123456"})

      assert {:error, %UserError{en: "This vendor number is already connected."}} =
               Sources.connect(admin, %{connection_id: connection.id, vendor_number: "88123456"})

      assert length(rows(tenant, SalesSource)) == 1
    end

    test "only tenant administrators may manage sources; string keys are accepted", %{
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      for role <- ["editor", "viewer"] do
        actor = SalesFixtures.actor_for(tenant, role)
        assert {:error, %UserError{}} = Sources.connect(actor, %{connection_id: connection.id, vendor_number: "1234"})
        assert Sources.list(actor) == [] and Sources.status(actor) == []
      end

      assert {:ok, source} = Sources.connect(admin, %{"connection_id" => connection.id, "vendor_number" => "5555"})
      editor = SalesFixtures.actor_for(tenant, "editor")
      assert {:error, %UserError{en: "Data source not found"}} = Sources.get(editor, source.id)
      assert {:error, %UserError{}} = Sources.update(editor, source.id, %{name: "x"})
      assert {:error, %UserError{}} = Sources.disconnect(editor, source.id)
      assert {:error, %UserError{}} = Sources.purge(editor, source.id)
      assert {:error, %UserError{}} = Sources.check_access(editor, source.id)
      assert {:error, %UserError{}} = Sources.request_resync(editor, source.id, Date.utc_today(), Date.utc_today())
      assert {:error, %UserError{}} = Sources.request_analytics(editor, source.id)
      assert {:ok, %{name: name}} = Sources.get(admin, source.id)
      assert name =~ "5555"
    end

    test "the same vendor number may exist in two tenants; a connection of another tenant is unknown", %{
      admin: admin,
      connection: connection
    } do
      other = TestTenants.b()
      other_admin = actor(other, TestTenants.admin(other))
      other_connection = asc_connection_fixture(other)

      assert {:ok, mine} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: "999999"})

      assert {:ok, theirs} =
               Sources.connect(other_admin, %{connection_id: other_connection.id, vendor_number: "999999"})

      assert {:error, %UserError{en: "The App Store Connect connection was not found."}} =
               Sources.connect(admin, %{connection_id: other_connection.id, vendor_number: "777777"})

      assert Enum.map(Sources.list(admin), & &1.id) == [mine.id]
      assert Enum.map(Sources.list(other_admin), & &1.id) == [theirs.id]
      assert {:error, _} = Sources.get(admin, theirs.id)
      assert {:error, _} = Sources.update(admin, theirs.id, %{name: "hijack"})
      assert {:error, _} = Sources.purge(admin, theirs.id)
      assert {:ok, %{name: name}} = Sources.get(other_admin, theirs.id)
      refute name == "hijack"
    end

    test "demo mode refuses new sources", %{admin: admin, connection: connection} do
      Application.put_env(:reviewrelay, :demo_mode, true)
      on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, false) end)

      assert {:error, %UserError{en: "The demo does not send requests to Apple."}} =
               Sources.connect(admin, %{connection_id: connection.id, vendor_number: "1234"})
    end
  end

  describe "update/3" do
    setup %{admin: admin, connection: connection} do
      %{source: connect!(admin, connection)}
    end

    test "changes name and switches, audits what changed, a no-op is not audited", %{
      tenant: tenant,
      admin: admin,
      source: source
    } do
      assert {:ok, updated} =
               Sources.update(admin, source.id, %{
                 name: "Renamed",
                 finance_enabled: true,
                 subscriptions_enabled: false,
                 vendor_number: "1",
                 unknown: 1
               })

      assert updated.name == "Renamed" and updated.finance_enabled and not updated.subscriptions_enabled
      assert updated.vendor_number == "88123456"
      assert audit_exists?(tenant, "sales.source_updated", source.id)
      before = Enum.count(rows(tenant, ReviewRelay.Accounts.AuditLog), &(&1.event == "sales.source_updated"))
      assert {:ok, _} = Sources.update(admin, source.id, %{name: "Renamed"})
      assert Enum.count(rows(tenant, ReviewRelay.Accounts.AuditLog), &(&1.event == "sales.source_updated")) == before
    end

    test "disabling pauses, enabling resumes; history_from and name are validated", %{
      admin: admin,
      source: source,
      today: today
    } do
      assert {:ok, %{status: "paused", enabled: false}} = Sources.update(admin, source.id, %{enabled: false})
      assert {:ok, %{status: "new", enabled: true}} = Sources.update(admin, source.id, %{enabled: "true"})
      assert {:error, %UserError{}} = Sources.update(admin, source.id, %{name: "   "})
      assert {:error, %UserError{}} = Sources.update(admin, source.id, %{history_from: Date.add(today, 1)})
      assert {:ok, %{history_from: from}} = Sources.update(admin, source.id, %{history_from: Date.add(today, -7)})
      assert from == Date.add(today, -7)
      assert {:error, %UserError{}} = Sources.update(admin, "unknown", %{name: "x"})
    end

    test "a disconnected source can be attached to a connection again", %{tenant: tenant, admin: admin, source: source} do
      assert :ok = Sources.disconnect(admin, source.id)
      assert {:ok, %{status: "disconnected", connection_id: nil}} = Sources.get(admin, source.id)
      other = asc_connection_fixture(tenant)
      assert {:ok, %{status: "new", connection_id: id}} = Sources.update(admin, source.id, %{connection_id: other.id})
      assert id == other.id
    end
  end

  describe "disconnect/2 and purge/2" do
    setup %{tenant: tenant, admin: admin} do
      %{source: source, connection: connection, app: app} = setup_source(tenant)
      day = Date.add(Filters.pacific_today(), -2)
      {:ok, _} = Importer.import_sales(tenant.id, source, day, sales_tsv(sales_day_rows(day)))
      %{source_id: source.id, connection: connection, app: app, admin: admin}
    end

    test "disconnect keeps all data and detaches the connection", %{tenant: tenant, admin: admin, source_id: id} do
      assert :ok = Sources.disconnect(admin, id)
      assert {:ok, %{status: "disconnected", connection_id: nil}} = Sources.get(admin, id)
      assert length(rows(tenant, SalesFact)) == 10
      assert length(rows(tenant, SalesDaily)) == 8
      assert audit_exists?(tenant, "sales.source_disconnected", id)

      stub_apple(fn _ -> flunk("a disconnected source must not be synced") end)
      assert %{sources: [%{status: "disconnected"}]} = Sync.pass(tenant.id, skip_analysis: true)
      assert requests() == []
    end

    test "purge deletes the source and everything imported, audits without secrets", %{
      tenant: tenant,
      admin: admin,
      source_id: id
    } do
      other = SalesFixtures.source_fixture(tenant)
      assert :ok = Sources.purge(admin, id)

      assert Enum.map(rows(tenant, SalesSource), & &1.id) == [other.id]
      for resource <- [SalesDaily, SalesFact, SalesImport, SalesProduct], do: assert(rows(tenant, resource) == [])
      assert audit_exists?(tenant, "sales.source_purged", id)

      audit = tenant |> rows(ReviewRelay.Accounts.AuditLog) |> Enum.find(&(&1.event == "sales.source_purged"))
      refute audit.detail =~ "BEGIN"
      assert {:error, %UserError{}} = Sources.purge(admin, id)
    end

    test "deleting the connection keeps the data and detaches the source (nilify)", %{
      tenant: tenant,
      admin: admin,
      source_id: id,
      connection: connection,
      app: app
    } do
      app |> Ash.Changeset.for_update(:update, %{connection_id: nil}) |> Ash.update!(sys(tenant))
      Ash.destroy!(connection, sys(tenant))
      assert {:ok, %{connection_id: nil}} = Sources.get(admin, id)
      assert length(rows(tenant, SalesFact)) == 10
    end
  end

  describe "check_access/2" do
    setup %{tenant: tenant, admin: admin} do
      %{source: source, connection: connection, app: app} =
        setup_source(tenant, %{finance_enabled: false, status: "new"})

      %{app: app, connection: connection, admin: admin, source_id: source.id}
    end

    test "classifies the report types; a 404 counts as permission granted", %{
      tenant: tenant,
      admin: admin,
      source_id: id
    } do
      stub_apple(fn
        %{path: "/v1/salesReports"} -> {:status, 404}
        %{path: "/v1/financeReports"} -> flunk("finance is not enabled")
        %{path: "/v1/apps/1500000001/analyticsReportRequests"} -> {:json, 200, %{data: []}}
      end)

      assert {:ok, caps} = Sources.check_access(admin, id)

      assert %{
               "sales" => "ok",
               "subscriptions" => "ok",
               "finance" => "unknown",
               "analytics" => "ok",
               "checked_at" => checked
             } = caps

      assert {:ok, _, _} = DateTime.from_iso8601(checked)

      assert [%{query: %{"filter[reportType]" => "SALES"}}, %{path: "/v1/apps/1500000001/analyticsReportRequests"}] =
               requests()

      assert {:ok, %{capabilities: ^caps, status: "new"}} = Sources.get(admin, id)
      assert audit_exists?(tenant, "sales.access_checked", id)
    end

    test "finance is probed only when enabled; 403 means forbidden per report type", %{admin: admin, source_id: id} do
      {:ok, _} = Sources.update(admin, id, %{finance_enabled: true})

      stub_apple(fn
        %{path: "/v1/salesReports"} -> {:report, "Provider\tUnits\n"}
        %{path: "/v1/financeReports"} -> {:status, 403}
        %{path: "/v1/apps/1500000001/analyticsReportRequests"} -> {:status, 403}
      end)

      assert {:ok, %{"sales" => "ok", "finance" => "forbidden", "analytics" => "forbidden"}} =
               Sources.check_access(admin, id)

      assert Enum.any?(requests(), &(&1.path == "/v1/financeReports" and &1.query["filter[regionCode]"] == "ZZ"))
    end

    test "without sales permission the source needs attention; a later ok check recovers it", %{
      admin: admin,
      source_id: id
    } do
      stub_apple(fn
        %{path: "/v1/salesReports"} -> {:status, 403}
        _ -> {:status, 404}
      end)

      assert {:ok, %{"sales" => "forbidden", "subscriptions" => "forbidden"}} = Sources.check_access(admin, id)

      assert {:ok, %{status: "attention", last_error: "forbidden: " <> _, last_error_code: :forbidden}} =
               Sources.get(admin, id)

      stub_apple(fn _ -> {:status, 404} end)
      assert {:ok, %{"sales" => "ok"}} = Sources.check_access(admin, id)
      assert {:ok, %{status: "new", last_error: nil}} = Sources.get(admin, id)
    end

    test "401, 429 and 5xx become friendly errors, never raw text", %{admin: admin, source_id: id} do
      stub_apple(fn _ -> {:raw, 401, "TOKEN LEAK <b>", []} end)
      assert {:error, %UserError{de: de, en: en}} = Sources.check_access(admin, id)
      assert de =~ "abgelehnt" and en =~ "rejected the API key"
      refute en =~ "LEAK"
      assert {:ok, %{status: "attention", last_error_code: :unauthorized}} = Sources.get(admin, id)

      stub_apple(fn _ -> {:status, 429, [{"retry-after", "120"}]} end)
      assert {:error, %UserError{en: "Apple's request limit was reached." <> _}} = Sources.check_access(admin, id)
      assert {:ok, %{rate_limited_until: %DateTime{}}} = Sources.get(admin, id)

      stub_apple(fn
        %{path: "/v1/salesReports"} -> {:status, 503}
        _ -> {:status, 404}
      end)

      assert {:ok, %{"sales" => "unknown"}} = Sources.check_access(admin, id)
    end

    test "a rejected request (vendor number) is reported, with one retry for another report version", %{
      admin: admin,
      source_id: id
    } do
      stub_apple(fn
        %{query: %{"filter[version]" => "1_0"}} ->
          {:json, 400, %{errors: [%{detail: "Version 1_0 is invalid. Latest version is 1_1"}]}}

        %{path: "/v1/salesReports"} ->
          {:status, 404}

        _ ->
          {:status, 404}
      end)

      assert {:ok, %{"sales" => "ok"}} = Sources.check_access(admin, id)

      stub_apple(fn _ -> {:json, 400, %{errors: [%{detail: "Vendor number is invalid"}]}} end)
      assert {:error, %UserError{en: "Apple rejected the request." <> _}} = Sources.check_access(admin, id)
    end

    test "demo sources answer ok without any request; unattached sources cannot be probed", %{
      tenant: tenant,
      admin: admin,
      source_id: id
    } do
      stub_apple(fn _ -> flunk("no request expected") end)
      demo = SalesFixtures.source_fixture(tenant, %{demo: true, vendor_number: nil, name: "Demo"})
      assert {:ok, %{"sales" => "ok", "finance" => "ok"}} = Sources.check_access(admin, demo.id)
      assert requests() == []

      assert :ok = Sources.disconnect(admin, id)

      assert {:error, %UserError{en: "The data source no longer has an App Store Connect connection."}} =
               Sources.check_access(admin, id)
    end
  end

  describe "request_resync/4" do
    setup %{tenant: tenant, admin: admin, today: today} do
      %{source: source} = base = setup_source(tenant, %{history_from: Date.add(today, -10)})
      days = for n <- 2..5, do: Date.add(today, -n)
      for day <- days, do: {:ok, _} = Importer.import_sales(tenant.id, source, day, sales_tsv([sales_row(day)]))
      Map.merge(base, %{admin: admin, days: days})
    end

    test "marks the days pending, queues a forced sync and audits", %{
      tenant: tenant,
      admin: admin,
      source: source,
      today: today
    } do
      assert :ok = Sources.request_resync(admin, source.id, Date.add(today, -4), Date.add(today, -2))
      status = tenant |> rows(SalesImport) |> Map.new(&{Date.diff(today, &1.period_start), &1.status})
      assert %{2 => "pending", 3 => "pending", 4 => "pending", 5 => "complete"} = status
      assert {:ok, %{resync_requested_at: %DateTime{}}} = Sources.get(admin, source.id)
      assert audit_exists?(tenant, "sales.resync_requested", source.id)
      assert_enqueued(worker: SalesSync, args: %{tenant_id: tenant.id, force: true})
    end

    test "re-importing identical data changes nothing, a changed report replaces the day", %{
      tenant: tenant,
      admin: admin,
      source: source,
      today: today
    } do
      day = Date.add(today, -3)
      facts = tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date == day)) |> Enum.map(& &1.id)
      assert :ok = Sources.request_resync(admin, source.id, day, day)

      stub_apple(fn
        %{query: %{"filter[reportDate]" => date}} ->
          if date == Date.to_iso8601(day), do: {:report, sales_tsv([sales_row(day)])}, else: {:status, 404}
      end)

      Sync.pass(tenant.id, skip_analysis: true, force: true)
      assert tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date == day)) |> Enum.map(& &1.id) == facts

      assert tenant |> rows(SalesImport) |> Enum.find(&(&1.period_start == day)) |> Map.take([:status, :revision]) == %{
               status: "complete",
               revision: 1
             }

      assert :ok = Sources.request_resync(admin, source.id, day, day)
      stub_apple(fn _ -> {:report, sales_tsv([sales_row(day, %{"Units" => "7"})])} end)
      Sync.pass(tenant.id, skip_analysis: true, force: true, source_id: source.id)
      assert [%{units: 7}] = tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date == day))

      assert tenant |> rows(SalesImport) |> Enum.find(&(&1.period_start == day)) |> Map.take([:status, :revision]) == %{
               status: "complete",
               revision: 2
             }
    end

    test "not_available days become pending again; the range is validated and clamped", %{
      tenant: tenant,
      admin: admin,
      source: source,
      today: today
    } do
      gone = Date.add(today, -8)
      Importer.mark_not_available(tenant.id, source, Importer.daily_spec("sales", gone), final: true)
      assert :ok = Sources.request_resync(admin, source.id, Date.add(today, -9), Date.add(today, -7))
      assert tenant |> rows(SalesImport) |> Enum.find(&(&1.period_start == gone)) |> Map.fetch!(:status) == "pending"

      assert :ok = Sources.request_resync(admin, source.id, today, Date.add(today, -3))

      assert {:error, %UserError{}} =
               Sources.request_resync(admin, source.id, Date.add(today, -2000), Date.add(today, -1000))

      assert {:error, %UserError{}} = Sources.request_resync(admin, source.id, today, today)
      assert {:error, %UserError{en: "Invalid date range."}} = Sources.request_resync(admin, source.id, "x", today)
    end

    test "unattached sources cannot be resynced", %{admin: admin, source: source, today: today} do
      :ok = Sources.disconnect(admin, source.id)
      assert {:error, %UserError{}} = Sources.request_resync(admin, source.id, Date.add(today, -3), Date.add(today, -2))
      assert {:error, %UserError{}} = Sources.sync_now(admin, source.id)
    end

    test "sync_now queues a forced pass and audits", %{tenant: tenant, admin: admin, source: source} do
      assert :ok = Sources.sync_now(admin, source.id)
      assert audit_exists?(tenant, "sales.sync_requested", source.id)
      assert_enqueued(worker: SalesSync, args: %{tenant_id: tenant.id})
    end
  end

  describe "request_analytics/2" do
    setup %{tenant: tenant, admin: admin} do
      %{source: source, connection: connection, app: app} = setup_source(tenant)

      second =
        ReviewRelay.Fixtures.app_fixture(tenant, %{connection_id: connection.id, apple_id: "1500000002", name: "Zeta"})

      ReviewRelay.Fixtures.app_fixture(tenant, %{connection_id: connection.id, name: "No Apple Id"})
      %{source: source, app: app, second: second, admin: admin}
    end

    test "creates ONGOING requests for the apps with an Apple ID, enables analytics and audits",
         %{tenant: tenant, admin: admin, source: source} do
      stub_apple(fn
        %{method: "GET", path: "/v1/apps/" <> _} ->
          {:json, 200, %{data: []}}

        %{method: "POST", body: %{"data" => %{"relationships" => %{"app" => %{"data" => %{"id" => id}}}}}} ->
          {:json, 201, %{data: %{id: "req-#{id}", attributes: %{accessType: "ONGOING"}}}}
      end)

      assert {:ok, %{apps: 2, created: 2, existing: 0, failed: 0}} = Sources.request_analytics(admin, source.id)
      posts = for %{method: "POST"} = request <- requests(), do: request.body["data"]["attributes"]
      assert posts == [%{"accessType" => "ONGOING"}, %{"accessType" => "ONGOING"}]

      assert {:ok, %{analytics_enabled: true, analytics: analytics, capabilities: %{"analytics" => "ok"}}} =
               Sources.get(admin, source.id)

      assert %{"1500000001" => %{"request_id" => "req-1500000001", "state" => "waiting"}, "1500000002" => %{}} =
               analytics

      assert audit_exists?(tenant, "sales.analytics_requested", source.id)
    end

    test "live requests are left alone, stopped ones are created again, 409 is tolerated", %{
      admin: admin,
      source: source
    } do
      stub_apple(fn
        %{method: "GET", path: "/v1/apps/1500000001/analyticsReportRequests"} ->
          {:json, 200, %{data: [%{id: "live", attributes: %{accessType: "ONGOING", stoppedDueToInactivity: false}}]}}

        %{method: "GET", path: "/v1/apps/1500000002/analyticsReportRequests"} ->
          {:json, 200, %{data: [%{id: "old", attributes: %{accessType: "ONGOING", stoppedDueToInactivity: true}}]}}

        %{method: "POST"} ->
          {:json, 409, %{errors: [%{detail: "STATE_ERROR"}]}}
      end)

      # the stopped request cannot be replaced (409) and nothing else is live: counted as failed
      assert {:ok, %{created: 0, existing: 1, failed: 1}} = Sources.request_analytics(admin, source.id)

      assert {:ok, %{analytics: %{"1500000001" => %{"request_id" => "live"}} = analytics}} =
               Sources.get(admin, source.id)

      refute Map.has_key?(analytics, "1500000002")
    end

    test "a key without the Admin role gets a clear message, the apps are marked needs_admin and analytics stays on",
         %{admin: admin, source: source} do
      stub_apple(fn
        %{method: "GET"} -> {:json, 200, %{data: []}}
        %{method: "POST"} -> {:json, 403, %{errors: [%{detail: "FORBIDDEN_ERROR"}]}}
      end)

      assert {:error, %UserError{de: de, en: en}} = Sources.request_analytics(admin, source.id)
      assert de =~ "Rolle Admin" and en =~ "Admin role"

      # listing works with the key, so analytics is switched on: the sync takes the apps on once a request exists
      assert {:ok, %{analytics_enabled: true, capabilities: %{"analytics" => "ok"}, analytics: analytics}} =
               Sources.get(admin, source.id)

      assert %{"1500000001" => %{"state" => "needs_admin"}, "1500000002" => %{"state" => "needs_admin"}} = analytics
      refute Enum.any?(Map.values(analytics), &Map.has_key?(&1, "request_id"))
      assert Enum.count(requests(), &(&1.method == "POST")) == 2
    end

    test "a key that may not even list requests stops at once and enables nothing", %{admin: admin, source: source} do
      stub_apple(fn _ -> {:json, 403, %{errors: [%{detail: "FORBIDDEN_ERROR"}]}} end)

      assert {:error, %UserError{en: en}} = Sources.request_analytics(admin, source.id)
      assert en =~ "Admin role"

      assert {:ok, %{analytics_enabled: false, capabilities: %{"analytics" => "forbidden"}, analytics: %{}}} =
               Sources.get(admin, source.id)

      assert Enum.count(requests()) == 1
    end

    test "a one-off admin key creates the requests, is never stored and leaves the stored key's state alone", %{
      tenant: tenant,
      admin: admin,
      source: source
    } do
      pem = ReviewRelay.ReviewsFixtures.ec_private_key_pem()
      caps_before = Sources.get(admin, source.id) |> elem(1) |> Map.fetch!(:capabilities)

      stub_apple(fn
        %{method: "GET", path: "/v1/apps/" <> _} ->
          {:json, 200, %{data: []}}

        %{method: "POST", body: %{"data" => %{"relationships" => %{"app" => %{"data" => %{"id" => id}}}}}} ->
          {:json, 201, %{data: %{id: "req-#{id}", attributes: %{accessType: "ONGOING"}}}}
      end)

      key = %{"issuer_id" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1", "key_id" => "ADMIN12345", "private_key" => pem}
      assert {:ok, %{created: 2, apps: 2}} = Sources.request_analytics(admin, source.id, admin_key: key)

      seen = requests()
      assert length(seen) == 4

      for %{auth: "Bearer " <> token} <- seen do
        assert %{"kid" => "ADMIN12345"} = token |> JOSE.JWT.peek_protected() |> JOSE.JWS.to_map() |> elem(1)
        assert %{"iss" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1"} = token |> JOSE.JWT.peek_payload() |> Map.get(:fields)
      end

      assert {:ok, %{analytics_enabled: true, capabilities: caps, analytics: analytics}} = Sources.get(admin, source.id)
      assert caps == caps_before
      assert %{"1500000001" => %{"request_id" => "req-1500000001"}} = analytics

      body = pem |> String.split("\n") |> Enum.at(1)
      record = Ash.get!(ReviewRelay.Sales.SalesSource, source.id, ReviewRelay.Tenancy.system_opts(tenant.id))
      refute inspect(record) =~ body
      refute inspect(record) =~ "ADMIN12345"

      [audit] =
        ReviewRelay.Accounts.AuditLog
        |> Ash.Query.filter(event == "sales.analytics_requested" and entity_id == ^source.id)
        |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

      assert audit.detail =~ "one_off_key"
      refute audit.detail =~ "ADMIN12345" or audit.detail =~ body

      refute Enum.any?(:persistent_term.get(), fn
               {{ReviewRelay.Sales.Apple.Client, :token, _, "one-off-" <> _}, _} -> true
               _ -> false
             end)
    end

    test "a one-off admin key is validated before anything is sent", %{admin: admin, source: source} do
      stub_apple(fn _ -> {:status, 500} end)
      pem = ReviewRelay.ReviewsFixtures.ec_private_key_pem()
      good = %{"issuer_id" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1", "key_id" => "ADMIN12345", "private_key" => pem}

      for {field, value, message} <- [
            {"issuer_id", "nope", "issuer ID"},
            {"key_id", "short", "key ID"},
            {"private_key", "-----BEGIN PRIVATE KEY-----\nxyz\n-----END PRIVATE KEY-----", "private key"},
            {"private_key", String.duplicate("a", 5000), "private key"}
          ] do
        assert {:error, %UserError{en: en}} =
                 Sources.request_analytics(admin, source.id, admin_key: Map.put(good, field, value))

        assert en =~ message
        refute en =~ value
      end

      assert requests() == []
    end

    test "Apple rejecting a one-off admin key says so and changes nothing", %{admin: admin, source: source} do
      stub_apple(fn _ -> {:json, 401, %{errors: [%{detail: "NOT_AUTHORIZED"}]}} end)
      pem = ReviewRelay.ReviewsFixtures.ec_private_key_pem()
      key = %{"issuer_id" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1", "key_id" => "ADMIN12345", "private_key" => pem}

      assert {:error, %UserError{de: de, en: en}} = Sources.request_analytics(admin, source.id, admin_key: key)
      assert en =~ "rejected the admin key" and de =~ "abgelehnt"

      assert {:ok, %{analytics_enabled: false, analytics: %{}, rate_limited_until: nil}} = Sources.get(admin, source.id)
    end

    test "status lists the apps of the connection with the state of their request", %{
      tenant: tenant,
      admin: admin,
      source: source,
      app: app,
      second: second
    } do
      state = %{
        app.apple_id => %{"request_id" => "req-1", "app_id" => app.id, "state" => "active"},
        second.apple_id => %{"app_id" => second.id, "state" => "needs_admin"}
      }

      source
      |> Ash.Changeset.for_update(:update, %{analytics_enabled: true, analytics_json: Jason.encode!(state)})
      |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

      third =
        ReviewRelay.Fixtures.app_fixture(tenant, %{
          connection_id: source.connection_id,
          apple_id: "1500000003",
          name: "Neu"
        })

      assert [%{analytics_apps: apps}] = Sources.status(admin)
      states = Map.new(apps, &{&1.id, &1.state})
      assert states == %{app.id => "active", second.id => "needs_admin", third.id => "pending"}
    end

    test "needs apps with an Apple ID", %{tenant: tenant, admin: admin} do
      empty = asc_connection_fixture(tenant)
      bare = SalesFixtures.source_fixture(tenant, %{connection_id: empty.id, vendor_number: "70000001"})
      ReviewRelay.Fixtures.app_fixture(tenant, %{name: "x", connection_id: empty.id})

      assert {:error, %UserError{en: "No app of the connection has an Apple ID." <> _}} =
               Sources.request_analytics(admin, bare.id)
    end
  end

  describe "status/1" do
    test "reports freshness, gaps, pending imports, last error and the rate limit", %{
      tenant: tenant,
      admin: admin,
      today: today
    } do
      %{source: source} = setup_source(tenant, %{history_from: Date.add(today, -4)})
      assert [%{freshness: %{state: :never, data_through: nil}, gaps: gaps}] = Sources.status(admin)
      assert length(gaps) == 4

      for n <- [1, 2, 4],
          do: Importer.import_sales(tenant.id, source, Date.add(today, -n), sales_tsv([sales_row(Date.add(today, -n))]))

      Importer.mark_not_available(tenant.id, source, Importer.daily_spec("sales", Date.add(today, -3)), final: true)

      Importer.mark_failed(
        tenant.id,
        source,
        Importer.daily_spec("subscription_event", Date.add(today, -1)),
        {:upstream, 500}
      )

      assert [entry] = Sources.status(admin)

      assert entry.freshness == %{
               state: :fresh,
               data_through: Date.add(today, -1),
               days_behind: 0,
               last_success_at: nil
             }

      assert entry.gaps == []
      assert entry.pending_imports == 1
      assert entry.import_counts == %{"complete" => 3, "not_available" => 1, "error" => 1}
      assert entry.rate_limit == %{limited?: false, until: nil}
      assert entry.source.id == source.id and entry.last_error == nil

      source
      |> then(&Ash.get!(SalesSource, &1.id, sys(tenant)))
      |> Ash.Changeset.for_update(:update, %{
        last_error: "forbidden: x",
        rate_limited_until: DateTime.add(DateTime.utc_now(), 600, :second),
        status: "attention"
      })
      |> Ash.update!(sys(tenant))

      assert [%{last_error: "forbidden: x", rate_limit: %{limited?: true}, source: %{last_error_code: :forbidden}}] =
               Sources.status(admin)
    end

    test "an import spanning several days covers all of them, also when it starts before the window", %{
      tenant: tenant,
      admin: admin,
      today: today
    } do
      # e.g. the sample data: one sales import for the whole year (it used to read as "nothing imported", 364 gaps)
      %{source: source} = setup_source(tenant)

      ReviewRelay.SalesFixtures.import_fixture(tenant, source, %{
        kind: "sales",
        period_start: Date.add(today, -365),
        period_end: Date.add(today, -1),
        status: "complete"
      })

      assert [%{freshness: %{state: :fresh, data_through: through}, gaps: []}] = Sources.status(admin)
      assert through == Date.add(today, -1)
    end

    test "old data is stale, paused and disconnected sources say so", %{tenant: tenant, admin: admin, today: today} do
      %{source: source} = setup_source(tenant, %{history_from: Date.add(today, -20)})
      Importer.import_sales(tenant.id, source, Date.add(today, -9), sales_tsv([sales_row(Date.add(today, -9))]))
      assert [%{freshness: %{state: :stale, days_behind: 8}}] = Sources.status(admin)
      {:ok, _} = Sources.update(admin, source.id, %{enabled: false})
      assert [%{freshness: %{state: :paused}}] = Sources.status(admin)
      :ok = Sources.disconnect(admin, source.id)
      assert [%{freshness: %{state: :disconnected}}] = Sources.status(admin)
    end
  end

  describe "error_message/2" do
    test "stable codes map to localised texts" do
      assert Sources.error_message(:forbidden, "de") =~ "Berechtigung"
      assert Sources.error_message(:forbidden, "en") =~ "permission"
      assert Sources.error_message("rate_limited: Apple's ...", "en") =~ "request limit"
      assert Sources.error_message("garbage", "de") =~ "unbekannter Fehler"
      assert Sources.error_message(nil, "en") =~ "unknown error"
      assert Sources.error_message(:no_such_code, "en") =~ "unknown error"

      for code <- ReviewRelay.Sales.Apple.Errors.codes(),
          locale <- ["de", "en"],
          do: assert(Sources.error_message(code, locale) != "")
    end
  end
end
