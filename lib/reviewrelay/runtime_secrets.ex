defmodule ReviewRelay.RuntimeSecrets do
  @moduledoc """
  Session secret and master encryption key (port of `src/lib/runtime-secrets.ts`), used by `config/runtime.exs`.

  An environment value (`SESSION_SECRET`, `APP_ENCRYPTION_KEY`) wins and is validated. Otherwise the value is read
  from the data directory (`reviewrelay-session.secret`, `reviewrelay-encryption.key`) or generated once: written to
  a private temp file (0600) and published with a hard link, so a concurrent process that lost the race reads the
  winner's file instead of overwriting it. The server recovery restore (`ReviewRelay.Release.restore_server/2`)
  installs the key file the same way.
  """

  @session_file "reviewrelay-session.secret"
  @key_file "reviewrelay-encryption.key"

  def session_file, do: @session_file
  def key_file, do: @key_file

  @doc "Session secret (≥ 24 characters) from `env` or the data directory. Raises on invalid values."
  def session_secret(data_dir, env \\ System.get_env("SESSION_SECRET")) do
    case env do
      value when is_binary(value) and byte_size(value) >= 24 ->
        value

      value when is_binary(value) and value != "" ->
        raise "SESSION_SECRET must be at least 24 characters"

      _ ->
        read_or_create(
          data_dir,
          @session_file,
          fn -> Base.url_encode64(:crypto.strong_rand_bytes(48), padding: false) end,
          &(byte_size(&1) >= 24)
        )
    end
  end

  @doc "Master key as 64 hex characters from `env` or the data directory. Raises on invalid values."
  def encryption_key_hex(data_dir, env \\ System.get_env("APP_ENCRYPTION_KEY")) do
    case env do
      value when is_binary(value) and value != "" ->
        if valid_key?(value), do: value, else: raise("APP_ENCRYPTION_KEY must be 64 hex characters (32 bytes)")

      _ ->
        read_or_create(
          data_dir,
          @key_file,
          fn -> Base.encode16(:crypto.strong_rand_bytes(32), case: :lower) end,
          &valid_key?/1
        )
    end
  end

  def valid_key?(value) when is_binary(value), do: Regex.match?(~r/^[a-fA-F0-9]{64}$/, value)
  def valid_key?(_), do: false

  @doc """
  Reads `file` from `data_dir` or creates it with `generate.()` (temp file 0600 + hard link). Raises when the stored
  value fails `valid?`.
  """
  def read_or_create(data_dir, file, generate, valid?) do
    target = Path.join(data_dir, file)

    case File.read(target) do
      {:ok, value} ->
        value = String.trim(value)
        if valid?.(value), do: value, else: raise("#{file} in #{data_dir} is invalid")

      {:error, :enoent} ->
        File.mkdir_p!(data_dir)
        publish(target, generate.())

      {:error, reason} ->
        raise "#{file} in #{data_dir} cannot be read: #{inspect(reason)}"
    end
  end

  @doc """
  Writes `value` to `target` (0600) without ever exposing a partially written file. With `replace: true` an existing
  file is replaced atomically (rename), otherwise the first writer wins and its value is returned.
  """
  def publish(target, value, opts \\ []) do
    tmp = "#{target}.tmp-#{System.unique_integer([:positive])}"
    File.write!(tmp, value <> "\n")
    File.chmod!(tmp, 0o600)

    try do
      cond do
        opts[:replace] ->
          File.rename!(tmp, target)
          value

        File.ln(tmp, target) == :ok ->
          value

        true ->
          target |> File.read!() |> String.trim()
      end
    after
      File.rm(tmp)
    end
  end
end
