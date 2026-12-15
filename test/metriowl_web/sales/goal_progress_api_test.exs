defmodule MetriOwlWeb.Sales.GoalProgressAPITest do
  @moduledoc """
  `sales_goal_progress_get` (spec `api/rest-v1`, „Zielfortschritt ohne Verwaltungsrecht“, task 2.8 of
  `add-mobile-apps`): with financial access goal, achieved earnings and share in the person's currency; without it no
  amount; without a goal 200 and no progress; reading needs `sales:read` only, changing goals stays an admin matter.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Sales.{ExchangeRate, Goals, Home, Preferences}
  alias MetriOwl.{SalesAPIFixtures, SalesFixtures, SalesIntelFixtures}

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Goal App")
    other = app_fixture(a, name: "Other Goal App")
    source = SalesIntelFixtures.source!(a, %{sales_synced_through: Date.add(Date.utc_today(), -2)})
    admin = TestTenants.admin(a)
    admin_actor = actor(a, admin)
    last = Home.last_day(admin_actor)
    month = last |> Date.to_iso8601() |> binary_part(0, 7)
    SalesIntelFixtures.sales_series(a, source, app, Date.beginning_of_month(last), last, 5)
    # sales:financial is no default of any role; the matrix allows it (financial access itself is the role or a grant).
    open_matrix!(a)

    %{a: a, b: TestTenants.b(), app: app, other: other, admin: admin, admin_actor: admin_actor, month: month}
  end

  defp progress(tenant, token, query \\ "") do
    build_conn() |> api_headers(tenant, token) |> get("/api/v1/sales/goals/progress" <> query)
  end

  test "with financial access: goal, achieved earnings, forecast and share", ctx do
    {:ok, _} = Goals.set(ctx.admin_actor, nil, ctx.month, "1000")
    token = api_token(ctx.a, ctx.admin, ["sales:read", "sales:financial"])

    assert %{"data" => data} = ctx.a |> progress(token) |> json_response(200)
    assert %{"month" => month, "amountsWithheld" => false, "currency" => "EUR"} = data
    assert month == ctx.month
    assert %{"goal" => 1000.0, "achieved" => achieved, "share" => share} = data["progress"]
    assert achieved > 0
    assert_in_delta share, achieved / 1000.0, 0.0001
    assert Map.has_key?(data["progress"], "forecast")
  end

  test "in the currency the person chose", ctx do
    last = Home.last_day(ctx.admin_actor)

    rows =
      for d <- Date.range(Date.add(Date.beginning_of_month(last), -12), last),
          do: %{date: d, currency: "USD", rate: Decimal.new("1.1")}

    %Ash.BulkResult{status: :success} =
      Ash.bulk_create(rows, ExchangeRate, :upsert, actor: MetriOwl.Actor.system(), return_errors?: true)

    {:ok, _} = Goals.set(ctx.admin_actor, nil, ctx.month, "1000")
    {:ok, "USD"} = Preferences.set_personal_currency(ctx.admin_actor, "USD")
    token = api_token(ctx.a, ctx.admin, ["sales:read", "sales:financial"])

    assert %{"data" => %{"currency" => "USD", "progress" => %{"goal" => goal}}} =
             ctx.a |> progress(token) |> json_response(200)

    assert_in_delta goal, 1100.0, 0.01
  end

  test "without financial access the answer holds no amount", ctx do
    {:ok, _} = Goals.set(ctx.admin_actor, nil, ctx.month, "1000")
    editor = user_fixture(ctx.a, role: "editor")

    for token <- [
          api_token(ctx.a, editor, ["sales:read"]),
          api_token(ctx.a, editor, MetriOwl.Auth.Permissions.names()),
          api_token(ctx.a, ctx.admin, ["sales:read"])
        ] do
      conn = progress(ctx.a, token)
      assert %{"data" => data} = json_response(conn, 200)
      assert data["amountsWithheld"] == true
      refute Map.has_key?(data, "progress")
      assert SalesAPIFixtures.money_in(data) == []
      refute conn.resp_body =~ "1000"
    end
  end

  test "an editor with granted financial access reads it without a manage permission", ctx do
    {:ok, _} = Goals.set(ctx.admin_actor, nil, ctx.month, "1000")
    editor = user_fixture(ctx.a, role: "editor")
    SalesFixtures.grant_financial_fixture(ctx.a, editor, ctx.admin.id)
    token = api_token(ctx.a, editor, ["sales:read", "sales:financial"])

    assert %{"data" => %{"amountsWithheld" => false, "progress" => %{"goal" => 1000.0}}} =
             ctx.a |> progress(token) |> json_response(200)

    # Changing goals stays an admin matter.
    put =
      build_conn()
      |> api_headers(ctx.a, api_token(ctx.a, editor, MetriOwl.Auth.Permissions.names()))
      |> put_req_header("content-type", "application/json")
      |> put("/api/v1/sales/goals", Jason.encode!(%{month: ctx.month, amount: 5}))

    assert put.status == 403
  end

  test "no goal for the period: 200 without progress", ctx do
    token = api_token(ctx.a, ctx.admin, ["sales:read", "sales:financial"])

    assert %{"data" => %{"progress" => nil, "amountsWithheld" => false, "apps" => []}} =
             ctx.a |> progress(token) |> json_response(200)
  end

  test "the goal of one app, other months, foreign apps and tenant B", ctx do
    {:ok, _} = Goals.set(ctx.admin_actor, ctx.app.id, ctx.month, "200")
    token = api_token(ctx.a, ctx.admin, ["sales:read", "sales:financial"])

    assert %{"data" => %{"appId" => app_id, "progress" => %{"goal" => 200.0}}} =
             ctx.a |> progress(token, "?app_id=#{ctx.app.id}") |> json_response(200)

    assert app_id == ctx.app.id

    assert %{"data" => %{"progress" => nil, "apps" => [%{"appId" => ^app_id, "goal" => 200.0}]}} =
             ctx.a |> progress(token) |> json_response(200)

    assert %{"data" => %{"progress" => nil}} =
             ctx.a |> progress(token, "?app_id=#{ctx.other.id}") |> json_response(200)

    assert %{"data" => %{"month" => "2020-01", "progress" => nil}} =
             ctx.a |> progress(token, "?month=2020-01") |> json_response(200)

    assert ctx.a |> progress(token, "?month=2999-01") |> json_response(422)
    assert ctx.a |> progress(token, "?month=13-2026") |> json_response(422)

    restricted = user_fixture(ctx.a, role: "editor", access_all_apps: false)
    SalesFixtures.grant_financial_fixture(ctx.a, restricted, ctx.admin.id)
    restricted_token = api_token(ctx.a, restricted, ["sales:read", "sales:financial"])
    assert ctx.a |> progress(restricted_token, "?app_id=#{ctx.app.id}") |> json_response(404)

    b_token = full_token(ctx.b, TestTenants.admin(ctx.b))
    conn = progress(ctx.b, b_token, "?app_id=#{ctx.app.id}")
    assert json_response(conn, 404)

    assert %{"data" => %{"progress" => nil, "apps" => []}} = ctx.b |> progress(b_token) |> json_response(200)
  end
end
