defmodule ReviewRelayWeb.LimitedMultipart do
  @moduledoc """
  `Plug.Parsers.MULTIPART` with the per-path body limit of `ReviewRelayWeb.RawBody.limit/1` (security review finding
  14): a chunked multipart upload to any path other than the support hand-off stops at 1 MB instead of 10 MB.
  """
  @behaviour Plug.Parsers

  @multipart Plug.Parsers.MULTIPART

  @impl true
  def init(opts), do: opts

  @impl true
  def parse(conn, "multipart", subtype, headers, opts) do
    opts = Keyword.merge(Keyword.drop(opts, [:multipart, :parsers, :pass, :body_reader]), opts[:multipart] || [])
    limit = min(Keyword.get(opts, :length, 10_000_000), ReviewRelayWeb.RawBody.limit(conn.request_path))
    @multipart.parse(conn, "multipart", subtype, headers, @multipart.init(Keyword.put(opts, :length, limit)))
  end

  def parse(conn, _type, _subtype, _headers, _opts), do: {:next, conn}
end
