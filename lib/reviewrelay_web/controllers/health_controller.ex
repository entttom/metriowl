defmodule ReviewRelayWeb.HealthController do
  @moduledoc """
  `GET /api/health` (no auth). Shape as in the Node.js version:
  `{ok, service: "reviewrelay", controlDb: "ok" | "error", setupRequired, tenantIsolation, time}` with 200 or 503.
  `tenantIsolation` is `"schema"` (one Postgres schema per tenant) instead of `"physical"` (one SQLite file).
  """
  use ReviewRelayWeb, :controller

  def show(conn, _params) do
    time = DateTime.utc_now() |> DateTime.to_iso8601()

    try do
      %{rows: [[1]]} = ReviewRelay.Repo.query!("SELECT 1")
      %{rows: [[count]]} = ReviewRelay.Repo.query!("SELECT count(*) FROM server_admins")

      conn
      |> put_resp_header("cache-control", "no-store")
      |> json(%{
        ok: true,
        service: "reviewrelay",
        controlDb: "ok",
        setupRequired: count == 0,
        tenantIsolation: "schema",
        time: time
      })
    rescue
      _ ->
        conn
        |> put_status(503)
        |> put_resp_header("cache-control", "no-store")
        |> json(%{ok: false, service: "reviewrelay", controlDb: "error", time: time})
    end
  end
end
