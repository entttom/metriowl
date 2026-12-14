defmodule MetriOwlWeb.PushRelay.RelayControllerTest do
  # add-mobile-app-foundation, tasks 6.4, 6.6 and 6.7: the HTTP endpoints of the push relay against its own endpoint
  # (MetriOwlWeb.PushRelayEndpoint), with Apple and Google stubbed. Plain ExUnit case without a database checkout:
  # any database access of the relay would fail these tests.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Plug.Conn, except: [push: 3]

  alias MetriOwl.Notifications.WebPush
  alias MetriOwl.PushRelay
  alias MetriOwl.PushRelayFixtures

  @endpoint MetriOwlWeb.PushRelayEndpoint
  @apns_token PushRelayFixtures.apns_token()
  @fcm_token PushRelayFixtures.fcm_token()

  setup do
    config = PushRelayFixtures.use_relay_config()
    start_supervised!(MetriOwlWeb.PushRelayEndpoint)
    %{config: config, sender: PushRelayFixtures.sender()}
  end

  # Sends every provider request to the test process; `fun` answers the push (Google's OAuth always succeeds).
  defp stub_providers(fun \\ &Plug.Conn.send_resp(&1, 200, "{}")) do
    test = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      if conn.host == "oauth2.googleapis.com" do
        Req.Test.json(conn, %{"access_token" => "ya29.relay", "expires_in" => 3600})
      else
        send(test, {:provider, conn.host, conn.request_path, body, conn.req_headers})
        fun.(conn)
      end
    end)
  end

  # An aes128gcm body exactly as an instance encrypts it for the device (RFC 8291).
  defp encrypted(plaintext \\ ~s({"title":"New 1-star review"})) do
    {device_public, _private} = WebPush.generate_keys()
    {:ok, body} = WebPush.encrypt(plaintext, device_public, Base.url_encode64(:crypto.strong_rand_bytes(16)))
    body
  end

  defp issue_conn(params), do: post(json_conn(), "/v1/addresses", Jason.encode!(params))

  defp json_conn, do: build_conn() |> put_req_header("content-type", "application/json")

  defp push(address, sender, body, headers \\ []) do
    base = [
      {"authorization", PushRelayFixtures.vapid(sender)},
      {"content-encoding", "aes128gcm"},
      {"content-type", "application/octet-stream"},
      {"ttl", "3600"}
    ]

    headers = Enum.reduce(headers, base, fn {k, v}, acc -> List.keystore(acc, k, 0, {k, v}) end)

    headers
    |> Enum.reject(fn {_k, v} -> v == nil end)
    |> Enum.reduce(build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> post("/v1/push/" <> address, body)
  end

  defp error(conn), do: Jason.decode!(conn.resp_body)["error"]

  describe "POST /v1/addresses (6.4)" do
    test "an address for a device, valid only under the relay", %{sender: sender} do
      conn = issue_conn(PushRelayFixtures.address_params(sender))
      assert %{"address" => address, "url" => url} = json_response(conn, 201)
      assert "v1.k2." <> _ = address
      assert url == "https://push.example.test/v1/push/" <> address
      refute address =~ @apns_token

      android = PushRelayFixtures.address_params(sender, %{"platform" => "android", "token" => @fcm_token})
      assert %{"address" => _} = json_response(issue_conn(Map.delete(android, "environment")), 201)
    end

    test "unknown app identifier, invalid sender key and other malformed input give 400", %{sender: sender} do
      off_curve = Base.url_encode64(<<4>> <> :binary.copy(<<1>>, 64), padding: false)
      compressed = Base.url_encode64(<<2>> <> :crypto.strong_rand_bytes(32), padding: false)

      cases = [
        {%{"app" => "com.stranger.app"}, "unknown_app"},
        {%{"senderKey" => off_curve}, "invalid_sender_key"},
        {%{"senderKey" => compressed}, "invalid_sender_key"},
        {%{"senderKey" => "not base64!"}, "invalid_sender_key"},
        {%{"senderKey" => nil}, "invalid_sender_key"},
        {%{"platform" => "windows"}, "invalid_platform"},
        {%{"kind" => "silent"}, "invalid_kind"},
        {%{"token" => "zz" <> String.duplicate("0", 62)}, "invalid_token"},
        {%{"token" => 42}, "invalid_token"},
        {%{"platform" => "android", "token" => "has spaces " <> @fcm_token}, "invalid_token"},
        {%{"environment" => "moon"}, "invalid_environment"}
      ]

      for {override, code} <- cases do
        conn = issue_conn(PushRelayFixtures.address_params(sender, override))
        assert json_response(conn, 400) == %{"error" => code}, inspect(override)
      end

      assert json_response(post(json_conn(), "/v1/addresses", "[1,2]"), 400) == %{"error" => "invalid_request"}
      assert json_response(post(json_conn(), "/v1/addresses", "{nope"), 400) == %{"error" => "invalid_request"}
      big = Jason.encode!(%{"pad" => String.duplicate("x", 9000)})
      assert json_response(post(json_conn(), "/v1/addresses", big), 413) == %{"error" => "too_large"}
    end

    test "a token too long for a usable address is refused; a long one that fits works", %{sender: sender} do
      android = fn length ->
        PushRelayFixtures.address_params(sender, %{
          "platform" => "android",
          "token" => String.duplicate("a", length)
        })
      end

      assert json_response(issue_conn(android.(3000)), 400) == %{"error" => "invalid_token"}

      assert %{"address" => address, "url" => url} = json_response(issue_conn(android.(1000)), 201)
      assert byte_size(url) <= 2048
      keys = PushRelay.Config.address_keys()
      assert {:ok, %{platform: "android", token: token}} = PushRelay.Address.read(address, keys)
      assert byte_size(token) == 1000
    end

    test "limit per client address with Retry-After", %{sender: sender} do
      PushRelayFixtures.use_relay_config(limits: [issue_ip: 2, window_ms: 60_000])
      params = PushRelayFixtures.address_params(sender)

      assert {:ok, _} = PushRelay.issue_address(params, "203.0.113.9")
      assert {:ok, _} = PushRelay.issue_address(params, "203.0.113.9")
      assert {:error, 429, "rate_limited"} = PushRelay.issue_address(params, "203.0.113.9")
      assert {:ok, _} = PushRelay.issue_address(params, "203.0.113.10")

      conn =
        Enum.reduce(1..3, nil, fn _, _ ->
          json_conn()
          |> put_req_header("x-forwarded-for", "203.0.113.11")
          |> post("/v1/addresses", Jason.encode!(params))
        end)

      assert json_response(conn, 429) == %{"error" => "rate_limited"}
      assert get_resp_header(conn, "retry-after") == ["60"]
    end

    test "without address keys the relay issues nothing (503)", %{sender: sender} do
      PushRelayFixtures.use_relay_config(address_keys: [])
      assert {:error, 503, "not_configured"} = PushRelay.issue_address(PushRelayFixtures.address_params(sender), nil)
    end
  end

  describe "acceptance only from the bound sender (6.5, 6.6)" do
    test "the right sender gets 201", %{sender: sender} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender)
      conn = push(address, sender, encrypted())
      assert conn.status == 201
      assert conn.resp_body == ""
      assert get_resp_header(conn, "ttl") == ["3600"]
      assert_receive {:provider, "api.push.apple.com", _, _, _}
    end

    test "another sender, an expired or misdirected signature give 403 and nothing is passed on", %{sender: sender} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender)
      now = System.os_time(:second)

      for authorization <- [
            PushRelayFixtures.vapid(PushRelayFixtures.sender()),
            PushRelayFixtures.vapid_with_claims(sender, %{"aud" => PushRelayFixtures.public_url(), "exp" => now - 5}),
            PushRelayFixtures.vapid(sender, "https://other-relay.example.test/v1/push/x"),
            nil
          ] do
        conn = push(address, sender, encrypted(), [{"authorization", authorization}])
        assert conn.status == 403
        assert error(conn) == "forbidden"
      end

      refute_receive {:provider, _, _, _, _}
    end

    test "a changed address or one of a removed key gives 404", %{sender: sender, config: config} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender)
      assert push(address <> "x", sender, encrypted()).status == 404
      assert push("v1.k2.AAAA", sender, encrypted()).status == 404

      # the operator adds a new key and removes the old one
      PushRelayFixtures.use_relay_config(address_keys: [{"k3", PushRelayFixtures.address_key()}])
      assert error(push(address, sender, encrypted())) == "not_found"

      # with the old key kept behind the new one, the old address works again
      PushRelayFixtures.use_relay_config(
        address_keys: [{"k3", PushRelayFixtures.address_key()} | config[:address_keys]]
      )

      assert push(address, sender, encrypted()).status == 201
    end
  end

  describe "delivery to Apple (6.6)" do
    test "urgent, normal and low alerts: interruption level, priority, placeholder and the unchanged bytes", ctx do
      stub_providers()
      address = PushRelayFixtures.issue!(ctx.sender)

      for {urgency, level, priority} <- [
            {"high", "time-sensitive", "10"},
            {"normal", "active", "10"},
            {"low", "passive", "5"},
            {nil, "active", "10"}
          ] do
        body = encrypted()
        before = System.os_time(:second)

        conn =
          push(address, ctx.sender, body, [{"urgency", urgency}, {"topic", "review-negative"}, {"ttl", "600"}])

        assert conn.status == 201
        assert_receive {:provider, "api.push.apple.com", path, payload, headers}
        assert path == "/3/device/" <> @apns_token
        assert {"apns-push-type", "alert"} in headers
        assert {"apns-topic", "com.metriowl.app"} in headers
        assert {"apns-priority", priority} in headers
        assert {"apns-collapse-id", "review-negative"} in headers
        {_, expiration} = List.keyfind(headers, "apns-expiration", 0)
        assert String.to_integer(expiration) in (before + 600)..(System.os_time(:second) + 600)

        assert %{"aps" => aps, "e" => e} = Jason.decode!(payload)
        assert Base.url_decode64!(e, padding: false) == body
        assert aps["alert"] == %{"loc-key" => "METRIOWL_NEW_NOTIFICATION"}
        assert aps["mutable-content"] == 1
        assert aps["interruption-level"] == level
        assert Map.has_key?(aps, "sound") == (urgency != "low")
        refute payload =~ "New 1-star review"
      end
    end

    test "sandbox tokens go to the sandbox host", %{sender: sender} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender, %{"environment" => "sandbox"})
      assert push(address, sender, encrypted()).status == 201
      assert_receive {:provider, "api.sandbox.push.apple.com", _, _, _}
    end

    test "a signal is a widget update without sound, text or badge", %{sender: sender} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender, %{"kind" => "signal"})
      conn = push(address, sender, "", [{"content-encoding", nil}, {"ttl", "0"}, {"topic", "sales"}])
      assert conn.status == 201

      assert_receive {:provider, "api.push.apple.com", _, payload, headers}
      assert Jason.decode!(payload) == %{"aps" => %{"content-changed" => true}}
      assert {"apns-push-type", "widgets"} in headers
      assert {"apns-topic", "com.metriowl.app.push-type.widgets"} in headers
      assert {"apns-priority", "5"} in headers
      assert {"apns-expiration", "0"} in headers
    end
  end

  describe "delivery to Google (6.6)" do
    test "a normal hint is a data message with normal priority, collapse key and ttl", %{sender: sender} do
      stub_providers()
      address = PushRelayFixtures.issue!(sender, %{"platform" => "android", "token" => @fcm_token})
      body = encrypted()
      assert push(address, sender, body, [{"topic", "sales-daily"}]).status == 201

      assert_receive {:provider, "fcm.googleapis.com", "/v1/projects/relay-project/messages:send", payload, _}
      assert %{"message" => message} = Jason.decode!(payload)
      assert message["token"] == @fcm_token
      refute Map.has_key?(message, "notification")
      assert message["android"] == %{"priority" => "NORMAL", "collapse_key" => "sales-daily", "ttl" => "3600s"}
      assert %{"k" => "alert", "e" => e} = message["data"]
      assert Base.url_decode64!(e, padding: false) == body
    end

    test "high priority only for Urgency high; a signal is an empty data message", %{sender: sender} do
      stub_providers()
      alert = PushRelayFixtures.issue!(sender, %{"platform" => "android", "token" => @fcm_token})
      assert push(alert, sender, encrypted(), [{"urgency", "high"}]).status == 201
      assert_receive {:provider, "fcm.googleapis.com", _, payload, _}
      assert %{"message" => %{"android" => %{"priority" => "HIGH"}}} = Jason.decode!(payload)

      signal = PushRelayFixtures.issue!(sender, %{"platform" => "android", "token" => @fcm_token, "kind" => "signal"})
      assert push(signal, sender, "", [{"urgency", "high"}, {"content-encoding", nil}]).status == 201
      assert_receive {:provider, "fcm.googleapis.com", _, payload, _}

      assert %{"message" => %{"data" => %{"k" => "signal"}, "android" => %{"priority" => "NORMAL"}}} =
               Jason.decode!(payload)
    end
  end

  describe "answers on success and failure (6.6)" do
    @tag :capture_log
    test "provider answers map to 410, 429 with Retry-After, 502 and 503", %{sender: sender} do
      address = PushRelayFixtures.issue!(sender)
      reason = fn status, why, headers -> fn conn -> apple(conn, status, why, headers) end end

      cases = [
        {reason.(410, "Unregistered", []), 410, "gone", nil},
        {reason.(400, "BadDeviceToken", []), 410, "gone", nil},
        {reason.(429, "TooManyRequests", [{"retry-after", "30"}]), 429, "provider_throttled", "30"},
        {reason.(429, "TooManyRequests", []), 429, "provider_throttled", "60"},
        {reason.(500, "InternalServerError", []), 502, "provider_error", nil},
        {reason.(403, "InvalidProviderToken", []), 502, "provider_error", nil},
        {reason.(400, "BadCollapseId", []), 502, "provider_error", nil},
        {&Req.Test.transport_error(&1, :econnrefused), 503, "provider_unreachable", nil}
      ]

      for {answer, status, code, retry_after} <- cases do
        stub_providers(answer)
        conn = push(address, sender, encrypted())
        assert conn.status == status, code
        assert error(conn) == code
        refute conn.resp_body =~ "Unregistered" or conn.resp_body =~ "InvalidProviderToken"
        if retry_after, do: assert(get_resp_header(conn, "retry-after") == [retry_after])
      end
    end

    test "a platform without credentials gives 503 without a request", %{sender: sender} do
      stub_providers()
      PushRelayFixtures.use_relay_config(apns: nil, fcm: nil)
      ios = PushRelayFixtures.issue!(sender)
      android = PushRelayFixtures.issue!(sender, %{"platform" => "android", "token" => @fcm_token})

      for address <- [ios, android] do
        conn = push(address, sender, encrypted())
        assert conn.status == 503
        assert error(conn) == "not_configured"
      end

      refute_receive {:provider, _, _, _, _}
    end
  end

  describe "limits (6.6)" do
    test "too large content, a signal with content and malformed headers", %{sender: sender} do
      stub_providers()
      alert = PushRelayFixtures.issue!(sender)
      signal = PushRelayFixtures.issue!(sender, %{"kind" => "signal"})

      assert error(push(alert, sender, :crypto.strong_rand_bytes(4000))) == "too_large"
      assert push(alert, sender, :crypto.strong_rand_bytes(4000)).status == 413
      # fits the relay's 3072 bytes, but not Apple's 4096-byte payload
      assert push(alert, sender, :crypto.strong_rand_bytes(3072)).status == 413
      assert push(signal, sender, "x").status == 400
      assert error(push(signal, sender, "x")) == "content_not_allowed"
      assert error(push(alert, sender, "")) == "missing_content"
      assert error(push(alert, sender, encrypted(), [{"content-encoding", "aesgcm"}])) == "invalid_encoding"
      assert error(push(alert, sender, encrypted(), [{"ttl", nil}])) == "invalid_ttl"
      assert error(push(alert, sender, encrypted(), [{"ttl", "-1"}])) == "invalid_ttl"
      assert error(push(alert, sender, encrypted(), [{"urgency", "urgent"}])) == "invalid_urgency"
      assert error(push(alert, sender, encrypted(), [{"topic", "no spaces allowed"}])) == "invalid_topic"
      refute_receive {:provider, _, _, _, _}

      # a body near the limit passes for Apple
      assert push(alert, sender, encrypted(String.duplicate("a", 2800))).status == 201
    end

    test "too many requests to one address, and from one sender address, give 429 with Retry-After", ctx do
      stub_providers()
      PushRelayFixtures.use_relay_config(limits: [address: 2, ip: 5, window_ms: 60_000])
      one = PushRelayFixtures.issue!(ctx.sender)
      two = PushRelayFixtures.issue!(ctx.sender)

      assert push(one, ctx.sender, encrypted()).status == 201
      assert push(one, ctx.sender, encrypted()).status == 201
      conn = push(one, ctx.sender, encrypted())
      assert conn.status == 429
      assert error(conn) == "rate_limited"
      assert [seconds] = get_resp_header(conn, "retry-after")
      assert String.to_integer(seconds) in 1..60

      assert push(two, ctx.sender, encrypted()).status == 201
      assert push(two, ctx.sender, encrypted()).status == 201
      # sixth request from 127.0.0.1: the limit per sender address
      assert error(push(two, ctx.sender, encrypted())) == "rate_limited"
    end
  end

  describe "health and logs (6.7)" do
    test "GET /health names only the state and the set-up platforms" do
      assert json_response(get(build_conn(), "/health"), 200) ==
               %{"status" => "ok", "platforms" => %{"ios" => true, "android" => true}}

      PushRelayFixtures.use_relay_config(fcm: nil)

      assert json_response(get(build_conn(), "/health"), 200) ==
               %{"status" => "ok", "platforms" => %{"ios" => true, "android" => false}}
    end

    test "log lines carry platform, kind, size and result; never token, address, key or content", ctx do
      %{sender: sender, config: config} = ctx
      # The test configuration logs warnings only; this module is not async, so the level can be raised for a moment.
      previous_level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous_level) end)
      body = encrypted()

      log =
        capture_log([level: :info], fn ->
          stub_providers()
          {:ok, %{address: address}} = PushRelay.issue_address(PushRelayFixtures.address_params(sender), "192.0.2.1")
          send(self(), {:address, address})
          assert push(address, sender, body).status == 201
          stub_providers(&apple(&1, 403, "InvalidProviderToken", []))
          assert push(address, sender, body).status == 502
          assert push(address <> "x", sender, body).status == 404
          bad = PushRelayFixtures.address_params(sender, %{"app" => "com.stranger.app"})
          assert {:error, 400, _} = PushRelay.issue_address(bad, "192.0.2.1")
        end)

      assert_received {:address, address}
      assert log =~ "[push_relay] address platform=ios kind=alert status=201 result=ok"
      assert log =~ "[push_relay] push platform=ios kind=alert bytes=#{byte_size(body)} status=201 result=ok"
      assert log =~ "status=502 result=provider_error"
      assert log =~ "push platform=- kind=- bytes=#{byte_size(body)} status=404 result=not_found"

      for secret <- [
            @apns_token,
            address,
            String.slice(address, 6, 40),
            sender.public_key,
            sender.private_key,
            Base.url_encode64(body, padding: false),
            "PRIVATE KEY",
            "com.stranger.app",
            "192.0.2.1"
          ] do
        refute log =~ secret
      end

      for {_kid, key} <- config[:address_keys] do
        refute log =~ Base.encode64(key)
        refute log =~ Base.url_encode64(key, padding: false)
      end
    end
  end

  describe "operating mode (6.1)" do
    test "the relay serves nothing of an instance" do
      for path <- ["/", "/api/health", "/api/v1/apps", "/api/v1/meta", "/login", "/robots.txt", "/live/websocket"] do
        conn = get(build_conn(), path)
        assert conn.status == 404, path
        assert Jason.decode!(conn.resp_body) == %{"error" => "not_found"}
      end

      assert get(build_conn(), "/v1/push/abc").status == 404
    end
  end

  defp apple(conn, status, reason, headers) do
    headers
    |> Enum.reduce(conn, fn {k, v}, conn -> Plug.Conn.put_resp_header(conn, k, v) end)
    |> Plug.Conn.send_resp(status, Jason.encode!(%{"reason" => reason}))
  end
end
