defmodule ReviewRelayWeb.GooglePlayDiscoveryLiveTest do
  @moduledoc "Google Play settings: load the apps of a service account, pick some and add them; the error case."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.Reviews.App

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    gp = google_connection_fixture(tenant, %{name: "Konto"})
    {:ok, conn: log_in_user(conn, tenant, admin), tenant: tenant, gp: gp}
  end

  test "load → select → add: new apps are created, bundle-id twins mapped, known ones disabled", %{
    conn: conn,
    tenant: tenant,
    gp: gp
  } do
    twin = app_fixture(tenant, %{name: "iOS Twin", bundle_id: "com.example.twin"})

    app_fixture(tenant, %{
      name: "Bekannt",
      google_package_name: "com.example.known",
      google_play_connection_id: gp.id,
      google_play_enabled: true
    })

    stub_google_discovery(fn _ ->
      {200,
       %{
         apps: [
           play_app("com.example.fresh", "Frische App"),
           play_app("com.example.other", "Andere App"),
           play_app("com.example.twin", "Twin"),
           play_app("com.example.known", "Bekannt")
         ]
       }}
    end)

    {:ok, view, html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    assert html =~ "Apps von Google Play laden"
    refute has_element?(view, "#gp-discover-form")

    view |> element("#gp-discover-button") |> render_click()
    html = render_async(view)

    assert html =~ "Frische App · com.example.fresh"
    assert html =~ "Wird der vorhandenen App „iOS Twin“ zugeordnet."
    assert html =~ "Bereits angelegt: „Bekannt“."
    assert has_element?(view, ~s(#gp-discover-form input[value="com.example.fresh"][checked]))
    assert has_element?(view, ~s(#gp-discover-form input[value="com.example.twin"][checked]))
    assert has_element?(view, ~s(#gp-discover-form input[value="com.example.known"][disabled]))

    # "Andere App" is deselected by the user.
    html =
      view
      |> form("#gp-discover-form")
      |> render_submit(%{"packages" => ["com.example.fresh", "com.example.twin"]})

    assert html =~ "1 angelegt, 1 zugeordnet, 0 übersprungen."
    assert html =~ "Bereits angelegt: „Frische App“."

    apps = Ash.read!(App, sys(tenant))
    assert Enum.any?(apps, &(&1.google_package_name == "com.example.fresh" and &1.name == "Frische App"))
    refute Enum.any?(apps, &(&1.google_package_name == "com.example.other"))
    assert reload(tenant, twin).google_package_name == "com.example.twin"
  end

  test "a failing search shows a clear hint and the manual way", %{conn: conn, gp: gp} do
    stub_google_discovery(fn _ ->
      {403,
       %{
         error: %{
           code: 403,
           status: "PERMISSION_DENIED",
           message: "Google Play Developer Reporting API has not been used in project 42 before or it is disabled.",
           details: [%{reason: "SERVICE_DISABLED"}]
         }
       }}
    end)

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    html = render_async(view)

    assert has_element?(view, "#gp-discover-error")
    assert html =~ "„Google Play Developer Reporting API“ ist im Google-Cloud-Projekt"
    refute html =~ "project 42"
    assert html =~ "Du kannst Apps weiterhin manuell per Package-Name anlegen."
    assert has_element?(view, ~s(#gp-discover-error a[href="/apps#add-android-app"]))
    refute has_element?(view, "#gp-discover-form")
  end

  test "an empty account says so; the list page points to the new function", %{conn: conn, tenant: tenant, gp: gp} do
    stub_google_discovery(fn _ -> {200, %{}} end)

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    assert render_async(view) =~ "Keine Apps gefunden"

    for app <- Ash.read!(App, sys(tenant)), do: Ash.destroy!(app, sys(tenant))
    second = google_connection_fixture(tenant, %{name: "Zweites"})
    {:ok, view, _html} = live(conn, ~p"/settings/google-play")
    assert has_element?(view, ~s(#gp-map-discover-hint a[href="/settings/google-play/connections/#{gp.id}"]))
    assert has_element?(view, ~s(#gp-map-discover-hint a[href="/settings/google-play/connections/#{second.id}"]))

    # The links are separated, not run together ("KontoZweites").
    hint = view |> element("#gp-map-discover-hint") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
    assert hint =~ ~r/(Konto, Zweites|Zweites, Konto)/
  end

  test "English texts", %{conn: conn, gp: gp} do
    stub_google_discovery(fn _ -> {200, %{apps: [play_app("com.example.en", "English App")]}} end)
    conn = put_req_cookie(conn, "reviewrelay_locale", "en")

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    html = render_async(view)
    assert html =~ "Load apps from Google Play"
    assert html =~ "Will be added as an Android app."

    html = view |> form("#gp-discover-form") |> render_submit(%{"packages" => ["com.example.en"]})
    assert html =~ "1 added, 0 mapped, 0 skipped."
  end
end
