defmodule ReviewRelay.Sales.ResourcesReferencesTest do
  @moduledoc "Foreign key behaviour: nilify on lost connections, cascade on purge and on deleted apps."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{
    SalesDaily,
    SalesEngagement,
    SalesFact,
    SalesFinanceLine,
    SalesFinancialAccess,
    SalesImport,
    SalesInsight,
    SalesProduct,
    SalesSource,
    SalesSubscriptionEvent
  }

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), sys: sys(tenant)}
  end

  defp count(resource, sys), do: resource |> Ash.read!(sys) |> length()

  defp populate(ctx, source) do
    import = import_fixture(ctx.tenant, source)
    fact_fixture(ctx.tenant, source, ctx.app, %{import_id: import.id})
    daily_fixture(ctx.tenant, source, ctx.app)
    engagement_fixture(ctx.tenant, source, ctx.app)
    finance_line_fixture(ctx.tenant, source, ctx.app)
    subscription_event_fixture(ctx.tenant, source, ctx.app)
    product_fixture(ctx.tenant, source, ctx.app)
    import
  end

  test "deleting the App Store connection keeps the source and its data, the connection becomes empty", ctx do
    connection = ReviewRelay.SettingsFixtures.app_store_connection_fixture(ctx.tenant)
    source = source_fixture(ctx.tenant, %{connection_id: connection.id})
    populate(ctx, source)

    Ash.destroy!(connection, ctx.sys)

    reloaded = Ash.get!(SalesSource, source.id, ctx.sys)
    assert is_nil(reloaded.connection_id)
    assert count(SalesFact, ctx.sys) == 1
    assert count(SalesDaily, ctx.sys) == 1
  end

  test "purging a source deletes imports, facts, aggregates, engagement, finance, events and products", ctx do
    source = source_fixture(ctx.tenant)
    keep = source_fixture(ctx.tenant)
    populate(ctx, source)
    populate(ctx, keep)

    Ash.destroy!(source, ctx.sys)

    for resource <- [
          SalesImport,
          SalesFact,
          SalesDaily,
          SalesEngagement,
          SalesFinanceLine,
          SalesSubscriptionEvent,
          SalesProduct
        ] do
      rows = Ash.read!(resource, ctx.sys)
      assert rows != [], "#{inspect(resource)} lost the rows of the other source"
      assert Enum.all?(rows, &(&1.source_id == keep.id)), "#{inspect(resource)} kept rows of the purged source"
    end
  end

  test "deleting an import removes the facts and engagement rows imported with it", ctx do
    source = source_fixture(ctx.tenant)
    import = populate(ctx, source)

    Ash.destroy!(import, ctx.sys)

    assert count(SalesFact, ctx.sys) == 0
    assert count(SalesDaily, ctx.sys) == 1
  end

  test "deleting an app deletes its facts, aggregates, engagement and insights", ctx do
    source = source_fixture(ctx.tenant)
    other_app = app_fixture(ctx.tenant)
    populate(ctx, source)
    fact_fixture(ctx.tenant, source, other_app)
    insight_fixture(ctx.tenant, ctx.app)
    insight_fixture(ctx.tenant, nil, %{kind: "sync_failure"})

    Ash.destroy!(ctx.app, ctx.sys)

    assert [%{app_id: app_id}] = Ash.read!(SalesFact, ctx.sys)
    assert app_id == other_app.id
    assert count(SalesDaily, ctx.sys) == 0
    assert count(SalesEngagement, ctx.sys) == 0
    assert count(SalesSubscriptionEvent, ctx.sys) == 0
    assert [%{kind: "sync_failure"}] = Ash.read!(SalesInsight, ctx.sys)
  end

  test "deleting an app keeps finance lines and products but detaches them from the app", ctx do
    source = source_fixture(ctx.tenant)
    populate(ctx, source)

    Ash.destroy!(ctx.app, ctx.sys)

    assert [%{app_id: nil}] = Ash.read!(SalesFinanceLine, ctx.sys)
    assert [%{app_id: nil}] = Ash.read!(SalesProduct, ctx.sys)
  end

  test "deleting a user removes the user's financial access grant", ctx do
    user = user_with_role(ctx.tenant, "viewer")
    grant_financial_fixture(ctx.tenant, user)

    Ash.destroy!(user, ctx.sys)

    assert count(SalesFinancialAccess, ctx.sys) == 0
  end
end
