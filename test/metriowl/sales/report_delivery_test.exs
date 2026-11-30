defmodule MetriOwl.Sales.ReportDeliveryTest do
  @moduledoc "Announcing generated sales reports: recipients, financial line, idempotency, audit (notifications area)."
  use MetriOwl.DataCase, async: false

  import MetriOwl.SalesAlertFixtures
  import MetriOwl.SalesFixtures, only: [grant_financial_fixture: 2, report_fixture: 3]

  alias MetriOwl.Notifications.{Notification, UserLocale}
  alias MetriOwl.Sales.{ReportDelivery, SalesReport}
  alias MetriOwl.Tenancy

  @body Jason.encode!(%{
          kpis: %{downloads: 12_345, impressions: nil},
          delta: %{downloads: %{abs: 1000, pct: 0.088}},
          reviews: %{current: %{count: 17, avg_rating: 4.1, negative: 3}},
          insights: [%{id: "i1", kind: "downloads_drop"}, %{id: "i2", kind: "downloads_surge"}]
        })
  @finance Jason.encode!(%{proceeds: %{"EUR" => "1234.56", "USD" => "99.5"}})

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant), app: app_fixture(tenant)}
  end

  defp report(ctx, attrs \\ %{}) do
    report_fixture(
      ctx.tenant,
      ctx.app,
      Map.merge(
        %{
          period_start: Date.add(today(), -7),
          period_end: Date.add(today(), -1),
          body_json: @body,
          finance_json: @finance
        },
        attrs
      )
    )
  end

  defp deliver(ctx, opts \\ []), do: ReportDelivery.deliver_due(ctx.tenant.id, opts)

  test "announces a weekly report to users with access to the app, money only for financial users", ctx do
    row = report(ctx)
    editor = user(ctx.tenant, "editor", apps: [ctx.app])
    granted = user(ctx.tenant, "viewer", apps: [ctx.app])
    grant_financial_fixture(ctx.tenant, granted)
    other = user(ctx.tenant, "viewer", apps: [app_fixture(ctx.tenant)])
    disabled = user(ctx.tenant, "viewer", enabled: false)

    assert :ok = deliver(ctx)

    assert [%Notification{type: "report", title: title, body: body, app_id: app_id}] =
             alerts_of(ctx.tenant, editor)

    assert title == "Wochenbericht: #{ctx.app.name}"
    assert app_id == ctx.app.id
    assert body =~ "Downloads: 12.345 (+8,8 %)"
    assert body =~ "Neue Reviews: 17, davon negativ: 3"
    assert body =~ "Auffällige Entwicklungen: 2"
    assert String.ends_with?(body, "\n/sales/reports/#{row.id}")
    refute body =~ ~r/EUR|USD|1234|Erlös|99,50/
    refute body =~ "Impressionen"

    for financial <- [ctx.admin, granted] do
      assert [%{body: financial_body}] = alerts_of(ctx.tenant, financial)
      assert financial_body =~ "Erlös nach Apple-Anteil: 1.234,56 EUR · 99,50 USD"
      assert financial_body =~ "Downloads: 12.345"
    end

    assert alerts_of(ctx.tenant, other) == []
    assert alerts_of(ctx.tenant, disabled) == []
  end

  test "workspace-wide monthly reports go to users with access to all apps", ctx do
    row =
      report_fixture(ctx.tenant, nil, %{
        kind: "monthly",
        period_start: ~D[2026-10-01],
        period_end: ~D[2026-10-31],
        body_json: @body
      })

    all_apps = user(ctx.tenant, "viewer")
    restricted = user(ctx.tenant, "viewer", apps: [ctx.app])

    # Fester Zeitpunkt: Berichte, deren Zeitraum länger als 31 Tage zurückliegt, werden nicht mehr zugestellt.
    deliver(ctx, now: ~U[2026-11-05 08:00:00Z])

    assert [%{title: "Monatsbericht: Alle Apps", app_id: nil, body: body}] = alerts_of(ctx.tenant, all_apps)
    assert body =~ "Zeitraum: 01.10.2026–31.10.2026"
    assert String.ends_with?(body, "/sales/reports/#{row.id}")
    assert alerts_of(ctx.tenant, restricted) == []
  end

  test "is idempotent: delivered_at, one audit entry, no second notification", ctx do
    row = report(ctx)

    deliver(ctx)
    delivered = reload(ctx.tenant, row)
    assert %DateTime{} = delivered.delivered_at
    assert [_] = alerts_of(ctx.tenant, ctx.admin)

    deliver(ctx)
    deliver(ctx, now: DateTime.add(DateTime.utc_now(), 3600, :second))
    assert [_] = alerts_of(ctx.tenant, ctx.admin)
    assert reload(ctx.tenant, row).delivered_at == delivered.delivered_at

    assert [entry] = audit(ctx.tenant, "sales.report_delivered")
    assert entry.entity_id == row.id
    assert %{"kind" => "weekly", "recipients" => 1} = Jason.decode!(entry.detail)
    refute entry.detail =~ ~r/1234|EUR/
  end

  test "already delivered reports and reports of other workspaces are left alone", ctx do
    report(ctx, %{delivered_at: DateTime.utc_now()})
    tenant_b = TestTenants.b()
    # explicit recent period: the fixture default is a pseudo-random day that can be older than `max_age_days`, in
    # which case the report is (correctly) marked stale without a notification – that made this test flaky
    row_b =
      report_fixture(tenant_b, app_fixture(tenant_b), %{
        body_json: @body,
        period_start: Date.add(today(), -7),
        period_end: Date.add(today(), -1)
      })

    deliver(ctx)
    assert alerts_of(ctx.tenant, ctx.admin) == []
    assert is_nil(reload(tenant_b, row_b).delivered_at)

    ReportDelivery.deliver_due(tenant_b.id)
    assert [_] = alerts_of(tenant_b, TestTenants.admin(tenant_b))
    assert alerts_of(ctx.tenant, ctx.admin) == []
  end

  test "English users get the report announcement in English, with English number formats", ctx do
    report(ctx)
    english = user(ctx.tenant, "viewer", apps: [ctx.app])
    UserLocale.remember(ctx.tenant.id, english.id, "en")

    deliver(ctx)

    assert [%{title: title, body: body}] = alerts_of(ctx.tenant, english)
    assert title == "Weekly report: #{ctx.app.name}"
    assert body =~ "Downloads: 12,345 (+8.8 %)"
    assert body =~ "New reviews: 17, negative: 3"
    refute body =~ ~r/EUR|Proceeds/
    assert [%{title: "Wochenbericht: " <> _}] = alerts_of(ctx.tenant, ctx.admin)
  end

  test "stale reports are marked delivered without a notification", ctx do
    row = report(ctx, %{period_start: Date.add(today(), -100), period_end: Date.add(today(), -94)})
    deliver(ctx)
    assert alerts_of(ctx.tenant, ctx.admin) == []
    assert %DateTime{} = reload(ctx.tenant, row).delivered_at
    assert [%{detail: detail}] = audit(ctx.tenant, "sales.report_delivered")
    assert %{"recipients" => 0} = Jason.decode!(detail)
  end

  test "reports without usable data still announce what is known and never show zeros", ctx do
    report(ctx, %{body_json: "{}", finance_json: nil})
    deliver(ctx)

    assert [%{body: body}] = alerts_of(ctx.tenant, ctx.admin)
    refute body =~ ~r/Downloads|Reviews|Erlös| 0\b/
    assert body =~ "Der Bericht ist unter Verkäufe → Berichte verfügbar."
  end

  test "unparsable JSON and unknown workspaces do not raise", ctx do
    report(ctx, %{body_json: "not json", finance_json: "[1]"})
    assert :ok = deliver(ctx)
    assert [_] = alerts_of(ctx.tenant, ctx.admin)
    assert :ok = ReportDelivery.deliver_due("11111111-2222-3333-4444-555555555555")
    assert :ok = ReportDelivery.deliver_due("nope")
  end

  test "a plain viewer never gets an amount, however many reports are announced", ctx do
    viewer = user(ctx.tenant, "viewer", apps: [ctx.app])
    report(ctx)
    report(ctx, %{kind: "monthly"})
    deliver(ctx)

    assert [bundle] = alerts_of(ctx.tenant, viewer)
    assert bundle.title == "2 neue Verkaufsberichte"
    assert bundle.body =~ "Wochenbericht: #{ctx.app.name}"
    assert bundle.body =~ "Monatsbericht: #{ctx.app.name}"
    refute bundle.body =~ ~r/EUR|USD|Erlös/
    assert SalesReport |> Ash.read!(Tenancy.system_opts(ctx.tenant.id)) |> Enum.all?(& &1.delivered_at)
  end

  test "several reports of one pass become one notification per user, even for financial users", ctx do
    for _ <- 1..3, do: report(ctx, %{app_id: app_fixture(ctx.tenant).id})
    report(ctx)
    deliver(ctx)

    assert [%Notification{type: "report", app_id: nil, title: title, body: body, group_key: "report:sales:" <> _}] =
             alerts_of(ctx.tenant, ctx.admin)

    assert title == "4 neue Verkaufsberichte"
    assert body |> String.split("\n") |> List.last() == "/sales/reports"
    refute body =~ ~r/EUR|USD|Erlös/

    assert [_, _, _, _] = audits = audit(ctx.tenant, "sales.report_delivered")
    assert Enum.all?(audits, &(Jason.decode!(&1.detail)["recipients"] >= 1))
  end

  test "reports of a muted app are left out, the report toggle turns announcements off", ctx do
    muted = user(ctx.tenant, "viewer", apps: [ctx.app])
    off = user(ctx.tenant, "viewer", apps: [ctx.app])
    save_prefs(ctx.tenant, muted, %{muted_app_ids_json: Jason.encode!([ctx.app.id])})
    save_prefs(ctx.tenant, off, %{report_sales_enabled: false})
    report(ctx)
    deliver(ctx)

    assert alerts_of(ctx.tenant, muted) == []
    assert alerts_of(ctx.tenant, off) == []
    assert [_] = alerts_of(ctx.tenant, ctx.admin)
  end

  defp save_prefs(tenant, user, attrs) do
    MetriOwl.Notifications.NotificationPreference
    |> Ash.Changeset.for_create(:create, Map.put(attrs, :user_id, user.id))
    |> Ash.create!(Tenancy.system_opts(tenant.id))
  end
end
