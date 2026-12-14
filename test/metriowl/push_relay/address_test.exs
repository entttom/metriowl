defmodule MetriOwl.PushRelay.AddressTest do
  # add-mobile-app-foundation, task 6.3: addresses without a database (spec push-relay: "Adresse für ein Gerät",
  # "Wechsel des Adress-Schlüssels", "Keine Speicherung").
  use ExUnit.Case, async: true

  alias MetriOwl.PushRelay.Address
  alias MetriOwl.PushRelayFixtures

  setup do
    sender = PushRelayFixtures.sender()

    fields = %{
      platform: "ios",
      kind: "alert",
      token: PushRelayFixtures.apns_token(),
      environment: "sandbox",
      app: "com.metriowl.app",
      sender_key: sender.public_key
    }

    %{fields: fields, key: {"k1", PushRelayFixtures.address_key()}}
  end

  test "round trip; the address reveals neither token nor sender key", %{fields: fields, key: key} do
    assert {:ok, address} = Address.issue(fields, [key])
    assert "v1.k1." <> encoded = address
    assert {:ok, ^fields} = Address.read(address, [key])

    refute address =~ fields.token
    refute address =~ fields.sender_key
    refute address =~ "com.metriowl.app"
    {:ok, raw} = Base.url_decode64(encoded, padding: false)
    refute raw =~ fields.token
    refute raw =~ Base.decode16!(fields.token, case: :lower)
  end

  test "every address is new (random IV), and both are valid", %{fields: fields, key: key} do
    {:ok, a} = Address.issue(fields, [key])
    {:ok, b} = Address.issue(fields, [key])
    assert a != b
    assert {:ok, _} = Address.read(a, [key])
    assert {:ok, _} = Address.read(b, [key])
  end

  test "a changed address is unreadable", %{fields: fields, key: key} do
    {:ok, address} = Address.issue(fields, [key])
    "v1.k1." <> encoded = address
    {:ok, raw} = Base.url_decode64(encoded, padding: false)
    <<head::binary-20, byte, rest::binary>> = raw
    flipped = "v1.k1." <> Base.url_encode64(head <> <<Bitwise.bxor(byte, 1)>> <> rest, padding: false)

    assert Address.read(flipped, [key]) == :error
    assert Address.read(address <> "A", [key]) == :error
    assert Address.read(String.replace_prefix(address, "v1.", "v2."), [key]) == :error
    assert Address.read("v1.k1", [key]) == :error
    assert Address.read("", [key]) == :error
    assert Address.read(String.duplicate("a", 5000), [key]) == :error
  end

  test "the key id is bound to the ciphertext", %{fields: fields, key: {_, secret} = key} do
    {:ok, address} = Address.issue(fields, [key])
    relabelled = String.replace_prefix(address, "v1.k1.", "v1.k9.")
    assert Address.read(relabelled, [{"k9", secret}]) == :error
  end

  test "changing the address key: old addresses stay valid until their key is removed", %{fields: fields} do
    old = {"k1", PushRelayFixtures.address_key()}
    new = {"k2", PushRelayFixtures.address_key()}

    {:ok, old_address} = Address.issue(fields, [old])

    # the operator adds the new key in front and keeps the old one for now
    {:ok, new_address} = Address.issue(fields, [new, old])
    assert "v1.k2." <> _ = new_address
    assert {:ok, _} = Address.read(old_address, [new, old])
    assert {:ok, _} = Address.read(new_address, [new, old])

    # the old key is removed: its addresses are unreadable
    assert Address.read(old_address, [new]) == :error
    assert {:ok, _} = Address.read(new_address, [new])
  end

  test "without a key nothing is issued", %{fields: fields} do
    assert Address.issue(fields, []) == {:error, :no_key}
  end
end
