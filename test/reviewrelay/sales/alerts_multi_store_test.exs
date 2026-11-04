defmodule ReviewRelay.Sales.AlertsMultiStoreTest do
  @moduledoc """
  Sales alerts with two stores: the notification names the store, financial Google insights go to financial
  recipients only (the others get nothing or the money-free version), and a failing Google source alerts the
  administrators in their language with the store in the title.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesAlertFixtures
  import ReviewRelay.SalesFixtures, only: [grant_financial_fixture: 2, source_fixture: 2]

  alias ReviewRelay.Sales.Alerts

  setup do
    ReviewRelay.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant)
    ready_source(tenant, app)

    google =
      ready_source(tenant, app, %{store: "google_play", vendor_number: nil, gcs_bucket: "pubsite_prod_rev_424242"})

    %{tenant: tenant, admin: admin, app: app, google: google}
  end

  defp google_evidence(extra), do: Jason.encode!(%{"params" => Map.merge(%{"store" => "google_play"}, extra)})

  test "a Google installs drop notifies with the store in title and body", ctx do
    insight(ctx.tenant, ctx.app, %{metric: "installs", evidence_json: google_evidence(%{"metric" => "installs"})})
    watcher = user(ctx.tenant, "viewer", apps: [ctx.app])

    assert :ok = Alerts.run_tenant(ctx.tenant.id)

    assert [%{title: title, body: body}] = alerts_of(ctx.tenant, watcher)
    assert title == "Installationen gesunken: #{ctx.app.name} (Google Play)"
    assert body =~ "Store: Google Play."
    assert body =~ "70 statt 120"
    assert body =~ "zeitliches Zusammentreffen, keine bewiesene Ursache"
  end

  test "an App Store insight is not held back by a Google source that is still warming up", ctx do
    # a Google source that was just connected must not suppress the App Store alert of the same app
    source_fixture(ctx.tenant, %{
      store: "google_play",
      vendor_number: nil,
      gcs_bucket: "pubsite_prod_rev_999",
      status: "backfilling"
    })

    ReviewRelay.SalesFixtures.product_fixture(ctx.tenant, ctx.google, ctx.app)
    insight(ctx.tenant, ctx.app, %{evidence_json: Jason.encode!(%{"params" => %{"store" => "apple"}})})

    Alerts.run_tenant(ctx.tenant.id)
    assert [%{title: title, body: body}] = alerts_of(ctx.tenant, ctx.admin)
    assert title == "Downloads gesunken: #{ctx.app.name}"
    assert body =~ "Store: App Store."
  end

  test "a financial Google insight (customer billing) reaches financial recipients only", ctx do
    financial_insight(ctx.tenant, ctx.app, %{
      metric: "customer_billing",
      currency: "CHF",
      evidence_json: google_evidence(%{"metric" => "customer_billing"})
    })

    plain = user(ctx.tenant, "viewer", apps: [ctx.app])
    granted = user(ctx.tenant, "viewer", apps: [ctx.app])
    grant_financial_fixture(ctx.tenant, granted)

    Alerts.run_tenant(ctx.tenant.id)

    assert alerts_of(ctx.tenant, plain) == []
    assert [%{title: title, body: body}] = alerts_of(ctx.tenant, granted)
    assert title =~ "Kundenzahlungen gesunken"
    assert title =~ "(Google Play)"
    assert body =~ "CHF"
  end

  test "a failing Google source: administrators are told once, in German, naming the store and the missing permission",
       ctx do
    failing =
      source_fixture(ctx.tenant, %{
        store: "google_play",
        vendor_number: nil,
        gcs_bucket: "pubsite_prod_rev_777",
        name: "Play Bucket",
        status: "attention",
        last_error: "gp_forbidden: The service account lacks permission"
      })

    editor = user(ctx.tenant, "editor")

    Alerts.run_tenant(ctx.tenant.id)

    assert [%{title: title, body: body}] = alerts_of(ctx.tenant, ctx.admin)
    assert title == "Verkaufsdaten-Abruf gestört: #{failing.name} (Google Play)"
    assert body =~ "Berechtigung"
    assert body =~ "Zugriffsrechte oder die Verbindung brauchen Aufmerksamkeit"
    assert alerts_of(ctx.tenant, editor) == []

    Alerts.run_tenant(ctx.tenant.id)
    assert [_] = alerts_of(ctx.tenant, ctx.admin)
  end
end
