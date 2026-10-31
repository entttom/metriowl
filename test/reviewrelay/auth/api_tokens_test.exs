defmodule ReviewRelay.Auth.ApiTokensTest do
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Auth.ApiTokens

  setup do
    a = TestTenants.a()
    admin = TestTenants.admin(a)
    %{a: a, admin: admin, admin_actor: actor(a, admin)}
  end

  defp headers(token, slug \\ "tenant-a"), do: [{"authorization", "Bearer #{token}"}, {"x-reviewrelay-tenant", slug}]

  test "creates rr_ tokens, stores only the hash and authenticates with scope, role and app access",
       %{a: a, admin_actor: admin_actor} do
    app = app_fixture(a)
    viewer = user_fixture(a, %{role: "viewer", access_all_apps: false})
    create!(a, ReviewRelay.Accounts.UserAppAccess, %{user_id: viewer.id, app_id: app.id})

    {:ok, %{token: token, prefix: prefix, scopes: scopes}} =
      ApiTokens.create(admin_actor, %{user_id: viewer.id, name: " n8n ", scopes: ["reviews:read", "x", "reviews:read"]})

    assert "rr_" <> _ = token
    assert prefix == String.slice(token, 0, 12)
    assert scopes == ["reviews:read"]
    [stored] = Ash.read!(ReviewRelay.Accounts.ApiToken, ReviewRelay.Tenancy.system_opts(a.id))
    assert stored.token_hash == ReviewRelay.Crypto.sha256_hex(token)
    assert stored.name == "n8n"

    assert {:ok, actor} = ApiTokens.authenticate(headers(token), "reviews:read")
    assert actor.kind == :api_token and actor.role == "viewer" and actor.app_ids == [app.id]
    assert actor.token_id == stored.id
    assert ReviewRelay.Actor.audit_label(actor) == "api:#{stored.id}"
    assert :error = ApiTokens.authenticate(headers(token), "notes:write")
    assert :error = ApiTokens.authenticate(headers(token, "tenant-b"), "reviews:read")
    assert :error = ApiTokens.authenticate([{"authorization", "Bearer #{token}"}], "reviews:read")
    assert :error = ApiTokens.authenticate(headers("rr_wrong"), "reviews:read")
    assert Ash.get!(ReviewRelay.Accounts.ApiToken, stored.id, ReviewRelay.Tenancy.system_opts(a.id)).last_used_at
  end

  test "publish scope only for admins; names, scopes and expiry are validated", %{
    a: a,
    admin: admin,
    admin_actor: admin_actor
  } do
    editor = user_fixture(a, %{role: "editor"})

    assert {:error, %ReviewRelay.UserError{en: "The publish scope can only be granted to admin users."}} =
             ApiTokens.create(admin_actor, %{user_id: editor.id, name: "x", scopes: ["reviews:publish"]})

    assert {:ok, _} = ApiTokens.create(admin_actor, %{user_id: admin.id, name: "x", scopes: ["reviews:publish"]})

    assert {:error, %{en: "Please enter a token name."}} =
             ApiTokens.create(admin_actor, %{user_id: admin.id, name: " ", scopes: ["reviews:read"]})

    assert {:error, %{en: "At least one permission (scope) is required."}} =
             ApiTokens.create(admin_actor, %{user_id: admin.id, name: "x", scopes: []})

    assert {:error, %{en: "The expiry date must be in the future."}} = ApiTokens.expiry_from_form("2001-01-01")

    assert {:ok, %DateTime{hour: 23, minute: 59}} =
             ApiTokens.expiry_from_form(Date.to_iso8601(Date.add(Date.utc_today(), 2)))
  end

  test "revoked and expired tokens no longer authenticate; revocation is audited", %{
    a: a,
    admin: admin,
    admin_actor: admin_actor
  } do
    {:ok, %{id: id, token: token}} =
      ApiTokens.create(admin_actor, %{user_id: admin.id, name: "x", scopes: ["reviews:read"]})

    assert {:ok, _} = ApiTokens.authenticate(headers(token), "reviews:read")
    assert :ok = ApiTokens.revoke(admin_actor, id)
    assert :error = ApiTokens.authenticate(headers(token), "reviews:read")

    {:ok, %{id: id2, token: token2}} =
      ApiTokens.create(admin_actor, %{
        user_id: admin.id,
        name: "y",
        scopes: ["reviews:read"],
        expires_at: DateTime.add(DateTime.utc_now(), 60)
      })

    ReviewRelay.Accounts.ApiToken
    |> Ash.get!(id2, ReviewRelay.Tenancy.system_opts(a.id))
    |> Ash.Changeset.for_update(:update, %{expires_at: DateTime.add(DateTime.utc_now(), -1)})
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(a.id))

    assert :error = ApiTokens.authenticate(headers(token2), "reviews:read")

    events = ReviewRelay.Accounts.AuditLog |> Ash.read!(ReviewRelay.Tenancy.system_opts(a.id)) |> Enum.map(& &1.event)
    assert "api_token.created" in events and "api_token.revoked" in events
  end

  test "a disabled user's token stops working", %{a: a, admin_actor: admin_actor} do
    user = user_fixture(a, %{role: "editor"})
    {:ok, %{token: token}} = ApiTokens.create(admin_actor, %{user_id: user.id, name: "x", scopes: ["reviews:read"]})

    user
    |> Ash.Changeset.for_update(:update_account, %{enabled: false})
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(a.id))

    assert :error = ApiTokens.authenticate(headers(token), "reviews:read")
  end
end
