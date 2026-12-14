defmodule MetriOwlWeb.PushRelay.RelayController do
  @moduledoc """
  HTTP side of the push relay: reads the body with tight limits, takes the client address
  (`MetriOwl.Auth.ClientIP.from_conn/1`) and hands everything to `MetriOwl.PushRelay`.
  """
  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  alias MetriOwl.PushRelay

  @max_address_request 8192

  @doc ~S|`GET /health`: 200 `{"status":"ok","platforms":{"ios":bool,"android":bool}}`.|
  def health(conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(PushRelay.health())
  end

  @doc "`POST /v1/addresses` (see `MetriOwl.PushRelay.issue_address/2`)."
  def create_address(conn, _params) do
    case read_limited(conn, @max_address_request) do
      {:too_large, conn} ->
        error(conn, 413, "too_large")

      {:error, conn} ->
        error(conn, 400, "invalid_request")

      {:ok, body, conn} ->
        params =
          case Jason.decode(body) do
            {:ok, map} when is_map(map) -> map
            _ -> nil
          end

        case PushRelay.issue_address(params, client_ip(conn)) do
          {:ok, %{address: address, url: url}} ->
            conn |> put_status(201) |> json(%{address: address, url: url})

          {:error, 429, code} ->
            conn |> put_resp_header("retry-after", "60") |> error(429, code)

          {:error, status, code} ->
            error(conn, status, code)
        end
    end
  end

  @doc "`POST /v1/push/:address` (see `MetriOwl.PushRelay.accept/4`)."
  def push(conn, %{"address" => address}) do
    # A body over the limit is handed on as an oversized placeholder, so accept/4 answers 413 (and counts and logs it).
    case read_limited(conn, PushRelay.max_body()) do
      {:error, conn} ->
        error(conn, 400, "invalid_request")

      {:ok, body, conn} ->
        reply(conn, PushRelay.accept(address, conn.req_headers, body, client_ip(conn)))

      {:too_large, conn} ->
        oversized = :binary.copy(<<0>>, PushRelay.max_body() + 1)
        reply(conn, PushRelay.accept(address, conn.req_headers, oversized, client_ip(conn)))
    end
  end

  defp reply(conn, {status, headers, body}) do
    conn
    |> merge_resp_headers(headers)
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
  end

  @doc "Everything else: 404."
  def not_found(conn, _params), do: error(conn, 404, "not_found")

  defp error(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})

  defp client_ip(conn), do: MetriOwl.Auth.ClientIP.from_conn(conn)

  # Reads at most `max` bytes; `{:too_large, conn}` as soon as the body (by Content-Length or as read) is longer.
  defp read_limited(conn, max) do
    declared =
      case conn |> get_req_header("content-length") |> List.first() do
        nil -> 0
        value -> content_length(value)
      end

    if declared > max, do: {:too_large, conn}, else: read_chunks(conn, max, "")
  end

  defp content_length(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} when n >= 0 -> n
      _ -> 0
    end
  end

  defp read_chunks(conn, max, acc) do
    case read_body(conn, length: max + 1, read_length: max + 1) do
      {:ok, chunk, conn} ->
        body = acc <> chunk
        if byte_size(body) > max, do: {:too_large, conn}, else: {:ok, body, conn}

      {:more, chunk, conn} ->
        body = acc <> chunk
        if byte_size(body) > max, do: {:too_large, conn}, else: read_chunks(conn, max, body)

      {:error, _} ->
        {:error, conn}
    end
  end
end
