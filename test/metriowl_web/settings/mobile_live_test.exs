defmodule MetriOwlWeb.Settings.MobileLiveTest do
  use MetriOwlWeb.ConnCase, async: false

  alias MetriOwl.Auth.OAuth

  @address "https://team.example.org:8443/work"
  @path "/settings/mobile"

  setup %{conn: conn} do
    previous = Application.fetch_env(:metriowl, :mobile_apps)
    env = ~w(METRIOWL_BASE_URL METRIOWL_IOS_APP_ID METRIOWL_GOOGLE_PLAY_LIVE)
    original = Map.new(env, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(original, fn
        {key, nil} -> System.delete_env(key)
        {key, val} -> System.put_env(key, val)
      end)

      case previous do
        {:ok, value} -> Application.put_env(:metriowl, :mobile_apps, value)
        :error -> Application.delete_env(:metriowl, :mobile_apps)
      end
    end)

    System.put_env("METRIOWL_BASE_URL", @address <> "/")
    System.delete_env("METRIOWL_IOS_APP_ID")
    System.delete_env("METRIOWL_GOOGLE_PLAY_LIVE")
    Application.put_env(:metriowl, :mobile_apps, true)
    {:ok, tenant: TestTenants.a(), conn: %{conn | scheme: :https, port: 443}}
  end

  test "requires a signed-in workspace member", %{conn: conn} do
    assert {:error, {:redirect, _}} = live(conn, @path)
  end

  test "members see a local QR with only the trusted instance URL in the fragment", %{conn: conn, tenant: t} do
    png = ("https://metriowl.com/connect#" <> @address) |> EQRCode.encode(:m) |> EQRCode.png(width: 480)

    for {role, locale, theme, title} <- [
          {"editor", "de", "dark", "Mobile App verbinden"},
          {"viewer", "en", "light", "Connect mobile app"}
        ] do
      conn =
        conn
        |> log_in_user(t, user_fixture(t, %{role: role}))
        |> put_req_cookie("metriowl_locale", locale)
        |> put_req_cookie("metriowl_theme", theme)
        |> put_req_header("x-forwarded-host", "wrong.example.org")

      assert {:ok, view, html} = live(conn, @path)
      assert has_element?(view, "h1", title)
      assert has_element?(view, "#mobile-address", @address)
      assert html =~ "data:image/png;base64," <> Base.encode64(png)
      refute html =~ "wrong.example.org"
      refute has_element?(view, "#mobile-stores a")
    end
  end

  test "both workspace and server switches suppress pairing", %{conn: conn, tenant: t} do
    admin = log_in_user(conn, t, TestTenants.admin(t))
    OAuth.store_mobile_switch(t.id, false)
    assert {:ok, view, _} = live(admin, @path)
    assert has_element?(view, "#mobile-disabled a[href='/security#mobile-apps']")
    refute has_element?(view, "#mobile-qr")

    OAuth.store_mobile_switch(t.id, true)
    Application.put_env(:metriowl, :mobile_apps, false)
    viewer = log_in_user(conn, t, user_fixture(t, %{role: "viewer"}))
    assert {:ok, view, _} = live(viewer, @path)
    assert has_element?(view, "#mobile-disabled", "Der Betreiber")
    refute has_element?(view, "#mobile-disabled a")
    refute has_element?(view, "#mobile-qr")
  end

  test "never encodes missing, insecure, credentialed or ambiguous URLs", %{conn: conn, tenant: t} do
    conn = log_in_user(conn, t, TestTenants.admin(t))

    for url <- ["", "http://host.example", "https://name@host.example", @address <> "?k=x", @address <> "#x"] do
      System.put_env("METRIOWL_BASE_URL", url)
      assert {:ok, view, _} = live(conn, @path)
      assert has_element?(view, "#mobile-no-url")
      refute has_element?(view, "#mobile-qr")
    end
  end

  test "uses only fixed store origins for published apps", %{conn: conn, tenant: t} do
    System.put_env("METRIOWL_IOS_APP_ID", "123456789")
    System.put_env("METRIOWL_GOOGLE_PLAY_LIVE", "1")
    assert {:ok, view, _} = conn |> log_in_user(t, TestTenants.admin(t)) |> live(@path)
    assert has_element?(view, "#mobile-stores a[href='https://apps.apple.com/app/id123456789']")
    assert has_element?(view, "#mobile-stores a[href='https://play.google.com/store/apps/details?id=com.metriowl.app']")
  end
end
