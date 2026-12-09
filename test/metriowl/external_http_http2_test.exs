defmodule MetriOwl.ExternalHTTPHttp2Test do
  # Task 8.1: `vendor_request/3` with `http2: true` for the push hosts; HTTP/1.1 stays unchanged.
  use ExUnit.Case, async: false

  alias MetriOwl.ExternalHTTP

  test "without the option the connection options are the ones of HTTP/1.1 (no protocol list)" do
    opts = ExternalHTTP.vendor_req_options(:get, "https://api.github.com/x", [])
    assert [timeout: _] = opts[:connect_options]
    refute Keyword.has_key?(opts[:connect_options], :protocols)
    assert opts[:retry] == false and opts[:redirect] == false

    opts = ExternalHTTP.vendor_req_options(:get, "https://api.github.com/x", http2: false)
    refute Keyword.has_key?(opts[:connect_options], :protocols)
  end

  test "http2: true selects HTTP/2 and keeps timeout, no retry and no redirects" do
    opts = ExternalHTTP.vendor_req_options(:post, "https://api.push.apple.com/3/device/x", http2: true, timeout: 5_000)
    assert opts[:connect_options][:protocols] == [:http2]
    assert opts[:connect_options][:timeout] == 5_000
    assert opts[:retry] == false and opts[:redirect] == false and opts[:receive_timeout] == 5_000
  end

  test "the push hosts are the vendor hosts of HTTP/2" do
    assert Enum.sort(ExternalHTTP.http2_hosts()) ==
             ~w(api.push.apple.com api.sandbox.push.apple.com fcm.googleapis.com oauth2.googleapis.com)
  end

  test "an HTTP/2 request reaches the stub for the push hosts and for plain requests alike" do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      Req.Test.json(Plug.Conn.put_status(conn, 200), %{host: conn.host})
    end)

    for url <- ["https://api.push.apple.com/3/device/abc", "https://fcm.googleapis.com/v1/projects/p/messages:send"] do
      assert {:ok, %{status: 200, body: body}} = ExternalHTTP.vendor_request(:post, url, http2: true, json: %{a: 1})
      assert %{"host" => _} = Jason.decode!(body)
    end

    assert {:ok, %{status: 200}} = ExternalHTTP.vendor_request(:get, "https://api.github.com/user")
  end

  test "http2: true is refused for hosts that are not push hosts, before any request" do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn _conn -> flunk("no request may be sent") end)

    for url <- ["https://api.github.com/x", "http://api.push.apple.com/x", "https://evil.example.com/", "nonsense"] do
      assert {:error, %MetriOwl.UserError{}} = ExternalHTTP.vendor_request(:get, url, http2: true)
    end
  end
end
