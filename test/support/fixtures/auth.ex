defmodule ReviewRelay.Fixtures.Auth do
  @moduledoc "Test helpers of the Auth area: server admins, sessions with jti, TOTP codes, OIDC provider stubs."

  alias ReviewRelay.Auth.{Access, Passwords, Session, TOTP}

  @system [actor: ReviewRelay.Actor.system()]

  def server_admin_fixture(attrs \\ %{}) do
    n = System.unique_integer([:positive])

    ReviewRelay.Control.ServerAdmin
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(
        %{
          username: "admin#{n}",
          display_name: "Server Admin #{n}",
          email: "server#{n}@example.test",
          password_hash: Passwords.hash(ReviewRelay.TestTenants.password()),
          enabled: true
        },
        Map.new(attrs)
      )
    )
    |> Ash.create!(@system)
  end

  @doc "Actor of a fresh tenant session (with jti), like the web layer builds it."
  def session_actor(tenant, user) do
    session = Session.new_tenant_session(tenant.id, user.id)
    {Access.actor_for_user(tenant, user, session_jti: session["jti"]), session}
  end

  def server_actor(admin) do
    session = Session.new_server_session(admin.id)

    {%ReviewRelay.Actor{
       kind: :server_admin,
       server_admin_id: admin.id,
       server_admin: admin,
       session_jti: session["jti"]
     }, session}
  end

  @doc "Current TOTP code for a base32 secret, shifted by `steps` periods."
  def totp_code(secret, steps \\ 0), do: TOTP.code_at(secret, System.system_time(:millisecond) + steps * 30_000)

  @doc "Enables TOTP for an account and returns `{secret, recovery_codes}`."
  def enable_totp!(account) do
    {:ok, %{secret: secret, recovery_codes: codes}} = TOTP.begin(account)
    true = TOTP.confirm(account, totp_code(secret, -1))
    {secret, codes}
  end

  def reload_user(tenant, user),
    do: Ash.get!(ReviewRelay.Accounts.User, user.id, ReviewRelay.Tenancy.system_opts(tenant.id))
end

defmodule ReviewRelay.Fixtures.SoftAuthenticator do
  @moduledoc """
  A software WebAuthn authenticator (ES256, attestation "none", user verified) to exercise registration and
  authentication end to end without a browser.
  """

  def new do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    <<4, x::binary-size(32), y::binary-size(32)>> = public
    %{credential_id: :crypto.strong_rand_bytes(16), private: private, x: x, y: y}
  end

  def credential_id(auth), do: b64(auth.credential_id)

  @doc "Registration response JSON for (string-keyed) creation options."
  def registration(auth, options, origin) do
    cose =
      CBOR.encode(%{
        1 => 2,
        3 => -7,
        -1 => 1,
        -2 => %CBOR.Tag{tag: :bytes, value: auth.x},
        -3 => %CBOR.Tag{tag: :bytes, value: auth.y}
      })

    auth_data =
      :crypto.hash(:sha256, options["rp"]["id"]) <>
        <<0x45, 0::32>> <> <<0::128>> <> <<byte_size(auth.credential_id)::16>> <> auth.credential_id <> cose

    attestation =
      CBOR.encode(%{"fmt" => "none", "attStmt" => %{}, "authData" => %CBOR.Tag{tag: :bytes, value: auth_data}})

    client_data =
      Jason.encode!(%{type: "webauthn.create", challenge: options["challenge"], origin: origin, crossOrigin: false})

    %{
      "id" => credential_id(auth),
      "rawId" => credential_id(auth),
      "type" => "public-key",
      "response" => %{
        "clientDataJSON" => b64(client_data),
        "attestationObject" => b64(attestation),
        "transports" => ["internal"]
      }
    }
  end

  @doc "Assertion response JSON for (string-keyed) request options."
  def assertion(auth, options, origin, count \\ 1) do
    auth_data = :crypto.hash(:sha256, options["rpId"]) <> <<0x05, count::32>>

    client_data =
      Jason.encode!(%{type: "webauthn.get", challenge: options["challenge"], origin: origin, crossOrigin: false})

    signature =
      :crypto.sign(:ecdsa, :sha256, auth_data <> :crypto.hash(:sha256, client_data), [auth.private, :prime256v1])

    %{
      "id" => credential_id(auth),
      "rawId" => credential_id(auth),
      "type" => "public-key",
      "response" => %{
        "clientDataJSON" => b64(client_data),
        "authenticatorData" => b64(auth_data),
        "signature" => b64(signature),
        "userHandle" => nil
      }
    }
  end

  @doc "String-keyed copy of a map (as it arrives after a JSON round trip)."
  def json(map), do: map |> Jason.encode!() |> Jason.decode!()

  defp b64(bin), do: Base.url_encode64(bin, padding: false)
end
