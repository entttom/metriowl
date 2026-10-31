defmodule ReviewRelayWeb.SecurityReview.Finding14Test do
  # Security review finding 14: chunked bodies are capped per path before routing; address classifier gaps.
  use ReviewRelayWeb.ConnCase, async: true

  alias ReviewRelay.ExternalHTTP

  # Requests without Content-Length (as with chunked transfer encoding) go straight to the endpoint.
  defp raw_post(path, content_type, body) do
    :post
    |> build_conn(path, body)
    |> put_req_header("content-type", content_type)
    |> ReviewRelayWeb.Endpoint.call([])
  end

  test "finding 14: a chunked urlencoded body above the path limit is refused" do
    body = "a=" <> String.duplicate("x", 1_100_000)

    assert_error_sent 413, fn ->
      raw_post("/api/backup/database", "application/x-www-form-urlencoded", body)
    end

    assert_error_sent 413, fn ->
      raw_post("/api/auth/login", "application/x-www-form-urlencoded", "email=" <> String.duplicate("x", 70_000))
    end
  end

  test "finding 14: a chunked multipart body above the path limit is refused" do
    boundary = "rrboundary"

    body =
      ~s(--#{boundary}\r\ncontent-disposition: form-data; name="file"; filename="a.bin"\r\n) <>
        "content-type: application/octet-stream\r\n\r\n" <>
        String.duplicate("x", 1_100_000) <> "\r\n--#{boundary}--\r\n"

    assert_error_sent 413, fn ->
      raw_post("/api/backup/database", "multipart/form-data; boundary=#{boundary}", body)
    end
  end

  test "finding 14: per-path limits" do
    assert ReviewRelayWeb.RawBody.limit("/api/public/handoff/t/x") == 9_500_000
    assert ReviewRelayWeb.RawBody.limit("/api/telemetry/ingest/t/i") == 2_100_000
    assert ReviewRelayWeb.RawBody.limit("/api/backup/database") == 1_000_000
    assert ReviewRelayWeb.RawBody.limit("/api/auth/login") == 64_000
  end

  test "finding 14: the address classifier covers the reported gaps" do
    for address <- ~w(::ffff:0:a00:1 ::ffff:0:808:808 2001::1 2001:0:4136:e378::1 100::1 192.88.99.1 3fff::1
                      2001:2::1 2001:10::1) do
      assert ExternalHTTP.private_or_reserved?(address), address
    end

    for address <- ~w(8.8.8.8 2001:4860:4860::8888 2606:4700::1111 2001:200::1) do
      refute ExternalHTTP.private_or_reserved?(address), address
    end
  end
end
