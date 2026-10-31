defmodule ReviewRelayWeb.Plugs.BodyLimit do
  @moduledoc """
  Request size limit (`src/lib/request-limits.ts`). Rejects with 413 when Content-Length exceeds `max`.
  Bodies without Content-Length (chunked) are bounded by the `:length` option of `Plug.Parsers` and by
  `read_limited_body/2` for controllers that read the raw body themselves.
  """
  import Plug.Conn

  def init(opts), do: Keyword.fetch!(opts, :max)

  def call(conn, max) do
    case conn |> get_req_header("content-length") |> List.first() |> parse_int() do
      size when is_integer(size) and size > max -> too_large(conn)
      _ -> conn
    end
  end

  @doc "Reads the raw body, failing with `{:error, :too_large}` past `max` bytes (also for chunked bodies)."
  def read_limited_body(conn, max, acc \\ []) do
    case read_body(conn, length: min(max + 1, 1_000_000), read_length: 64_000) do
      {:ok, chunk, conn} ->
        body = IO.iodata_to_binary([acc, chunk])
        if byte_size(body) > max, do: {:error, :too_large, conn}, else: {:ok, body, conn}

      {:more, chunk, conn} ->
        acc = [acc, chunk]
        if IO.iodata_length(acc) > max, do: {:error, :too_large, conn}, else: read_limited_body(conn, max, acc)

      {:error, reason} ->
        {:error, reason, conn}
    end
  end

  def too_large(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(413, "Payload too large")
    |> halt()
  end

  defp parse_int(nil), do: nil

  defp parse_int(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end
end
