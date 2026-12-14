defmodule MetriOwlWeb.Public.MobileEndToEndTest do
  @moduledoc """
  The whole way of `add-mobile-app-foundation` without a real device (task 12.1): version check, sign-in with PKCE,
  addresses from the push relay, push target, an event in the workspace, the relay (called in the test instead of over
  HTTP) passing the message to a stubbed Apple, the device decrypting it with its own key, a refresh signal, and after
  removing the device nothing more.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.AuthDevices
  import MetriOwl.Fixtures.Notifications

  alias MetriOwl.Auth.OAuth.Devices
  alias MetriOwl.Notifications.{DevicePush, WebPush}
  alias MetriOwl.PushRelayFixtures
  alias MetriOwl.Reviews.Records

  setup do
    PushRelayFixtures.use_relay_config()
    previous = Application.get_env(:metriowl, :push_relay_url)
    Application.put_env(:metriowl, :push_relay_url, PushRelayFixtures.public_url())
    on_exit(fn -> Application.put_env(:metriowl, :push_relay_url, previous) end)

    {:ok, apple} = Agent.start_link(fn -> [] end)
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant), editor: user_fixture(tenant, role: "editor"), apple: apple}
  end

  # The instance reaches the relay through ExternalHTTP; the relay reaches Apple through ExternalHTTP too.
  defp stub_network(apple) do
    relay_host = URI.parse(PushRelayFixtures.public_url()).host

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      cond do
        conn.host == relay_host ->
          "/v1/push/" <> address = conn.request_path
          # Req's test adapter drops `Content-Encoding` from requests (it would decompress the body); the instance
          # sends `aes128gcm` with every message (see `device_push_test.exs`), so it is put back here.
          headers = if body == "", do: conn.req_headers, else: [{"content-encoding", "aes128gcm"} | conn.req_headers]
          {status, headers, resp} = MetriOwl.PushRelay.accept(address, headers, body, "203.0.113.9")
          conn |> Plug.Conn.merge_resp_headers(headers) |> Plug.Conn.send_resp(status, resp)

        conn.host in ["api.push.apple.com", "api.sandbox.push.apple.com"] ->
          Agent.update(apple, &(&1 ++ [%{path: conn.request_path, headers: conn.req_headers, body: body}]))
          conn |> Plug.Conn.put_resp_header("apns-id", Ecto.UUID.generate()) |> Plug.Conn.send_resp(200, "")

        true ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp header(request, name), do: request.headers |> List.keyfind(name, 0) |> elem(1)

  # RFC 8291 decryption with the device's private key and auth secret.
  defp decrypt(body, keys) do
    <<salt::binary-16, _rs::unsigned-big-32, idlen::unsigned-8, rest::binary>> = body
    <<as_public::binary-size(^idlen), ciphertext::binary>> = rest
    ecdh = :crypto.compute_key(:ecdh, as_public, keys.private, :prime256v1)
    hmac = fn key, data -> :crypto.mac(:hmac, :sha256, key, data) end
    ikm = hmac.(hmac.(keys.secret, ecdh), "WebPush: info" <> <<0>> <> keys.public <> as_public <> <<1>>)
    prk = hmac.(salt, ikm)
    cek = binary_part(hmac.(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
    nonce = binary_part(hmac.(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)
    size = byte_size(ciphertext) - 16
    <<data::binary-size(^size), tag::binary-16>> = ciphertext
    plain = :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, data, <<>>, tag, false)
    trimmed = String.trim_trailing(plain, <<0>>)
    trimmed |> binary_part(0, byte_size(trimmed) - 1) |> Jason.decode!()
  end

  test "sign in, register, receive and decrypt a message and a signal, then nothing after removal", ctx do
    %{tenant: t, admin: admin, editor: editor, apple: apple} = ctx

    # 1. Version check without sign-in.
    meta = build_conn() |> get("/api/v1/meta") |> json_response(200) |> Map.get("data")
    assert meta["apiLevel"] >= 1
    assert "device-sign-in" in meta["capabilities"] and "device-push" in meta["capabilities"]
    assert meta["push"]["relay"] == PushRelayFixtures.public_url()

    # 2. Sign-in with PKCE through the real OAuth flow.
    device = sign_in_device(t, editor, name: "Testphone")

    self_info =
      build_conn() |> device_headers(device.access_token) |> get("/api/v1/devices/self") |> json_response(200)

    sender_key = self_info["data"]["push"]["senderKey"]
    assert sender_key == DevicePush.public_key(t.id)

    # 3. Addresses from the relay, bound to the workspace's sender key.
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    secret = :crypto.strong_rand_bytes(16)
    keys = %{public: public, private: private, secret: secret}
    sender = %{public_key: sender_key}
    {:ok, alert} = MetriOwl.PushRelay.issue_address(PushRelayFixtures.address_params(sender), "198.51.100.7")

    {:ok, signal} =
      MetriOwl.PushRelay.issue_address(PushRelayFixtures.address_params(sender, %{"kind" => "signal"}), "198.51.100.7")

    # 4. Push target over REST.
    target = %{
      endpoint: alert.url,
      p256dh: Base.url_encode64(public, padding: false),
      auth: Base.url_encode64(secret, padding: false),
      signalEndpoint: signal.url,
      signalTopics: ["reviews"]
    }

    build_conn()
    |> device_headers(device.access_token)
    |> put_req_header("content-type", "application/json")
    |> put("/api/v1/devices/self/push", Jason.encode!(target))
    |> json_response(200)

    # 5. An event: a review is assigned to the editor (notification) and changes its status (signal).
    stub_network(apple)
    app = app_fixture(t)
    review = review_fixture(t, app, %{status: "new"})
    notification_fixture(t, editor, %{type: "assigned", review_id: review.id, app_id: app.id, push_status: "pending"})
    Records.update_review!(t.id, review, %{status: "ignored"})

    assert %{sent: 1} = WebPush.process_pending(t.id)
    assert %{sent: 1} = DevicePush.process_signals(t.id)

    [message, widget] = Agent.get(apple, & &1)
    assert message.path == "/3/device/" <> PushRelayFixtures.apns_token()
    assert header(message, "apns-push-type") == "alert"
    payload = Jason.decode!(message.body)
    refute message.body =~ "Title"

    decrypted = payload["e"] |> Base.url_decode64!(padding: false) |> decrypt(keys)
    assert decrypted["type"] == "assigned" and decrypted["reviewId"] == review.id and decrypted["appId"] == app.id

    assert header(widget, "apns-push-type") == "widgets"
    assert Jason.decode!(widget.body)["aps"]["content-changed"] == true

    # 6. The admin removes the device: no message, no signal, the token is dead.
    :ok = Devices.remove(MetriOwl.Fixtures.actor(t, admin), device.device_id)
    notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})
    MetriOwl.Notifications.Signals.touch(t.id, "reviews")
    WebPush.process_pending(t.id)
    DevicePush.process_signals(t.id)

    assert length(Agent.get(apple, & &1)) == 2
    assert build_conn() |> device_headers(device.access_token) |> get("/api/v1/devices/self") |> response(401)
  end
end
