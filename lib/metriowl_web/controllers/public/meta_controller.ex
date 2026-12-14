defmodule MetriOwlWeb.API.V1.MetaController do
  @moduledoc """
  `GET /api/v1/meta`: version, API level and capabilities of the instance (`MetriOwl.Public.Meta`). Public, no
  credential, cacheable for 5 minutes; the per-IP limit of the machine endpoints applies
  (`MetriOwlWeb.Plugs.MachineRateLimit`).
  """
  use MetriOwlWeb, :controller

  def show(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> json(%{data: MetriOwl.Public.Meta.describe()})
  end
end
