defmodule ReviewRelay.Sales.Google.SecurityTest do
  @moduledoc """
  Google Play data is financial data (customer billing, earnings) and must stay protected; unknown money is `nil`,
  never zero, in every layer (facts, daily aggregates, KPIs); no secret reaches logs, audit entries, errors or pages.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import ReviewRelay.SalesGoogleFixtures
  import ReviewRelay.SalesFixtures, only: [actor_for: 2, nothing_visible?: 1, read_as: 2, user_with_role: 2]

  alias ReviewRelay.Sales.Google.Client
  alias ReviewRelay.Sales.{Importer, Metrics, SalesDaily, SalesFact, SalesFinanceLine, SalesImport, SalesSource, Sync}
  alias ReviewRelay.{SalesFixtures, SalesIntelFixtures}

  @today ~D[2026-11-04]
  @month ~D[2026-10-01]
  @day ~D[2026-10-15]

  setup do
    tenant = TestTenants.a()
    base = setup_source(tenant)
    Client.invalidate_token(Client.ctx(tenant.id, base.connection, bucket()))

    info = %{kind: "google_sales", month: @month, name: "salesreport_202610.zip", token: "t1", bytes: 1}
    {:ok, _} = Importer.import_google(tenant.id, base.source, info, [sales_csv(sales_day_rows(@day))])

    einfo = %{kind: "google_earnings", month: @month, name: "earnings_202610.zip", token: "e1", bytes: 1}
    {:ok, _} = Importer.import_google(tenant.id, base.source, einfo, [earnings_csv(earnings_month_rows(@day))])

    Map.merge(base, %{
      tenant: tenant,
      admin: actor(tenant, TestTenants.admin(tenant)),
      viewer: actor_for(tenant, "viewer"),
      granted: granted(tenant)
    })
  end

  defp granted(tenant) do
    user = user_with_role(tenant, "viewer")
    SalesFixtures.grant_financial_fixture(tenant, user)
    actor(tenant, user)
  end

  defp forbidden?(value), do: match?(%Ash.ForbiddenField{}, value)

  describe "financial protection" do
    test "customer billing is hidden from non-financial actors; counts stay visible", ctx do
      assert {:ok, facts} = read_as(ctx.viewer, SalesFact)
      assert length(facts) == 6
      assert Enum.all?(facts, &(&1.units in [1, -1] and &1.platform == "android"))
      assert Enum.all?(facts, &(forbidden?(&1.customer_price) and forbidden?(&1.customer_total)))
      assert Enum.all?(facts, &forbidden?(&1.developer_proceeds))

      assert {:ok, days} = read_as(ctx.viewer, SalesDaily)

      assert Enum.all?(
               days,
               &(forbidden?(&1.customer_total) and forbidden?(&1.proceeds) and forbidden?(&1.refund_proceeds))
             )

      assert Enum.sum(Enum.map(days, & &1.transactions)) == 6
    end

    test "financial actors see customer billing; proceeds are nil, not zero", ctx do
      for actor <- [ctx.admin, ctx.granted] do
        assert {:ok, days} = read_as(actor, SalesDaily)
        assert Enum.all?(days, &(is_nil(&1.proceeds) and is_nil(&1.refund_proceeds)))

        assert Enum.any?(
                 days,
                 &(&1.kind == "iap" and &1.customer_currency == "USD" and Decimal.equal?(&1.customer_total, "2.99"))
               )

        assert {:ok, facts} = read_as(actor, SalesFact)
        assert Enum.all?(facts, &(is_nil(&1.developer_proceeds) and is_nil(&1.proceeds_total)))
      end
    end

    test "earnings lines are invisible to everyone without financial access (and to app-restricted financial users)",
         ctx do
      assert {:ok, [_ | _] = lines} = read_as(ctx.admin, SalesFinanceLine)
      assert Enum.all?(lines, &(&1.store == "google_play"))
      assert {:ok, [_ | _]} = read_as(ctx.granted, SalesFinanceLine)
      assert nothing_visible?(read_as(ctx.viewer, SalesFinanceLine))
      assert nothing_visible?(read_as(actor_for(ctx.tenant, "editor"), SalesFinanceLine))

      restricted = SalesFixtures.user_with_role(ctx.tenant, "viewer", apps: [ctx.app])
      SalesFixtures.grant_financial_fixture(ctx.tenant, restricted)
      assert nothing_visible?(read_as(actor(ctx.tenant, restricted), SalesFinanceLine))
    end

    test "tenants never see each other's Google data", ctx do
      other = TestTenants.b()
      %{source: other_source} = setup_source(other)
      info = %{kind: "google_sales", month: @month, name: "salesreport_202610.zip", token: "b1", bytes: 1}
      {:ok, _} = Importer.import_google(other.id, other_source, info, [sales_csv([sales_row(@day)])])

      other_admin = actor(other, TestTenants.admin(other))
      assert {:ok, [_]} = read_as(other_admin, SalesFact)
      assert {:ok, facts} = read_as(ctx.admin, SalesFact)
      assert length(facts) == 6

      assert {:ok, [only]} = read_as(other_admin, SalesSource)
      assert only.id == other_source.id
      assert nothing_visible?(read_as(actor_for(other, "viewer"), SalesFinanceLine))
      assert {:ok, []} = read_as(other_admin, SalesFinanceLine)
    end

    test "imports and sources are admin data", ctx do
      assert nothing_visible?(read_as(ctx.viewer, SalesSource))
      assert nothing_visible?(read_as(ctx.granted, SalesImport))
      assert {:ok, [_ | _]} = read_as(ctx.admin, SalesImport)
    end
  end

  describe "metrics over Google data" do
    test "customer billing per buyer currency, no proceeds anywhere, nothing zero", ctx do
      filters = SalesIntelFixtures.filters(%{from: ~D[2026-10-01], to: ~D[2026-10-31]})
      %{kpis: %{current: kpis}} = Metrics.overview(ctx.admin, filters, today: @today)

      # Google reports no proceeds: unknown (nil), neither an empty map nor zero; and a purchase is no download.
      assert is_nil(kpis.proceeds) and is_nil(kpis.refund_proceeds)
      assert is_nil(kpis.downloads) and is_nil(kpis.first_downloads)
      assert Map.keys(kpis.revenue) |> Enum.sort() == ["EUR", "JPY", "USD"]
      assert Decimal.equal?(kpis.revenue["JPY"], 1100)
      assert Decimal.equal?(kpis.revenue["USD"], "2.99")
      assert kpis.units_sold >= 4
    end

    test "a non-financial viewer gets counts but no money key at all", ctx do
      filters = SalesIntelFixtures.filters(%{from: ~D[2026-10-01], to: ~D[2026-10-31]})
      %{kpis: %{current: kpis}} = Metrics.overview(ctx.viewer, filters, today: @today)
      refute Map.has_key?(kpis, :proceeds) or Map.has_key?(kpis, :revenue) or Map.has_key?(kpis, :refund_proceeds)
      assert kpis.units_sold >= 4
    end
  end

  describe "secrets" do
    test "service-account key, JWT and access token never reach logs, errors, imports or audit entries", ctx do
      bucket = full_bucket()

      log =
        capture_log([level: :debug], fn ->
          stub_bucket(bucket,
            fail: fn
              %{kind: :list, prefix: "earnings/"} -> {:status, 403}
              _ -> nil
            end
          )

          Sync.pass(ctx.tenant.id, today: @today, skip_analysis: true)
          stub_bucket(bucket, token_status: 400)
          Client.invalidate_token(Client.ctx(ctx.tenant.id, ctx.connection, bucket()))
          Sync.pass(ctx.tenant.id, today: @today, skip_analysis: true, force: true)
        end)

      stored =
        [
          inspect(Ash.read!(SalesSource, ReviewRelay.Tenancy.system_opts(ctx.tenant.id))),
          inspect(Ash.read!(SalesImport, ReviewRelay.Tenancy.system_opts(ctx.tenant.id))),
          inspect(Ash.read!(ReviewRelay.Accounts.AuditLog, ReviewRelay.Tenancy.system_opts(ctx.tenant.id)))
        ]
        |> Enum.join("\n")

      for text <- [log, stored],
          secret <- ["PRIVATE KEY", "test-access-token", "eyJ", "svc@example.test", "assertion"] do
        refute text =~ secret, "#{secret} leaked"
      end
    end

    test "the store account page lists a Google source without secrets or crashes", %{conn: conn} = ctx do
      user = TestTenants.admin(ctx.tenant)
      conn = log_in_user(conn, ctx.tenant, user)

      for path <- ["/stores", "/stores/google/#{ctx.connection.id}?tab=sales"] do
        {:ok, _view, html} = live(conn, path)
        refute html =~ "PRIVATE KEY"
        refute html =~ "service_account"
      end

      {:ok, view, html} = live(conn, "/stores/google/#{ctx.connection.id}?tab=sales")
      assert has_element?(view, "#source-#{ctx.source.id}")
      assert html =~ ctx.source.gcs_bucket
    end
  end

  defp full_bucket do
    start_bucket(%{
      sales_name(@month) => zip("r.csv", sales_csv([sales_row(@day)])),
      earnings_name(@month) => zip("e.csv", earnings_csv([earnings_row(@day)])),
      installs_name(@month, "overview") => utf16le(installs_overview_csv([installs_overview_row(@day)]))
    })
  end
end
