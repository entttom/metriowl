defmodule MetriOwl.Notifications.PushVectorsTest do
  @moduledoc """
  Test vectors for the push decryption of the MetriOwl apps (`add-mobile-apps`, task 2.3): `docs/mobile/push-vectors.json`.

  For every kind of message the server builds the real plaintext (`DevicePush.payload/3`, `summary_payload/2`) and
  encrypts it with `WebPush.encrypt/4` for a fixed device key; ids and `sentAt` are fixed so the file is reproducible.
  The test fails when the file no longer matches what the server produces. Regenerate it with

      METRIOWL_WRITE_PUSH_VECTORS=1 mix test test/metriowl/notifications/push_vectors_test.exs

  and commit the result; the iOS and Android apps run their decryption against the same file.
  """
  use MetriOwl.DataCase, async: false

  alias MetriOwl.Notifications.{DevicePush, Preferences, SalesLink, WebPush}

  @file_path Path.expand("../../../docs/mobile/push-vectors.json", __DIR__)
  @sent_at "2026-12-15T09:30:00.000000Z"
  @app_id "6b1f3a52-5c3e-4d7e-9a51-1f0c2b7d9e10"
  @review_id "0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f"
  @draft_id "5e4d3c2b-1a09-4f8e-9d7c-6b5a4f3e2d1c"
  @conversation_id "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"

  # Fixed key material: device (the app's key pair and auth secret) and the server's ephemeral key per message.
  @device_private Base.decode16!("C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721")
  @device_auth Base.decode16!("0123456789ABCDEF0123456789ABCDEF")
  @other_private Base.decode16!("519B423D715F8B581F4FA8EE59F4771A5B44C8130B4E3EACCA54A56DDA72B464")

  @review_types ~w(new_review assigned mention draft_ready publish_error approval_required sla_warning sla_breach escalation)

  test "docs/mobile/push-vectors.json matches what the server encrypts" do
    content = Jason.encode!(ordered_document(document()), pretty: true) <> "\n"

    if System.get_env("METRIOWL_WRITE_PUSH_VECTORS") == "1" do
      File.mkdir_p!(Path.dirname(@file_path))
      File.write!(@file_path, content)
    end

    if File.read!(@file_path) != content,
      do: File.write!(Path.join(System.tmp_dir!(), "push-vectors.actual.json"), content)

    assert File.read!(@file_path) == content,
           "docs/mobile/push-vectors.json is out of date; regenerate with METRIOWL_WRITE_PUSH_VECTORS=1 (see moduledoc)"
  end

  test "every vector decrypts to its plaintext and the unreadable ones do not" do
    doc = document()
    device = device_keys(@device_private)

    for vector <- doc.vectors do
      body = Base.url_decode64!(vector.body, padding: false)
      assert decrypt(body, device) == {:ok, vector.plaintext}
      assert Jason.decode!(vector.plaintext) == vector.expected
    end

    for vector <- doc.unreadable do
      assert decrypt(Base.url_decode64!(vector.body, padding: false), device) == :error
    end
  end

  test "every notification type and the summary have a vector" do
    names = Enum.map(document().vectors, & &1.type)
    assert Enum.sort(Enum.uniq(names)) == Enum.sort(["summary" | Preferences.types()])
  end

  # --------------------------------------------------------------------------------------------- document

  # Maps with atom keys can be enumerated in different orders across OTP releases and even
  # compilation orders. Keep the published bytes identical for both apps without touching
  # any plaintext or ciphertext. Never silently discard a newly added field.
  defp ordered_document(doc) do
    %{
      doc
      | format: ordered(doc.format, ~w(fallback plaintext fixed transport encryption)a),
        device: ordered(doc.device, ~w(note privateKey publicKey authSecret)a),
        unreadable: Enum.map(doc.unreadable, &ordered(&1, ~w(name reason body)a)),
        vectors: Enum.map(doc.vectors, &ordered(&1, ~w(name type body expected plaintext urgency)a))
    }
    |> ordered(~w(format device description unreadable vectors)a)
  end

  defp ordered(map, keys) do
    assert MapSet.new(Map.keys(map)) == MapSet.new(keys)
    Jason.OrderedObject.new(Enum.map(keys, &{&1, Map.fetch!(map, &1)}))
  end

  defp document do
    tenant = TestTenants.a()
    # Fresh users: the shared admin of the test tenant may carry state from other tests (role, language).
    admin = user_fixture(tenant, role: "admin")
    editor = user_fixture(tenant, role: "editor")
    device = device_keys(@device_private)

    plain =
      (Enum.map(Preferences.types(), &{&1, &1, payload(tenant.id, row(&1, admin.id), admin)}) ++
         [
           {"sales_alert_without_financial_access", "sales_alert",
            payload(tenant.id, row("sales_alert", editor.id), editor)},
           {"summary", "summary",
            "3 neue Mitteilungen"
            |> DevicePush.summary_payload("2 Reviews, 1 Support-Nachricht")
            |> normalize("summary")}
         ])
      |> Enum.with_index(1)

    vectors =
      for {{name, type, plaintext}, index} <- plain do
        class = Preferences.class(type)

        %{
          name: name,
          type: type,
          urgency: DevicePush.urgency_for(class),
          body: plaintext |> encrypt(device, index) |> b64(),
          plaintext: plaintext,
          expected: Jason.decode!(plaintext)
        }
      end

    {_, _, sample} = hd(Enum.map(plain, &elem(&1, 0)))
    good = encrypt(sample, device, 90)
    tampered = binary_part(good, 0, byte_size(good) - 1) <> <<:binary.last(good) |> Bitwise.bxor(1)>>
    for_other = encrypt(sample, device_keys(@other_private), 91)

    %{
      description:
        "Push test vectors for the MetriOwl apps (openspec change add-mobile-apps, task 2.3). Generated by " <>
          "test/metriowl/notifications/push_vectors_test.exs; do not edit by hand.",
      format: %{
        encryption: "RFC 8291, Content-Encoding aes128gcm, one record (salt 16, rs 4, idlen 1, server public key 65)",
        transport:
          "The relay forwards the encrypted body unchanged as base64url without padding in the field `e` " <>
            "(APNs: top-level key `e`; FCM: data message {\"k\": \"alert\", \"e\": ...}).",
        plaintext:
          "UTF-8 JSON, at most #{DevicePush.max_payload()} bytes, followed by the padding delimiter 0x02 inside the " <>
            "record (strip it and any trailing zero bytes). `v` is the format version; ignore unknown fields.",
        fallback:
          "If decryption fails, keep the neutral text of the notification (iOS: loc-key METRIOWL_NEW_NOTIFICATION) " <>
            "and register the push target again at the next start.",
        fixed:
          "Ids, sentAt and the server's ephemeral keys and salts are fixed so the file is reproducible; real " <>
            "messages carry random values."
      },
      device: %{
        privateKey: b64(@device_private),
        publicKey: b64(device.public),
        authSecret: b64(@device_auth),
        note: "privateKey is the raw P-256 scalar (32 bytes); publicKey the uncompressed point (65 bytes)."
      },
      vectors: vectors,
      unreadable: [
        %{name: "tampered_tag", reason: "last byte of the authentication tag flipped", body: b64(tampered)},
        %{name: "other_device", reason: "encrypted for a different device key", body: b64(for_other)}
      ]
    }
  end

  defp row(type, user_id) do
    body =
      case type do
        "support_message" -> SalesLink.append("Wie kann ich mein Abo kündigen?", "/support/#{@conversation_id}")
        "sales_alert" -> SalesLink.append("Umsatz gestern 1.234,56 € (−18 % zur Vorwoche)", "/sales/insights")
        "report" -> SalesLink.append("Umsatz der Woche: 8.765,43 €", "/sales/reports/weekly")
        "source_error" -> SalesLink.append("Die Verbindung zu App Store Connect ist abgelaufen.", "/stores")
        _ -> "Die App stürzt seit dem letzten Update beim Start ab. ★☆☆☆☆"
      end

    %{
      id: fixed_id(type),
      type: type,
      title: title(type),
      body: body,
      app_id: @app_id,
      review_id: if(type in @review_types, do: @review_id),
      user_id: user_id,
      group_key: if(type == "report", do: "report:sales:weekly")
    }
  end

  defp title("support_message"), do: "Neue Nachricht von Anna"
  defp title("sales_alert"), do: "Umsatz unter dem Erwartungswert"
  defp title("report"), do: "Verkaufsbericht der Woche"
  defp title("approval_required"), do: "Entwurf wartet auf Freigabe"
  defp title(type), do: "MetriOwl: " <> type

  defp payload(tenant_id, row, user), do: tenant_id |> DevicePush.payload(row, user) |> normalize(row.type)

  # Fixes the values that differ per message so the file stays reproducible.
  defp normalize(json, type) do
    map = json |> Jason.decode!() |> Map.put("sentAt", @sent_at)
    map = if type == "draft_ready", do: Map.put(map, "draftId", @draft_id), else: map
    Jason.encode!(map)
  end

  defp fixed_id(type) do
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12>> =
      :crypto.hash(:sha256, type) |> binary_part(0, 16) |> Base.encode16(case: :lower)

    Enum.join([a, b, c, d, e], "-")
  end

  # --------------------------------------------------------------------------------------------- crypto

  defp device_keys(private) do
    {public, ^private} = :crypto.generate_key(:ecdh, :prime256v1, private)
    %{public: public, private: private, secret: @device_auth}
  end

  defp encrypt(plaintext, device, index) do
    server_private = :crypto.hash(:sha256, "server-#{index}")
    server_keys = :crypto.generate_key(:ecdh, :prime256v1, server_private)
    salt = :crypto.hash(:sha256, "salt-#{index}") |> binary_part(0, 16)

    {:ok, body} =
      WebPush.encrypt(plaintext, b64(device.public), b64(device.secret), salt: salt, server_keys: server_keys)

    body
  end

  defp decrypt(body, keys) do
    <<salt::binary-16, _rs::unsigned-big-32, idlen::unsigned-8, rest::binary>> = body
    <<as_public::binary-size(^idlen), ciphertext::binary>> = rest
    ecdh = :crypto.compute_key(:ecdh, as_public, keys.private, :prime256v1)
    hmac = fn key, data -> :crypto.mac(:hmac, :sha256, key, data) end
    prk_key = hmac.(keys.secret, ecdh)
    ikm = hmac.(prk_key, "WebPush: info" <> <<0>> <> keys.public <> as_public <> <<1>>)
    prk = hmac.(salt, ikm)
    cek = binary_part(hmac.(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
    nonce = binary_part(hmac.(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)
    size = byte_size(ciphertext) - 16
    <<data::binary-size(^size), tag::binary-16>> = ciphertext

    case :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, data, <<>>, tag, false) do
      :error ->
        :error

      plain ->
        trimmed = String.trim_trailing(plain, <<0>>)
        size = byte_size(trimmed) - 1
        <<text::binary-size(^size), 2>> = trimmed
        {:ok, text}
    end
  end

  defp b64(value), do: Base.url_encode64(value, padding: false)
end
