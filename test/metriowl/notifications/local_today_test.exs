defmodule MetriOwl.Notifications.LocalTodayTest do
  use MetriOwl.DataCase

  alias MetriOwl.Notifications.Core

  test "the day follows the user's time zone, Europe/Vienna without settings" do
    tenant = TestTenants.a()
    user = TestTenants.admin(tenant)

    assert Core.local_today(tenant.id, user.id, ~U[2026-11-30 22:59:00Z]) == ~D[2026-11-30]
    assert Core.local_today(tenant.id, user.id, ~U[2026-11-30 23:00:00Z]) == ~D[2026-12-01]
  end
end
