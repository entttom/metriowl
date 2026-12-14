defmodule MetriOwl.PushRelay.Address do
  @moduledoc """
  Relay addresses without a database: `v1.<kid>.<base64url(iv ‖ ciphertext ‖ tag)>`.

  The ciphertext is AES-256-GCM over a compact JSON object with platform (`p`: `ios` | `android`), kind (`k`:
  `alert` | `signal`), device token (`t`), environment (`e`: `production` | `sandbox`), app identifier (`a`) and the
  sender key (`s`: the instance's P-256 public key, uncompressed, base64url). The additional data is `v1.<kid>`, so
  neither version nor key id can be swapped. Only the relay holds the keys: the address reveals nothing, and any
  change makes it unreadable.

  `issue/2` encrypts with the first key of the list; `read/2` accepts every key of the list, so the operator can add
  a new key in front and remove the old one later (addresses of a removed key are unreadable: 404).
  """

  @version "v1"
  @max_length 4096

  @type fields :: %{
          platform: String.t(),
          kind: String.t(),
          token: String.t(),
          environment: String.t(),
          app: String.t(),
          sender_key: String.t()
        }

  @doc "Encrypts `fields` with the first key of `keys` (`[{kid, 32-byte key}]`)."
  @spec issue(fields(), [{String.t(), binary()}]) :: {:ok, String.t()} | {:error, :no_key}
  def issue(_fields, []), do: {:error, :no_key}

  def issue(fields, [{kid, key} | _]) do
    plain =
      Jason.encode!(%{
        "p" => fields.platform,
        "k" => fields.kind,
        "t" => fields.token,
        "e" => fields.environment,
        "a" => fields.app,
        "s" => fields.sender_key
      })

    iv = :crypto.strong_rand_bytes(12)
    {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, plain, aad(kid), 16, true)
    {:ok, "#{@version}.#{kid}." <> Base.url_encode64(iv <> ciphertext <> tag, padding: false)}
  end

  @doc "Decrypts an address with the matching key of `keys`. `:error` for anything unreadable."
  @spec read(String.t(), [{String.t(), binary()}]) :: {:ok, fields()} | :error
  def read(address, keys) when is_binary(address) and byte_size(address) <= @max_length do
    with [@version, kid, encoded] <- String.split(address, ".", parts: 3),
         {^kid, key} <- List.keyfind(keys, kid, 0),
         {:ok, <<iv::binary-12, rest::binary>>} when byte_size(rest) > 16 <-
           Base.url_decode64(encoded, padding: false),
         plain when is_binary(plain) <- decrypt(key, iv, rest, kid),
         {:ok, map} <- Jason.decode(plain) do
      fields(map)
    else
      _ -> :error
    end
  end

  def read(_address, _keys), do: :error

  defp decrypt(key, iv, rest, kid) do
    size = byte_size(rest) - 16
    <<ciphertext::binary-size(^size), tag::binary-16>> = rest
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, aad(kid), tag, false)
  end

  defp fields(%{"p" => p, "k" => k, "t" => t, "e" => e, "a" => a, "s" => s})
       when p in ["ios", "android"] and k in ["alert", "signal"] and is_binary(t) and is_binary(e) and is_binary(a) and
              is_binary(s) do
    {:ok, %{platform: p, kind: k, token: t, environment: e, app: a, sender_key: s}}
  end

  defp fields(_), do: :error

  defp aad(kid), do: "#{@version}.#{kid}"
end
