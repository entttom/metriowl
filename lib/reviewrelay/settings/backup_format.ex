defmodule ReviewRelay.Settings.BackupFormat do
  @moduledoc """
  Encrypted container for tenant backups (`RVBK1`) and server recovery kits (`RVSRK1`).

  This replaces RRBK3/RRSRK3 of the Node.js version (no compatibility needed, decision of 2026-10-31).

  Envelope (UTF-8 JSON):

      {"format": "RVBK1" | "RVSRK1",
       "kdf": "pbkdf2-sha256",
       "kdfParams": {"iterations": 600000},
       "salt": <16 bytes, base64>, "iv": <12 bytes, base64>, "tag": <16 bytes, base64>,
       "ciphertext": <base64>}

  * Key: PBKDF2-HMAC-SHA256(passphrase, salt, iterations, 32 bytes) from `:crypto` (OWASP 2023 recommends
    600 000 iterations for PBKDF2-SHA256). On read the iteration count must be within 100 000..5 000 000, so a
    crafted file cannot make the server burn CPU for minutes.
  * Cipher: AES-256-GCM with a random 12-byte IV and 16-byte tag; the format name is the additional authenticated
    data, so a tenant backup can never be opened as a recovery kit (or the other way round).
  * Plaintext: gzip of the payload bytes (the payload itself is defined by `ReviewRelay.Settings.TenantExport` and
    `ReviewRelay.Settings.ServerRecovery`).
  * Limits: the envelope and the inflated payload are both capped at 256 MiB (restore refuses larger files, so
    creation refuses them too).
  """

  alias ReviewRelay.UserError

  @max_bytes 256 * 1024 * 1024
  @iterations 600_000
  @min_iterations 100_000
  @max_iterations 5_000_000
  @formats ~w(RVBK1 RVSRK1)

  def max_bytes, do: @max_bytes
  def iterations, do: @iterations

  @doc "Encrypts `payload` (binary) for `format`. Returns `{:ok, envelope}` or `{:error, reason}`."
  def seal(format, payload, passphrase, opts \\ [])
      when format in @formats and is_binary(payload) and is_binary(passphrase) do
    iterations = Keyword.get(opts, :iterations, @iterations)
    compressed = :zlib.gzip(payload)
    salt = :crypto.strong_rand_bytes(16)
    iv = :crypto.strong_rand_bytes(12)
    key = derive_key(passphrase, salt, iterations)
    {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, compressed, format, 16, true)

    envelope =
      Jason.encode!(%{
        format: format,
        kdf: "pbkdf2-sha256",
        kdfParams: %{iterations: iterations},
        salt: Base.encode64(salt),
        iv: Base.encode64(iv),
        tag: Base.encode64(tag),
        ciphertext: Base.encode64(ciphertext)
      })

    if byte_size(envelope) > @max_bytes, do: {:error, :too_large}, else: {:ok, envelope}
  end

  @doc "Decrypts an envelope of the expected `format`. Returns `{:ok, payload}` or `{:error, atom}`."
  def open(expected_format, envelope, passphrase) when expected_format in @formats and is_binary(envelope) do
    with :ok <- check_size(envelope),
         {:ok, outer} <- decode_json(envelope),
         :ok <- check_format(outer, expected_format),
         {:ok, iterations} <- check_kdf(outer),
         {:ok, salt, iv, tag, ciphertext} <- decode_parts(outer),
         key = derive_key(to_string(passphrase), salt, iterations),
         compressed when is_binary(compressed) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, expected_format, tag, false) do
      inflate(compressed)
    else
      :error -> {:error, :decrypt_failed}
      {:error, _} = error -> error
    end
  end

  def open(_format, _envelope, _passphrase), do: {:error, :invalid_format}

  @doc "The `format` field of an envelope without decrypting it (nil when unreadable)."
  def peek_format(envelope) do
    case decode_json(envelope) do
      {:ok, %{"format" => format}} -> format
      _ -> nil
    end
  end

  @doc "User-facing error for `open/3` failures."
  def error_text(:decrypt_failed),
    do:
      UserError.new(
        "Die Datei konnte nicht entschlüsselt werden. Ist die Passphrase richtig?",
        "The file could not be decrypted. Is the passphrase correct?"
      )

  def error_text(:too_large),
    do:
      UserError.new(
        "Die Sicherung ist größer als 256 MB und kann nicht verarbeitet werden.",
        "The backup is larger than 256 MB and cannot be processed."
      )

  def error_text(_),
    do:
      UserError.new("Die Datei ist keine gültige ReviewRelay-Sicherung.", "The file is not a valid ReviewRelay backup.")

  defp derive_key(passphrase, salt, iterations),
    do: :crypto.pbkdf2_hmac(:sha256, passphrase, salt, iterations, 32)

  defp check_size(envelope) when byte_size(envelope) > @max_bytes, do: {:error, :too_large}
  defp check_size(_), do: :ok

  defp decode_json(envelope) do
    case Jason.decode(envelope) do
      {:ok, %{} = outer} -> {:ok, outer}
      _ -> {:error, :invalid_format}
    end
  end

  defp check_format(%{"format" => format}, format), do: :ok
  defp check_format(_, _), do: {:error, :unknown_format}

  defp check_kdf(%{"kdf" => "pbkdf2-sha256", "kdfParams" => %{"iterations" => n}})
       when is_integer(n) and n >= @min_iterations and n <= @max_iterations,
       do: {:ok, n}

  defp check_kdf(_), do: {:error, :invalid_kdf}

  defp decode_parts(outer) do
    with {:ok, salt} <- b64(outer["salt"]),
         {:ok, iv} <- b64(outer["iv"]),
         {:ok, tag} <- b64(outer["tag"]),
         {:ok, ciphertext} <- b64(outer["ciphertext"]),
         true <- byte_size(salt) == 16 and byte_size(iv) == 12 and byte_size(tag) == 16 do
      {:ok, salt, iv, tag, ciphertext}
    else
      _ -> {:error, :invalid_format}
    end
  end

  defp b64(value) when is_binary(value), do: Base.decode64(value)
  defp b64(_), do: :error

  # Bounded inflate: never expands beyond the 256 MiB payload limit.
  defp inflate(compressed) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31)
      inflate_loop(z, :zlib.safeInflate(z, compressed), [], 0)
    rescue
      _ -> {:error, :invalid_format}
    after
      :zlib.close(z)
    end
  end

  defp inflate_loop(z, {status, chunk}, acc, size) do
    size = size + IO.iodata_length(chunk)

    cond do
      size > @max_bytes -> {:error, :too_large}
      status == :continue -> inflate_loop(z, :zlib.safeInflate(z, []), [acc, chunk], size)
      status == :finished -> {:ok, IO.iodata_to_binary([acc, chunk])}
    end
  end
end
