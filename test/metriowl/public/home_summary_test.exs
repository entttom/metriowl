defmodule MetriOwl.Public.HomeSummaryTest do
  @moduledoc """
  The compact overview (`MetriOwl.Public.HomeSummary`, tasks 10.1–10.3 of `add-mobile-app-foundation`): every block
  on its own and with `app_id`, the most urgent entries, access to apps and the 14-day trends, all at a fixed time.
  The support block comes from a stand-in for `MetriOwl.Public.Contracts.support_summary/0`.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.ReviewsFixtures, only: [draft_fixture: 3, grant_app: 3]

  alias MetriOwl.Auth.Access
  alias MetriOwl.Public.HomeSummary
  alias MetriOwl.{SalesFixtures, SalesIntelFixtures}

  # 12:00 in Los Angeles (sales report day 2026-11-04, yesterday 2026-11-03), 21:00 in Vienna.
  @now ~U[2026-11-04 20:00:00Z]

  defmodule SupportStub do
    @moduledoc false
    def home_summary(actor, app_id) do
      send(self(), {:support_summary, actor.user_id, app_id})
      Process.get(:support_result, %{open: 0, unread: 0, top: []})
    end
  end

  setup do
    previous = Application.get_env(:metriowl, :public_contracts)
    Application.put_env(:metriowl, :public_contracts, Map.merge(previous || %{}, %{support_summary: SupportStub}))

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, :public_contracts, previous),
        else: Application.delete_env(:metriowl, :public_contracts)
    end)

    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha"})
    other = app_fixture(tenant, %{name: "Beta"})
    admin = TestTenants.admin(tenant)
    editor = user_fixture(tenant, role: "editor")
    %{tenant: tenant, app: app, other: other, admin: admin, editor: editor}
  end

  defp summary(tenant, user, opts \\ []) do
    {:ok, summary} = HomeSummary.build(actor(tenant, user), Keyword.put_new(opts, :now, @now))
    summary
  end

  defp at(hours), do: DateTime.add(@now, hours * 3600, :second)

  describe "reviews" do
    test "open, mine, overdue and due today; top in work-queue order", ctx do
      %{tenant: t, app: app, editor: editor} = ctx

      for hours <- 1..5 do
        review_fixture(t, app, %{assigned_user_id: editor.id, apple_created_at: at(-hours), body: "Mine #{hours}"})
      end

      review_fixture(t, app, %{apple_created_at: at(-1), sla_due_at: at(-1)})
      review_fixture(t, ctx.other, %{apple_created_at: at(-2), sla_due_at: at(1)})
      review_fixture(t, app, %{apple_created_at: at(-3), sla_due_at: at(5)})
      review_fixture(t, app, %{status: "published", apple_created_at: at(-1)})

      reviews = summary(t, editor).reviews
      assert %{open: 8, mine: 5, overdue: 1, due_today: 1, top_scope: "mine"} = reviews
      assert Enum.map(reviews.top, & &1.preview) == ["Mine 1", "Mine 2", "Mine 3"]

      assert [%{kind: "review", app_id: app_id, app_name: "Alpha", rating: 2, id: id} | _] = reviews.top
      assert app_id == app.id and is_binary(id)

      # Without assignments the top comes from the open reviews.
      assert %{top_scope: "open", mine: 0, top: [_, _, _]} = summary(t, ctx.admin).reviews
    end

    test "app_id restricts every count and the top", ctx do
      %{tenant: t, app: app, other: other} = ctx
      review_fixture(t, app, %{apple_created_at: at(-1)})
      review_fixture(t, other, %{apple_created_at: at(-1), body: "Beta review"})

      assert %{open: 2} = summary(t, ctx.admin).reviews
      assert %{open: 1, top: [%{preview: "Beta review"}]} = summary(t, ctx.admin, app_id: other.id).reviews
      assert %{reviews: _, rating: %{count: 1}} = summary(t, ctx.admin, app_id: other.id)
    end

    test "long texts are cut to a short preview", ctx do
      review_fixture(ctx.tenant, ctx.app, %{body: String.duplicate("Wort ", 100), apple_created_at: at(-1)})
      [%{preview: preview}] = summary(ctx.tenant, ctx.admin).reviews.top
      assert String.length(preview) <= 140 and String.ends_with?(preview, "…")
    end
  end

  describe "approvals" do
    test "admins get the waiting drafts, the longest waiting first", ctx do
      %{tenant: t, app: app} = ctx

      drafts =
        for hours <- [3, 1, 5, 2] do
          review = review_fixture(t, app, %{status: "awaiting_approval", rating: 4})

          draft_fixture(t, review, %{
            status: "awaiting_approval",
            body: "Antwort #{hours}",
            approval_requested_at: at(-hours)
          })
        end

      approvals = summary(t, ctx.admin).approvals
      assert approvals.pending == 4
      assert Enum.map(approvals.top, & &1.preview) == ["Antwort 5", "Antwort 3", "Antwort 2"]
      assert [%{kind: "approval", rating: 4, app_name: "Alpha", review_id: review_id} | _] = approvals.top
      assert review_id in Enum.map(drafts, & &1.review_id)

      assert summary(t, ctx.admin, app_id: ctx.other.id).approvals == %{pending: 0, top: []}
    end

    test "people who cannot approve in the web get no approvals block", ctx do
      refute Map.has_key?(summary(ctx.tenant, ctx.editor), :approvals)
      refute Map.has_key?(summary(ctx.tenant, user_fixture(ctx.tenant, role: "viewer")), :approvals)
    end
  end

  describe "support" do
    test "the block comes from the support area, only for visible apps", ctx do
      %{tenant: t, app: app} = ctx

      Process.put(:support_result, %{
        open: 4,
        unread: 2,
        top: [
          %{id: "c1", appId: app.id, preview: "Hilfe bitte", at: at(-1)},
          %{id: "c2", appId: "app-of-somebody-else", preview: "Fremd", at: at(-2)}
        ]
      })

      support = summary(t, ctx.editor, app_id: app.id).support
      assert_received {:support_summary, _user_id, app_id} when app_id == app.id

      assert %{open: 4, unread: 2, top: [%{kind: "support", id: "c1", app_name: "Alpha", preview: "Hilfe bitte"}]} =
               support
    end
  end

  describe "access" do
    test "only accessible apps; an app without access is not found", ctx do
      %{tenant: t, app: app, other: other} = ctx
      restricted = user_fixture(t, role: "editor", access_all_apps: false)
      grant_app(t, restricted, app)

      review_fixture(t, other, %{apple_created_at: at(-1), body: "Hidden"})
      review_fixture(t, app, %{apple_created_at: at(-1), body: "Visible"})

      result = summary(t, restricted)
      assert %{open: 1, top: [%{preview: "Visible"}]} = result.reviews
      assert result.rating.count == 1
      assert {:error, :not_found} = HomeSummary.build(actor(t, restricted), app_id: other.id, now: @now)
      assert {:error, :not_found} = HomeSummary.build(actor(t, restricted), app_id: "nope", now: @now)
    end

    test "a token without the permissions of a block gets no block", ctx do
      %{tenant: t, admin: admin} = ctx

      token_actor = fn scopes ->
        Access.actor_for_user(t, admin, kind: :api_token, scopes: scopes, token_id: "token-#{unique()}")
      end

      blocks = fn scopes ->
        {:ok, result} = HomeSummary.build(token_actor.(scopes), now: @now)
        result |> Map.drop([:generated_at, :app_id]) |> Map.keys() |> Enum.sort()
      end

      assert blocks.(["reviews:read"]) == [:rating, :reviews]
      assert blocks.(["support:read", "sales:read"]) == [:sales, :support]
      assert blocks.(["reviews:publish"]) == [:approvals]
      assert blocks.([]) == []

      {:ok, result} = HomeSummary.build(token_actor.(["sales:read"]), now: @now)
      assert result.sales.amounts_withheld and result.generated_at == @now
    end
  end

  describe "rating" do
    test "average, change and response rate of 30 days and 14 daily values with empty days", ctx do
      %{tenant: t, app: app} = ctx
      review_fixture(t, app, %{rating: 5, apple_created_at: at(-2), status: "published"})
      review_fixture(t, app, %{rating: 3, apple_created_at: at(-2)})
      review_fixture(t, app, %{rating: 4, apple_created_at: at(-24 * 5), published_response_body: "Danke"})
      review_fixture(t, app, %{rating: 1, apple_created_at: at(-24 * 40)})

      rating = summary(t, ctx.admin).rating
      assert %{days: 30, count: 3, average: 4.0, previous_average: 1.0, change: 3.0} = rating
      assert_in_delta rating.response_rate, 2 / 3, 0.001

      assert length(rating.trend) == 14
      assert List.first(rating.trend).date == ~D[2026-10-22]
      assert List.last(rating.trend) == %{date: ~D[2026-11-04], count: 2, average: 4.0}
      assert Enum.find(rating.trend, &(&1.date == ~D[2026-10-30])) == %{date: ~D[2026-10-30], count: 1, average: 4.0}
      assert Enum.count(rating.trend, &(&1.count == 0 and is_nil(&1.average))) == 12
    end

    test "no reviews: 14 empty days, no average", ctx do
      rating = summary(ctx.tenant, ctx.admin).rating
      assert %{count: 0, average: nil, change: nil, response_rate: nil} = rating
      assert length(rating.trend) == 14 and Enum.all?(rating.trend, &(&1.count == 0))
    end
  end

  describe "sales" do
    setup ctx do
      app = app_fixture(ctx.tenant, %{name: "Gamma", apple_id: "6450099301"})
      %{sales_app: app}
    end

    defp sales_days(ctx, source, from, to) do
      # 10 downloads a day and, on every day, as many IAP units as the day of the month (2.00 EUR proceeds each).
      SalesIntelFixtures.download_series(ctx.tenant, source, ctx.sales_app, from, to, 10)
      SalesIntelFixtures.sales_series(ctx.tenant, source, ctx.sales_app, from, to, & &1.day)
    end

    test "with financial access: units, earnings, goal and the trends of 14 days", ctx do
      source = SalesIntelFixtures.source!(ctx.tenant)
      sales_days(ctx, source, ~D[2026-10-01], ~D[2026-11-03])
      admin = actor(ctx.tenant, ctx.admin)
      {:ok, _} = MetriOwl.Sales.Goals.set(admin, nil, "2026-11", "100")

      sales = summary(ctx.tenant, ctx.admin).sales
      assert %{last_day: ~D[2026-11-03], amounts_withheld: false} = sales
      assert sales.units.units_sold == %{value: 3, previous: 27, change: Float.round((3 - 27) / 27, 4)}
      assert %{value: 10, previous: 10, change: +0.0} = sales.units.downloads
      assert length(sales.trend) == 14
      assert List.first(sales.trend).date == ~D[2026-10-21] and List.last(sales.trend).date == ~D[2026-11-03]
      assert %{units_sold: 3, downloads: 10, complete: true} = List.last(sales.trend)

      assert %{currency: "EUR", value: 6.0, previous: 54.0} = sales.earnings
      assert length(sales.earnings.trend) == 14
      assert List.last(sales.earnings.trend) == %{date: ~D[2026-11-03], value: 6.0}
      assert %{month: "2026-11", currency: "EUR", goal: 100.0, achieved: 12.0} = sales.goal
    end

    test "without financial access: units only, amountsWithheld", ctx do
      source = SalesIntelFixtures.source!(ctx.tenant)
      sales_days(ctx, source, ~D[2026-10-15], ~D[2026-11-03])
      viewer = SalesFixtures.user_with_role(ctx.tenant, "viewer")

      sales = summary(ctx.tenant, viewer).sales
      assert sales.amounts_withheld
      refute Map.has_key?(sales, :earnings) or Map.has_key?(sales, :goal)
      assert length(sales.trend) == 14
      assert Enum.all?(sales.trend, &(is_integer(&1.units_sold) and is_integer(&1.downloads)))

      json = sales |> MetriOwl.Public.APIJSON.clean() |> Jason.encode!()
      refute json =~ "earnings" or json =~ "proceeds" or json =~ "revenue" or json =~ "goal"
    end

    test "the last report day not delivered yet: the trend ends on the last delivered day", ctx do
      source = SalesIntelFixtures.source!(ctx.tenant, %{sales_synced_through: ~D[2026-11-01]})
      sales_days(ctx, source, ~D[2026-10-15], ~D[2026-11-01])

      sales = summary(ctx.tenant, ctx.admin).sales
      assert sales.last_day == ~D[2026-11-01]
      assert length(sales.trend) == 14
      assert List.last(sales.trend).date == ~D[2026-11-01]
      assert List.first(sales.trend).date == ~D[2026-10-19]
      assert sales.units.units_sold.value == 1
      assert List.last(sales.earnings.trend).date == ~D[2026-11-01]
    end

    test "app_id: only the sales of this app", ctx do
      source = SalesIntelFixtures.source!(ctx.tenant)
      sales_days(ctx, source, ~D[2026-10-15], ~D[2026-11-03])

      assert summary(ctx.tenant, ctx.admin, app_id: ctx.sales_app.id).sales.units.downloads.value == 10
      assert summary(ctx.tenant, ctx.admin, app_id: ctx.app.id).sales.units.downloads.value == nil
    end
  end

  describe "widget settings (Einstellbare kompakte Übersicht)" do
    test "Mehrere Apps: app_ids restricts every block; one app without access is not found", ctx do
      %{tenant: t, app: app, other: other} = ctx
      third = app_fixture(t, %{name: "Gamma"})
      review_fixture(t, app, %{apple_created_at: at(-1), rating: 5})
      review_fixture(t, other, %{apple_created_at: at(-1), rating: 3})
      review_fixture(t, third, %{apple_created_at: at(-1), rating: 1})

      result = summary(t, ctx.admin, app_ids: [app.id, other.id])
      assert result.app_ids == [app.id, other.id] and result.app_id == nil
      assert %{open: 2} = result.reviews
      assert %{count: 2, average: 4.0} = result.rating
      assert_received {:support_summary, _user, [_, _] = ids}
      assert Enum.sort(ids) == Enum.sort([app.id, other.id])

      # One id in the list is the plain app id for the support contract; a comma-separated text works too.
      summary(t, ctx.admin, app_ids: "#{other.id}, ")
      assert_received {:support_summary, _user, id} when id == other.id

      assert {:error, :not_found} = HomeSummary.build(actor(t, ctx.admin), app_ids: [app.id, "nope"], now: @now)
    end

    test "without settings the answer has no new keys", ctx do
      result = summary(ctx.tenant, ctx.admin)
      refute Map.has_key?(result, :app_ids) or Map.has_key?(result, :figure)
      assert result.rating.days == 30
    end

    test "top_scope and top_limit choose the listed reviews", ctx do
      %{tenant: t, app: app, editor: editor} = ctx
      review_fixture(t, app, %{assigned_user_id: editor.id, apple_created_at: at(-1), body: "Mine"})
      for hours <- 2..8, do: review_fixture(t, app, %{apple_created_at: at(-hours), body: "Open #{hours}"})

      assert %{top_scope: "mine", top: [%{preview: "Mine"}]} = summary(t, editor).reviews

      reviews = summary(t, editor, top_scope: "open", top_limit: 5).reviews
      assert reviews.top_scope == "open"
      assert Enum.map(reviews.top, & &1.preview) == ["Mine", "Open 2", "Open 3", "Open 4", "Open 5"]

      assert length(summary(t, editor, top_scope: "open", top_limit: 99).reviews.top) == 6
      assert %{top_scope: "mine"} = summary(t, editor, top_scope: "anything").reviews
    end

    test "top_limit also applies to approvals and is passed to the support area", ctx do
      %{tenant: t, app: app} = ctx

      for n <- 1..4 do
        review = review_fixture(t, app, %{apple_created_at: at(-n)})
        draft_fixture(t, review, %{status: "awaiting_approval", approval_requested_at: at(-n)})
      end

      assert %{pending: 4, top: top} = summary(t, ctx.admin, top_limit: 4).approvals
      assert length(top) == 4
      assert %{pending: 4, top: [_, _, _]} = summary(t, ctx.admin).approvals
    end

    test "Bewertung über 90 Tage: rating_days changes the period", ctx do
      %{tenant: t, app: app} = ctx
      review_fixture(t, app, %{rating: 5, apple_created_at: at(-24 * 2)})
      review_fixture(t, app, %{rating: 1, apple_created_at: at(-24 * 60)})

      assert %{days: 30, count: 1, average: 5.0} = summary(t, ctx.admin).rating
      assert %{days: 90, count: 2, average: 3.0} = summary(t, ctx.admin, rating_days: 90).rating
      assert %{days: 90} = summary(t, ctx.admin, rating_days: "90").rating
      assert %{days: 30} = summary(t, ctx.admin, rating_days: 45).rating
    end
  end

  describe "figure (Frei gewählte Verkaufskennzahl)" do
    setup ctx do
      app = app_fixture(ctx.tenant, %{name: "Delta", apple_id: "6450099302"})
      source = SalesIntelFixtures.source!(ctx.tenant)
      # 10 downloads a day and as many IAP units as the day of the month (2.00 EUR proceeds each).
      SalesIntelFixtures.download_series(ctx.tenant, source, app, ~D[2026-08-01], ~D[2026-11-03], 10)
      SalesIntelFixtures.sales_series(ctx.tenant, source, app, ~D[2026-08-01], ~D[2026-11-03], & &1.day)
      %{figure_app: app}
    end

    test "Kennzahl und Zeitraum: downloads of 30 days against the 30 days before", ctx do
      figure = summary(ctx.tenant, ctx.admin, figure_metric: "downloads", figure_period: "30d").figure

      assert %{metric: "downloads", requested_metric: "downloads", money: false, currency: nil, period: "30d"} = figure
      assert %{from: ~D[2026-10-05], to: ~D[2026-11-03], value: 300, previous: 300, change: +0.0} = figure
      assert length(figure.trend) == 30
      assert List.last(figure.trend) == %{date: ~D[2026-11-03], value: 10}
    end

    test "earnings of the last day with financial access, 14 days of trend", ctx do
      figure = summary(ctx.tenant, ctx.admin, figure_metric: "earnings").figure

      assert %{metric: "earnings", money: true, currency: "EUR", period: "last_day"} = figure
      assert %{from: ~D[2026-11-03], to: ~D[2026-11-03], value: 6.0, previous: 4.0, change: 0.5} = figure
      assert length(figure.trend) == 14
      assert List.last(figure.trend) == %{date: ~D[2026-11-03], value: 6.0}
    end

    test "the running month and a weekly trend over 365 days", ctx do
      month = summary(ctx.tenant, ctx.admin, figure_metric: "units_sold", figure_period: "month").figure
      assert %{from: ~D[2026-11-01], to: ~D[2026-11-03], value: 6} = month

      year = summary(ctx.tenant, ctx.admin, figure_metric: "downloads", figure_period: "365d").figure
      assert year.from == ~D[2025-11-04]
      assert length(year.trend) in 52..54
    end

    test "Betrag ohne Finanzzugriff: a money measure becomes units", ctx do
      viewer = SalesFixtures.user_with_role(ctx.tenant, "viewer")
      figure = summary(ctx.tenant, viewer, figure_metric: "mrr", figure_period: "7d").figure

      assert %{metric: "units_sold", requested_metric: "mrr", money: false, currency: nil} = figure
      json = figure |> MetriOwl.Public.APIJSON.clean() |> Jason.encode!()
      refute json =~ "EUR"
    end

    test "figure of several apps sums only them", ctx do
      %{tenant: t, figure_app: app} = ctx
      figure = summary(t, ctx.admin, app_ids: [app.id, ctx.app.id], figure_metric: "downloads", figure_period: "7d")
      assert figure.figure.value == 70
      assert summary(t, ctx.admin, app_id: ctx.app.id, figure_metric: "downloads").figure.value in [nil, 0]
    end

    test "no figure without sales:read", ctx do
      token = Access.actor_for_user(ctx.tenant, ctx.admin, kind: :api_token, scopes: ["reviews:read"], token_id: "t1")
      {:ok, result} = HomeSummary.build(token, figure_metric: "downloads", now: @now)
      refute Map.has_key?(result, :figure)
    end
  end
end
