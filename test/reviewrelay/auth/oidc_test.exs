defmodule ReviewRelay.Auth.OIDCTest do
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Accounts.{OidcIdentity, OidcSetting, User}
  alias ReviewRelay.Auth.OIDC
  alias ReviewRelay.Tenancy

  @issuer "https://idp.example.test"

  setup do
    a = TestTenants.a()
    jwk = JOSE.JWK.generate_key({:ec, "P-256"})
    {_, public} = JOSE.JWK.to_public_map(jwk)
    OIDC.invalidate_domain_cache()
    on_exit(&OIDC.invalidate_domain_cache/0)
    %{a: a, jwk: jwk, jwks: [Map.merge(public, %{"kid" => "k1", "use" => "sig"})]}
  end

  defp configure(tenant, attrs \\ %{}) do
    admin = TestTenants.admin(tenant)

    {:ok, _} =
      OIDC.save_settings(
        actor(tenant, admin),
        Map.merge(
          %{
            enabled: true,
            issuer: @issuer <> "/",
            client_id: "reviewrelay",
            client_secret: "s3cret",
            allowed_domains: "corp.example",
            auto_provision: false
          },
          attrs
        )
      )
  end

  defp discovery do
    %{
      "issuer" => @issuer,
      "authorization_endpoint" => @issuer <> "/authorize",
      "token_endpoint" => @issuer <> "/token",
      "jwks_uri" => @issuer <> "/jwks"
    }
  end

  defp stub(id_token, jwks) do
    test = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      case conn.request_path do
        "/.well-known/openid-configuration" ->
          Req.Test.json(conn, discovery())

        "/token" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test, {:token_request, URI.decode_query(body)})
          Req.Test.json(conn, %{"id_token" => id_token})

        "/jwks" ->
          Req.Test.json(conn, %{"keys" => jwks})
      end
    end)
  end

  defp begin(tenant) do
    stub("unused", [])
    {:ok, url} = OIDC.begin(tenant, "https://reviews.example.test")
    query = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {url, query}
  end

  defp id_token(jwk, claims) do
    now = System.system_time(:second)

    base = %{
      "iss" => @issuer,
      "aud" => "reviewrelay",
      "sub" => "subject-1",
      "exp" => now + 300,
      "iat" => now,
      "email" => "sso.person@corp.example",
      "email_verified" => true,
      "name" => "SSO Person"
    }

    {_, token} = jwk |> JOSE.JWT.sign(%{"alg" => "ES256", "kid" => "k1"}, Map.merge(base, claims)) |> JOSE.JWS.compact()
    token
  end

  test "begin: PKCE S256, state and nonce stored with the tenant redirect URI", %{a: a} do
    configure(a)
    {url, query} = begin(a)
    assert String.starts_with?(url, @issuer <> "/authorize?")
    assert query["code_challenge_method"] == "S256"
    assert query["redirect_uri"] == "https://reviews.example.test/api/auth/oidc/callback?tenant=tenant-a"
    assert query["client_id"] == "reviewrelay"
    state = Ash.get!(ReviewRelay.Accounts.OidcState, query["state"], Tenancy.system_opts(a.id))
    assert state.nonce == query["nonce"]

    assert query["code_challenge"] ==
             Base.url_encode64(:crypto.hash(:sha256, state.code_verifier), padding: false)
  end

  test "complete: auto-provisioning creates the user with the default role and links the identity",
       %{a: a, jwk: jwk, jwks: jwks} do
    configure(a, %{auto_provision: true, default_role: "editor", allowed_domains: "corp.example"})
    {_url, query} = begin(a)
    stub(id_token(jwk, %{"nonce" => query["nonce"]}), jwks)

    assert {:ok, %User{} = user} = OIDC.complete(a, query["state"], "code-1")
    assert user.role == "editor" and user.email == "sso.person@corp.example" and user.display_name == "SSO Person"
    refute user.access_all_apps
    assert_received {:token_request, %{"code" => "code-1", "client_secret" => "s3cret", "code_verifier" => _}}
    assert [%{issuer: @issuer, subject: "subject-1"}] = Ash.read!(OidcIdentity, Tenancy.system_opts(a.id))

    events = ReviewRelay.Accounts.AuditLog |> Ash.read!(Tenancy.system_opts(a.id)) |> Enum.map(& &1.event)
    assert "user.oidc_provisioned" in events and "user.oidc_identity_linked" in events and "user.oidc_login" in events

    assert {:error, %ReviewRelay.UserError{}} = OIDC.complete(a, query["state"], "code-1"), "state was reusable"
  end

  test "complete: wrong nonce, wrong audience or wrong key are rejected", %{a: a, jwk: jwk, jwks: jwks} do
    configure(a, %{auto_provision: true})

    for {claims, keys} <- [
          {%{"nonce" => "other"}, jwks},
          {%{"aud" => "someone-else"}, jwks},
          {%{}, [Map.merge(elem(JOSE.JWK.to_public_map(JOSE.JWK.generate_key({:ec, "P-256"})), 1), %{"kid" => "k1"})]}
        ] do
      {_url, query} = begin(a)
      claims = Map.put_new(claims, "nonce", query["nonce"])
      stub(id_token(jwk, claims), keys)
      assert {:error, _} = OIDC.complete(a, query["state"], "code")
    end

    assert Ash.read!(User, Tenancy.system_opts(a.id)) |> Enum.all?(&(&1.email != "sso.person@corp.example"))
  end

  test "complete: first link needs a verified email; without auto-provisioning only existing users",
       %{a: a, jwk: jwk, jwks: jwks} do
    configure(a)
    {_url, query} = begin(a)
    stub(id_token(jwk, %{"nonce" => query["nonce"], "email_verified" => "true"}), jwks)

    assert {:error, %{en: "Linking an OIDC account for the first time requires" <> _}} =
             OIDC.complete(a, query["state"], "c")

    {_url, query} = begin(a)
    stub(id_token(jwk, %{"nonce" => query["nonce"]}), jwks)

    assert {:error, %{en: "No ReviewRelay user exists for this SSO account yet."}} =
             OIDC.complete(a, query["state"], "c")

    existing = user_fixture(a, %{email: "sso.person@corp.example"})
    {_url, query} = begin(a)
    stub(id_token(jwk, %{"nonce" => query["nonce"]}), jwks)
    assert {:ok, %User{id: id}} = OIDC.complete(a, query["state"], "c")
    assert id == existing.id
  end

  test "security review finding 7: admins and 2FA accounts are never auto-linked; domains are required",
       %{a: a, jwk: jwk, jwks: jwks} do
    configure(a)

    for attrs <- [%{role: "admin"}, %{role: "editor"}] do
      user = user_fixture(a, Map.put(attrs, :email, "sso.person@corp.example"))
      if attrs.role == "editor", do: ReviewRelay.Fixtures.Auth.enable_totp!({:tenant, a.id, user.id})

      {_url, query} = begin(a)
      stub(id_token(jwk, %{"nonce" => query["nonce"]}), jwks)

      assert {:error, %{en: "This existing account cannot be linked to SSO automatically."}} =
               OIDC.complete(a, query["state"], "c")

      assert Ash.read!(OidcIdentity, Tenancy.system_opts(a.id)) == []
      Ash.destroy!(user, Tenancy.system_opts(a.id))
      ReviewRelay.LoginDirectory.remove(a.id, user.id)
    end

    admin = TestTenants.admin(a)

    assert {:error, %{en: "Please enter at least one allowed email domain."}} =
             OIDC.save_settings(actor(a, admin), %{
               enabled: true,
               issuer: @issuer,
               client_id: "rr",
               allowed_domains: " "
             })

    assert {:ok, _} = OIDC.save_settings(actor(a, admin), %{enabled: false, issuer: @issuer, client_id: "rr"})
  end

  test "complete: disallowed domains are rejected", %{a: a, jwk: jwk, jwks: jwks} do
    configure(a, %{auto_provision: true, allowed_domains: "other.example"})
    {_url, query} = begin(a)
    stub(id_token(jwk, %{"nonce" => query["nonce"]}), jwks)

    assert {:error, %{en: "This email domain is not allowed for ReviewRelay SSO."}} =
             OIDC.complete(a, query["state"], "c")
  end

  test "settings: issuer must be HTTPS, secret kept/cleared, admin-only, domain index", %{a: a} do
    admin = TestTenants.admin(a)

    assert {:error, %ReviewRelay.UserError{}} =
             OIDC.save_settings(actor(a, admin), %{issuer: "http://idp.example.test"})

    configure(a, %{auto_provision: true, allowed_domains: "corp.example, Corp2.example"})
    stored = OIDC.settings(a.id)
    assert "v2t." <> _ = stored.client_secret_encrypted
    assert stored.issuer == @issuer

    {:ok, _} =
      OIDC.save_settings(actor(a, admin), %{
        enabled: true,
        issuer: @issuer,
        client_id: "reviewrelay",
        auto_provision: true,
        allowed_domains: "corp.example"
      })

    assert OIDC.settings(a.id).client_secret_encrypted == stored.client_secret_encrypted

    {:ok, _} =
      OIDC.save_settings(actor(a, admin), %{
        enabled: true,
        issuer: @issuer,
        client_id: "reviewrelay",
        client_secret: "",
        allowed_domains: "corp.example"
      })

    assert is_nil(OIDC.settings(a.id).client_secret_encrypted)

    {:ok, _} =
      OIDC.save_settings(actor(a, admin), %{
        enabled: true,
        issuer: @issuer,
        client_id: "reviewrelay",
        auto_provision: true,
        allowed_domains: "corp.example"
      })

    assert OIDC.auto_provision_tenants_for_domain("CORP.example") == [a.id]
    assert OIDC.auto_provision_tenants_for_domain("nowhere.example") == []

    editor = user_fixture(a, %{role: "editor"})
    assert {:error, %Ash.Error.Forbidden{}} = OIDC.save_settings(actor(a, editor), %{enabled: false})
    assert Ash.read!(OidcSetting, Tenancy.system_opts(a.id)) != []
  end
end
