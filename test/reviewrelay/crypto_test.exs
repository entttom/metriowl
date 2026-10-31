defmodule ReviewRelay.CryptoTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Auth.Passwords
  alias ReviewRelay.Crypto

  @tenant "639e65cd-3462-4f74-b0f3-8fdd78c6b614"

  test "round trip uses the v2t/v2c format and tenant-bound keys" do
    encrypted = Crypto.encrypt_secret(@tenant, "hello")
    assert ["v2t", _, _, _] = String.split(encrypted, ".")
    assert {:ok, "hello"} = Crypto.decrypt_secret(@tenant, encrypted)
    assert {:error, _} = Crypto.decrypt_secret("11111111-2222-3333-4444-555555555555", encrypted)
    assert {:error, _} = Crypto.decrypt_control_secret(encrypted)
    assert ["v2c", _, _, _] = String.split(Crypto.encrypt_control_secret("x"), ".")
  end

  test "only v2t/v2c formats are accepted" do
    assert {:error, _} = Crypto.decrypt_secret(@tenant, "v1.abc.def")
    assert {:error, _} = Crypto.decrypt_secret(@tenant, "plaintext")
  end

  test "login email digest is case/space insensitive and never contains the address" do
    digest = Crypto.login_email_digest(" Admin@Example.com ")
    assert digest == Crypto.login_email_digest("admin@example.com")
    refute digest =~ "@"
  end

  test "hashes passwords with Argon2id" do
    hash = Passwords.hash("correct horse battery staple")
    assert String.starts_with?(hash, "$argon2id$")
    assert Passwords.verify("correct horse battery staple", hash)
    refute Passwords.verify("wrong password!!", hash)
    refute Passwords.verify("x", "scrypt2$131072$8$1$00$00")
    refute Passwords.verify("x", nil)
    assert_raise ArgumentError, fn -> Passwords.hash("short") end
  end
end
