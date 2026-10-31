defmodule ReviewRelay.Auth.TenancyAuthTest do
  # Port of the auth-related checks of src/scripts/tenancy-test.ts.
  use ReviewRelay.DataCase, async: false

  require Ash.Query
  alias ReviewRelay.Accounts.WebauthnCredential
  alias ReviewRelay.{Crypto, LoginDirectory, Tenancy}

  setup do
    %{a: TestTenants.a(), b: TestTenants.b()}
  end

  test "tenancy-test: the email login directory resolves each tenant uniquely", %{a: a, b: b} do
    alice = user_fixture(a, %{username: "shared", email: "alice@example.com"})
    bob = user_fixture(b, %{username: "shared", email: "bob@example.com"})

    assert LoginDirectory.candidates("shared") == []
    assert [%{tenant_id: tid, user_id: uid}] = LoginDirectory.candidates("alice@example.com")
    assert {tid, uid} == {a.id, alice.id}
    assert [%{tenant_id: tid_b}] = LoginDirectory.candidates("BOB@example.com ")
    assert tid_b == b.id
    assert bob.id
  end

  test "tenancy-test: the same email is rejected for a second tenant", %{a: a, b: b} do
    user_fixture(a, %{email: "alice@example.com"})
    other = user_fixture(b, %{email: "other@example.com"})
    assert {:error, :login_email_already_exists} = LoginDirectory.upsert(b.id, other.id, "alice@example.com", true)
  end

  test "tenancy-test: the login directory stores no raw email identifiers", %{a: a} do
    user_fixture(a, %{email: "alice@example.com"})

    for row <- Ash.read!(ReviewRelay.Control.LoginDirectory, actor: ReviewRelay.Actor.system()) do
      refute row.email_digest =~ "example.com"
      refute row.email_digest =~ "alice"
    end
  end

  test "tenancy-test: passkeys are isolated per tenant", %{a: a, b: b} do
    ua = user_fixture(a)
    ub = user_fixture(b)
    create!(a, WebauthnCredential, %{user_id: ua.id, credential_id: "credential-a", public_key: "key-a"})
    create!(b, WebauthnCredential, %{user_id: ub.id, credential_id: "credential-b", public_key: "key-b"})

    read = fn tenant ->
      WebauthnCredential |> Ash.read!(Tenancy.system_opts(tenant.id)) |> Enum.map(& &1.credential_id)
    end

    assert read.(a) == ["credential-a"]
    assert read.(b) == ["credential-b"]
  end

  test "tenancy-test: only the tenant (v2t) and control (v2c) formats exist and they do not cross", %{a: a, b: b} do
    cipher_a = Crypto.encrypt_secret(a.id, "same plaintext")
    cipher_b = Crypto.encrypt_secret(b.id, "same plaintext")
    assert "v2t." <> _ = cipher_a
    refute cipher_a == cipher_b
    assert {:ok, "same plaintext"} = Crypto.decrypt_secret(a.id, cipher_a)
    assert {:error, _} = Crypto.decrypt_secret(b.id, cipher_a)
    control = Crypto.encrypt_control_secret("control-only")
    assert "v2c." <> _ = control
    assert {:error, _} = Crypto.decrypt_secret(a.id, control)
    unscoped = Enum.join(["v1" | tl(String.split(cipher_a, "."))], ".")
    assert {:error, _} = Crypto.decrypt_secret(a.id, unscoped)
    assert {:error, _} = Crypto.decrypt_control_secret(unscoped)
  end

  test "tenancy-test: WebAuthn tables live in every tenant schema", %{a: a, b: b} do
    for tenant <- [a, b], table <- ["webauthn_credentials", "webauthn_challenges", "oidc_identities", "api_tokens"] do
      %{rows: rows} =
        ReviewRelay.Repo.query!(
          "SELECT 1 FROM information_schema.tables WHERE table_schema = $1 AND table_name = $2",
          [Tenancy.prefix(tenant.id), table]
        )

      assert rows != [], "#{table} missing in #{tenant.slug}"
    end
  end
end
