defmodule MetriOwlWeb.Settings.MobileConnectLiveTest do
  # "Connect mobile app" (/mobile): change add-mobile-apps, task 3.1.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.AuthDevices
  import MetriOwl.SettingsFixtures, only: [warm_tenant_migrations!: 0]

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.Devices
  alias MetriOwl.Settings.MobileConnect

  @address "https://owl.example.com"

  setup_all do
    warm_tenant_migrations!()
  end

  setup do
    put_env(OAuth, Keyword.put(Application.get_env(:metriowl, OAuth, []), :issuer, @address))
    tenant = TestTenants.a()

    %{
      tenant: tenant,
      other: TestTenants.b(),
      admin: user_fixture(tenant, role: "admin"),
      viewer: user_fixture(tenant, role: "viewer")
    }
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:metriowl, key)
    Application.put_env(:metriowl, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:metriowl, key, old)
        :error -> Application.delete_env(:metriowl, key)
      end
    end)
  end

  defp open(tenant, user, opts \\ []) do
    conn =
      build_conn()
      |> log_in_user(tenant, user)
      |> put_req_cookie("metriowl_locale", Keyword.get(opts, :locale, "de"))
      |> put_req_cookie("metriowl_theme", Keyword.get(opts, :theme, "light"))

    {:ok, view, html} = live(conn, "/mobile")
    {view, html}
  end

  test "needs a sign-in" do
    assert {:error, {:redirect, %{to: "/login" <> _}}} = live(build_conn(), "/mobile")
  end

  for theme <- ["light", "dark"], locale <- ["de", "en"] do
    test "viewers get code, link and address (#{theme}, #{locale})", ctx do
      {view, html} = open(ctx.tenant, ctx.viewer, theme: unquote(theme), locale: unquote(locale))

      assert html =~
               if(unquote(locale) == "de", do: "In drei Schritten verbunden", else: "Connected in three steps")

      assert has_element?(view, "svg#mobile-qr[role=img] path")
      assert has_element?(view, ~s|a#mobile-open-app[href="https://metriowl.com/connect##{@address}"]|)
      assert view |> element("#mobile-address") |> render() =~ @address
      assert has_element?(view, ~s|#mobile-address-copy[data-text="#{@address}"]|)
      assert has_element?(view, "#mobile-waiting")
      assert has_element?(view, ~s|.userMenu a[href="/mobile"]|)
    end
  end

  test "the security page leads here", ctx do
    {:ok, view, _html} = live(log_in_user(build_conn(), ctx.tenant, ctx.admin), "/security")
    assert has_element?(view, ~s|#devices a[href="/mobile"]|, "Mobile App verbinden")
    refute has_element?(view, ~s|#tenant-devices a[href="/mobile"]|)
  end

  test "store links appear once they are configured", ctx do
    {_view, html} = open(ctx.tenant, ctx.viewer)
    assert html =~ "Bald im App Store"
    assert html =~ "Bald bei Google Play"

    put_env(:mobile_store_urls, ios: "https://apps.apple.com/app/id1", android: nil)
    {view, html} = open(ctx.tenant, ctx.viewer)
    assert has_element?(view, ~s|a[href="https://apps.apple.com/app/id1"]|, "Im App Store laden")
    assert html =~ "Bald bei Google Play"
  end

  test "a newly signed-in device is confirmed while the page is open", ctx do
    sign_in_device(ctx.tenant, ctx.viewer, name: "Altes iPad")
    {view, _html} = open(ctx.tenant, ctx.viewer)
    send(view.pid, :look_for_device)
    refute has_element?(view, "#mobile-connected")

    %{device_id: id} = sign_in_device(ctx.tenant, ctx.viewer, name: "Neues iPhone")
    send(view.pid, :look_for_device)
    assert view |> element("#mobile-connected") |> render() =~ "Neues iPhone ist verbunden."
    assert has_element?(view, "#mobile-device-#{id}")
    refute has_element?(view, "#mobile-waiting")
  end

  test "devices of other people and other workspaces stay invisible", ctx do
    {view, _html} = open(ctx.tenant, ctx.viewer)
    sign_in_device(ctx.tenant, ctx.admin, name: "Admin-Telefon")
    sign_in_device(ctx.other, user_fixture(ctx.other, role: "viewer"), name: "Fremdes Telefon")
    send(view.pid, :look_for_device)

    html = render(view)
    refute html =~ "Admin-Telefon"
    refute html =~ "Fremdes Telefon"
    refute has_element?(view, "#mobile-connected")
  end

  test "workspace switch off: no code, admins get the way to the switch", ctx do
    :ok = Devices.set_enabled(actor(ctx.tenant, ctx.admin), false)

    {view, html} = open(ctx.tenant, ctx.viewer)
    assert html =~ "Mobile Apps sind in diesem Arbeitsbereich ausgeschaltet"
    assert html =~ "Bitte einen Admin"
    refute has_element?(view, "#mobile-qr")
    refute has_element?(view, ~s|a[href="/security#mobile-apps"]|)

    {view, _html} = open(ctx.tenant, ctx.admin)
    assert has_element?(view, ~s|a[href="/security#mobile-apps"]|)
  end

  test "server switch off", ctx do
    put_env(:mobile_apps, false)
    {view, html} = open(ctx.tenant, ctx.admin)
    assert html =~ "Mobile Apps sind auf diesem Server ausgeschaltet"
    refute has_element?(view, "#mobile-qr")
  end

  test "an address no phone can reach is explained instead of encoded", ctx do
    put_env(OAuth, issuer: "http://localhost:4000")
    {view, html} = open(ctx.tenant, ctx.admin)
    assert html =~ "http://localhost:4000"
    assert html =~ "METRIOWL_BASE_URL"
    refute has_element?(view, "#mobile-qr")
  end

  test "too many devices: hint with the way to remove one", ctx do
    put_env(OAuth, issuer: @address, max_devices_per_user: 1)
    sign_in_device(ctx.tenant, ctx.viewer)
    {view, _html} = open(ctx.tenant, ctx.viewer)
    assert has_element?(view, ~s|#mobile-limit a[href="/security#devices"]|)
    refute has_element?(view, "#mobile-waiting")
  end

  test "usable_address?/1 follows the rules of both apps" do
    for ok <- ["https://app.metriowl.com", "https://10.0.0.5:8443", "https://[fd00::1]"],
        do: assert(MobileConnect.usable_address?(ok), ok)

    for bad <- [
          "http://app.example.com",
          "https://localhost",
          "https://127.0.0.1",
          "https://[::1]",
          "https://a.localhost",
          "https://owl",
          "https://u:p@owl.example.com",
          "https://owl.example.com?x=1",
          nil
        ],
        do: refute(MobileConnect.usable_address?(bad), inspect(bad))
  end
end
