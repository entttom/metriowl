defmodule ReviewRelay.Auth.Passwords do
  @moduledoc """
  Password hashes. New hashes are always Argon2id (`argon2_elixir`).

  `verify/2` additionally accepts the scrypt hashes of the Node.js version (imported with
  `mix reviewrelay.import_sqlite`, see `src/lib/passwords.ts`):

  * `scrypt2$<N>$<r>$<p>$<saltHex>$<hashHex>` – salt used as raw bytes, parameters bounded like `validScryptParams`
  * `scrypt$<saltHex>$<hashHex>` – legacy 1.0 hashes, N=16384 r=8 p=1, the hex salt *string* is the salt

  Both use a 64-byte key. After a successful password login with such a hash the login flow stores an Argon2id
  hash instead (`needs_rehash?/1`, `ReviewRelay.Auth.Login`).
  """

  alias ReviewRelay.Auth.Scrypt

  @min_length 10
  @max_length 1024
  @scrypt_key_length 64

  @doc "Argon2id hash. Raises for passwords shorter than 10 or longer than 1024 characters."
  def hash(password) when is_binary(password) do
    length = String.length(password)
    if length < @min_length, do: raise(ArgumentError, "Password must be at least 10 characters")
    if length > @max_length, do: raise(ArgumentError, "Password is too long")
    Argon2.hash_pwd_salt(password)
  end

  @doc "Verifies a password against an Argon2id hash or an imported scrypt hash. Never raises."
  def verify(password, "$argon2id$" <> _ = stored) when is_binary(password) do
    Argon2.verify_pass(password, stored)
  rescue
    _ -> false
  end

  def verify(password, "scrypt" <> _ = stored) when is_binary(password) do
    with {:ok, salt, expected, params} <- parse_scrypt(stored),
         {:ok, actual} <- Scrypt.derive(password, salt, @scrypt_key_length, params) do
      :crypto.hash_equals(actual, expected)
    else
      _ -> false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  def verify(_password, _stored), do: false

  @doc "True when a (successfully verified) stored hash is not Argon2id – store `hash(password)` then."
  def needs_rehash?("$argon2id$" <> _), do: false
  def needs_rehash?(_), do: true

  @doc "Spends the work of a real check so unknown or disabled accounts are not distinguishable by timing."
  def reject_constant_time(password) do
    Argon2.no_user_verify(password: password)
    false
  end

  defp parse_scrypt(stored) do
    case String.split(stored, "$") do
      ["scrypt", salt_hex, hash_hex] when salt_hex != "" and hash_hex != "" ->
        with {:ok, expected} <- decode_key(hash_hex), do: {:ok, salt_hex, expected, Scrypt.legacy_params()}

      ["scrypt2", n, r, p, salt_hex, hash_hex] when salt_hex != "" and hash_hex != "" ->
        with {:ok, params} <- parse_params(n, r, p),
             {:ok, salt} <- Base.decode16(salt_hex, case: :mixed),
             {:ok, expected} <- decode_key(hash_hex) do
          {:ok, salt, expected, params}
        end

      _ ->
        :error
    end
  end

  defp parse_params(n, r, p) do
    with {n, ""} <- Integer.parse(n),
         {r, ""} <- Integer.parse(r),
         {p, ""} <- Integer.parse(p),
         params = %{n: n, r: r, p: p},
         true <- Scrypt.valid_params?(params) do
      {:ok, params}
    else
      _ -> :error
    end
  end

  defp decode_key(hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, <<_::binary-size(@scrypt_key_length)>> = key} -> {:ok, key}
      _ -> :error
    end
  end
end
