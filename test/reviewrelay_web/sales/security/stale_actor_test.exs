defmodule ReviewRelayWeb.Sales.Security.StaleActorTest do
  @moduledoc """
  QA: an open LiveView must not keep financial visibility or app access that was revoked after mount, not even
  through URL patches (which do not pass through `handle_event`).
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{Access, Filters}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, %{name: "Money App"})
    source = source_fixture(tenant)
    day = Date.add(Filters.pacific_today(), -2)

    daily_fixture(tenant, source, app, %{
      report_date: day,
      units: 7,
      gross_units: 7,
      proceeds: Decimal.new("123456.78"),
      customer_total: Decimal.new("200000.01")
    })

    %{tenant: tenant, conn: conn, admin: admin, app: app, source: source}
  end

  defp money?(html), do: html =~ "123.456,78" or html =~ "123,456.78" or html =~ "123456.78"

  # A reload (redirect) is the correct reaction; a re-render must not contain the revoked data.
  defp assert_redirect_or_render(view, path, check) do
    try do
      case render_patch(view, path) do
        html when is_binary(html) -> check.(render_async(view))
        {:error, {kind, _}} when kind in [:redirect, :live_redirect] -> :ok
      end
    catch
      :exit, {{:shutdown, {kind, _, _}}, _} when kind in [:redirect, :live_redirect] -> :ok
      :exit, {{:shutdown, {kind, _}}, _} when kind in [:redirect, :live_redirect] -> :ok
    end
  end

  test "revoking the financial grant is effective for URL patches of an open page", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    viewer = user_with_role(tenant, "viewer")
    grant_financial_fixture(tenant, viewer, admin.id)

    {:ok, view, _} = conn |> log_in_user(tenant, viewer) |> live("/sales")
    assert money?(render_async(view))

    :ok = Access.revoke(ReviewRelay.Fixtures.actor(tenant, admin), viewer.id)

    assert_redirect_or_render(view, "/sales?compare=none", fn html ->
      leaked = money?(html)
      refute leaked, "money still visible after the grant was revoked"
    end)
  end

  test "revoking app access is effective for URL patches", %{conn: conn, tenant: tenant, app: app} do
    viewer = user_with_role(tenant, "viewer", apps: [app])
    {:ok, view, _} = conn |> log_in_user(tenant, viewer) |> live("/sales")
    assert render_async(view) =~ "Money App"

    [grant] = Ash.read!(ReviewRelay.Accounts.UserAppAccess, ReviewRelay.Tenancy.system_opts(tenant.id))
    :ok = Ash.destroy!(grant, ReviewRelay.Tenancy.system_opts(tenant.id))

    assert_redirect_or_render(view, "/sales?compare=none", fn html ->
      leaked = html =~ "Money App"
      refute leaked, "revoked app still visible"
    end)
  end
end
