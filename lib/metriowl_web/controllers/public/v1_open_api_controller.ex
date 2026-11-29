defmodule MetriOwlWeb.API.V1.OpenAPIController do
  @moduledoc "`GET /api/v1/openapi.json`: the OpenAPI 3.1 document of the REST API, without authentication."
  use MetriOwlWeb, :controller

  def show(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=300")
    |> json(MetriOwl.Public.OpenAPI.document(MetriOwlWeb.Endpoint.url()))
  end
end
