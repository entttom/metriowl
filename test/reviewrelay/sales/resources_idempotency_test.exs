defmodule ReviewRelay.Sales.ResourcesIdempotencyTest do
  @moduledoc "Upsert actions make importers idempotent; validations keep the tables clean."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{SalesAlertRule, SalesDaily, SalesFact, SalesImport, SalesInsight, SalesReport, SalesSource}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), source: source_fixture(tenant), sys: sys(tenant)}
  end

  defp upsert(resource, params, sys) do
    resource |> Ash.Changeset.for_create(:upsert, params, sys) |> Ash.create!()
  end

  defp count(resource, sys), do: resource |> Ash.read!(sys) |> length()

  describe "upserts" do
    test "writing a fact twice with the same row_key keeps one row and updates its values", ctx do
      import = import_fixture(ctx.tenant, ctx.source)

      params = %{
        source_id: ctx.source.id,
        import_id: import.id,
        app_id: ctx.app.id,
        report_date: ~D[2026-01-05],
        sku: "A",
        units: 1,
        developer_proceeds: Decimal.new("0.70"),
        row_key: "same-key"
      }

      first = upsert(SalesFact, params, ctx.sys)
      second = upsert(SalesFact, %{params | units: 5}, ctx.sys)

      assert first.id == second.id
      assert count(SalesFact, ctx.sys) == 1
      assert [%{units: 5}] = Ash.read!(SalesFact, ctx.sys)
    end

    test "the same row_key may exist for two different sources", ctx do
      other = source_fixture(ctx.tenant)
      import_a = import_fixture(ctx.tenant, ctx.source)
      import_b = import_fixture(ctx.tenant, other)
      base = %{report_date: ~D[2026-01-05], sku: "A", units: 1, row_key: "k"}

      upsert(SalesFact, Map.merge(base, %{source_id: ctx.source.id, import_id: import_a.id}), ctx.sys)
      upsert(SalesFact, Map.merge(base, %{source_id: other.id, import_id: import_b.id}), ctx.sys)
      assert count(SalesFact, ctx.sys) == 2
    end

    test "bulk upsert of overlapping batches does not duplicate rows", ctx do
      import = import_fixture(ctx.tenant, ctx.source)

      rows = fn range ->
        for i <- range,
            do: %{
              source_id: ctx.source.id,
              import_id: import.id,
              report_date: ~D[2026-01-05],
              sku: "S#{i}",
              units: i,
              row_key: "bulk-#{i}"
            }
      end

      for range <- [1..5, 3..8] do
        result = Ash.bulk_create(rows.(range), SalesFact, :upsert, Keyword.merge(ctx.sys, return_errors?: true))
        assert result.status == :success
      end

      assert count(SalesFact, ctx.sys) == 8
    end

    test "an import is identified by source, kind, frequency, period and discriminator", ctx do
      params = %{
        source_id: ctx.source.id,
        kind: "finance",
        frequency: "MONTHLY",
        period_start: ~D[2026-01-01],
        period_end: ~D[2026-01-31],
        discriminator: "ZZ"
      }

      first = upsert(SalesImport, Map.put(params, :status, "pending"), ctx.sys)
      second = upsert(SalesImport, Map.merge(params, %{status: "complete", revision: 2, row_count: 12}), ctx.sys)
      other_region = upsert(SalesImport, Map.put(params, :discriminator, "EU"), ctx.sys)

      assert first.id == second.id
      assert second.status == "complete" and second.revision == 2
      refute other_region.id == first.id
    end

    test "daily aggregates are unique per source, app, day, country, platform, kind and currency", ctx do
      params = %{
        source_id: ctx.source.id,
        app_id: ctx.app.id,
        report_date: ~D[2026-01-05],
        country_code: "DE",
        platform: "ios",
        kind: "download",
        proceeds_currency: "EUR",
        units: 1,
        proceeds: Decimal.new("1")
      }

      upsert(SalesDaily, params, ctx.sys)
      upsert(SalesDaily, %{params | units: 9}, ctx.sys)
      upsert(SalesDaily, %{params | proceeds_currency: "USD"}, ctx.sys)

      assert count(SalesDaily, ctx.sys) == 2
    end

    test "re-detecting an insight updates the figures but keeps state, notification and AI text", ctx do
      first = insight_fixture(ctx.tenant, ctx.app, %{insight_key: "k1"})

      first
      |> Ash.Changeset.for_update(
        :update,
        %{state: "acknowledged", notified_at: DateTime.utc_now(), ai_summary: "text"},
        ctx.sys
      )
      |> Ash.update!()

      again =
        upsert(
          SalesInsight,
          %{
            insight_key: "k1",
            app_id: ctx.app.id,
            kind: "downloads_drop",
            period_start: ~D[2026-02-01],
            period_end: ~D[2026-02-08],
            observed_value: Decimal.new("70"),
            state: "open",
            sample_size: 300
          },
          ctx.sys
        )

      assert again.id == first.id
      assert count(SalesInsight, ctx.sys) == 1
      assert again.sample_size == 300
      assert again.period_end == ~D[2026-02-08]
      assert again.state == "acknowledged"
      assert again.ai_summary == "text"
      assert %DateTime{} = again.notified_at
    end

    test "alert rules and reports with an empty app (workspace-wide) are unique too", ctx do
      upsert(SalesAlertRule, %{kind: "revenue_drop", app_id: nil, threshold_pct: Decimal.new("20")}, ctx.sys)
      upsert(SalesAlertRule, %{kind: "revenue_drop", app_id: nil, threshold_pct: Decimal.new("35")}, ctx.sys)
      upsert(SalesAlertRule, %{kind: "revenue_drop", app_id: ctx.app.id}, ctx.sys)
      assert count(SalesAlertRule, ctx.sys) == 2

      report = %{kind: "weekly", period_start: ~D[2026-02-02], period_end: ~D[2026-02-08], app_id: nil}
      upsert(SalesReport, report, ctx.sys)
      upsert(SalesReport, Map.put(report, :summary_text, "neu"), ctx.sys)
      assert [%{summary_text: "neu"}] = Ash.read!(SalesReport, ctx.sys)
    end

    test "two sources without a vendor number (demo) do not collide", ctx do
      attrs = %{demo: true, vendor_number: nil, name: "Demo"}
      source_fixture(ctx.tenant, attrs)
      source_fixture(ctx.tenant, attrs)
      assert count(SalesSource, ctx.sys) == 3
    end

    test "the same store and vendor number cannot be connected twice", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               SalesSource
               |> Ash.Changeset.for_create(
                 :create,
                 %{name: "Dup", vendor_number: ctx.source.vendor_number},
                 ctx.sys
               )
               |> Ash.create()
    end
  end

  describe "validations" do
    test "a vendor number must be digits only", ctx do
      for bad <- ["12ab5678", "12 34", "", "1234-5678"] do
        assert {:error, %Ash.Error.Invalid{}} =
                 SalesSource
                 |> Ash.Changeset.for_create(:create, %{name: "S", vendor_number: bad}, ctx.sys)
                 |> Ash.create()
      end
    end

    test "a real source needs a vendor number, a demo source does not", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               SalesSource |> Ash.Changeset.for_create(:create, %{name: "S"}, ctx.sys) |> Ash.create()

      assert {:ok, _} =
               SalesSource |> Ash.Changeset.for_create(:create, %{name: "S", demo: true}, ctx.sys) |> Ash.create()
    end

    test "enumerated columns reject unknown values", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               SalesSource
               |> Ash.Changeset.for_create(:create, %{name: "S", vendor_number: "123", status: "weird"}, ctx.sys)
               |> Ash.create()

      assert_raise Ash.Error.Invalid, fn -> insight_fixture(ctx.tenant, ctx.app, %{severity: "huge"}) end
      assert_raise Ash.Error.Invalid, fn -> fact_fixture(ctx.tenant, ctx.source, ctx.app, %{platform: "amiga"}) end
      assert_raise Ash.Error.Invalid, fn -> fact_fixture(ctx.tenant, ctx.source, ctx.app, %{product_kind: "gift"}) end
    end

    test "money is rounded to four decimal places and stored exactly", ctx do
      fact =
        fact_fixture(ctx.tenant, ctx.source, ctx.app, %{
          developer_proceeds: "0.123456",
          proceeds_total: Decimal.new("1.00005")
        })

      reloaded = Ash.get!(SalesFact, fact.id, ctx.sys)
      assert Decimal.equal?(reloaded.developer_proceeds, "0.1235")
      assert Decimal.equal?(reloaded.proceeds_total, "1.0001")
    end

    test "missing money stays empty instead of becoming zero", ctx do
      fact = fact_fixture(ctx.tenant, ctx.source, ctx.app, %{developer_proceeds: nil, proceeds_total: nil})
      reloaded = Ash.get!(SalesFact, fact.id, ctx.sys)
      assert is_nil(reloaded.developer_proceeds)
      assert is_nil(reloaded.proceeds_total)
    end

    test "tenant options are required (no global reads)" do
      assert_raise Ash.Error.Invalid, fn -> Ash.read!(SalesFact, actor: ReviewRelay.Actor.system()) end
      assert Tenancy.prefix(TestTenants.a().id) =~ "tenant_"
    end
  end
end
