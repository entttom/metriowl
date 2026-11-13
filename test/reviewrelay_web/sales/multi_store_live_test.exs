defmodule ReviewRelayWeb.Sales.MultiStoreLiveTest do
  @moduledoc """
  The pages with App Store and Google Play data: store chips and URL state, per-store tiles and split cards in German
  and English, the Google funnel section, the payout view (separate sections), the Google source in the settings
  (connect form validation, capability hints, step-up) and the money-free view of non-financial viewers. The data is
  relative to the real Pacific day because the pages use it.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures, only: [google_connection_fixture: 1]
  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{Filters, SalesSource, Sources}
  alias ReviewRelay.{SalesIntelFixtures, SalesMultiFixtures}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    yesterday = Date.add(Filters.pacific_today(), -1)
    from = Date.add(yesterday, -34)
    app = app_fixture(tenant, %{name: "Duo App", apple_id: "6450099001", google_package_name: "de.demo.duo"})

    apple =
      source_fixture(tenant, %{
        store: "apple",
        status: "ok",
        analytics_enabled: true,
        sales_synced_through: yesterday,
        history_from: Date.add(yesterday, -400)
      })

    connection = google_connection_fixture(tenant)

    google =
      source_fixture(tenant, %{
        store: "google_play",
        google_play_connection_id: connection.id,
        vendor_number: nil,
        gcs_bucket: "pubsite_prod_rev_01234567890987654321",
        status: "ok",
        sales_enabled: true,
        finance_enabled: true,
        analytics_enabled: true,
        sales_synced_through: yesterday,
        history_from: Date.add(yesterday, -400)
      })

    ctx = %{app: app, apple: apple, google: google}
    SalesMultiFixtures.apple_days(tenant, ctx, from, yesterday)
    SalesMultiFixtures.google_days(tenant, ctx, from, yesterday)
    SalesMultiFixtures.google_installs(tenant, ctx, from, yesterday)

    SalesMultiFixtures.google_finance_line(
      tenant,
      ctx,
      Calendar.strftime(Date.add(yesterday, -45), "%Y-%m"),
      "Charge",
      "100.00"
    )

    SalesMultiFixtures.google_finance_line(
      tenant,
      ctx,
      Calendar.strftime(Date.add(yesterday, -45), "%Y-%m"),
      "Google fee",
      "-15.00"
    )

    %{
      conn: conn,
      tenant: tenant,
      app: app,
      apple: apple,
      google: google,
      admin: TestTenants.admin(tenant),
      viewer: user_with_role(tenant, "viewer"),
      month: Calendar.strftime(Date.add(yesterday, -45), "%Y-%m")
    }
  end

  defp open(conn, tenant, user, path, locale \\ nil) do
    conn = if locale, do: put_req_cookie(conn, "reviewrelay_locale", locale), else: conn
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view, 5_000)}
  end

  describe "/sales with both stores" do
    test "German: per-store tiles, the split cards and the explanation of what is not comparable", ctx do
      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales")

      assert html =~ "Downloads (App Store)"
      assert html =~ "Installationen (Google Play)"
      assert html =~ "Verkaufte Einheiten (alle Stores)"
      assert html =~ "App Store und Google Play nebeneinander"
      assert html =~ "Erlöse (App Store)"
      assert html =~ "Google Play meldet keinen Erlös je Verkauf"
      assert html =~ "Kundenzahlungen, alle Stores (inkl. Steuern)"
      assert html =~ "CHF"
      # the unit: Google proceeds are unknown, not 0
      assert html =~ "Von Google Play nicht gemeldet (unbekannt, nicht 0)"

      assert has_element?(view, "[data-store-card=apple]")
      assert has_element?(view, "[data-store-card=google_play]")
      assert has_element?(view, "#kpi-installs")
      assert has_element?(view, "#kpi-downloads")
      assert has_element?(view, "[data-app-card=\"#{ctx.app.id}\"] [data-installs]")
      assert has_element?(view, ".sxStoreBadge[data-store=google_play]")
    end

    test "English texts", ctx do
      {_view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales", "en")

      assert html =~ "Installs (Google Play)"
      assert html =~ "App Store and Google Play side by side"
      assert html =~ "Not reported by Google Play (unknown, not 0)"
      refute html =~ "Installationen (Google Play)"
    end

    test "the store chips are a radio group; the store is part of the URL and restored from it", ctx do
      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales")
      assert html =~ "Alle Stores"
      assert has_element?(view, "#sales-filters-store input[name=store][value=''][checked]")

      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales?store=google_play")
      assert has_element?(view, "#sales-filters-store input[name=store][value=google_play][checked]")
      # Google only: installs, no App Store downloads or impressions tile, no proceeds tile
      assert has_element?(view, "#kpi-installs")
      refute has_element?(view, "#kpi-downloads")
      refute has_element?(view, "#kpi-impressions")
      refute has_element?(view, "#kpi-proceeds")
      assert html =~ "Kundenzahlungen"

      view |> form("#sales-filters", %{"store" => "apple"}) |> render_change()
      assert assert_patch(view) =~ "store=apple"
    end

    test "platform android belongs to Google Play and is a platform option", ctx do
      {view, _html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales?platform=android")
      assert has_element?(view, "select[name=platform] option[value=android][selected]")
      assert has_element?(view, "#kpi-installs")
      refute has_element?(view, "#kpi-downloads .ixKpiValue", "300")
    end

    test "a non-financial viewer sees both stores' counts and not a single amount", ctx do
      {view, html} = open(ctx.conn, ctx.tenant, ctx.viewer, "/sales")

      assert has_element?(view, "#kpi-installs")
      assert html =~ "Nur für berechtigte Personen sichtbar" or html =~ "Finanzdaten sind nur"
      for money <- ["CHF", "€", "Erlöse (App Store)", "Earnings", "527"], do: refute(html =~ money, money)
    end

    test "a tenant without a Google source sees no store chips and no Google wording", ctx do
      other = TestTenants.b()
      admin = TestTenants.admin(other)
      app = app_fixture(other, %{name: "Solo", apple_id: "6450099002"})
      yesterday = Date.add(Filters.pacific_today(), -1)
      source = SalesIntelFixtures.source!(other, %{sales_synced_through: yesterday})
      SalesIntelFixtures.download_series(other, source, app, Date.add(yesterday, -20), yesterday, 5)

      {view, html} = open(ctx.conn, other, admin, "/sales")
      refute has_element?(view, "#sales-filters-store")
      refute has_element?(view, ".sxStoreBadge")
      refute html =~ "Installationen (Google Play)"
      assert html =~ "Downloads"
    end
  end

  describe "/sales/apps/:id" do
    test "the funnel tab shows the Google section with what Google does not report", ctx do
      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/apps/#{ctx.app.id}?tab=funnel")

      assert has_element?(view, "#sales-google-installs")
      assert html =~ "Installationen (Google Play)"
      assert html =~ "In diesen Dateien von Google nicht gemeldet"
      assert html =~ "Aktive Geräte (Momentaufnahme)"
      assert html =~ "Nicht mit Downloads im App Store vergleichbar"
      # the snapshot is shown once (5.000), not summed over the days
      assert html =~ "5.000"
      refute html =~ "175.000"
      assert has_element?(view, "#gp-installs-chart")
    end

    test "the overview tab has the store cards, the releases tab names the store", ctx do
      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "9.1", Date.add(Filters.pacific_today(), -20), %{
        source: "google_play",
        platform: "ANDROID"
      })

      {view, _html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/apps/#{ctx.app.id}")
      assert has_element?(view, "#sales-stores")

      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/apps/#{ctx.app.id}?tab=releases")
      assert has_element?(view, "#sales-releases .sxStoreBadge[data-store=google_play]")
      assert html =~ "Installationen (Nutzer, Google Play)"
    end

    test "an app of another tenant is a 404 for the store views too", ctx do
      foreign = app_fixture(TestTenants.b(), %{name: "Foreign", google_package_name: "de.other"})

      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
        ctx.conn |> log_in_user(ctx.tenant, ctx.admin) |> live("/sales/apps/#{foreign.id}?tab=funnel&store=google_play")
      end
    end
  end

  describe "/sales/payouts" do
    test "Apple fiscal months and Google calendar months are separate sections; no net amount", ctx do
      {view, html} =
        open(ctx.conn, ctx.tenant, ctx.admin, "/sales/payouts?from=#{Date.add(Filters.pacific_today(), -60)}")

      assert has_element?(view, "#payout-google")
      assert html =~ "Apple-Geschäftsmonate"
      assert html =~ "Google Play: Einnahmen je Kalendermonat"
      assert html =~ "Berechnet aus dem Google-Earnings-Bericht"
      assert html =~ "Charge"
      assert html =~ "Google fee"
      assert html =~ "Es wird kein Nettobetrag berechnet"
      refute html =~ "Netto:"
      assert has_element?(view, "#payout-google-table")
    end

    test "the store filter hides the other section", ctx do
      {view, _} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/payouts?store=google_play")
      assert has_element?(view, "#payout-google")
      refute has_element?(view, "#payout-table")

      {view, _} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/payouts?store=apple")
      refute has_element?(view, "#payout-google")
    end

    test "non-financial viewers get the explanatory page without a figure", ctx do
      {_view, html} = open(ctx.conn, ctx.tenant, ctx.viewer, "/sales/payouts")
      assert html =~ "Nur für berechtigte Personen"
      refute html =~ "Google fee"
      refute html =~ "Charge"
    end
  end

  describe "store account page with a Google Play source" do
    defp settings(conn, tenant, admin, path, opts \\ []) do
      conn = log_in_user(conn, tenant, admin)
      conn = if opts[:step_up], do: with_step_up(conn), else: conn
      {:ok, view, html} = live(conn, path)
      {view, html}
    end

    defp google_path(%{google_play_connection_id: id}), do: "/stores/google/#{id}?tab=sales"
    defp google_path(id) when is_binary(id), do: "/stores/google/#{id}?tab=sales"

    test "the Google source panel with its bucket, without Apple-only controls; the help for a new account", ctx do
      {view, html} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(ctx.google))

      assert html =~ "pubsite_prod_rev_01234567890987654321"
      assert has_element?(view, "#source-#{ctx.google.id}")
      # no Apple-only controls on the Google panel
      refute has_element?(view, "#source-#{ctx.google.id} button[phx-click=request_analytics]")
      refute has_element?(view, "#update-#{ctx.google.id} input[name=subscriptions_enabled]")
      assert has_element?(view, "#update-#{ctx.google.id} [data-report-type=finance] input[name=finance_enabled]")

      # an Apple account of the same tenant has the subscriptions switch
      asc = ReviewRelay.ReviewsFixtures.asc_connection_fixture(ctx.tenant)
      apple = source_fixture(ctx.tenant, %{connection_id: asc.id, status: "ok"})
      {view, _} = settings(build_conn(), ctx.tenant, ctx.admin, "/stores/apple/#{asc.id}?tab=sales")
      assert has_element?(view, "#update-#{apple.id} input[name=subscriptions_enabled]")

      # a Google account without sales data gets the step-by-step help and the bucket form
      fresh = google_connection_fixture(ctx.tenant)
      {view, html} = settings(build_conn(), ctx.tenant, ctx.admin, google_path(fresh.id))
      assert html =~ "Berichte herunterladen"
      assert has_element?(view, "#google-setup-steps li", "Cloud-Storage-URI")
      assert has_element?(view, "#google-setup-steps li", "Finanzdaten ansehen")
      assert has_element?(view, "#connect-google-source input[type=hidden][name=google_play_connection_id]")
      refute has_element?(view, "#source-#{ctx.google.id}")
    end

    test "the capability result shows the hint for the missing Play Console permission", ctx do
      caps = Jason.encode!(%{"sales" => "ok", "finance" => "forbidden", "analytics" => "empty"})
      sys = sys(ctx.tenant)

      ctx.google
      |> Ash.Changeset.for_update(
        :update,
        %{capabilities_json: caps, status: "attention", last_error: "gp_forbidden: no"},
        sys
      )
      |> Ash.update!(sys)

      {view, _html} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(ctx.google))

      assert has_element?(view, "[data-report-type=finance] .stReportFix", "Finanzdaten ansehen")
      assert has_element?(view, "[data-report-type=finance] .stReportAccess", "Berechtigung fehlt")
      assert has_element?(view, "[data-report-type=analytics] .stReportAccess", "Noch keine Daten vom Store")
      assert has_element?(view, "[data-report-type=sales] .stReportAccess", "Zugriff in Ordnung")
      refute has_element?(view, "[data-report-type=sales] .stReportFix")
      assert has_element?(view, "[data-source-error]", "Berechtigung")
    end

    test "the connect form validates before anything is created", ctx do
      fresh = google_connection_fixture(ctx.tenant)
      {view, _} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(fresh.id))
      before = length(Sources.list(admin_actor(ctx)))

      html = view |> form("#connect-google-source", %{"gcs_bucket" => "ab"}) |> render_submit()
      assert html =~ "Gib die Bucket-ID aus der Play Console ein"

      # a forged submission without the account is refused as well
      html =
        render_hook(view, "connect_google", %{
          "google_play_connection_id" => "",
          "gcs_bucket" => "pubsite_prod_rev_99999999999999999999"
        })

      assert html =~ "Wähle eine Google-Play-Verbindung."
      assert length(Sources.list(admin_actor(ctx))) == before
    end

    test "a valid form connects the source; a pasted gs:// address is reduced to the bucket id", ctx do
      connection = google_connection_fixture(ctx.tenant)
      {view, _} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(connection.id))

      html =
        view
        |> form("#connect-google-source", %{"gcs_bucket" => "gs://pubsite_prod_rev_99999999999999999999/"})
        |> render_submit()

      assert html =~ "Quelle verbunden"
      sources = Sources.list(admin_actor(ctx))

      assert source =
               Enum.find(
                 sources,
                 &(&1.store == "google_play" and &1.gcs_bucket == "pubsite_prod_rev_99999999999999999999")
               )

      assert source.google_play_connection_id == connection.id
      assert has_element?(view, "#source-#{source.id}")
    end

    test "deleting a Google source's data needs the step-up", ctx do
      {view, _} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(ctx.google))
      view |> form("#purge-#{ctx.google.id}") |> render_submit()
      assert Enum.any?(Sources.list(admin_actor(ctx)), &(&1.id == ctx.google.id))

      {stepped, _} = settings(build_conn(), ctx.tenant, ctx.admin, google_path(ctx.google), step_up: true)
      html = stepped |> form("#purge-#{ctx.google.id}") |> render_submit()
      assert html =~ "Die Quelle und alle importierten Daten wurden gelöscht."
      refute Enum.any?(Sources.list(admin_actor(ctx)), &(&1.id == ctx.google.id))
    end

    test "a Google re-import accepts any month, not Apple's one-year limit", ctx do
      {view, _} = settings(ctx.conn, ctx.tenant, ctx.admin, google_path(ctx.google))

      html =
        view
        |> form("#resync-#{ctx.google.id}", %{
          "from" => Date.to_iso8601(Date.add(Filters.pacific_today(), -500)),
          "to" => Date.to_iso8601(Date.add(Filters.pacific_today(), -480))
        })
        |> render_submit()

      assert html =~ "Neuimport angefordert"
    end

    test "viewers and other tenants do not reach the Google settings", ctx do
      assert match?(
               {:error, {kind, _}} when kind in [:redirect, :live_redirect],
               ctx.conn |> log_in_user(ctx.tenant, ctx.viewer) |> live(google_path(ctx.google))
             )

      other = TestTenants.b()
      other_admin = TestTenants.admin(other)
      {_view, html} = settings(build_conn(), other, other_admin, "/stores")
      refute html =~ ctx.google.id
      refute html =~ ctx.google.gcs_bucket

      # the account of tenant A does not exist for B ...
      assert_error_sent 404, fn -> build_conn() |> log_in_user(other, other_admin) |> get(google_path(ctx.google)) end

      # ... and forged events from B's own account page do not touch A's source
      own = google_connection_fixture(other)
      {view, _} = settings(build_conn(), other, other_admin, google_path(own.id), step_up: true)

      for event <- ["purge", "disconnect", "update_source", "resync"] do
        render_hook(view, event, %{"source_id" => ctx.google.id, "from" => "2026-01-01", "to" => "2026-01-02"})
      end

      render_hook(view, "check_access", %{"id" => ctx.google.id})
      assert %{status: "ok", enabled: true} = Ash.get!(SalesSource, ctx.google.id, sys(ctx.tenant))
    end

    defp admin_actor(ctx), do: ReviewRelay.Auth.Access.actor_for_user(ctx.tenant, ctx.admin)
  end

  describe "insights page" do
    test "an insight of the Google store carries a store badge and can be filtered", ctx do
      insight_fixture(ctx.tenant, ctx.app, %{
        kind: "downloads_drop",
        metric: "installs",
        evidence_json: Jason.encode!(%{"params" => %{"store" => "google_play", "metric" => "installs"}})
      })

      {view, html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/insights")
      assert html =~ "Google Play"
      assert has_element?(view, ".sxStoreBadge[data-store=google_play]")

      {view, _html} = open(ctx.conn, ctx.tenant, ctx.admin, "/sales/insights?store=apple")
      refute has_element?(view, "article.sxInsight")
    end
  end

  # The domain sources exist for the module attribute below (compile-time check that the struct is the real one).
  @source SalesSource
  def source_module, do: @source
end
