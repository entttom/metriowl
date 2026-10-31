defmodule ReviewRelay.Auth.Passwords do
  @moduledoc """
  Password hashes with Argon2id (`argon2_elixir`). There is no compatibility with the scrypt hashes of the
  Node.js version (decision 2026-10-31: no existing installations to migrate).
  """

  @min_length 10
  @max_length 1024

  @doc "Argon2id hash. Raises for passwords shorter than 10 or longer than 1024 characters."
  def hash(password) when is_binary(password) do
    length = String.length(password)
    if length < @min_length, do: raise(ArgumentError, "Password must be at least 10 characters")
    if length > @max_length, do: raise(ArgumentError, "Password is too long")
    Argon2.hash_pwd_salt(password)
  end

  @doc "Verifies a password against an Argon2id hash. Never raises."
  def verify(password, "$argon2id$" <> _ = stored) when is_binary(password) do
    Argon2.verify_pass(password, stored)
  rescue
    _ -> false
  end

  def verify(_password, _stored), do: false

  @doc "Spends the work of a real check so unknown or disabled accounts are not distinguishable by timing."
  def reject_constant_time(password) do
    Argon2.no_user_verify(password: password)
    false
  end
end
