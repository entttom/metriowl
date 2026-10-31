defmodule ReviewRelay.Auth.PasskeysTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{Passkeys, ServerPasskeys, WebAuthn}
  alias ReviewRelay.Fixtures.SoftAuthenticator, as: Soft

  @origin "https://reviews.example.test"

  setup do
    a = TestTenants.a()
    {:ok, rp} = WebAuthn.relying_party(@origin)
    %{a: a, user: user_fixture(a), rp: rp}
  end

  defp register(a, user, rp, auth, device \\ "MacBook") do
    {:ok, %{options: options, challenge_id: cid}} = Passkeys.registration_options(a.id, user, rp)
    options = Soft.json(options)
    Passkeys.verify_registration(a.id, user.id, cid, Soft.registration(auth, options, @origin), device)
  end

  test "relying party comes from the request origin or REVIEWRELAY_WEBAUTHN_*" do
    assert {:ok, %{origin: @origin, rp_id: "reviews.example.test"}} = WebAuthn.relying_party(@origin)
    System.put_env("REVIEWRELAY_WEBAUTHN_ORIGIN", "https://login.example.test/")
    System.put_env("REVIEWRELAY_WEBAUTHN_RP_ID", "example.test")

    try do
      assert {:ok, %{origin: "https://login.example.test", rp_id: "example.test"}} = WebAuthn.relying_party("http://x")
    after
      System.delete_env("REVIEWRELAY_WEBAUTHN_ORIGIN")
      System.delete_env("REVIEWRELAY_WEBAUTHN_RP_ID")
    end
  end

  test "options require user verification, prefer resident keys and offer ES256/RS256", %{a: a, user: user, rp: rp} do
    {:ok, %{options: options}} = Passkeys.registration_options(a.id, user, rp)

    assert options.authenticatorSelection == %{
             residentKey: "preferred",
             userVerification: "required",
             requireResidentKey: false
           }

    assert options.attestation == "none"
    assert Enum.map(options.pubKeyCredParams, & &1.alg) == [-7, -257]
    assert options.user.id == WebAuthn.user_handle("reviewrelay-user:", user.id)
  end

  test "register, authenticate, counter and single-use challenges", %{a: a, user: user, rp: rp} do
    auth = Soft.new()
    assert {:ok, %{id: id, credential_id: cred_id}} = register(a, user, rp, auth, "  " <> String.duplicate("x", 130))
    assert cred_id == Soft.credential_id(auth)
    [stored] = Passkeys.list(actor(a, user) |> Map.put(:session_jti, "x"))
    assert stored.id == id
    assert String.length(stored.device_name) == 120

    {:ok, %{options: options, challenge_id: cid}} = Passkeys.authentication_options(a.id, user.id, rp)
    options = Soft.json(options)
    assert [%{"id" => ^cred_id}] = options["allowCredentials"]
    response = Soft.assertion(auth, options, @origin, 5)
    assert {:ok, ^cred_id} = Passkeys.verify_authentication(a.id, user.id, cid, response)
    assert {:error, :challenge_expired} = Passkeys.verify_authentication(a.id, user.id, cid, response)

    {:ok, %{options: options2, challenge_id: cid2}} = Passkeys.authentication_options(a.id, user.id, rp)
    stale = Soft.assertion(auth, Soft.json(options2), @origin, 5)
    assert {:error, :counter_regression} = Passkeys.verify_authentication(a.id, user.id, cid2, stale)
  end

  test "a wrong origin or another user's challenge is rejected", %{a: a, user: user, rp: rp} do
    auth = Soft.new()
    {:ok, _} = register(a, user, rp, auth)
    other = user_fixture(a)

    {:ok, %{options: options, challenge_id: cid}} = Passkeys.authentication_options(a.id, user.id, rp)
    bad_origin = Soft.assertion(auth, Soft.json(options), "https://evil.example.test")
    assert {:error, _} = Passkeys.verify_authentication(a.id, user.id, cid, bad_origin)

    {:ok, %{options: options, challenge_id: cid}} = Passkeys.authentication_options(a.id, user.id, rp)

    assert {:error, :challenge_expired} =
             Passkeys.verify_authentication(a.id, other.id, cid, Soft.assertion(auth, Soft.json(options), @origin))
  end

  test "the same credential cannot be registered for two users", %{a: a, user: user, rp: rp} do
    auth = Soft.new()
    {:ok, _} = register(a, user, rp, auth)
    assert {:error, :credential_already_registered} = register(a, user_fixture(a), rp, auth)
  end

  test "at most 5 active challenges per user and purpose", %{a: a, user: user, rp: rp} do
    for _ <- 1..7, do: Passkeys.registration_options(a.id, user.id |> then(fn _ -> user end), rp)
    count = ReviewRelay.Accounts.WebauthnChallenge |> Ash.count!(ReviewRelay.Tenancy.system_opts(a.id))
    assert count == 5
  end

  test "decoy options look like a single-passkey challenge and are stable per email", %{rp: rp} do
    one = WebAuthn.decoy_options(rp, "nobody@example.test")
    two = WebAuthn.decoy_options(rp, "nobody@example.test")
    assert [%{id: id, transports: ["internal", "hybrid"]}] = one.allowCredentials
    assert [%{id: ^id}] = two.allowCredentials
    refute one.challenge == two.challenge
    assert one.userVerification == "required"
  end

  test "server passkeys: register, list own, authenticate, delete", %{rp: rp} do
    admin = server_admin_fixture()
    auth = Soft.new()
    {:ok, %{options: options, challenge_id: cid}} = ServerPasskeys.registration_options(admin.id, rp)

    {:ok, %{id: id}} =
      ServerPasskeys.verify_registration(admin.id, cid, Soft.registration(auth, Soft.json(options), @origin), nil)

    {actor, _} = server_actor(admin)
    assert [%{id: ^id}] = ServerPasskeys.list(actor)

    {:ok, %{options: options, challenge_id: cid}} = ServerPasskeys.authentication_options(admin.id, rp)

    assert {:ok, _} =
             ServerPasskeys.verify_authentication(admin.id, cid, Soft.assertion(auth, Soft.json(options), @origin))

    {other_actor, _} = server_actor(server_admin_fixture())
    refute ServerPasskeys.delete(other_actor, id)
    assert ServerPasskeys.delete(actor, id)
    assert ServerPasskeys.list(actor) == []
  end
end
