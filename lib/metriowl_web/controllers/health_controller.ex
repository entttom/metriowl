defmodule MetriOwlWeb.HealthController do
  @moduledoc """
  `GET /api/health` (no auth). Shape as in the Node.js version:
  `{ok, service: "metriowl", controlDb: "ok" | "error", setupRequired, tenantIsolation, time}` with 200 or 503.
  `tenantIsolation` is `"schema"` (one Postgres schema per tenant) instead of `"physical"` (one SQLite file).
  """
  use MetriOwlWeb, :controller

  def show(conn, _params) do
    time = DateTime.utc_now() |> DateTime.to_iso8601()

    try do
      %{rows: [[1]]} = MetriOwl.Repo.query!("SELECT 1")
      %{rows: [[count]]} = MetriOwl.Repo.query!("SELECT count(*) FROM server_admins")

      conn
      |> put_resp_header("cache-control", "no-store")
      |> json(%{
        ok: true,
        service: "metriowl",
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
        |> json(%{ok: false, service: "metriowl", controlDb: "error", time: time})
    end
  end
end
