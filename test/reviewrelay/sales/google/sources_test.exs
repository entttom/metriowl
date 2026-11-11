defmodule ReviewRelay.Sales.Google.SourcesTest do
  use ReviewRelay.DataCase, async: false
  use Oban.Testing, repo: ReviewRelay.Repo

  import ReviewRelay.ReviewsFixtures,
    only: [google_connection_fixture: 1, google_connection_fixture: 2, audit_exists?: 3]

  import ReviewRelay.SalesGoogleFixtures

  require Ash.Query

  alias ReviewRelay.Sales.Google.Client
  alias ReviewRelay.Sales.{SalesFact, SalesImport, SalesSource, Sources, Sync}
  alias ReviewRelay.{SalesFixtures, UserError}
  alias ReviewRelay.Workers.SalesSync

  @bucket "pubsite_prod_rev_01234567890987654321"

  setup do
    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    connection = google_connection_fixture(tenant)
    on_exit(fn -> Client.invalidate_token(Client.ctx(tenant.id, connection, @bucket)) end)
    %{tenant: tenant, admin: admin, connection: connection}
  end

  defp sys(tenant), do: ReviewRelay.Tenancy.system_opts(tenant.id)
  defp rows(tenant, resource), do: Ash.read!(resource, sys(tenant))

  defp connect(admin, connection, attrs \\ %{}),
    do:
      Sources.connect(
        admin,
        Map.merge(%{store: "google_play", google_play_connection_id: connection.id, gcs_bucket: @bucket}, attrs)
      )

  describe "connect/2" do
    test "creates a source with defaults, audits it with the store and queues a first sync",
         %{tenant: tenant, admin: admin, connection: connection} do
      assert {:ok, source} = connect(admin, connection)
      assert source.store == "google_play" and source.status == "new" and source.gcs_bucket == @bucket

      assert source.google_play_connection_id == connection.id and is_nil(source.vendor_number) and
               is_nil(source.connection_id)

      assert source.name == "#{connection.name} (#{@bucket})"
      assert source.enabled and source.sales_enabled and source.finance_enabled and source.analytics_enabled
      refute source.subscriptions_enabled or source.demo
      assert source.history_from == Date.utc_today() |> Date.shift(month: -24) |> Date.beginning_of_month()
      assert source.capabilities == %{} and source.last_error == nil

      assert audit_exists?(tenant, "sales.source_connected", source.id)

      entry =
        ReviewRelay.Accounts.AuditLog
        |> Ash.Query.filter(event == "sales.source_connected" and entity_id == ^source.id)
        |> Ash.read_one!(sys(tenant))

      assert inspect(entry.detail) =~ "google_play" and inspect(entry.detail) =~ @bucket
      refute inspect(entry) =~ "PRIVATE"
      assert_enqueued(worker: SalesSync, args: %{tenant_id: tenant.id})
      refute inspect(source) =~ "PRIVATE"
    end

    test "a pasted gs:// path is normalised; name, flags and history_from are honoured",
         %{admin: admin, connection: connection} do
      assert {:ok, source} =
               connect(admin, connection, %{
                 gcs_bucket: " gs://#{@bucket}/stats/installs/ ",
                 name: "  Play  ",
                 finance_enabled: false,
                 history_from: "2025-01-15"
               })

      assert source.gcs_bucket == @bucket and source.name == "Play" and not source.finance_enabled
      assert source.history_from == ~D[2025-01-15]
    end

    test "validates connection, bucket, uniqueness and dates", %{tenant: tenant, admin: admin, connection: connection} do
      assert {:error, %UserError{en: "Please choose a Google Play connection."}} =
               Sources.connect(admin, %{store: "google_play", gcs_bucket: @bucket})

      assert {:error, %UserError{en: "The Google Play connection was not found."}} =
               connect(admin, %{id: "missing"})

      for bucket <- [nil, "", "x", "a b", "gs://", "bad!bucket", "../x"] do
        assert {:error, %UserError{en: "Invalid bucket ID" <> _}} = connect(admin, connection, %{gcs_bucket: bucket})
      end

      assert {:error, %UserError{en: "The start date must not be in the future."}} =
               connect(admin, connection, %{history_from: Date.add(Date.utc_today(), 3)})

      assert {:error, %UserError{en: "Invalid start date."}} = connect(admin, connection, %{history_from: "garbage"})

      disabled = google_connection_fixture(tenant, %{enabled: false})
      assert {:error, %UserError{en: "The Google Play connection is disabled."}} = connect(admin, disabled)

      assert {:ok, _} = connect(admin, connection)

      assert {:error, %UserError{en: "This bucket is already connected."}} =
               connect(admin, connection, %{gcs_bucket: String.upcase(@bucket)})

      assert length(rows(tenant, SalesSource)) == 1
    end

    test "an App Store Connect connection is not a Google connection", %{tenant: tenant, admin: admin} do
      asc = ReviewRelay.ReviewsFixtures.asc_connection_fixture(tenant)

      assert {:error, %UserError{}} =
               Sources.connect(admin, %{store: "google_play", google_play_connection_id: asc.id, gcs_bucket: @bucket})
    end

    test "only administrators; demo mode refuses", %{tenant: tenant, admin: admin, connection: connection} do
      for role <- ["editor", "viewer"] do
        assert {:error, %UserError{}} = connect(SalesFixtures.actor_for(tenant, role), connection)
      end

      Application.put_env(:reviewrelay, :demo_mode, true)
      on_exit(fn -> Application.delete_env(:reviewrelay, :demo_mode) end)
      assert {:error, %UserError{en: "The demo does not send requests to Google."}} = connect(admin, connection)
    end
  end

  describe "update, disconnect, purge" do
    setup %{admin: admin, connection: connection} do
      {:ok, source} = connect(admin, connection)
      %{source: source}
    end

    test "toggles, name and bucket change are validated and audited; Apple fields are ignored",
         %{tenant: tenant, admin: admin, source: source, connection: connection} do
      assert {:ok, updated} =
               Sources.update(admin, source.id, %{
                 analytics_enabled: false,
                 name: "Renamed",
                 vendor_number: "1234",
                 connection_id: "x"
               })

      assert updated.name == "Renamed" and not updated.analytics_enabled
      assert is_nil(updated.vendor_number) and is_nil(updated.connection_id)
      assert audit_exists?(tenant, "sales.source_updated", source.id)

      assert {:ok, moved} = Sources.update(admin, source.id, %{gcs_bucket: "pubsite_prod_rev_999"})
      assert moved.gcs_bucket == "pubsite_prod_rev_999"

      assert {:error, %UserError{en: "Invalid bucket ID" <> _}} =
               Sources.update(admin, source.id, %{gcs_bucket: "no way"})

      {:ok, second} = connect(admin, connection, %{gcs_bucket: "pubsite_prod_rev_555"})

      assert {:error, %UserError{en: "This bucket is already connected."}} =
               Sources.update(admin, second.id, %{gcs_bucket: "pubsite_prod_rev_999"})

      other = google_connection_fixture(tenant)

      assert {:ok, %{google_play_connection_id: id}} =
               Sources.update(admin, source.id, %{google_play_connection_id: other.id})

      assert id == other.id
    end

    test "disabling pauses; disconnect keeps the data and nilifies the connection; purge deletes everything",
         %{tenant: tenant, admin: admin, source: source} do
      %{app: _} = Map.new(app: ReviewRelay.Fixtures.app_fixture(tenant, %{google_package_name: package()}))
      {:ok, paused} = Sources.update(admin, source.id, %{enabled: false})
      assert paused.status == "paused"
      {:ok, resumed} = Sources.update(admin, source.id, %{enabled: true})
      assert resumed.status == "new"

      db_source = Ash.get!(SalesSource, source.id, sys(tenant))

      SalesFixtures.import_fixture(tenant, db_source, %{
        kind: "google_sales",
        frequency: "MONTHLY",
        discriminator: "a.zip"
      })

      assert :ok = Sources.disconnect(admin, source.id)
      assert {:ok, %{status: "disconnected", google_play_connection_id: nil}} = Sources.get(admin, source.id)
      assert audit_exists?(tenant, "sales.source_disconnected", source.id)
      assert length(rows(tenant, SalesImport)) == 1

      assert :ok = Sources.purge(admin, source.id)
      assert rows(tenant, SalesSource) == [] and rows(tenant, SalesImport) == []
      assert audit_exists?(tenant, "sales.source_purged", source.id)
    end

    test "deleting the Google connection keeps the source and its data (foreign key nilified)",
         %{tenant: tenant, source: source, connection: connection} do
      Ash.destroy!(Ash.get!(connection.__struct__, connection.id, sys(tenant)), sys(tenant))
      assert %{google_play_connection_id: nil, gcs_bucket: @bucket} = Ash.get!(SalesSource, source.id, sys(tenant))
    end
  end

  describe "check_access/2" do
    setup %{admin: admin, connection: connection} do
      {:ok, source} = connect(admin, connection)
      %{source: source}
    end

    test "reports ok, empty and forbidden per report type, stores them and audits; read only", %{
      tenant: tenant,
      admin: admin,
      source: source
    } do
      bucket = start_bucket(%{sales_name(~D[2026-10-01]) => "x"})

      stub_bucket(bucket,
        fail: fn
          %{kind: :list, prefix: "earnings/"} -> {:status, 403}
          _ -> nil
        end
      )

      assert {:ok, %{"sales" => "ok", "finance" => "forbidden", "analytics" => "empty", "checked_at" => _}} =
               Sources.check_access(admin, source.id)

      requests = requests()

      assert Enum.all?(
               requests,
               &(&1.method in ["GET", "POST"] and &1.host in ["oauth2.googleapis.com", "storage.googleapis.com"])
             )

      assert Enum.filter(requests, &(&1.kind == :list)) |> Enum.map(& &1.prefix) == [
               "sales/",
               "earnings/",
               "stats/installs/"
             ]

      assert Enum.all?(requests, &(&1.kind in [:token, :list]))

      {:ok, reloaded} = Sources.get(admin, source.id)
      assert reloaded.status == "attention" and reloaded.last_error_code == :gp_forbidden
      assert reloaded.capabilities["finance"] == "forbidden"
      assert Sources.error_message(reloaded.last_error_code, "de") =~ "Berechtigung"
      assert audit_exists?(tenant, "sales.access_checked", source.id)

      # permission granted in the Play Console: the next check clears the warning
      stub_bucket(bucket)
      assert {:ok, %{"finance" => "empty"}} = Sources.check_access(admin, source.id)
      assert {:ok, %{status: "new", last_error: nil}} = Sources.get(admin, source.id)
    end

    test "a forbidden report type that is switched off does not raise attention", %{admin: admin, source: source} do
      Sources.update(admin, source.id, %{finance_enabled: false})

      stub_bucket(start_bucket(),
        fail: fn
          %{kind: :list, prefix: "earnings/"} -> {:status, 403}
          _ -> nil
        end
      )

      assert {:ok, %{"finance" => "forbidden"}} = Sources.check_access(admin, source.id)
      assert {:ok, %{last_error: nil}} = Sources.get(admin, source.id)
    end

    test "bucket not found, bad credentials and rate limits are friendly errors", %{admin: admin, source: source} do
      stub_bucket(start_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 404}
          _ -> nil
        end
      )

      assert {:error, %UserError{de: de, en: en}} = Sources.check_access(admin, source.id)
      assert de =~ "Bucket" and en =~ "bucket was not found"
      assert {:ok, %{status: "attention", last_error_code: :gp_bucket_missing}} = Sources.get(admin, source.id)

      stub_bucket(start_bucket(),
        fail: fn
          %{kind: :list} -> {:status, 429, [{"retry-after", "300"}]}
          _ -> nil
        end
      )

      assert {:error, %UserError{}} = Sources.check_access(admin, source.id)
      assert {:ok, %{rate_limited_until: %DateTime{}}} = Sources.get(admin, source.id)
    end

    test "demo sources answer without a request", %{tenant: tenant, admin: admin, source: source} do
      source
      |> then(&Ash.get!(SalesSource, &1.id, sys(tenant)))
      |> Ash.Changeset.for_update(:update, %{demo: true})
      |> Ash.update!(sys(tenant))

      stub_bucket(start_bucket())
      assert {:ok, %{"sales" => "ok", "finance" => "ok"}} = Sources.check_access(admin, source.id)
      assert requests() == []
    end
  end

  describe "status/1, resync, analytics" do
    test "status shows months instead of daily gaps; analytics requests do not apply", %{
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      %{source: source} = setup_source(tenant, %{history_from: ~D[2026-08-01]})

      SalesFixtures.import_fixture(tenant, source, %{
        kind: "google_sales",
        frequency: "MONTHLY",
        period_start: ~D[2026-08-01],
        period_end: ~D[2026-08-31],
        discriminator: "a"
      })

      SalesFixtures.import_fixture(tenant, source, %{
        kind: "google_sales",
        frequency: "MONTHLY",
        period_start: ~D[2026-10-01],
        period_end: ~D[2026-10-31],
        discriminator: "b"
      })

      SalesFixtures.import_fixture(tenant, source, %{
        kind: "google_earnings",
        frequency: "MONTHLY",
        period_start: ~D[2026-09-01],
        period_end: ~D[2026-09-30],
        discriminator: "c",
        status: "error"
      })

      assert [
               %{
                 gaps: [],
                 pending_imports: 1,
                 google: google,
                 freshness: %{state: state},
                 source: %{store: "google_play"}
               }
             ] = Sources.status(admin)

      assert state == :never
      assert google.months.sales == [~D[2026-08-01], ~D[2026-10-01]]
      assert google.months.earnings == []
      assert ~D[2026-09-01] in google.missing_months

      assert {:error, %UserError{en: "Google Play needs no analytics request" <> _}} =
               Sources.request_analytics(admin, source.id)

      _ = connection
    end

    test "resync needs a connection and validates the range", %{tenant: tenant, admin: admin} do
      %{source: source} = setup_source(tenant)
      assert :ok = Sources.request_resync(admin, source.id, ~D[2026-10-20], ~D[2026-10-05])

      assert {:error, %UserError{en: "The range is in the future."}} =
               Sources.request_resync(admin, source.id, Date.add(Date.utc_today(), 5), Date.add(Date.utc_today(), 9))

      assert {:error, %UserError{en: "Invalid date range."}} = Sources.request_resync(admin, source.id, "x", "y")

      source
      |> then(&Ash.get!(SalesSource, &1.id, sys(tenant)))
      |> Ash.Changeset.for_update(:update, %{google_play_connection_id: nil})
      |> Ash.update!(sys(tenant))

      assert {:error, %UserError{en: "The data source no longer has a Google Play connection."}} =
               Sources.request_resync(admin, source.id, ~D[2026-10-05], ~D[2026-10-06])
    end
  end

  describe "sync lock and isolation" do
    test "two tenants: a Google source and its data are invisible and untouchable from the other tenant" do
      a = TestTenants.a()
      b = TestTenants.b()
      admin_a = actor(a, TestTenants.admin(a))
      admin_b = actor(b, TestTenants.admin(b))
      %{source: source} = setup_source(a)

      assert [%{id: id}] = Sources.list(admin_a)
      assert id == source.id
      assert Sources.list(admin_b) == []
      assert {:error, %UserError{en: "Data source not found"}} = Sources.get(admin_b, source.id)
      assert {:error, _} = Sources.update(admin_b, source.id, %{name: "x"})
      assert {:error, _} = Sources.check_access(admin_b, source.id)
      assert {:error, _} = Sources.purge(admin_b, source.id)
      assert {:error, _} = Sources.request_resync(admin_b, source.id, ~D[2026-10-01], ~D[2026-10-02])

      # a connection of tenant A cannot be used for a source of tenant B (a second `setup_source(a)` would give a
      # second app the same package name, which `apps_google_package_name_unique` forbids)
      conn_a = google_connection_fixture(a)

      assert {:error, %UserError{}} =
               Sources.connect(admin_b, %{
                 store: "google_play",
                 google_play_connection_id: conn_a.id,
                 gcs_bucket: @bucket
               })

      stub_bucket(start_bucket(%{sales_name(~D[2026-10-01]) => zip("r.csv", sales_csv([sales_row(~D[2026-10-10])]))}))
      Sync.pass(a.id, today: ~D[2026-11-04], skip_analysis: true)
      assert length(rows(a, SalesFact)) == 1
      assert rows(b, SalesFact) == []
      assert Sync.pass(b.id, today: ~D[2026-11-04], skip_analysis: true).sources == []
    end
  end
end
