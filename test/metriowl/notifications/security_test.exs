defmodule MetriOwl.Notifications.SecurityTest do
  @moduledoc "Ports of the Notifications checks in src/scripts/security-test.ts."
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications

  alias MetriOwl.ExternalHTTP
  alias MetriOwl.Notifications.{Mailer, PushSubscription, Webhooks, WebPush}

  setup do
    MetriOwl.TestDNS.reset()
    on_exit(&MetriOwl.TestDNS.reset/0)
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  describe "security-test.ts: URL/IP/SMTP/Push SSRF guards" do
    test "Push HTTP endpoint and private push endpoint are rejected" do
      assert {:error, _} = ExternalHTTP.validate_public_https_url("http://example.com/push", "push HTTP")
      assert {:error, _} = ExternalHTTP.validate_public_https_url("https://192.168.1.10/push", "push private endpoint")
    end

    test "SMTP localhost and loopback are rejected, a public SMTP host is accepted" do
      assert {:error, _} = ExternalHTTP.validate_external_network_host("localhost", "SMTP")
      assert {:error, _} = ExternalHTTP.validate_external_network_host("127.0.0.1", "SMTP")
      assert {:ok, "smtp.example.com"} = ExternalHTTP.validate_external_network_host("smtp.example.com", "SMTP")
    end
  end

  describe "security-test.ts: SMTP DNS pinning + requireTLS" do
    test "SMTP connection is pinned to the validated IP with hostname TLS verification" do
      {:ok, target} = ExternalHTTP.resolve_external_network_target("smtp.example.com", "SMTP-Server")
      assert target.host == "smtp.example.com"
      assert target.address == {93, 184, 216, 34}

      config = Mailer.smtp_config(%{host: target.host, address: target.address, port: 587, secure: false})
      assert config[:relay] == "93.184.216.34"
      assert config[:tls_options][:server_name_indication] == ~c"smtp.example.com"
      assert config[:tls_options][:verify] == :verify_peer
      assert config[:no_mx_lookups] == true
    end

    test "SMTP host resolving to a private address is rejected (DNS rebinding)" do
      MetriOwl.TestDNS.put("smtp.example.com", [{10, 0, 0, 5}])
      assert {:error, _} = ExternalHTTP.resolve_external_network_target("smtp.example.com", "SMTP-Server")
    end

    test "SMTP on port 587 requires STARTTLS; implicit TLS on 465 stays implicit" do
      starttls =
        Mailer.smtp_config(%{
          host: "smtp.example.com",
          address: {93, 184, 216, 34},
          port: 587,
          secure: false,
          username: "u",
          password: "p"
        })

      implicit = Mailer.smtp_config(%{host: "smtp.example.com", address: {93, 184, 216, 34}, port: 465, secure: true})

      assert starttls[:tls] == :always
      assert starttls[:ssl] == false
      assert starttls[:relay] == "93.184.216.34"
      assert starttls[:auth] == :always
      assert implicit[:ssl] == true
      assert implicit[:tls] == :never
      assert implicit[:sockopts][:server_name_indication] == ~c"smtp.example.com"
      assert implicit[:auth] == :never
    end

    test "Mailer sends through the pinned configuration", %{tenant: tenant} do
      smtp_fixture(tenant, %{username: "mailer", password_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "pw")})

      fake_smtp()

      assert :ok = Mailer.deliver(tenant.id, %{to: "a@example.com", subject: String.duplicate("x", 600), text: "t"})
      assert_receive {:smtp, :deliver, email, config}
      assert String.length(email.subject) == 500
      assert email.from == {"MetriOwl", "noreply@example.com"}
      assert config[:relay] == "93.184.216.34"
      assert config[:password] == "pw"
    end

    test "SMTP errors are classified and never echo the server response", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp({:error, {:permanent_failure, "535 authentication failed for secret-user"}})

      assert {:error, %{message: message, detail: detail}} =
               Mailer.deliver(tenant.id, %{to: "a@example.com", subject: "s", text: "t"})

      assert message.de == "Der SMTP-Server hat die Anmeldung abgelehnt."
      refute detail.de =~ "secret-user"
    end
  end

  describe "security-test.ts: Web Push timeout and pinned endpoint" do
    setup %{tenant: tenant} do
      {public, private} = WebPush.generate_keys()

      vapid = %{subject: "mailto:ops@example.com", public_key: public, private_key: private}
      {ua_public, ua_private} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)

      subscription = %{
        endpoint: "https://push.example.com/send/abc",
        p256dh: Base.url_encode64(ua_public, padding: false),
        auth: Base.url_encode64(auth, padding: false)
      }

      %{tenant: tenant, vapid: vapid, subscription: subscription, ua_private: ua_private, auth_secret: auth}
    end

    # The key is raw bytes, not text: padded as text it grew by a byte for every multi-byte sequence in it and the
    # generation crashed on some byte sequences.
    test "generated keys are a 65-byte public point and a 32-byte private key that signs" do
      for _ <- 1..500 do
        {public, private} = WebPush.generate_keys()
        assert byte_size(Base.url_decode64!(public, padding: false)) == 65
        assert byte_size(Base.url_decode64!(private, padding: false)) == 32
      end

      {public, private} = WebPush.generate_keys()
      vapid = %{subject: "mailto:ops@example.com", public_key: public, private_key: private}
      assert "vapid t=" <> _ = WebPush.vapid_authorization(URI.parse("https://push.example.com/send/abc"), vapid)
    end

    test "push is sent as aes128gcm with VAPID, TTL and the payload decrypts for the browser", ctx do
      test_pid = self()

      Req.Test.stub(ExternalHTTP, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:push, conn.host, conn.req_headers, body})
        Plug.Conn.send_resp(conn, 201, "")
      end)

      assert :ok = WebPush.send_push(ctx.subscription, ~s({"title":"Hi"}), ctx.vapid)
      assert_receive {:push, "push.example.com", headers, body}
      headers = Map.new(headers)
      # Req's plug test adapter consumes `content-encoding` (it decodes request bodies); the Mint path sends it.
      assert headers["content-type"] == "application/octet-stream"
      sent = Map.new(WebPush.request_headers(URI.parse(ctx.subscription.endpoint), ctx.vapid))
      assert sent["content-encoding"] == "aes128gcm"
      assert headers["ttl"] == "3600"
      assert headers["authorization"] =~ ~r/^vapid t=[^,]+, k=#{ctx.vapid.public_key}$/

      assert decrypt(body, ctx.ua_private, ctx.subscription.p256dh, ctx.auth_secret) == ~s({"title":"Hi"})
    end

    test "VAPID JWT is ES256 for the endpoint origin and verifies with the public key", ctx do
      "vapid t=" <> rest = WebPush.vapid_authorization(URI.parse(ctx.subscription.endpoint), ctx.vapid)
      [jwt, _] = String.split(rest, ", k=")
      {:ok, public} = Base.url_decode64(ctx.vapid.public_key, padding: false)
      jwk = JOSE.JWK.from_key({{:ECPoint, public}, {:namedCurve, {1, 2, 840, 10_045, 3, 1, 7}}})
      assert {true, %JOSE.JWT{fields: claims}, _} = JOSE.JWT.verify_strict(jwk, ["ES256"], jwt)
      assert claims["aud"] == "https://push.example.com"
      assert claims["sub"] == "mailto:ops@example.com"
      assert claims["exp"] > System.os_time(:second)
    end

    test "an endpoint resolving to a private address is never contacted and the subscription is dropped", ctx do
      MetriOwl.TestDNS.put("push.example.com", [{10, 1, 2, 3}])
      Req.Test.stub(ExternalHTTP, fn _conn -> flunk("private push endpoint was contacted") end)
      assert :gone = WebPush.send_push(ctx.subscription, "{}", ctx.vapid)
    end

    test "404/410 remove, 429/5xx keep the subscription with a German message", ctx do
      for {status, expected} <- [
            {410, :gone},
            {404, :gone},
            {429, {:error, WebPush.user_message(429)}},
            {503, {:error, "Der Push-Dienst ist vorübergehend nicht erreichbar."}}
          ] do
        Req.Test.stub(ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, status, "") end)
        assert WebPush.send_push(ctx.subscription, "{}", ctx.vapid) == expected
      end
    end

    test "subscribing validates the endpoint (public HTTPS, public address) and the keys", ctx do
      user = user_fixture(ctx.tenant)
      actor = actor(ctx.tenant, user)
      base = %{p256dh: ctx.subscription.p256dh, auth: ctx.subscription.auth}

      assert {:error, _} = WebPush.subscribe(actor, Map.put(base, :endpoint, "http://push.example.com/x"))
      assert {:error, _} = WebPush.subscribe(actor, Map.put(base, :endpoint, "https://10.0.0.1/x"))

      assert {:error, :invalid_keys} =
               WebPush.subscribe(actor, %{base | p256dh: "short"} |> Map.put(:endpoint, ctx.subscription.endpoint))

      assert :ok = WebPush.subscribe(actor, Map.put(base, :endpoint, ctx.subscription.endpoint))

      assert [%{user_id: user_id}] =
               PushSubscription |> Ash.read!(MetriOwl.Tenancy.system_opts(ctx.tenant.id))

      assert user_id == user.id
    end
  end

  test "security-test.ts: external URL validation error is bilingual (webhook URL)", %{admin: admin, tenant: tenant} do
    assert {:error, error} =
             Webhooks.save_endpoint(actor(tenant, admin), %{
               name: "Hook",
               url: "http://api.example.com/hooks",
               events: ["review.created"]
             })

    assert error.en =~ "must use HTTPS"
    assert error.de =~ "muss HTTPS verwenden"
  end

  # RFC 8291 decryption as a browser would do it.
  defp decrypt(body, ua_private, ua_public_b64, auth_secret) do
    <<salt::binary-16, _rs::unsigned-big-32, idlen::unsigned-8, rest::binary>> = body
    <<as_public::binary-size(^idlen), ciphertext::binary>> = rest
    {:ok, ua_public} = Base.url_decode64(ua_public_b64, padding: false)
    ecdh = :crypto.compute_key(:ecdh, as_public, ua_private, :prime256v1)
    hmac = fn key, data -> :crypto.mac(:hmac, :sha256, key, data) end
    ikm = hmac.(hmac.(auth_secret, ecdh), "WebPush: info" <> <<0>> <> ua_public <> as_public <> <<1>>)
    prk = hmac.(salt, ikm)
    cek = binary_part(hmac.(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
    nonce = binary_part(hmac.(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)
    size = byte_size(ciphertext) - 16
    <<data::binary-size(^size), tag::binary-16>> = ciphertext
    plain = :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, data, <<>>, tag, false)
    String.trim_trailing(plain, <<2>>)
  end
end
