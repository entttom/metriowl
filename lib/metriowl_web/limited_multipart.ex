defmodule MetriOwlWeb.LimitedMultipart do
  @moduledoc """
  `Plug.Parsers.MULTIPART` with the per-path body limit of `MetriOwlWeb.RawBody.limit/1` (security review finding
  14): a chunked multipart upload to any path other than the support hand-off stops at 1 MB instead of 10 MB.
  """
  @behaviour Plug.Parsers

  @multipart Plug.Parsers.MULTIPART
  @support_prefix "/api/v0/support/"

  @impl true
  def init(opts), do: opts

  # The support app endpoints (messages with images, up to 10 MB) read their multipart body themselves after the app
  # key and the installation secret were verified (`MetriOwlWeb.Support.Body`), never before.
  def parse(%Plug.Conn{request_path: @support_prefix <> _} = conn, "multipart", _subtype, _headers, _opts),
    do: {:next, conn}

  @impl true
  def parse(conn, "multipart", subtype, headers, opts) do
    opts = Keyword.merge(Keyword.drop(opts, [:multipart, :parsers, :pass, :body_reader]), opts[:multipart] || [])
    limit = min(Keyword.get(opts, :length, 10_000_000), MetriOwlWeb.RawBody.limit(conn.request_path))
    @multipart.parse(conn, "multipart", subtype, headers, @multipart.init(Keyword.put(opts, :length, limit)))
  end

  def parse(conn, _type, _subtype, _headers, _opts), do: {:next, conn}
end
