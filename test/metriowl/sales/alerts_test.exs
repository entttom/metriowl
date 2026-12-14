defmodule MetriOwl.Sales.AlertsTest do
  @moduledoc """
  Alert rules, thresholds, history suppression, dedupe, flood control, financial recipients, channels and source
  failures of `MetriOwl.Sales.Alerts` (notifications area, new `sales_alert` event type).
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications
  import MetriOwl.SalesAlertFixtures
  import MetriOwl.SalesFixtures, only: [grant_financial_fixture: 2, source_fixture: 2]

  require Ash.Query

  alias MetriOwl.Notifications.{EmailDelivery, Notification, UserLocale, WebhookDelivery, Webhooks}
  alias MetriOwl.Sales.{Alerts, SalesAlertRule, SalesInsight}
  alias MetriOwl.{Tenancy, UserError}

  setup do
    MetriOwl.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant)
    %{tenant: tenant, admin: admin, app: app, admin_actor: actor(tenant, admin)}
  end

  defp run(tenant, opts \\ []), do: Alerts.run_tenant(tenant.id, opts)
  defp rule(rules, kind, app_id \\ nil), do: Enum.find(rules, &(&1.kind == kind and &1.app_id == app_id))

  # ------------------------------------------------------------------------------------------------ rules

  describe "list_rules/1" do
    test "members see one virtual default rule per kind with the documented thresholds", ctx do
      viewer = actor(ctx.tenant, user(ctx.tenant, "viewer"))
      rules = Alerts.list_rules(viewer)

      assert Enum.map(rules, & &1.kind) == Alerts.kinds()
      assert Enum.all?(rules, &(&1.id == nil and &1.app_id == nil and &1.enabled and &1.min_severity == "warning"))

      assert %{threshold_pct: threshold, min_sample: 10, min_history_days: 14, cooldown_hours: 48} =
               rule(rules, "revenue_drop")

      assert Decimal.equal?(threshold, 20)
      assert rule(rules, "sync_failure").threshold_pct == nil
      assert rule(rules, "sync_failure").cooldown_hours == 24
      # Reading never writes.
      assert Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id)) == []
    end

    test "a stored all-apps rule replaces the default; restricted users only see rules of their apps", ctx do
      other = app_fixture(ctx.tenant)
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", threshold_pct: 45})
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", app_id: ctx.app.id})
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", app_id: other.id})

      restricted = actor(ctx.tenant, user(ctx.tenant, "viewer", apps: [ctx.app]))
      rules = restricted |> Alerts.list_rules() |> Enum.filter(&(&1.kind == "download_change"))

      assert [%{app_id: nil, id: id}, %{app_id: app_id}] = rules
      assert is_binary(id)
      assert app_id == ctx.app.id
      assert Decimal.equal?(hd(rules).threshold_pct, 45)
    end

    test "rules of another workspace are invisible", ctx do
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "revenue_drop", threshold_pct: 77})
      other_admin = actor(TestTenants.b(), TestTenants.admin(TestTenants.b()))
      assert Alerts.list_rules(other_admin) |> rule("revenue_drop") |> Map.fetch!(:id) == nil
    end

    test "non-members and infrastructure errors give an empty list" do
      assert Alerts.list_rules(%MetriOwl.Actor{kind: :server_admin}) == []
      assert Alerts.list_rules(nil) == []
    end
  end

  describe "save_rule/2" do
    test "creates and updates by [kind, app_id], keeps omitted values, audits", ctx do
      assert {:ok, %{id: id, threshold_pct: threshold, min_sample: 10, cooldown_hours: 48}} =
               Alerts.save_rule(ctx.admin_actor, %{kind: "revenue_drop", threshold_pct: "12,5"})

      assert Decimal.equal?(threshold, Decimal.new("12.5"))

      assert {:ok, %{id: ^id, enabled: false, min_sample: 30, threshold_pct: still}} =
               Alerts.save_rule(ctx.admin_actor, %{"kind" => "revenue_drop", "enabled" => "false", "min_sample" => "30"})

      assert Decimal.equal?(still, Decimal.new("12.5"))
      assert [_] = Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id))

      assert {:ok, %{app_id: app_id}} = Alerts.save_rule(ctx.admin_actor, %{kind: "revenue_drop", app_id: ctx.app.id})
      assert app_id == ctx.app.id
      assert [_, _] = Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id))

      assert [first, _second, _third] = audit(ctx.tenant, "sales.alert_rule_saved")
      assert first.entity_type == "sales_alert_rule"
      assert Jason.decode!(first.detail)["kind"] == "revenue_drop"
      assert first.actor =~ "web:"
    end

    test "validates kind, app, numbers and severity with bilingual messages", ctx do
      save = &Alerts.save_rule(ctx.admin_actor, &1)

      assert {:error, %UserError{de: "Unbekannte Regelart."}} = save.(%{kind: "nope"})
      assert {:error, %UserError{de: "App nicht gefunden."}} = save.(%{kind: "revenue_drop", app_id: "missing"})

      assert {:error, %UserError{en: "The rule for import failures applies to all apps."}} =
               save.(%{kind: "sync_failure", app_id: ctx.app.id})

      assert {:error, %UserError{de: "Der Schwellenwert muss größer als 0 und höchstens 100 Prozent sein."}} =
               save.(%{kind: "revenue_drop", threshold_pct: 101})

      assert {:error, %UserError{}} = save.(%{kind: "revenue_drop", threshold_pct: 0})
      assert {:error, %UserError{}} = save.(%{kind: "revenue_drop", threshold_pct: "abc"})
      assert {:ok, _} = save.(%{kind: "download_change", threshold_pct: 250})
      assert {:error, %UserError{}} = save.(%{kind: "download_change", threshold_pct: 1001})
      assert {:error, %UserError{}} = save.(%{kind: "download_change", min_sample: -1})
      assert {:error, %UserError{}} = save.(%{kind: "download_change", min_sample: "x"})
      assert {:error, %UserError{}} = save.(%{kind: "download_change", min_history_days: 731})
      assert {:error, %UserError{}} = save.(%{kind: "download_change", cooldown_hours: 2161})

      assert {:error, %UserError{de: "Ungültige Mindest-Schwere."}} =
               save.(%{kind: "download_change", min_severity: "huge"})

      assert {:error, %UserError{}} = save.(%{kind: "download_change", enabled: "maybe"})

      # Nothing invalid was stored or audited.
      assert [%{kind: "download_change"}] = Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id))
      assert [_] = audit(ctx.tenant, "sales.alert_rule_saved")
    end

    test "only administrators can save; another workspace's app is not found", ctx do
      for role <- ["viewer", "editor"] do
        actor = actor(ctx.tenant, user(ctx.tenant, role))

        assert {:error, %UserError{de: "Nur Administratoren dürfen Alarmregeln ändern."}} =
                 Alerts.save_rule(actor, %{kind: "revenue_drop", threshold_pct: 5})
      end

      assert {:error, %UserError{}} = Alerts.save_rule(%MetriOwl.Actor{kind: :system}, %{kind: "revenue_drop"})
      assert {:error, %UserError{}} = Alerts.save_rule(nil, %{kind: "revenue_drop"})
      assert Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id)) == []
      assert audit(ctx.tenant, "sales.alert_rule_saved") == []

      tenant_b = TestTenants.b()
      admin_b = actor(tenant_b, TestTenants.admin(tenant_b))

      assert {:error, %UserError{de: "App nicht gefunden."}} =
               Alerts.save_rule(admin_b, %{kind: "revenue_drop", app_id: ctx.app.id})

      assert {:ok, %{id: id}} = Alerts.save_rule(admin_b, %{kind: "revenue_drop", threshold_pct: 10})
      assert is_binary(id)
      assert Ash.read!(SalesAlertRule, Tenancy.system_opts(ctx.tenant.id)) == []
    end
  end

  # ------------------------------------------------------------------------------------------------ thresholds

  describe "run_tenant/1 rules and thresholds" do
    setup ctx do
      ready_source(ctx.tenant, ctx.app)
      :ok
    end

    test "a drop beyond the threshold notifies users with access once, in German with a link", ctx do
      insight(ctx.tenant, ctx.app)
      watcher = user(ctx.tenant, "viewer", apps: [ctx.app])
      stranger = user(ctx.tenant, "viewer", apps: [app_fixture(ctx.tenant)])

      assert :ok = run(ctx.tenant)

      assert [%{title: title, body: body, type: "sales_alert", app_id: app_id}] = alerts_of(ctx.tenant, watcher)
      assert app_id == ctx.app.id
      assert title == "Downloads gesunken: #{ctx.app.name}"
      assert body =~ "70 statt 120 (-42 %)"
      assert body =~ "Aussagekraft: hoch."
      assert body =~ "zeitliches Zusammentreffen, keine bewiesene Ursache"
      assert String.ends_with?(body, "\n/sales/insights")
      refute body =~ "verursacht"

      assert [_] = alerts_of(ctx.tenant, ctx.admin)
      assert alerts_of(ctx.tenant, stranger) == []
    end

    test "English texts are available for callers with a language source", ctx do
      {title, body} = MetriOwl.Sales.AlertText.insight(insight(ctx.tenant, ctx.app), ctx.app.name, "en")
      assert title == "Downloads dropped: #{ctx.app.name}"
      assert body =~ "70 instead of 120 (-42 %)"
      assert body =~ "Confidence: high."
    end

    test "threshold_pct decides: 30 % default fires, 50 % does not, surge needs the change in either direction", ctx do
      insight(ctx.tenant, ctx.app)
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", threshold_pct: 50})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []

      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", threshold_pct: 40})
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      surge =
        insight(ctx.tenant, ctx.app, %{
          kind: "downloads_surge",
          observed_value: Decimal.new("200"),
          baseline_value: Decimal.new("100")
        })

      run(ctx.tenant)
      assert [_, second] = alerts_of(ctx.tenant, ctx.admin)
      assert second.title =~ "Downloads gestiegen"
      assert second.body =~ "200 statt 100 (+100 %)"
      assert reload(ctx.tenant, surge).notified_at
    end

    test "a drop kind with a rising metric, and a metric insight without a computable change, never alert", ctx do
      insight(ctx.tenant, ctx.app, %{observed_value: Decimal.new("150"), baseline_value: Decimal.new("100")})
      insight(ctx.tenant, ctx.app, %{observed_value: nil, baseline_value: nil, change_pct: nil})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []
    end

    test "the stored change ratio is used when observed and baseline are missing", ctx do
      insight(ctx.tenant, ctx.app, %{observed_value: nil, baseline_value: nil, change_pct: Decimal.new("-0.5")})
      run(ctx.tenant)
      assert [%{body: body}] = alerts_of(ctx.tenant, ctx.admin)
      assert body =~ "Veränderung: -50 %"
    end

    test "min_sample, min_severity, confidence and a disabled rule suppress", ctx do
      small = insight(ctx.tenant, ctx.app, %{sample_size: 10})
      info = insight(ctx.tenant, ctx.app, %{severity: "info"})
      low = insight(ctx.tenant, ctx.app, %{confidence: "low"})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []
      assert Enum.all?([small, info, low], &is_nil(reload(ctx.tenant, &1).notified_at))

      assert {:ok, _} =
               Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", min_sample: 5, min_severity: "info"})

      run(ctx.tenant)
      # `low` confidence stays quiet.
      assert length(alerts_of(ctx.tenant, ctx.admin)) == 2
      assert is_nil(reload(ctx.tenant, low).notified_at)

      other = insight(ctx.tenant, ctx.app)
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", enabled: false})
      run(ctx.tenant)
      assert is_nil(reload(ctx.tenant, other).notified_at)
    end

    test "an app rule overrides the all-apps rule for that app only", ctx do
      other_app = app_fixture(ctx.tenant)
      ready_source(ctx.tenant, other_app)
      insight(ctx.tenant, ctx.app)
      insight(ctx.tenant, other_app)

      assert {:ok, _} =
               Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", app_id: ctx.app.id, enabled: false})

      run(ctx.tenant)
      assert [%{app_id: app_id}] = alerts_of(ctx.tenant, ctx.admin)
      assert app_id == other_app.id
    end

    test "kinds map to their rule: conversion, release, combination and sales units", ctx do
      insight(ctx.tenant, ctx.app, %{
        kind: "conversion_decline",
        metric: "conversion",
        observed_value: Decimal.new("0.02"),
        baseline_value: Decimal.new("0.04"),
        sample_size: 500
      })

      insight(ctx.tenant, ctx.app, %{
        kind: "rating_drop_after_release",
        observed_value: Decimal.new("3.1"),
        baseline_value: Decimal.new("4.2"),
        change_pct: nil
      })

      insight(ctx.tenant, ctx.app, %{
        kind: "negative_reviews_sales_down",
        observed_value: nil,
        baseline_value: nil,
        change_pct: nil
      })

      insight(ctx.tenant, ctx.app, %{
        kind: "sales_drop",
        metric: "units_sold",
        observed_value: Decimal.new("40"),
        baseline_value: Decimal.new("100")
      })

      insight(ctx.tenant, ctx.app, %{
        kind: "sales_surge",
        observed_value: Decimal.new("300"),
        baseline_value: Decimal.new("100")
      })

      run(ctx.tenant, flood_cap: 10)
      titles = ctx.tenant |> alerts_of(ctx.admin) |> Enum.map(& &1.title)

      assert Enum.any?(titles, &String.starts_with?(&1, "Conversion gesunken"))
      assert Enum.any?(titles, &String.starts_with?(&1, "Bewertung nach Release gesunken"))
      assert Enum.any?(titles, &String.starts_with?(&1, "Negative Reviews bei sinkenden Verkäufen"))
      assert Enum.any?(titles, &String.starts_with?(&1, "Verkäufe gesunken"))
      refute Enum.any?(titles, &String.contains?(&1, "gestiegen"))

      bodies = ctx.tenant |> alerts_of(ctx.admin) |> Enum.map(& &1.body)
      assert Enum.any?(bodies, &(&1 =~ "2,0 % statt 4,0 % (-50 %)"))
      assert Enum.any?(bodies, &(&1 =~ "Ø 3,1 statt Ø 4,2"))
      assert Enum.any?(bodies, &(&1 =~ "40 statt 100 (-60 %)"))
    end

    test "insights of another workspace and acknowledged or resolved ones are ignored", ctx do
      tenant_b = TestTenants.b()
      app_b = app_fixture(tenant_b)
      ready_source(tenant_b, app_b)
      insight(tenant_b, app_b)
      insight(ctx.tenant, ctx.app, %{state: "acknowledged"})
      insight(ctx.tenant, ctx.app, %{state: "resolved"})

      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []
      assert alerts_of(tenant_b, TestTenants.admin(tenant_b)) == []

      run(tenant_b)
      assert [_] = alerts_of(tenant_b, TestTenants.admin(tenant_b))
      assert alerts_of(ctx.tenant, ctx.admin) == []
    end

    test "never raises, also for unknown or disabled workspaces" do
      assert :ok = Alerts.run_tenant("11111111-2222-3333-4444-555555555555")
      assert :ok = Alerts.run_tenant("not a tenant id")
    end
  end

  # ------------------------------------------------------------------------------------------------ history

  describe "run_tenant/1 suppresses historical imports" do
    test "insights whose period ended more than 3 days ago are skipped", ctx do
      ready_source(ctx.tenant, ctx.app)
      old = insight(ctx.tenant, ctx.app, %{period_end: Date.add(today(), -4)})
      recent = insight(ctx.tenant, ctx.app, %{period_end: Date.add(today(), -3)})

      run(ctx.tenant)
      assert [%{}] = alerts_of(ctx.tenant, ctx.admin)
      assert is_nil(reload(ctx.tenant, old).notified_at)
      assert reload(ctx.tenant, recent).notified_at
    end

    test "backfilling and brand-new sources stay silent until the warm-up is over", ctx do
      source = ready_source(ctx.tenant, ctx.app, %{status: "backfilling"})
      insight(ctx.tenant, ctx.app)

      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []

      update!(ctx.tenant, source, %{status: "ok"})
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      # The first report of another source was fetched one hour ago: its first backfill just finished.
      fresh_app = app_fixture(ctx.tenant)
      fresh = source_fixture(ctx.tenant, %{created_at: ago(30)})
      MetriOwl.SalesFixtures.product_fixture(ctx.tenant, fresh, fresh_app)

      first_import =
        MetriOwl.SalesFixtures.import_fixture(ctx.tenant, fresh, %{
          period_start: Date.add(today(), -100),
          period_end: Date.add(today(), -100),
          fetched_at: ago(0, 1)
        })

      fresh_insight = insight(ctx.tenant, fresh_app)
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)
      assert is_nil(reload(ctx.tenant, fresh_insight).notified_at)

      update!(ctx.tenant, first_import, %{fetched_at: ago(3)})
      run(ctx.tenant)
      assert [_, _] = alerts_of(ctx.tenant, ctx.admin)
    end

    test "less than min_history_days of imported history before the insight is not enough", ctx do
      source = source_fixture(ctx.tenant, %{created_at: ago(10)})
      MetriOwl.SalesFixtures.product_fixture(ctx.tenant, source, ctx.app)

      MetriOwl.SalesFixtures.import_fixture(ctx.tenant, source, %{
        period_start: Date.add(today(), -10),
        period_end: Date.add(today(), -10),
        fetched_at: ago(10)
      })

      insight(ctx.tenant, ctx.app, %{period_start: Date.add(today(), -6)})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []

      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "download_change", min_history_days: 3})
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)
    end

    test "demo sources have synthetic history and are exempt", ctx do
      source = source_fixture(ctx.tenant, %{demo: true, vendor_number: nil, name: "Demo"})
      MetriOwl.SalesFixtures.product_fixture(ctx.tenant, source, ctx.app)
      insight(ctx.tenant, ctx.app)
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)
    end
  end

  # ------------------------------------------------------------------------------------------------ dedupe

  describe "run_tenant/1 dedupe, escalation and cooldown" do
    setup ctx do
      ready_source(ctx.tenant, ctx.app)
      :ok
    end

    test "one notification per insight; repeated runs stay quiet", ctx do
      row = insight(ctx.tenant, ctx.app)
      run(ctx.tenant)
      run(ctx.tenant)
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)
      assert %DateTime{} = reload(ctx.tenant, row).notified_at
      assert [%{entity_id: id}] = audit(ctx.tenant, "sales.alert_notified")
      assert id == row.id
    end

    test "a severity escalation notifies again, a repeat of the same severity does not", ctx do
      row = insight(ctx.tenant, ctx.app, %{severity: "warning"})
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      update!(ctx.tenant, row, %{severity: "critical"})
      run(ctx.tenant)
      assert [_, escalated] = alerts_of(ctx.tenant, ctx.admin)
      assert escalated.title =~ "Downloads gesunken"

      run(ctx.tenant)
      assert [_, _] = alerts_of(ctx.tenant, ctx.admin)

      update!(ctx.tenant, row, %{severity: "warning"})
      run(ctx.tenant)
      assert [_, _] = alerts_of(ctx.tenant, ctx.admin)
    end

    test "after resolving and the cooldown the same insight can alert again; within the cooldown it cannot", ctx do
      row = insight(ctx.tenant, ctx.app)
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      resolved = update!(ctx.tenant, row, %{state: "resolved", resolved_at: DateTime.utc_now()})

      # Cooldown (48 h) not over: stays armed as notified, reopening is silent.
      run(ctx.tenant)
      assert reload(ctx.tenant, resolved).notified_at
      update!(ctx.tenant, resolved, %{state: "open", resolved_at: nil})
      run(ctx.tenant)
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      # 49 hours later it is resolved again, the cooldown has passed and the insight is re-armed.
      later = DateTime.add(DateTime.utc_now(), 49 * 3600, :second)
      update!(ctx.tenant, resolved, %{state: "resolved", resolved_at: later})
      run(ctx.tenant, now: later)
      assert is_nil(reload(ctx.tenant, resolved).notified_at)

      update!(ctx.tenant, resolved, %{state: "open", resolved_at: nil})
      run(ctx.tenant, now: later)
      assert [_, _] = alerts_of(ctx.tenant, ctx.admin)
    end
  end

  # ------------------------------------------------------------------------------------------------ flood

  describe "run_tenant/1 flood control" do
    setup ctx do
      ready_source(ctx.tenant, ctx.app)
      :ok
    end

    test "at most five alerts per hour, the rest becomes one summary without figures", ctx do
      rows = for n <- 1..8, do: insight(ctx.tenant, ctx.app, %{severity: if(n <= 2, do: "critical", else: "warning")})
      viewer = user(ctx.tenant, "viewer", apps: [ctx.app])

      run(ctx.tenant)

      for recipient <- [ctx.admin, viewer] do
        alerts = alerts_of(ctx.tenant, recipient)
        assert length(alerts) == 6
        assert [summary] = Enum.filter(alerts, &String.contains?(&1.title, "weitere"))
        assert summary.title == "3 weitere Umsatz-Hinweise"
        refute summary.body =~ ~r/\d/
        assert String.ends_with?(summary.body, "/sales/insights")
      end

      # The two critical insights are among the individually announced ones.
      criticals = Enum.filter(alerts_of(ctx.tenant, ctx.admin), &(&1.title =~ "Downloads gesunken"))
      assert length(criticals) == 5

      # Everything is marked, so later runs (even in the next hour) do not repeat or add anything.
      assert Enum.all?(rows, &reload(ctx.tenant, &1).notified_at)
      run(ctx.tenant)
      run(ctx.tenant, now: DateTime.add(DateTime.utc_now(), 2 * 3600, :second))
      assert length(alerts_of(ctx.tenant, ctx.admin)) == 6
      assert length(audit(ctx.tenant, "sales.alert_notified")) == 5
      assert length(audit(ctx.tenant, "sales.alert_summarized")) == 3
    end

    test "the cap is a rolling hourly budget across runs", ctx do
      for _ <- 1..3, do: insight(ctx.tenant, ctx.app)
      run(ctx.tenant, flood_cap: 2)
      assert length(alerts_of(ctx.tenant, ctx.admin)) == 3

      for _ <- 1..2, do: insight(ctx.tenant, ctx.app)
      run(ctx.tenant, flood_cap: 2)
      # Budget exhausted within the hour: both new ones collapse into a summary.
      assert [_, _, _, summary] = alerts_of(ctx.tenant, ctx.admin)
      assert summary.title == "2 weitere Umsatz-Hinweise"

      for _ <- 1..2, do: insight(ctx.tenant, ctx.app)
      run(ctx.tenant, flood_cap: 2, now: DateTime.add(DateTime.utc_now(), 2 * 3600, :second))
      assert length(alerts_of(ctx.tenant, ctx.admin)) == 6
    end
  end

  # ------------------------------------------------------------------------------------------------ financial

  describe "run_tenant/1 financial insights" do
    setup ctx do
      ready_source(ctx.tenant, ctx.app)
      :ok
    end

    test "only financial recipients get them, with the amount; everybody else gets nothing", ctx do
      editor = user(ctx.tenant, "editor")
      granted = user(ctx.tenant, "viewer", apps: [ctx.app])
      grant_financial_fixture(ctx.tenant, granted)
      viewer = user(ctx.tenant, "viewer", apps: [ctx.app])
      stranger_admin_like = user(ctx.tenant, "viewer", apps: [app_fixture(ctx.tenant)])
      grant_financial_fixture(ctx.tenant, stranger_admin_like)

      financial_insight(ctx.tenant, ctx.app)
      run(ctx.tenant)

      assert [%{title: "Umsatzrückgang: " <> _, body: body}] = alerts_of(ctx.tenant, ctx.admin)
      assert body =~ "1.234,56 EUR statt 2.000,00 EUR (-38 %)"
      assert [%{body: granted_body}] = alerts_of(ctx.tenant, granted)
      assert granted_body =~ "1.234,56 EUR"

      for recipient <- [editor, viewer, stranger_admin_like] do
        assert alerts_of(ctx.tenant, recipient) == []
      end
    end

    test "a non-financial insight never carries money, even if a currency is set", ctx do
      insight(ctx.tenant, ctx.app, %{currency: "EUR"})
      insight(ctx.tenant, ctx.app, %{kind: "sales_drop", metric: "units_sold"})
      viewer = user(ctx.tenant, "viewer", apps: [ctx.app])

      run(ctx.tenant)
      all = alerts_of(ctx.tenant, viewer)
      assert length(all) == 2

      for %{title: title, body: body} <- all do
        refute title <> body =~ ~r/EUR|USD|€|\$/
      end
    end

    test "workspace-wide insights go to users with access to all apps only", ctx do
      all_apps = user(ctx.tenant, "viewer")
      restricted = user(ctx.tenant, "viewer", apps: [ctx.app])
      insight(ctx.tenant, nil)

      run(ctx.tenant)
      assert [%{title: title, app_id: nil}] = alerts_of(ctx.tenant, all_apps)
      assert title == "Downloads gesunken: Alle Apps"
      assert alerts_of(ctx.tenant, restricted) == []
    end

    test "the webhook event has ids and a financial flag but no figures", ctx do
      assert {:ok, _} =
               Webhooks.save_endpoint(ctx.admin_actor, %{
                 name: "Sales hook",
                 url: "https://hooks.example.com/sales",
                 events: ["sales.insight.created"]
               })

      financial_insight(ctx.tenant, ctx.app)
      insight(ctx.tenant, ctx.app)
      run(ctx.tenant)

      deliveries = WebhookDelivery |> Ash.read!(Tenancy.system_opts(ctx.tenant.id))
      assert length(deliveries) == 2

      for delivery <- deliveries do
        assert delivery.event == "sales.insight.created"
        payload = Jason.decode!(delivery.payload_json)
        refute delivery.payload_json =~ ~r/1234|2000|EUR|observed|baseline|proceeds|amount/i
        assert %{"insightId" => _, "kind" => _, "severity" => "warning", "financial" => financial?} = payload["data"]
        assert is_boolean(financial?)
      end

      assert "sales.insight.created" in Webhooks.events()
    end
  end

  # ------------------------------------------------------------------------------------------------ channels

  describe "run_tenant/1 respects personal settings" do
    setup ctx do
      ready_source(ctx.tenant, ctx.app)
      :ok
    end

    test "a user who switched the sales_alert cells off gets nothing, others do; the cells default to on", ctx do
      quiet = user(ctx.tenant, "viewer", apps: [ctx.app])
      loud = user(ctx.tenant, "viewer", apps: [ctx.app])

      for channel <- MetriOwl.Notifications.Preferences.channels(),
          do: matrix_cell(ctx.tenant, quiet, "sales_alert", channel, false)

      assert MetriOwl.Notifications.Preferences.matrix(ctx.tenant.id, loud.id)["sales_alert:web"]

      insight(ctx.tenant, ctx.app)
      run(ctx.tenant)

      assert alerts_of(ctx.tenant, quiet) == []
      assert [_] = alerts_of(ctx.tenant, loud)
    end

    test "the e-mail channel follows the matrix, the digest and quiet hours", ctx do
      smtp_fixture(ctx.tenant)
      fake_smtp()

      digest = user(ctx.tenant, "viewer", apps: [ctx.app], email: "digest#{unique()}@example.test")
      preferences_fixture(ctx.tenant, digest, %{email_enabled: true, email_digest_enabled: true})

      mailed = user(ctx.tenant, "viewer", apps: [ctx.app], email: "mail#{unique()}@example.test")
      preferences_fixture(ctx.tenant, mailed, %{email_enabled: true})

      muted = user(ctx.tenant, "viewer", apps: [ctx.app], email: "muted#{unique()}@example.test")
      preferences_fixture(ctx.tenant, muted, %{email_enabled: true})
      matrix_cell(ctx.tenant, muted, "sales_alert", "email", false)

      night = user(ctx.tenant, "viewer", apps: [ctx.app], email: "night#{unique()}@example.test")

      preferences_fixture(ctx.tenant, night, %{
        email_enabled: true,
        quiet_hours_enabled: true,
        quiet_start: "00:00",
        quiet_end: "23:59",
        timezone: "Etc/UTC"
      })

      insight(ctx.tenant, ctx.app)
      run(ctx.tenant)

      assert [%{email_status: "digest_pending"}] = alerts_of(ctx.tenant, digest)
      assert [%{email_status: "pending"}] = alerts_of(ctx.tenant, mailed)
      assert [%{email_status: "skipped"}] = alerts_of(ctx.tenant, muted)
      assert [%{email_status: "pending"}] = alerts_of(ctx.tenant, night)

      result = EmailDelivery.process_pending(ctx.tenant.id, 50)
      now = DateTime.utc_now()

      # Quiet hours hold the night owl's mail back (except in the last minute of the quiet window).
      unless now.hour == 23 and now.minute == 59 do
        assert result.deferred == 1
        assert [%{email_status: "pending"}] = alerts_of(ctx.tenant, night)
      end

      assert [%{email_status: "sent"}] = alerts_of(ctx.tenant, mailed)
    end
  end

  # ------------------------------------------------------------------------------------------------ sources

  describe "run_tenant/1 sync failures" do
    test "a failing source alerts administrators once per failure episode", ctx do
      source =
        source_fixture(ctx.tenant, %{
          status: "error",
          last_error: "Apple lehnt den Zugriff ab (403).\n\nSecret-ish   spaces"
        })

      admin2 = user(ctx.tenant, "admin")
      editor = user(ctx.tenant, "editor")

      run(ctx.tenant)

      assert [%{title: title, body: body, app_id: nil}] = alerts_of(ctx.tenant, ctx.admin)
      assert title == "Verkaufsdaten-Abruf gestört: #{source.name}"
      assert body =~ "Der letzte Abruf ist fehlgeschlagen."
      assert body =~ "Meldung: Apple lehnt den Zugriff ab (403). Secret-ish spaces"
      assert body =~ "fehlende Tage werden nicht als 0 gezählt"
      assert String.ends_with?(body, "\n/stores")
      assert [_] = alerts_of(ctx.tenant, admin2)
      assert alerts_of(ctx.tenant, editor) == []

      # Still failing: no repeat, even long after the cooldown.
      run(ctx.tenant)
      run(ctx.tenant, now: DateTime.add(DateTime.utc_now(), 72 * 3600, :second))
      assert [_] = alerts_of(ctx.tenant, ctx.admin)

      # Recovered after the notification, fails again after the 24 h cooldown: a new episode.
      later = DateTime.add(DateTime.utc_now(), 30 * 3600, :second)

      update!(ctx.tenant, source, %{
        status: "ok",
        last_error: nil,
        last_success_at: DateTime.add(DateTime.utc_now(), 3600, :second)
      })

      update!(ctx.tenant, source, %{status: "attention", last_error: "Keine Berechtigung"})
      run(ctx.tenant, now: later)
      assert [_, second] = alerts_of(ctx.tenant, ctx.admin)
      assert second.body =~ "Zugriffsrechte oder die Verbindung brauchen Aufmerksamkeit"
    end

    test "healthy, paused, demo and error-free sources and a disabled rule stay silent", ctx do
      source_fixture(ctx.tenant, %{status: "ok"})
      source_fixture(ctx.tenant, %{status: "paused", last_error: "alt"})
      source_fixture(ctx.tenant, %{status: "error", last_error: nil})
      source_fixture(ctx.tenant, %{status: "error", last_error: "Demo", demo: true, vendor_number: nil})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []

      source_fixture(ctx.tenant, %{status: "error", last_error: "kaputt"})
      assert {:ok, _} = Alerts.save_rule(ctx.admin_actor, %{kind: "sync_failure", enabled: false})
      run(ctx.tenant)
      assert alerts_of(ctx.tenant, ctx.admin) == []
    end

    test "a sync_failure insight alerts administrators only and is not doubled by its source", ctx do
      source = source_fixture(ctx.tenant, %{status: "error", last_error: "Format unbekannt"})
      editor = user(ctx.tenant, "editor")

      insight(ctx.tenant, nil, %{
        kind: "sync_failure",
        metric: nil,
        insight_key: "sync_failure:#{source.id}",
        severity: "critical",
        observed_value: nil,
        baseline_value: nil,
        change_pct: nil,
        sample_size: 0,
        confidence: "low",
        period_start: Date.add(today(), -32),
        period_end: Date.add(today(), -30),
        evidence_json:
          Jason.encode!(%{"params" => %{"message" => "invalid_report: total rows 5 does not match 10 data rows"}})
      })

      run(ctx.tenant)
      assert [%{title: title, body: body}] = alerts_of(ctx.tenant, ctx.admin)
      assert title == "Verkaufsdaten-Abruf gestört: Alle Apps"
      assert body =~ "Gestört seit: " <> Calendar.strftime(Date.add(today(), -32), "%d.%m.%Y")
      assert body =~ "Meldung: invalid_report: total rows 5 does not match 10 data rows"
      refute body =~ "Betroffener Zeitraum"
      assert alerts_of(ctx.tenant, editor) == []
      assert audit(ctx.tenant, "sales.alert_notified") |> length() == 1
    end

    test "the notification is a plain row of type source_error (needs an admin to act)", ctx do
      source_fixture(ctx.tenant, %{status: "error", last_error: "kaputt"})
      run(ctx.tenant)
      assert [%Notification{type: "source_error"}] = alerts_of(ctx.tenant, ctx.admin)
      assert SalesInsight |> Ash.read!(Tenancy.system_opts(ctx.tenant.id)) == []
    end
  end

  test "each recipient gets the alert in their own language (UserLocale), German by default", ctx do
    english = user(ctx.tenant, "admin")
    UserLocale.remember(ctx.tenant.id, english.id, "en")
    source_fixture(ctx.tenant, %{status: "error", last_error: "kaputt", name: "Konto"})

    run(ctx.tenant)

    assert [%{title: "Sales data import failing: Konto", body: en_body}] = alerts_of(ctx.tenant, english)
    assert en_body =~ "missing days are not counted as 0"
    assert [%{title: "Verkaufsdaten-Abruf gestört: Konto"}] = alerts_of(ctx.tenant, ctx.admin)

    # switching back to German removes the preference
    UserLocale.remember(ctx.tenant.id, english.id, "de")
    assert UserLocale.get(ctx.tenant.id, english.id) == "de"
  end

  test "alert texts say what they know: no zeros for missing figures, locale pairs differ" do
    alias MetriOwl.Sales.AlertText

    assert AlertText.int(nil, "de") == nil
    assert AlertText.int(1_234_567, "de") == "1.234.567"
    assert AlertText.int(1_234_567, "en") == "1,234,567"
    assert AlertText.money(Decimal.new("5"), "EUR", "de") == "5,00 EUR"
    assert AlertText.money(Decimal.new("5"), nil, "de") == nil
    assert AlertText.signed_percent(Decimal.new("-4.25"), "de") == "-4,3 %"
    assert AlertText.signed_percent(Decimal.new("12.4"), "en") == "+12 %"
    assert AlertText.period(~D[2026-02-02], ~D[2026-02-08], "de") == "02.02.2026–08.02.2026"
    assert AlertText.date(nil, "de") == "—"
  end
end
