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
    view
    |> form("#gp-discover-form")
    |> render_submit(%{"packages" => ["com.example.fresh", "com.example.twin"]})

    html = render_async(view)

    assert html =~ "1 angelegt, 1 zugeordnet, 0 übersprungen."
    assert html =~ "Bereits angelegt: „Frische App“."

    apps = Ash.read!(App, sys(tenant))
    assert Enum.any?(apps, &(&1.google_package_name == "com.example.fresh" and &1.name == "Frische App"))
    refute Enum.any?(apps, &(&1.google_package_name == "com.example.other"))
    assert reload(tenant, twin).google_package_name == "com.example.twin"
  end

  # apps:search answers the first call (the list on the page) at once; later calls (the import loads the list again)
  # block until the test sends `:go` to the reported process, then answer with `later`.
  defp gated_search(first, later) do
    test_pid = self()
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    stub_google_discovery(fn _page ->
      case Agent.get_and_update(calls, &{&1, &1 + 1}) do
        0 ->
          first

        _ ->
          send(test_pid, {:search_waiting, self()})

          receive do
            :go -> later
          after
            5_000 -> {503, %{}}
          end
      end
    end)
  end

  test "the list is a labelled group; the import runs in the background with a busy state", %{
    conn: conn,
    tenant: tenant,
    gp: gp
  } do
    listed = {200, %{apps: [play_app("com.example.bg", "Background App")]}}
    gated_search(listed, listed)

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    render_async(view)

    assert has_element?(view, "#gp-discover-form fieldset#gp-discover-apps > legend", "Apps zum Hinzufügen auswählen")
    assert has_element?(view, ~s(#gp-discover-apps input[name="packages[]"][value="com.example.bg"]))
    assert has_element?(view, ~s(#gp-discover-submit[phx-disable-with="Apps werden hinzugefügt …"]))

    # The submit returns at once although Google has not answered yet.
    html = view |> form("#gp-discover-form") |> render_submit(%{"packages" => ["com.example.bg"]})
    assert_receive {:search_waiting, search}
    assert html =~ "Apps werden hinzugefügt …"
    assert has_element?(view, "#gp-discover-submit[disabled]")
    assert has_element?(view, "#gp-discover-apps[disabled]")
    assert has_element?(view, "#gp-discover-button[disabled]")
    assert has_element?(view, ~s(#gp-discover-form[aria-busy="true"]))

    # A second submit while the first runs is ignored.
    render_submit(view, "import_discovered", %{"packages" => ["com.example.bg"]})
    refute_receive {:search_waiting, _}, 50

    send(search, :go)
    html = render_async(view)
    assert html =~ "1 angelegt, 0 zugeordnet, 0 übersprungen."
    assert html =~ "Bereits angelegt: „Background App“."
    refute has_element?(view, "#gp-discover-apps[disabled]")
    assert Enum.count(Ash.read!(App, sys(tenant)), &(&1.google_package_name == "com.example.bg")) == 1
  end

  test "a result that arrives after switching to another connection is ignored", %{
    conn: conn,
    tenant: tenant,
    gp: gp
  } do
    other = google_connection_fixture(tenant, %{name: "Anderes Konto"})
    listed = {200, %{apps: [play_app("com.example.late", "Late App")]}}
    gated_search(listed, listed)

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    render_async(view)
    view |> form("#gp-discover-form") |> render_submit(%{"packages" => ["com.example.late"]})
    assert_receive {:search_waiting, search}

    html = render_patch(view, ~p"/settings/google-play/connections/#{other.id}")
    assert html =~ "Anderes Konto"

    send(search, :go)
    html = render_async(view)

    # No message and no list on the other connection's page; the import itself did happen.
    refute html =~ "1 angelegt"
    refute html =~ "Late App"
    refute has_element?(view, "#gp-discover-form")
    refute has_element?(view, "#gp-discover-button[disabled]")
    assert Enum.any?(Ash.read!(App, sys(tenant)), &(&1.google_package_name == "com.example.late"))

    # Back on the first connection nothing stale is shown either.
    html = render_patch(view, ~p"/settings/google-play/connections/#{gp.id}")
    refute html =~ "1 angelegt"
    refute has_element?(view, "#gp-discover-form")
  end

  test "a failing import shows the error instead of crashing; the list stays and can be retried", %{
    conn: conn,
    tenant: tenant,
    gp: gp
  } do
    gated_search({200, %{apps: [play_app("com.example.fail", "Fail App")]}}, {503, %{error: %{code: 503}}})

    {:ok, view, _html} = live(conn, ~p"/settings/google-play/connections/#{gp.id}")
    view |> element("#gp-discover-button") |> render_click()
    render_async(view)
    view |> form("#gp-discover-form") |> render_submit(%{"packages" => ["com.example.fail"]})
    assert_receive {:search_waiting, search}
    send(search, :go)
    html = render_async(view)

    assert Process.alive?(view.pid)
    assert html =~ "Google Play ist gerade nicht erreichbar."
    assert has_element?(view, ~s(#gp-discover-apps input[value="com.example.fail"]))
    refute has_element?(view, "#gp-discover-submit[disabled]")
    refute Enum.any?(Ash.read!(App, sys(tenant)), &(&1.google_package_name == "com.example.fail"))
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

    view |> form("#gp-discover-form") |> render_submit(%{"packages" => ["com.example.en"]})
    html = render_async(view)
    assert html =~ "1 added, 0 mapped, 0 skipped."
  end
end
