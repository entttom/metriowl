defmodule ReviewRelay.ExternalHTTPTest do
  # Port of the SSRF checks in src/scripts/security-test.ts.
  use ExUnit.Case, async: false

  alias ReviewRelay.ExternalHTTP

  setup do
    ReviewRelay.TestDNS.reset()
    on_exit(&ReviewRelay.TestDNS.reset/0)
  end

  test "classifies private and reserved addresses" do
    for ip <- ~w(0.0.0.0 10.1.2.3 100.64.0.1 127.0.0.1 169.254.169.254 172.16.0.1 192.0.0.8 192.0.2.1 192.168.1.1
                 198.18.0.1 198.51.100.7 203.0.113.9 224.0.0.1 240.0.0.1 :: ::1 ::ffff:127.0.0.1 ::ffff:10.0.0.1
                 fc00::1 fd12::1 fe80::1 fec0::1 ff02::1 2001:db8::1 64:ff9b::1 2002::1 [::1]) do
      assert ExternalHTTP.private_or_reserved?(ip), "#{ip} must be private/reserved"
    end

    for ip <- ~w(93.184.216.34 8.8.8.8 1.1.1.1 2606:4700:4700::1111 ::ffff:8.8.8.8) do
      refute ExternalHTTP.private_or_reserved?(ip), "#{ip} must be public"
    end
  end

  test "rejects suspicious hostnames and non-https URLs" do
    for url <-
          ~w(https://localhost/x https://foo.localhost https://printer.local https://svc.internal https://router.home.arpa
                  https://api.svc https://x.cluster.local https://metadata.google.internal https://intranet https://127.0.0.1/
                  https://[::1]/ https://169.254.169.254/latest) do
      assert {:error, %ReviewRelay.UserError{}} = ExternalHTTP.validate_external_http_url(url), url
    end

    assert {:error, _} = ExternalHTTP.validate_external_http_url("http://example.com/hook")
    assert {:error, _} = ExternalHTTP.validate_external_http_url("https://user:pass@example.com/")
    assert {:error, _} = ExternalHTTP.validate_external_http_url("ftp://example.com/")
    assert {:ok, %URI{}} = ExternalHTTP.validate_external_http_url("https://hooks.example.com/x")
  end

  test "rejects hosts that resolve to private addresses (DNS rebinding guard)" do
    ReviewRelay.TestDNS.put("evil.example.com", [{93, 184, 216, 34}, {10, 0, 0, 5}])

    assert {:error, %ReviewRelay.UserError{}} =
             ExternalHTTP.assert_external_http_target("https://evil.example.com/hook")

    assert {:error, _} = ExternalHTTP.request(:post, "https://evil.example.com/hook", body: "x")
  end

  test "public https URLs (Web Push) never allow overrides" do
    System.put_env("ALLOW_PRIVATE_INTEGRATION_URLS", "1")
    on_exit(fn -> System.delete_env("ALLOW_PRIVATE_INTEGRATION_URLS") end)
    assert {:error, _} = ExternalHTTP.validate_public_https_url("https://localhost/push")
    assert {:ok, _} = ExternalHTTP.validate_external_http_url("https://localhost/push")
  end

  test "follows same-origin redirects only" do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      case conn.request_path do
        "/start" ->
          conn |> Plug.Conn.put_resp_header("location", "https://other.example.com/x") |> Plug.Conn.send_resp(302, "")

        "/same" ->
          conn |> Plug.Conn.put_resp_header("location", "/done") |> Plug.Conn.send_resp(302, "")

        "/done" ->
          Plug.Conn.send_resp(conn, 200, "ok")
      end
    end)

    assert {:error, %ReviewRelay.UserError{en: en}} = ExternalHTTP.request(:get, "https://hooks.example.com/start")
    assert en =~ "different origin"
    assert {:ok, %{status: 200, body: "ok"}} = ExternalHTTP.request(:get, "https://hooks.example.com/same")
  end

  test "enforces the response size limit" do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 200, String.duplicate("a", 5000)) end)

    assert {:error, %ReviewRelay.UserError{}} =
             ExternalHTTP.request(:get, "https://hooks.example.com/big", max_body: 1024)

    assert {:ok, %{body: body}} = ExternalHTTP.request(:get, "https://hooks.example.com/big", max_body: 10_000)
    assert byte_size(body) == 5000
  end

  test "sanitizes upstream error details" do
    assert ExternalHTTP.upstream_error_detail(%{body: ~s({"error":"invalid_grant","error_description":"Bad\\nkey"})}) ==
             "invalid_grant: Bad key"

    assert ExternalHTTP.upstream_error_detail(%{body: "<html>secret</html>"}) == ""
  end
end
