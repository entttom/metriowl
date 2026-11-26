defmodule ReviewRelay.Sales.HomeViewsTest do
  @moduledoc "The personal overview views: lazy creation, team templates with a default, pinned charts, limits, isolation."
  use ReviewRelay.DataCase

  alias ReviewRelay.Sales.{DashboardLayout, Dashboards, HomeViews, Preferences}
  alias ReviewRelay.{SalesFixtures, TestTenants}

  setup do
    tenant = TestTenants.a()

    %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      viewer: SalesFixtures.actor_for(tenant, "viewer")
    }
  end

  test "a view is created once from the built-in preset and is not a sales dashboard", ctx do
    view = HomeViews.ensure(ctx.admin, "de")
    assert view.scope == "home"
    assert HomeViews.ensure(ctx.admin, "de").id == view.id
    assert Enum.map(HomeViews.layout(view), & &1.id) == DashboardLayout.blocks(:home)
    refute Enum.any?(Dashboards.list(ctx.admin), &(&1.id == view.id))
  end

  test "new members start from the default team template", ctx do
    view = HomeViews.ensure(ctx.admin, "de")
    {:ok, view} = HomeViews.save_layout(ctx.admin, view, DashboardLayout.home_preset("support").layout)
    assert {:error, _} = HomeViews.publish_template(ctx.viewer, view, "Support")
    {:ok, template} = HomeViews.publish_template(ctx.admin, view, "Support-Team")
    assert :ok = HomeViews.set_default(ctx.admin, template.id)
    assert {:error, _} = HomeViews.set_default(ctx.viewer, nil)

    newcomer = SalesFixtures.actor_for(ctx.tenant, "editor")
    layout = newcomer |> HomeViews.ensure("de") |> HomeViews.layout()
    assert DashboardLayout.get(layout, "earnings").hidden

    assert :ok = HomeViews.delete_template(ctx.admin, template.id)
    assert HomeViews.templates(ctx.admin) == []
  end

  test "pinning charts respects the visible block limit", ctx do
    settings = %{"metric" => "downloads", "split" => "app"}
    {:ok, view} = HomeViews.pin_chart(ctx.viewer, settings, "de")
    charts = view |> HomeViews.layout() |> Enum.filter(&DashboardLayout.chart?(&1.id))
    assert [%{settings: %{"metric" => "downloads", "split" => "app"}}] = charts

    results = for _ <- 1..6, do: HomeViews.pin_chart(ctx.viewer, settings, "de")
    assert {:error, %ReviewRelay.UserError{}} = List.last(results)

    assert DashboardLayout.visible_count(HomeViews.layout(HomeViews.ensure(ctx.viewer, "de"))) ==
             DashboardLayout.max_visible()
  end

  test "the money mode of a view is stored", ctx do
    view = HomeViews.ensure(ctx.admin, "de")
    {:ok, view} = HomeViews.save_amounts(ctx.admin, view, "converted")
    assert HomeViews.amounts(view) == "converted"
    {:ok, view} = HomeViews.save_amounts(ctx.admin, view, "bogus")
    assert HomeViews.amounts(view) == nil
  end

  test "target currency: team default by admins, personal choice overrides it", ctx do
    assert Preferences.target_currency(ctx.viewer) == "EUR"
    assert {:error, _} = Preferences.set_team_currency(ctx.viewer, "USD")
    assert {:ok, "USD"} = Preferences.set_team_currency(ctx.admin, "usd")
    assert Preferences.target_currency(ctx.viewer) == "USD"
    assert {:ok, "GBP"} = Preferences.set_personal_currency(ctx.viewer, "GBP")
    assert Preferences.target_currency(ctx.viewer) == "GBP"
    assert Preferences.target_currency(ctx.admin) == "USD"
    assert {:error, _} = Preferences.set_personal_currency(ctx.viewer, "XXX")
    assert {:ok, nil} = Preferences.set_personal_currency(ctx.viewer, "")
    assert Preferences.target_currency(ctx.viewer) == "USD"
  end

  test "views and preferences do not cross tenants", ctx do
    view = HomeViews.ensure(ctx.admin, "de")
    {:ok, _} = HomeViews.publish_template(ctx.admin, view, "Team A")
    {:ok, _} = Preferences.set_team_currency(ctx.admin, "CHF")

    other = SalesFixtures.actor_for(TestTenants.b(), "admin")
    assert HomeViews.templates(other) == []
    assert Preferences.team_currency(other) == nil
    refute HomeViews.ensure(other, "de").id == view.id
  end
end
