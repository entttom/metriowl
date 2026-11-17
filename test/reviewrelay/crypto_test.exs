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

  test "a truncated GCM tag or a wrong IV length is rejected" do
    for {encrypt, decrypt} <- [
          {&Crypto.encrypt_secret(@tenant, &1), &Crypto.decrypt_secret(@tenant, &1)},
          {&Crypto.encrypt_control_secret/1, &Crypto.decrypt_control_secret/1}
        ] do
      [version, iv, tag, ciphertext] = encrypt.("hello") |> String.split(".")
      {:ok, raw_tag} = Base.url_decode64(tag, padding: false)
      {:ok, raw_iv} = Base.url_decode64(iv, padding: false)
      short_tag = Base.url_encode64(binary_part(raw_tag, 0, 4), padding: false)
      long_iv = Base.url_encode64(raw_iv <> <<0>>, padding: false)

      assert {:ok, "hello"} = decrypt.(Enum.join([version, iv, tag, ciphertext], "."))
      # OpenSSL alone would accept the first bytes of the tag.
      assert {:error, _} = decrypt.(Enum.join([version, iv, short_tag, ciphertext], "."))
      assert {:error, _} = decrypt.(Enum.join([version, long_iv, tag, ciphertext], "."))
    end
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
