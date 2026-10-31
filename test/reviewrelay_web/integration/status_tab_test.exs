defmodule ReviewRelayWeb.Integration.StatusTabTest do
  @moduledoc "Intelligence wish 2: the store-status tab calls the Settings functions and reports their counters."
  use ReviewRelayWeb.ConnCase, async: false

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{conn: log_in_user(conn, tenant, admin), tenant: tenant, app: app_fixture(tenant, %{name: "Alpha"})}
  end

  test "gate_run, status_sync and gate_ack", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, _html} = live(conn, "/intelligence?tab=status")

    html = render_submit(view, "intel", %{"endpoint" => "operations", "action" => "gate_run"})
    assert html =~ "Release Gates bewertet: 0, Warnungen 0, Hold 0."

    html = render_submit(view, "intel", %{"endpoint" => "operations", "action" => "status_sync"})
    assert html =~ "Service-Status synchronisiert: 0 Quellen, 0 aktive Meldungen, 0 Fehler."

    gate =
      create!(tenant, ReviewRelay.Settings.ReleaseGate, %{
        app_id: app.id,
        app_version: "2.0",
        state: "warning",
        score: 42.0,
        evidence_json: "{}",
        first_seen_at: DateTime.utc_now()
      })

    html = render_submit(view, "intel", %{"endpoint" => "operations", "action" => "gate_ack", "id" => gate.id})
    assert html =~ "Release Gate bestätigt."
    gate = Ash.get!(ReviewRelay.Settings.ReleaseGate, gate.id, ReviewRelay.Tenancy.system_opts(tenant.id))
    assert gate.state == "acknowledged"
    assert gate.acknowledged_score == 42.0

    html = render_submit(view, "intel", %{"endpoint" => "operations", "action" => "gate_ack", "id" => gate.id})
    assert html =~ "kann nicht bestätigt werden"
  end
end
