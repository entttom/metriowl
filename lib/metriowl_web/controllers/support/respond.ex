defmodule MetriOwlWeb.Support.Respond do
  @moduledoc """
  Answers of the app endpoints (`/api/v0/support/*`): JSON with `Cache-Control: no-store`; errors are
  `{"error": code, "detail": text}` with the text of `MetriOwl.Support.AppErrors` in the language of the
  `Accept-Language` header. Rate limit answers carry `Retry-After` (seconds).
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias MetriOwl.Support.AppErrors

  @doc "JSON answer with no-store."
  def json_resp(conn, status, body),
    do: conn |> put_resp_header("cache-control", "no-store") |> put_status(status) |> json(body)

  @doc "304 without a body (`If-None-Match` matched the `ETag`)."
  def not_modified(conn, etag),
    do: conn |> put_resp_header("cache-control", "no-store") |> put_resp_header("etag", etag) |> send_resp(304, "")

  @doc "Error answer for an error code (halts the connection)."
  def error(conn, code) when is_atom(code) do
    conn
    |> json_resp(AppErrors.status(code), %{error: code, detail: AppErrors.detail(code, locale(conn))})
    |> halt()
  end

  @doc "429 with `Retry-After`."
  def rate_limited(conn, retry_after) do
    conn |> put_resp_header("retry-after", Integer.to_string(retry_after)) |> error(:rate_limited)
  end

  @doc "Answer for the result of a domain call."
  def result(conn, {:ok, status, body}), do: json_resp(conn, status, body)
  def result(conn, {:error, :rate_limited, retry_after}), do: rate_limited(conn, retry_after)
  def result(conn, {:error, code}) when is_atom(code), do: error(conn, code)

  @doc "German (`de`) or English (`en`) from the `Accept-Language` header."
  def locale(conn), do: conn |> get_req_header("accept-language") |> List.first() |> AppErrors.locale()
end
