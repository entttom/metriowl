defmodule ReviewRelay.Sales.Security.ScopeTest do
  @moduledoc """
  QA: tenant isolation, app scope and financial protection of every read function that works on raw SQL, with forged
  ids, filters that name inaccessible apps, API tokens and users without a financial grant.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures
  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.{Actor, Fixtures}
  alias ReviewRelay.Sales.{AISummary, Combined, Export, Insights, Metrics, ReleaseImpact, Reports}

  @alpha_money "1111.11"
  @beta_money "2222.22"
  @foreign_money "5555.55"

  setup do
    tenant = TestTenants.a()
    other = TestTenants.b()

    alpha = app_fixture(tenant, %{name: "AlphaVisible"})
    beta = app_fixture(tenant, %{name: "BetaHiddenApp"})
    foreign = app_fixture(other, %{name: "ForeignTenantApp"})

    src = source!(tenant)
    foreign_src = source!(other)

    day = Date.add(today(), -3)

    for {app, money, sku, title} <- [
          {alpha, @alpha_money, "alpha-sku", "AlphaTitle"},
          {beta, @beta_money, "beta-secret-sku", "BetaSecretTitle"}
        ] do
      insert_daily(tenant, src, app, [
        %{report_date: day, kind: "download", units: 10, proceeds_currency: "EUR", proceeds: Decimal.new(money)}
      ])

      fact_fixture(tenant, src, app, %{
        report_date: day,
        sku: sku,
        title: title,
        product_kind: "download",
        proceeds_total: Decimal.new(money),
        units: 10
      })
    end

    insert_daily(other, foreign_src, foreign, [
      %{report_date: day, kind: "download", units: 77, proceeds_currency: "EUR", proceeds: Decimal.new(@foreign_money)}
    ])

    fact_fixture(other, foreign_src, foreign, %{
      report_date: day,
      sku: "foreign-sku",
      title: "ForeignSecretTitle",
      units: 77
    })

    alpha_insight = insight_fixture(tenant, alpha, %{insight_key: "alpha-i"})
    beta_insight = insight_fixture(tenant, beta, %{insight_key: "beta-i"})
    beta_fin = insight_fixture(tenant, beta, %{insight_key: "beta-fin", financial: true})
    alpha_fin = insight_fixture(tenant, alpha, %{insight_key: "alpha-fin", financial: true, currency: "EUR"})
    ws_insight = insight_fixture(tenant, nil, %{insight_key: "ws-i"})
    foreign_insight = insight_fixture(other, foreign, %{insight_key: "foreign-i"})

    alpha_report = report_fixture(tenant, alpha, %{period_start: ~D[2026-02-02], period_end: ~D[2026-02-08]})
    beta_report = report_fixture(tenant, beta, %{period_start: ~D[2026-02-02], period_end: ~D[2026-02-08]})
    ws_report = report_fixture(tenant, nil, %{period_start: ~D[2026-02-02], period_end: ~D[2026-02-08]})
    foreign_report = report_fixture(other, foreign, %{})

    restricted = actor_for(tenant, "viewer", apps: [alpha])
    restricted_fin = actor_for(tenant, "viewer", apps: [alpha])
    grant_financial_fixture(tenant, restricted_fin.user)
    restricted_fin = ReviewRelay.Auth.Access.actor_for_user(tenant, restricted_fin.user)

    editor = actor_for(tenant, "editor")
    admin = actor_for(tenant, "admin")
    token = %{admin | kind: :api_token, token_id: "t1", scopes: ["read"], financial?: false}

    %{
      tenant: tenant,
      other: other,
      alpha: alpha,
      beta: beta,
      foreign: foreign,
      day: day,
      restricted: restricted,
      restricted_fin: restricted_fin,
      editor: editor,
      admin: admin,
      token: token,
      ids: %{
        alpha_insight: alpha_insight.id,
        beta_insight: beta_insight.id,
        beta_fin: beta_fin.id,
        alpha_fin: alpha_fin.id,
        ws_insight: ws_insight.id,
        foreign_insight: foreign_insight.id,
        alpha_report: alpha_report.id,
        beta_report: beta_report.id,
        ws_report: ws_report.id,
        foreign_report: foreign_report.id
      }
    }
  end

  defp seen(term), do: inspect(term, limit: :infinity, printable_limit: :infinity)

  defp refute_leak(term, markers, label) do
    text = seen(term)

    for marker <- markers do
      leaked = String.contains?(text, marker)
      refute leaked, "#{label}: leaked #{marker}"
    end
  end

  defp f(app_ids \\ nil, extra \\ %{}) do
    filters(Map.merge(%{app_ids: app_ids, compare: :none}, extra))
  end

  @foreign_markers ["ForeignSecretTitle", "foreign-sku", "ForeignTenantApp", @foreign_money]
  @beta_markers ["BetaSecretTitle", "beta-secret-sku", "BetaHiddenApp"]

  describe "tenant isolation" do
    test "no metrics function of tenant A sees tenant B", ctx do
      for actor <- [ctx.admin, ctx.editor, ctx.restricted_fin] do
        results = [
          Metrics.overview(actor, f(), today: today()),
          Metrics.by_country(actor, f(), today: today()),
          Metrics.by_platform(actor, f(), today: today()),
          Metrics.by_product(actor, f(), today: today()),
          Metrics.apps_overview(actor, f(), today: today()),
          Metrics.funnel(actor, f(), today: today()),
          Metrics.subscriptions(actor, f(), today: today()),
          Metrics.availability(actor, f(), today: today()),
          Combined.series(actor, f(), today: today()),
          ReleaseImpact.compare(actor, ctx.foreign.id, today: today())
        ]

        refute_leak(results, @foreign_markers, "metrics")
      end
    end

    test "forged foreign ids in filters are harmless", ctx do
      filters = f([ctx.foreign.id])
      assert Metrics.overview(ctx.admin, filters, today: today()).kpis.current.downloads in [nil, 0]
      refute_leak(Metrics.by_product(ctx.admin, filters, today: today()), @foreign_markers, "by_product")
    end

    test "insights and reports of another tenant are not found, listed or changed", ctx do
      assert {:error, _} = Insights.get(ctx.admin, ctx.ids.foreign_insight)
      assert {:error, _} = Insights.acknowledge(ctx.admin, ctx.ids.foreign_insight)
      assert {:error, _} = Insights.resolve(ctx.admin, ctx.ids.foreign_insight)
      assert {:error, _} = Reports.get(ctx.admin, ctx.ids.foreign_report)
      assert {:error, _} = AISummary.explain(ctx.admin, {:insight, ctx.ids.foreign_insight})
      assert {:error, _} = AISummary.explain(ctx.admin, {:report, ctx.ids.foreign_report})

      listed = Insights.list(ctx.admin, state: ["open", "acknowledged", "resolved"]) |> Enum.map(& &1.id)
      refute ctx.ids.foreign_insight in listed
      refute ctx.ids.foreign_report in Enum.map(Reports.list(ctx.admin), & &1.id)

      untouched = Ash.get!(ReviewRelay.Sales.SalesInsight, ctx.ids.foreign_insight, sys(ctx.other))
      assert untouched.state == "open"
    end

    test "an actor with a forged tenant id cannot read a schema that is not a tenant id", ctx do
      forged = %{ctx.admin | tenant_id: "x; DROP SCHEMA public CASCADE"}
      assert Metrics.overview(forged, f(), today: today()).kpis.current.downloads == nil
      assert Insights.list(forged) == []
      assert Reports.list(forged) == []
    end

    test "exports never contain another tenant", ctx do
      for kind <- Export.kinds() -- [:payouts] do
        {:ok, stream, _} = Export.csv_stream(ctx.admin, kind, f(), today: today())
        refute_leak(stream |> Enum.to_list() |> IO.iodata_to_binary(), @foreign_markers, "export #{kind}")
      end
    end
  end

  describe "app scope of restricted users" do
    test "filters that name hidden apps are intersected, never trusted", ctx do
      both = f([ctx.alpha.id, ctx.beta.id])
      only_beta = f([ctx.beta.id])

      for actor <- [ctx.restricted, ctx.restricted_fin] do
        results = [
          Metrics.overview(actor, both, today: today()),
          Metrics.by_country(actor, both, today: today()),
          Metrics.by_product(actor, both, today: today()),
          Metrics.apps_overview(actor, both, today: today()),
          Combined.series(actor, both, today: today()),
          Metrics.by_product(actor, only_beta, today: today()),
          Metrics.overview(actor, only_beta, today: today()),
          Metrics.apps_overview(actor, only_beta, today: today()),
          ReleaseImpact.compare(actor, ctx.beta.id, today: today())
        ]

        refute_leak(results, @beta_markers ++ [@beta_money], "restricted metrics")
      end

      assert Metrics.overview(ctx.restricted, only_beta, today: today()).kpis.current.downloads in [nil, 0]
      assert Metrics.overview(ctx.restricted, both, today: today()).kpis.current.downloads == 10
    end

    test "the unfiltered view of a restricted user covers only the accessible apps", ctx do
      assert Metrics.overview(ctx.restricted, f(), today: today()).kpis.current.downloads == 10
      assert Metrics.overview(ctx.admin, f(), today: today()).kpis.current.downloads == 20
    end

    test "restricted exports never contain hidden apps", ctx do
      for actor <- [ctx.restricted, ctx.restricted_fin], kind <- Export.kinds() -- [:payouts] do
        {:ok, stream, _} = Export.csv_stream(actor, kind, f([ctx.alpha.id, ctx.beta.id]), today: today())
        refute_leak(stream |> Enum.to_list() |> IO.iodata_to_binary(), @beta_markers ++ [@beta_money], "export #{kind}")
      end
    end

    test "insights: hidden-app and workspace-wide ones are invisible, direct ids are not found", ctx do
      ids = ctx.restricted_fin |> Insights.list(state: ["open", "acknowledged", "resolved"]) |> Enum.map(& &1.id)
      assert ctx.ids.alpha_insight in ids
      refute ctx.ids.beta_insight in ids
      refute ctx.ids.beta_fin in ids
      refute ctx.ids.ws_insight in ids

      for key <- [:beta_insight, :beta_fin, :ws_insight] do
        assert {:error, _} = Insights.get(ctx.restricted_fin, ctx.ids[key])
        assert {:error, _} = Insights.acknowledge(ctx.restricted_fin, ctx.ids[key])
      end

      hidden = Ash.get!(ReviewRelay.Sales.SalesInsight, ctx.ids.beta_insight, sys(ctx.tenant))
      assert hidden.state == "open"
    end

    test "reports: hidden-app and workspace-wide ones are invisible", ctx do
      ids = ctx.restricted |> Reports.list() |> Enum.map(& &1.id)
      assert ctx.ids.alpha_report in ids
      refute ctx.ids.beta_report in ids
      refute ctx.ids.ws_report in ids
      assert {:error, _} = Reports.get(ctx.restricted, ctx.ids.beta_report)
      assert {:error, _} = Reports.get(ctx.restricted, ctx.ids.ws_report)
      assert {:error, _} = AISummary.explain(ctx.restricted, {:report, ctx.ids.beta_report})
    end

    test "payouts are refused for restricted users even with a financial grant", ctx do
      assert {:error, :forbidden} = Metrics.payouts(ctx.restricted_fin, f(), today: today())
    end
  end

  describe "financial protection" do
    test "non-financial actors and API tokens get no money anywhere", ctx do
      for actor <- [ctx.restricted, ctx.editor, ctx.token] do
        overview = Metrics.overview(actor, f(), today: today())
        refute Map.has_key?(overview.kpis.current, :proceeds)
        refute Map.has_key?(overview.kpis.current, :revenue)

        results = [
          overview,
          Metrics.by_country(actor, f(), today: today()),
          Metrics.by_platform(actor, f(), today: today()),
          Metrics.by_product(actor, f(), today: today()),
          Metrics.apps_overview(actor, f(), today: today()),
          Combined.series(actor, f(), today: today()),
          Reports.list(actor),
          Insights.list(actor, state: ["open", "acknowledged", "resolved"])
        ]

        refute_leak(results, [@alpha_money, @beta_money, "7.00", "4242"], "money for #{actor.kind}/#{actor.role}")
        assert {:error, :forbidden} = Metrics.payouts(actor, f(), today: today())
      end
    end

    test "non-financial exports have no money columns and payouts are refused", ctx do
      for actor <- [ctx.restricted, ctx.editor, ctx.token] do
        assert {:error, _} = Export.csv_stream(actor, :payouts, f(), today: today())

        for kind <- Export.kinds() -- [:payouts] do
          {:ok, stream, _} = Export.csv_stream(actor, kind, f(), today: today())
          csv = stream |> Enum.to_list() |> IO.iodata_to_binary()
          [header | _] = String.split(csv, "\r\n")
          refute header =~ "proceeds"
          refute header =~ "revenue"
          if kind != :insights, do: refute(header =~ "currency,")
          refute_leak(csv, [@alpha_money, @beta_money], "csv #{kind}")
        end
      end
    end

    test "financial insights are invisible and un-actionable for non-financial users", ctx do
      for actor <- [ctx.editor, ctx.token] do
        ids = actor |> Insights.list(state: ["open", "acknowledged", "resolved"]) |> Enum.map(& &1.id)
        refute ctx.ids.alpha_fin in ids
        assert {:error, _} = Insights.get(actor, ctx.ids.alpha_fin)
        assert {:error, _} = AISummary.explain(actor, {:insight, ctx.ids.alpha_fin})
      end

      assert {:ok, _} = Insights.get(ctx.restricted_fin, ctx.ids.alpha_fin)
    end

    test "the finance part of a report and finance lines are not readable by non-financial actors", ctx do
      {:ok, report} = Reports.get(ctx.editor, ctx.ids.alpha_report)
      assert report.finance == nil
      refute_leak(report, ["7.00"], "report")

      src = hd(Ash.read!(ReviewRelay.Sales.SalesSource, sys(ctx.tenant)))
      finance_line_fixture(ctx.tenant, src, ctx.alpha, %{})

      for actor <- [ctx.editor, ctx.restricted_fin, ctx.token] do
        result = read_as(actor, ReviewRelay.Sales.SalesFinanceLine)
        assert nothing_visible?(result)
      end
    end

    test "money fields of facts and daily rows are forbidden fields for non-financial reads", ctx do
      case read_as(ctx.editor, ReviewRelay.Sales.SalesDaily) do
        {:ok, rows} ->
          for row <- rows do
            refute match?(%Decimal{}, row.proceeds), "daily proceeds readable"
            refute match?(%Decimal{}, row.customer_total), "daily customer_total readable"
          end

        {:error, _} ->
          :ok
      end
    end

    test "a user without grant who is made financial and then revoked loses money on the next actor", ctx do
      assert ctx.restricted_fin.financial?
      :ok = ReviewRelay.Sales.Access.revoke(ctx.admin, ctx.restricted_fin.user_id)
      fresh = ReviewRelay.Auth.Access.actor_for_user(ctx.tenant, ctx.restricted_fin.user)
      refute Actor.financial?(fresh)
      refute Map.has_key?(Metrics.overview(fresh, f(), today: today()).kpis.current, :proceeds)
    end
  end

  describe "writes" do
    test "only admins change insights state; viewers cannot write sales resources", ctx do
      assert {:error, _} = Insights.acknowledge(ctx.restricted, ctx.ids.alpha_insight)
      assert {:error, _} = Insights.resolve(ctx.restricted, ctx.ids.alpha_insight)
      assert Ash.get!(ReviewRelay.Sales.SalesInsight, ctx.ids.alpha_insight, sys(ctx.tenant)).state == "open"

      for resource <- [ReviewRelay.Sales.SalesSource, ReviewRelay.Sales.SalesFinancialAccess] do
        refute match?({:ok, [_ | _]}, read_as(ctx.editor, resource)), "#{inspect(resource)} readable by editor"
      end

      assert {:error, _} = ReviewRelay.Sales.Access.grant(ctx.editor, ctx.restricted.user_id)
      assert {:error, _} = ReviewRelay.Sales.Access.grant(ctx.token, ctx.restricted.user_id)
      assert {:error, _} = ReviewRelay.Sales.Access.revoke(ctx.editor, ctx.restricted_fin.user_id)
      assert {:error, _} = ReviewRelay.Sales.Access.list_grants(ctx.editor)
      assert {:error, _} = ReviewRelay.Sales.Access.grant(ctx.admin, "no-such-user")
    end

    test "grants cannot cross tenants", ctx do
      foreign_user = Fixtures.user_fixture(ctx.other, %{role: "viewer"})
      assert {:error, _} = ReviewRelay.Sales.Access.grant(ctx.admin, foreign_user.id)
    end
  end
end
