defmodule MetriOwl.PushRelay.VapidTest do
  # add-mobile-app-foundation, task 6.5: "Annahme nur vom gebundenen Absender" (RFC 8292 against the bound key).
  use ExUnit.Case, async: true

  alias MetriOwl.PushRelay.Vapid
  alias MetriOwl.PushRelayFixtures

  @aud "https://push.example.test"

  setup do
    %{sender: PushRelayFixtures.sender(), now: System.os_time(:second)}
  end

  test "the header of an instance (WebPush.vapid_authorization/2) is accepted", %{sender: sender} do
    header = PushRelayFixtures.vapid(sender, @aud <> "/v1/push/v1.k1.abc")
    assert Vapid.verify(header, sender.public_key, @aud) == :ok
  end

  test "a signature of another key is refused, also when k names the bound key", %{sender: sender} do
    other = PushRelayFixtures.sender()
    assert Vapid.verify(PushRelayFixtures.vapid(other), sender.public_key, @aud) == {:error, :forbidden}

    # signed by `other`, but k claims the bound key
    "vapid t=" <> rest = PushRelayFixtures.vapid(other)
    [jwt, _] = String.split(rest, ", k=")
    forged = "vapid t=#{jwt}, k=#{sender.public_key}"
    assert Vapid.verify(forged, sender.public_key, @aud) == {:error, :forbidden}
  end

  test "expired, too far ahead, without exp or for another audience", %{sender: sender, now: now} do
    for claims <- [
          %{"aud" => @aud, "exp" => now - 1, "sub" => "mailto:a@b.test"},
          %{"aud" => @aud, "exp" => now + 25 * 3600},
          %{"aud" => @aud},
          %{"aud" => @aud, "exp" => "#{now + 60}"},
          %{"aud" => "https://other.example.test", "exp" => now + 3600},
          %{"aud" => @aud <> "/v1/push", "exp" => now + 3600}
        ] do
      header = PushRelayFixtures.vapid_with_claims(sender, claims)
      assert Vapid.verify(header, sender.public_key, @aud, now) == {:error, :forbidden}, inspect(claims)
    end

    ok = PushRelayFixtures.vapid_with_claims(sender, %{"aud" => @aud, "exp" => now + 24 * 3600})
    assert Vapid.verify(ok, sender.public_key, @aud, now) == :ok
  end

  test "malformed headers", %{sender: sender} do
    valid = PushRelayFixtures.vapid(sender)

    for header <- [
          nil,
          "",
          "Bearer abc",
          String.replace(valid, "vapid", "WebPush"),
          "vapid t=abc, k=#{sender.public_key}",
          "vapid k=#{sender.public_key}",
          String.duplicate("a", 5000)
        ] do
      assert Vapid.verify(header, sender.public_key, @aud) == {:error, :forbidden}, inspect(header)
    end

    assert Vapid.verify(valid, sender.public_key, nil) == {:error, :forbidden}
  end
end
