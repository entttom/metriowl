defmodule ReviewRelayWeb.PublicURLTest do
  @moduledoc "Public base URL (`src/lib/public-url.ts`)."
  use ExUnit.Case, async: true

  import Plug.Conn
  alias ReviewRelayWeb.PublicURL

  test "configured base URL: http(s) only, no credentials, trailing slashes removed" do
    assert PublicURL.configured_base_url("https://Reviews.Example.com/") == "https://reviews.example.com"

    assert PublicURL.configured_base_url("https://example.com:8443/reviewrelay//") ==
             "https://example.com:8443/reviewrelay"

    assert PublicURL.configured_base_url("https://example.com:443") == "https://example.com"
    assert PublicURL.configured_base_url("ftp://example.com") == nil
    assert PublicURL.configured_base_url("https://user:pw@example.com") == nil
    assert PublicURL.configured_base_url("  ") == nil
    assert PublicURL.configured_base_url(nil) == nil
  end

  test "request origin prefers forwarded headers and defaults to https except for localhost" do
    conn = Phoenix.ConnTest.build_conn(:get, "/")

    assert conn
           |> put_req_header("x-forwarded-host", "reviews.example.com, proxy")
           |> put_req_header("x-forwarded-proto", "https")
           |> PublicURL.request_origin() == "https://reviews.example.com"

    assert %{conn | host: "localhost:4000"} |> PublicURL.request_origin() == "http://localhost:4000"
  end
end
