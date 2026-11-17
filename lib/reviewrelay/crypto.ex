defmodule ReviewRelay.Crypto do
  @moduledoc """
  Encrypted secrets (same construction as `src/lib/crypto.ts`, with the ReviewRelay derivation labels).

  * key = HMAC-SHA256(APP_ENCRYPTION_KEY, "reviewrelay:tenant:<id>") for tenant secrets,
    HMAC-SHA256(APP_ENCRYPTION_KEY, "reviewrelay:control") for server secrets
  * AES-256-GCM, 12-byte random IV, 16-byte tag, no AAD
  * format `v2t.<iv>.<tag>.<ciphertext>` (tenant) or `v2c.…` (control), unpadded base64url

  The label is part of the derivation: changing it would make every stored secret unreadable.
  """

  @doc "Encrypts a tenant secret. A tenant id is mandatory; there is no global fallback."
  def encrypt_secret(tenant_id, value) when is_binary(tenant_id) and tenant_id != "" and is_binary(value),
    do: encrypt_with_key(value, derive_key("tenant:" <> tenant_id), "v2t")

  @doc "Decrypts a tenant secret with the key of exactly this tenant."
  def decrypt_secret(tenant_id, value) when is_binary(tenant_id) and tenant_id != "" and is_binary(value),
    do: decrypt_with_key(value, derive_key("tenant:" <> tenant_id), "v2t")

  @doc "Like `decrypt_secret/2` but returns `nil` for nil/blank or undecryptable values."
  def decrypt_secret_or_nil(_tenant_id, nil), do: nil
  def decrypt_secret_or_nil(_tenant_id, ""), do: nil

  def decrypt_secret_or_nil(tenant_id, value) do
    case decrypt_secret(tenant_id, value) do
      {:ok, plain} -> plain
      _ -> nil
    end
  end

  @doc "Encrypts a server-control secret (distinct derived key)."
  def encrypt_control_secret(value) when is_binary(value),
    do: encrypt_with_key(value, derive_key("control"), "v2c")

  def decrypt_control_secret(value) when is_binary(value),
    do: decrypt_with_key(value, derive_key("control"), "v2c")

  @doc """
  Decrypts a secret that was encrypted with another master key (`mix reviewrelay.import_sqlite`: secrets of the
  Node.js data directory). `scope` is `{:tenant, tenant_id}` (`v2t.`) or `:control` (`v2c.`).
  """
  def decrypt_with_master_key(<<_::binary-size(32)>> = master, {:tenant, tenant_id}, value)
      when is_binary(tenant_id) and tenant_id != "" and is_binary(value),
      do: decrypt_with_key(value, :crypto.mac(:hmac, :sha256, master, "reviewrelay:tenant:" <> tenant_id), "v2t")

  def decrypt_with_master_key(<<_::binary-size(32)>> = master, :control, value) when is_binary(value),
    do: decrypt_with_key(value, :crypto.mac(:hmac, :sha256, master, "reviewrelay:control"), "v2c")

  @doc "Random webhook secret: 32 random bytes, base64url without padding."
  def random_webhook_secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @doc "Random token: `bytes` random bytes, base64url without padding."
  def random_token(bytes \\ 32), do: Base.url_encode64(:crypto.strong_rand_bytes(bytes), padding: false)

  @doc "SHA-256 hex digest (token hashes)."
  def sha256_hex(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  @doc "Constant-time comparison of two binaries."
  def secure_compare(a, b) when is_binary(a) and is_binary(b) and byte_size(a) == byte_size(b),
    do: :crypto.hash_equals(a, b)

  def secure_compare(_, _), do: false

  @doc """
  Login-directory digest of an email address (`login_directory.email_digest`):
  base64url(HMAC-SHA256(master key, "reviewrelay-login-email:v1\\x1f" <> lowercase(trim(email)))).
  """
  def login_email_digest(email) when is_binary(email) do
    normalized = email |> String.trim() |> String.downcase()

    :crypto.mac(:hmac, :sha256, master_key(), "reviewrelay-login-email:v1\x1f" <> normalized)
    |> Base.url_encode64(padding: false)
  end

  @doc "sha256 hex of the master key's hex string (`encryptionKeyFingerprint` of backups)."
  def key_fingerprint, do: sha256_hex(Base.encode16(master_key(), case: :lower))

  @doc "HMAC-SHA256 with the server's session secret (signed handles and state values)."
  def session_hmac(data), do: :crypto.mac(:hmac, :sha256, session_secret(), data)

  @doc "The 32-byte master key (APP_ENCRYPTION_KEY)."
  def master_key do
    case Application.get_env(:reviewrelay, :encryption_key) do
      <<_::binary-size(32)>> = key -> key
      _ -> raise "APP_ENCRYPTION_KEY must be 64 hex characters (32 bytes)"
    end
  end

  @doc "The session secret (SESSION_SECRET)."
  def session_secret do
    case Application.get_env(:reviewrelay, :session_secret) do
      secret when is_binary(secret) and byte_size(secret) >= 24 -> secret
      _ -> raise "SESSION_SECRET is not configured"
    end
  end

  defp derive_key(scope), do: :crypto.mac(:hmac, :sha256, master_key(), "reviewrelay:" <> scope)

  defp encrypt_with_key(value, key, version) do
    iv = :crypto.strong_rand_bytes(12)
    {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, value, "", 16, true)
    Enum.map_join([iv, tag, ciphertext], ".", &Base.url_encode64(&1, padding: false)) |> then(&(version <> "." <> &1))
  end

  defp decrypt_with_key(value, key, expected_version) do
    with [^expected_version, iv_raw, tag_raw, ct_raw] <- String.split(value, "."),
         {:ok, iv} <- b64(iv_raw),
         {:ok, tag} <- b64(tag_raw),
         {:ok, ciphertext} <- b64(ct_raw),
         # A truncated GCM tag would be accepted by OpenSSL and weaken the authentication: exactly the 12-byte IV and
         # 16-byte tag that `encrypt_with_key/3` writes.
         true <- byte_size(iv) == 12 and byte_size(tag) == 16 and ct_raw != "",
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, "", tag, false) do
      {:ok, plain}
    else
      _ -> {:error, :unsupported_encrypted_secret}
    end
  end

  defp b64(value), do: Base.url_decode64(value, padding: false)
end
