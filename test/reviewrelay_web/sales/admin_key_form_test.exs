defmodule ReviewRelayWeb.Sales.AdminKeyFormTest do
  @moduledoc """
  The one-off admin key form of the Analytics requests (tab “Sales & statistics” of an App Store account): the
  outcome shows right at the form, the form is emptied and closed after a success, an error stays inline, and the
  .p8 file is read in the browser only (the file input has no name).
  """
  use ReviewRelayWeb.ConnCase, async: false

  alias ReviewRelay.SalesAppleFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{source: source, connection: connection} = SalesAppleFixtures.setup_source(tenant, %{analytics_enabled: true})
    {:ok, conn: log_in_user(conn, tenant, admin), source: source, path: "/stores/apple/#{connection.id}?tab=sales"}
  end

  test "the .p8 upload never sends the file itself", %{conn: conn, source: source, path: path} do
    {:ok, view, _html} = live(conn, path)
    input = view |> element("#admin-key-file-#{source.id}") |> render()
    assert input =~ ~s(phx-hook="AdminKeyFile")
    refute input =~ "name="
  end

  test "success: green notice at the form, form emptied and closed", %{conn: conn, source: source, path: path} do
    SalesAppleFixtures.stub_apple(fn
      %{method: "GET", path: "/v1/apps/" <> _} -> {:json, 200, %{data: []}}
      %{method: "POST"} -> {:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}
      _ -> {:status, 404}
    end)

    {:ok, view, _html} = live(conn, path)

    view
    |> form("#admin-key-form-#{source.id}", %{
      "issuer_id" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1",
      "key_id" => "ADMIN12345",
      "private_key" => ReviewRelay.ReviewsFixtures.ec_private_key_pem()
    })
    |> render_submit()

    notice = view |> element("#admin-key-result-#{source.id}") |> render()
    assert notice =~ ~s(role="status")
    assert notice =~ "Erledigt: Apple hat die Anfragen erhalten."
    assert notice =~ "1 neu, 0 bereits vorhanden"
    assert_push_event(view, "form-reset", %{id: "admin-key-form-" <> _})
    refute render(view) =~ ~s(id="admin-key-#{source.id}" open)
    refute has_element?(view, "#admin-key-error-#{source.id}")
  end

  test "an error stays inline at the open form", %{conn: conn, source: source, path: path} do
    {:ok, view, _html} = live(conn, path)

    view
    |> form("#admin-key-form-#{source.id}", %{"issuer_id" => "x", "key_id" => "y", "private_key" => "z"})
    |> render_submit()

    assert view |> element("#admin-key-error-#{source.id}") |> render() =~ "Issuer-ID"
    assert render(view) =~ ~s(id="admin-key-#{source.id}" open)
    refute has_element?(view, "#admin-key-result-#{source.id}")
  end
end
