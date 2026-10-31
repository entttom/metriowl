defmodule ReviewRelayWeb.Parity.WebSecurityChecksTest do
  # Ports of src/scripts/web-security-test.ts cases without an ExUnit test so far: :33 Origin null, :37 same-origin
  # behind a reverse proxy (X-Forwarded-Host), :40-42 scheme mismatches, :44 default port in Host, and :100-102
  # safeReturnPath (dot segments, /feedbackx, javascript:, newlines).
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test, only: [conn: 3]

  alias ReviewRelayWeb.Plugs.RequestOrigin
  alias ReviewRelayWeb.ReturnTo

  @app "https://reviews.example.com"

  defp post(url, headers) do
    conn = conn(:post, url, "x=1")
    {host, headers} = Map.pop(headers, "host")
    conn = %{conn | req_headers: Enum.reject(conn.req_headers, &(elem(&1, 0) == "host")) ++ [{"host", host}]}
    conn = %{conn | host: host |> String.split(":") |> hd()}
    Enum.reduce(headers, conn, fn {name, value}, acc -> put_req_header(acc, name, value) end)
  end

  defp blocked?(conn), do: RequestOrigin.call(conn, []).status == 403
  defp passed?(conn), do: not RequestOrigin.call(conn, []).halted

  test "web-security-test.ts:30-44: central CSRF check (Origin null, reverse proxy, scheme, default port)" do
    path = "/api/reviews/assign"

    assert blocked?(post(@app <> path, %{"host" => "reviews.example.com", "origin" => "null"})),
           "POST with Origin: null was not rejected"

    assert passed?(
             post("http://app:3100" <> path, %{
               "host" => "app:3100",
               "x-forwarded-host" => "reviews.example.com",
               "x-forwarded-proto" => "https",
               "origin" => @app,
               "sec-fetch-site" => "same-origin"
             })
           ),
           "Same-origin POST behind a reverse proxy (X-Forwarded-Host) was rejected"

    assert passed?(post(@app <> path, %{"host" => "reviews.example.com"})), "Header-less POST was rejected"

    assert blocked?(post(@app <> path, %{"host" => "reviews.example.com", "origin" => "http://reviews.example.com"})),
           "Origin with the same host but http:// was accepted for an HTTPS request"

    assert blocked?(
             post("http://app:3100" <> path, %{
               "host" => "app:3100",
               "x-forwarded-host" => "reviews.example.com",
               "x-forwarded-proto" => "https",
               "origin" => "http://reviews.example.com",
               "sec-fetch-site" => "same-origin"
             })
           ),
           "http:// Origin was accepted behind an HTTPS reverse proxy"

    assert blocked?(
             post("http://localhost:3100" <> path, %{"host" => "localhost:3100", "origin" => "https://localhost:3100"})
           ),
           "https:// Origin was accepted for a plain-HTTP request"

    assert passed?(
             post("http://localhost:3100" <> path, %{
               "host" => "localhost:3100",
               "origin" => "http://localhost:3100",
               "sec-fetch-site" => "same-origin"
             })
           ),
           "Plain-HTTP local development POST was rejected"

    assert passed?(post(@app <> path, %{"host" => "reviews.example.com:443", "origin" => @app})),
           "Default port in Host broke the same-origin comparison"
  end

  test "web-security-test.ts:100-102: safeReturnPath accepts allowed paths and rejects everything else" do
    prefixes = ["/feedback", "/intelligence/automation"]

    assert ReturnTo.safe("/feedback?tab=features&state=all#feature-1", "/x", prefixes) ==
             "/feedback?tab=features&state=all#feature-1"

    assert ReturnTo.safe("/intelligence/automation#watchlists", "/x", prefixes) == "/intelligence/automation#watchlists"
    assert ReturnTo.safe("/feedback/./sub/../list", "/x", prefixes) == "/feedback/list"

    for bad <- [
          "https://evil.example/feedback",
          "//evil.example/feedback",
          "/\\evil.example",
          "/feedbackx",
          "/feedback/../users",
          "/feedback/%2e%2e/users",
          "/feedback/.%2E/users",
          "/users",
          "javascript:alert(1)",
          "/feed\nback",
          nil,
          42
        ] do
      assert ReturnTo.safe(bad, "/x", prefixes) == "/x", "Unsafe returnTo was accepted: #{inspect(bad)}"
    end

    # the login return_to also resolves dot segments before its /api/ check
    assert ReturnTo.safe("/reviews/../api/export", "/") == "/"
    assert ReturnTo.safe("/reviews/./x", "/") == "/reviews/x"
  end
end
