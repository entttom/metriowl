defmodule MetriOwlWeb.Sales.APIDashboardsTest do
  @moduledoc """
  Own sales dashboards, the own overview, pinned charts and the own currency over REST and MCP
  (`MetriOwl.Sales.DashboardAPIOperations`): everything belongs to the token's user (the web shows it to them, other
  users never see it), templates need `dashboards:manage`.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.SalesAPIFixtures

  alias MetriOwl.Sales.{Dashboards, HomeViews, Preferences}
  alias MetriOwl.SalesFixtures

  setup do
    lift_rate_limits()
    tenant = TestTenants.a()
    open_matrix!(tenant)
    admin = TestTenants.admin(tenant)
    viewer = SalesFixtures.user_with_role(tenant, "viewer")
    other = SalesFixtures.user_with_role(tenant, "viewer")

    %{
      tenant: tenant,
      admin: admin,
      viewer: viewer,
      other: other,
      token: api_token(tenant, viewer, ["dashboards:write"]),
      other_token: api_token(tenant, other, ["dashboards:write"]),
      admin_token: full_token(tenant, admin)
    }
  end

  defp web_actor(tenant, user), do: MetriOwl.Auth.Access.actor_for_user(tenant, user)

  describe "sales dashboards" do
    test "a dashboard created over the API belongs to the token user and is in their web list", ctx do
      assert %{"data" => %{"dashboards" => [%{"name" => first}]}} =
               rest!(:get, "/v1/dashboards/sales", ctx.tenant, ctx.token, 200)

      assert first in ["Überblick", "Overview"]

      assert %{"data" => %{"id" => id, "name" => "Revenue view"}} =
               rest!(:post, "/v1/dashboards/sales", ctx.tenant, ctx.token, 201, %{
                 name: "Revenue view",
                 from: "preset:revenue"
               })

      web = ctx.tenant |> web_actor(ctx.viewer) |> Dashboards.list()
      assert Enum.any?(web, &(&1.id == id and &1.user_id == ctx.viewer.id))

      # another user neither lists nor reaches it
      others = rest!(:get, "/v1/dashboards/sales", ctx.tenant, ctx.other_token, 200)["data"]["dashboards"]
      refute Enum.any?(others, &(&1["id"] == id))
      assert rest!(:get, "/v1/dashboards/sales/#{id}", ctx.tenant, ctx.other_token, 404)
      assert rest!(:put, "/v1/dashboards/sales/#{id}/layout", ctx.tenant, ctx.other_token, 404, %{layout: []})
      assert rest!(:delete, "/v1/dashboards/sales/#{id}", ctx.tenant, ctx.other_token, 404)
    end

    test "rename, filters, current, layout, reset and delete", ctx do
      # the list creates the first dashboard like the page does
      assert [_] = rest!(:get, "/v1/dashboards/sales", ctx.tenant, ctx.token, 200)["data"]["dashboards"]

      %{"data" => %{"id" => id}} = rest!(:post, "/v1/dashboards/sales", ctx.tenant, ctx.token, 201, %{name: "Mine"})

      assert %{"data" => %{"name" => "Renamed", "current" => true, "filters" => filters}} =
               rest!(:patch, "/v1/dashboards/sales/#{id}", ctx.tenant, ctx.token, 200, %{
                 name: "Renamed",
                 filters: %{period: 90, country: "de", currency: "EUR"},
                 current: true
               })

      # saved like the page saves them: normalised, a period stays relative, no currency without financial access
      assert filters["period"] == "90"
      assert filters["country"] == "DE"
      refute Map.has_key?(filters, "currency")

      layout = [
        %{id: "apps", width: "half", settings: %{view: "table", sort: "name"}},
        %{id: "kpis", hidden: true},
        %{id: "chart-abc", settings: %{metric: "downloads", split: "country"}},
        %{id: "bogus"}
      ]

      assert %{"data" => %{"layout" => [apps, kpis, chart | rest]}} =
               rest!(:put, "/v1/dashboards/sales/#{id}/layout", ctx.tenant, ctx.token, 200, %{layout: layout})

      assert apps == %{
               "id" => "apps",
               "width" => "half",
               "collapsed" => false,
               "hidden" => false,
               "settings" => %{"view" => "table", "sort" => "name"}
             }

      assert kpis["hidden"]
      assert chart["settings"]["split"] == "country"
      refute Enum.any?(rest, &(&1["id"] == "bogus"))

      too_many = for n <- 1..13, do: %{id: "chart-c#{n}"}

      assert %{"error" => "unprocessable"} =
               rest!(:put, "/v1/dashboards/sales/#{id}/layout", ctx.tenant, ctx.token, 422, %{layout: too_many})

      assert %{"data" => %{"layout" => reset}} =
               rest!(:post, "/v1/dashboards/sales/#{id}/layout/reset", ctx.tenant, ctx.token, 200)

      assert Enum.map(reset, & &1["id"]) == MetriOwl.Sales.DashboardLayout.blocks()

      assert %{"data" => %{"deleted" => true}} =
               rest!(:delete, "/v1/dashboards/sales/#{id}", ctx.tenant, ctx.token, 200)

      [last] = rest!(:get, "/v1/dashboards/sales", ctx.tenant, ctx.token, 200)["data"]["dashboards"]

      assert %{"error" => "unprocessable"} =
               rest!(:delete, "/v1/dashboards/sales/#{last["id"]}", ctx.tenant, ctx.token, 422)
    end

    test "templates need dashboards:manage and an admin; anyone copies them", ctx do
      %{"data" => %{"id" => id}} =
        rest!(:post, "/v1/dashboards/sales", ctx.tenant, ctx.admin_token, 201, %{name: "Team"})

      assert %{"error" => "missing_permission"} =
               rest!(:post, "/v1/dashboards/sales/#{id}/publish", ctx.tenant, ctx.token, 403)

      assert %{"data" => %{"id" => template_id, "name" => "Team"}} =
               rest!(:post, "/v1/dashboards/sales/#{id}/publish", ctx.tenant, ctx.admin_token, 201)

      assert %{"data" => %{"templates" => [%{"id" => ^template_id}]}} =
               rest!(:get, "/v1/dashboards/sales", ctx.tenant, ctx.token, 200)

      assert %{"data" => %{"name" => "Team"}} =
               rest!(:post, "/v1/dashboards/sales", ctx.tenant, ctx.token, 201, %{from: "template:" <> template_id})

      assert rest!(:delete, "/v1/dashboards/sales/templates/#{template_id}", ctx.tenant, ctx.token, 403)

      assert %{"data" => %{"deleted" => true}} =
               rest!(:delete, "/v1/dashboards/sales/templates/#{template_id}", ctx.tenant, ctx.admin_token, 200)

      assert Dashboards.templates(web_actor(ctx.tenant, ctx.admin)) == []
    end
  end

  describe "overview" do
    test "layout, reset, money mode, presets and pinned charts of the own overview", ctx do
      assert %{"data" => %{"id" => view_id, "layout" => layout}} =
               rest!(:get, "/v1/home/layout", ctx.tenant, ctx.token, 200)

      assert Enum.any?(layout, &(&1["id"] == "kpis"))

      changed = [%{id: "incidents", width: "full"}, %{id: "kpis", collapsed: true}]

      assert %{"data" => %{"layout" => [%{"id" => "incidents"}, %{"id" => "kpis", "collapsed" => true} | _]}} =
               rest!(:put, "/v1/home/layout", ctx.tenant, ctx.token, 200, %{layout: changed})

      view = HomeViews.ensure(web_actor(ctx.tenant, ctx.viewer), "de")
      assert view.id == view_id
      assert hd(HomeViews.layout(view)).id == "incidents"

      assert %{"data" => %{"amounts" => "converted"}} =
               rest!(:put, "/v1/home/amounts", ctx.tenant, ctx.token, 200, %{amounts: "converted"})

      assert %{"fields" => %{"amounts" => _}} =
               rest!(:put, "/v1/home/amounts", ctx.tenant, ctx.token, 422, %{amounts: "nope"})

      assert %{"data" => %{"layout" => [%{"id" => "kpis"}, %{"id" => "next"} | _]}} =
               rest!(:post, "/v1/home/layout/apply", ctx.tenant, ctx.token, 200, %{preset: "support"})

      answer =
        mcp_call(
          ctx.tenant,
          api_token(ctx.tenant, ctx.viewer, ["analytics:read", "dashboards:write"]),
          "dashboards_home_chart_pin",
          %{settings: %{metric: "downloads", split: "app"}}
        )

      assert %{"data" => %{"layout" => pinned}} = answer["result"]["structuredContent"]
      assert Enum.any?(pinned, &(String.starts_with?(&1["id"], "chart-") and &1["settings"]["metric"] == "downloads"))

      assert %{"data" => %{"layout" => reset}} = rest!(:post, "/v1/home/layout/reset", ctx.tenant, ctx.token, 200)
      refute Enum.any?(reset, &String.starts_with?(&1["id"], "chart-"))

      # the other user's overview is untouched
      other = rest!(:get, "/v1/home/layout", ctx.tenant, ctx.other_token, 200)["data"]
      refute other["id"] == view_id
      assert other["amounts"] == nil
    end

    test "overview templates and the default for new members (admins)", ctx do
      assert %{"error" => "missing_permission"} =
               rest!(:post, "/v1/home/templates", ctx.tenant, ctx.token, 403, %{name: "Support team"})

      assert %{"data" => %{"id" => template_id, "default" => false}} =
               rest!(:post, "/v1/home/templates", ctx.tenant, ctx.admin_token, 201, %{name: "Support team"})

      assert %{"data" => %{"defaultTemplateId" => ^template_id}} =
               rest!(:put, "/v1/home/templates/default", ctx.tenant, ctx.admin_token, 200, %{template_id: template_id})

      assert [%{default_template: true}] = HomeViews.templates(web_actor(ctx.tenant, ctx.admin))

      assert %{"data" => %{"templates" => [%{"id" => ^template_id, "default" => true}]}} =
               rest!(:post, "/v1/home/layout/apply", ctx.tenant, ctx.token, 200, %{template_id: template_id})

      assert rest!(:post, "/v1/home/layout/apply", ctx.tenant, ctx.token, 404, %{template_id: Ash.UUID.generate()})

      assert %{"data" => %{"deleted" => true}} =
               rest!(:delete, "/v1/home/templates/#{template_id}", ctx.tenant, ctx.admin_token, 200)

      assert HomeViews.templates(web_actor(ctx.tenant, ctx.admin)) == []
    end
  end

  describe "own currency" do
    test "read with dashboards:write, change only with financial access too", ctx do
      assert %{"data" => %{"currency" => "EUR", "available" => []}} =
               rest!(:get, "/v1/dashboards/currency", ctx.tenant, ctx.token, 200)

      assert %{"missingPermissions" => ["sales:financial"]} =
               rest!(:put, "/v1/dashboards/currency", ctx.tenant, ctx.token, 403, %{currency: "USD"})

      assert %{"data" => %{"personal" => "USD", "currency" => "USD"}} =
               rest!(:put, "/v1/dashboards/currency", ctx.tenant, ctx.admin_token, 200, %{currency: "USD"})

      assert Preferences.personal_currency(web_actor(ctx.tenant, ctx.admin)) == "USD"
      assert Preferences.personal_currency(web_actor(ctx.tenant, ctx.viewer)) == nil
    end
  end

  test "tenant B never sees dashboards of tenant A", ctx do
    %{"data" => %{"id" => id}} = rest!(:post, "/v1/dashboards/sales", ctx.tenant, ctx.token, 201, %{name: "A only"})
    b = TestTenants.b()
    token = full_token(b, TestTenants.admin(b))

    assert rest!(:get, "/v1/dashboards/sales/#{id}", b, token, 404)
    refute rest(:get, "/v1/dashboards/sales", b, token).resp_body =~ id
    assert rest!(:delete, "/v1/dashboards/sales/templates/#{id}", b, token, 404)
  end
end
