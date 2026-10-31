defmodule ReviewRelayWeb.Integration.SettingsLayoutTest do
  @moduledoc "Settings wish 3: the settings layout shows the way back to the setup before the page header."
  use ReviewRelayWeb.ConnCase, async: false

  test "return bar on every settings page while the setup is open", %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    conn = log_in_user(conn, tenant, admin)

    for path <- ["/settings", "/settings/api", "/settings/delivery"] do
      {:ok, _view, html} = live(conn, path)
      assert html =~ ~r/admSetupReturn.*admPageHeader/s
    end

    ReviewRelay.Onboarding.dismiss(tenant.id, actor(tenant, admin))
    {:ok, _view, html} = live(conn, "/settings/api")
    refute html =~ "admSetupReturn"
  end
end
