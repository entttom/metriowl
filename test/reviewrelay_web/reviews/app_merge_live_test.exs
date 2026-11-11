defmodule ReviewRelayWeb.AppMergeLiveTest do
  @moduledoc "Google Play settings: merge an Android-only app into its iOS app from the suggestions or its own page."
  use ReviewRelayWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.Reviews.{App, Review}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    gp = google_connection_fixture(tenant)
    ios = apple_app_fixture(tenant, %{name: "Hitze-V", bundle_id: "at.example.hitzev"})

    android =
      app_fixture(tenant, %{
        name: "Hitze-V",
        bundle_id: nil,
        google_play_connection_id: gp.id,
        google_package_name: "at.example.hitze",
        google_play_enabled: true
      })

    {:ok, conn: log_in_user(conn, tenant, TestTenants.admin(tenant)), tenant: tenant, ios: ios, android: android}
  end

  test "the list suggests the pair; one click merges and the suggestion disappears", ctx do
    %{conn: conn, tenant: tenant, ios: ios, android: android} = ctx
    review = review_fixture(tenant, android, %{source: "google_play", apple_review_id: "gp:live-1"})

    {:ok, view, html} = live(conn, ~p"/settings/google-play")
    assert html =~ "Zusammengehörige Apps verknüpfen"
    assert has_element?(view, "#merge-suggestion-#{android.id}")
    assert has_element?(view, "#gp-app-#{android.id}", "Nur Android")

    html = view |> element("#merge-suggestion-#{android.id} button", "Zusammenführen") |> render_click()

    assert html =~ "wurde mit „Hitze-V“ zusammengeführt"
    refute has_element?(view, "#merge-suggestions")
    refute has_element?(view, "#gp-app-#{android.id}")

    assert reload(tenant, ios).google_package_name == "at.example.hitze"
    assert reload(tenant, review).app_id == ios.id
    assert [%Review{}] = all(tenant, Review)
  end

  test "the page of the Android app offers the targets; after merging the target's page opens", ctx do
    %{conn: conn, tenant: tenant, ios: ios, android: android} = ctx

    {:ok, view, html} = live(conn, ~p"/settings/google-play/apps/#{android.id}")
    assert html =~ "Mit einer anderen App zusammenführen"

    assert {:error, {:live_redirect, %{to: to}}} =
             view
             |> form("#gp-app-merge-form-#{android.id}", %{"targetId" => ios.id})
             |> render_submit()

    assert to == "/settings/google-play/apps/#{ios.id}"
    assert {:ok, nil} = Ash.get(App, android.id, sys(tenant) ++ [error?: false])

    # The iOS app (now with both stores) offers no merge.
    {:ok, _view, html} = live(conn, to)
    refute html =~ "Mit einer anderen App zusammenführen"
    assert html =~ "at.example.hitze"
  end

  test "English texts", ctx do
    %{conn: conn, android: android} = ctx
    conn = put_req_cookie(conn, "reviewrelay_locale", "en")

    {:ok, _view, html} = live(conn, ~p"/settings/google-play")
    assert html =~ "Link matching apps"

    {:ok, _view, html} = live(conn, ~p"/settings/google-play/apps/#{android.id}")
    assert html =~ "Merge with another app"
  end
end
