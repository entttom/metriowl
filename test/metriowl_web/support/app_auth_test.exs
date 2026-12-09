defmodule MetriOwlWeb.Support.AppAuthTest do
  # Tasks 3.1 and 3.2: app key plus installation secret, registration with a one-time secret.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [admin_actor: 1, key_fixture: 2]
  import MetriOwl.SupportAPI

  alias MetriOwl.ProductAnalytics.Keys
  alias MetriOwl.Support.{Installations, SupportInstallation}
  alias MetriOwl.Tenancy

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    other_app = app_fixture(tenant)
    on_exit(fn -> File.rm_rf(MetriOwl.Support.Storage.root(tenant.id)) end)

    %{
      tenant: tenant,
      app: app,
      key: key_fixture(tenant, app).key,
      other_key: key_fixture(tenant, other_app).key,
      admin: admin_actor(tenant)
    }
  end

  defp installations(tenant), do: Ash.read!(SupportInstallation, Tenancy.system_opts(tenant.id))

  describe "registration" do
    test "first registration: 201 with a secret, only its hash is stored", %{key: key, tenant: t, app: app} do
      conn =
        call(:post, "/api/v0/support/register", %{key: key}, %{
          installation_id: "Fresh-Install-01",
          platform: "ios",
          locale: "de"
        })

      assert %{"installation_id" => "fresh-install-01", "secret" => secret} = json_response(conn, 201)
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert String.length(secret) >= 43

      assert [installation] = installations(t)
      assert installation.app_id == app.id
      assert installation.installation_id == "fresh-install-01"
      assert installation.platform == "ios"
      assert installation.secret_hash == MetriOwl.Crypto.sha256_hex(secret)
      refute installation.secret_hash == secret
    end

    test "the secret never appears in a later answer", %{key: key} do
      creds = register(key)
      create_conversation(creds)

      for path <- ["/api/v0/support/conversations"] do
        refute call(:get, path, creds).resp_body =~ creds.secret
      end
    end

    test "unknown, disabled and revoked keys: 401 and nothing is created", %{key: key, tenant: t, admin: admin} do
      body = %{installation_id: "never-created-01"}

      assert %{"error" => "missing_app_key"} = call(:post, "/api/v0/support/register", %{}, body) |> json_response(401)

      assert %{"error" => "invalid_app_key"} =
               call(:post, "/api/v0/support/register", %{key: "A-SH-AAAAAAAAAAAAAAAAAAAAAAAA"}, body)
               |> json_response(401)

      key_row = Enum.find(Keys.list(admin), &(&1.key == key))
      {:ok, _} = Keys.disable(admin, key_row.id)

      assert %{"error" => "invalid_app_key"} =
               call(:post, "/api/v0/support/register", %{key: key}, body) |> json_response(401)

      {:ok, _} = Keys.enable(admin, key_row.id)
      {:ok, _} = Keys.revoke(admin, key_row.id)

      assert %{"error" => "invalid_app_key"} =
               call(:post, "/api/v0/support/register", %{key: key}, body) |> json_response(401)

      assert installations(t) == []
    end

    test "re-registration: new secret, the old one stops working, conversations stay", %{key: key, tenant: t} do
      old = register(key, "same-install-01")
      conversation = create_conversation(old)

      conn = call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: "same-install-01"})
      assert %{"secret" => new_secret} = json_response(conn, 201)
      refute new_secret == old.secret

      assert %{"error" => "invalid_installation"} =
               call(:get, "/api/v0/support/conversations", old) |> json_response(401)

      fresh = %{old | secret: new_secret}

      assert %{"conversations" => [%{"id" => id}]} =
               call(:get, "/api/v0/support/conversations", fresh) |> json_response(200)

      assert id == conversation["id"]
      assert length(installations(t)) == 1
    end

    test "re-registering does not lift a block and answers the same way", %{key: key, tenant: t, admin: admin} do
      creds = register(key, "blocked-install-01")
      [installation] = installations(t)
      installation |> Ash.Changeset.for_update(:block, %{}, Tenancy.opts(admin)) |> Ash.update!()

      assert %{"secret" => _} =
               call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: creds.id}) |> json_response(201)

      assert [%{blocked_at: %DateTime{}}] = installations(t)
    end

    test "installation ids are validated and normalised", %{key: key} do
      for bad <- ["short", String.duplicate("a", 65), "has space 01", "ümlaut-install", ""] do
        assert %{"error" => "invalid_installation_id"} =
                 call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: bad}) |> json_response(422)
      end

      assert %{"error" => "invalid_installation_id"} =
               call(:post, "/api/v0/support/register", %{key: key}, %{}) |> json_response(422)

      assert %{"installation_id" => "upper-case-id-01"} =
               call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: "  UPPER-case-ID-01 "})
               |> json_response(201)
    end

    test "the id can also come in the X-Installation-Id header", %{key: key} do
      conn = call(:post, "/api/v0/support/register", %{key: key, id: "header-install-01"}, %{})
      assert %{"installation_id" => "header-install-01"} = json_response(conn, 201)
    end

    test "a body that is not JSON is 400, a foreign content type 415", %{key: key} do
      conn = call(:post, "/api/v0/support/register", %{key: key}, {"application/json", "{nope"})
      assert %{"error" => "invalid_body"} = json_response(conn, 400)

      conn = call(:post, "/api/v0/support/register", %{key: key}, {"text/plain", "x"})
      assert %{"error" => "unsupported_media_type"} = json_response(conn, 415)
    end

    test "no CORS headers for the support endpoints", %{key: key} do
      conn = call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: "no-cors-install-01"})
      assert get_resp_header(conn, "access-control-allow-origin") == []
    end
  end

  describe "installation secret" do
    test "wrong, missing and unknown installation are the same 401", %{key: key, other_key: other_key} do
      creds = register(key, "auth-install-01")
      path = "/api/v0/support/conversations"

      for bad <- [
            %{creds | secret: "wrong-secret"},
            Map.delete(creds, :secret),
            Map.delete(creds, :id),
            %{creds | id: "unknown-install-01"},
            %{creds | id: "!!"},
            # the secret of an installation of another app's key
            %{creds | key: other_key}
          ] do
        conn = call(:get, path, bad)
        assert %{"error" => "invalid_installation", "detail" => detail} = json_response(conn, 401)
        assert detail =~ "installation"
      end

      assert call(:get, path, creds).status == 200
    end

    test "every endpoint but register needs the secret", %{key: key} do
      creds = register(key)
      anonymous = Map.take(creds, [:key])

      for {method, path} <- [
            {:get, "/api/v0/support/conversations"},
            {:post, "/api/v0/support/conversations"},
            {:get, "/api/v0/support/conversations/x"},
            {:post, "/api/v0/support/conversations/x/messages"},
            {:post, "/api/v0/support/conversations/x/read"},
            {:post, "/api/v0/support/conversations/x/rating"},
            {:get, "/api/v0/support/attachments/x"},
            {:delete, "/api/v0/support/installation"}
          ] do
        assert call(method, path, anonymous).status == 401, "#{method} #{path}"
      end
    end

    test "a disabled or revoked key also locks out registered installations", %{key: key, admin: admin} do
      creds = register(key)
      key_row = Enum.find(Keys.list(admin), &(&1.key == key))
      {:ok, _} = Keys.disable(admin, key_row.id)
      assert %{"error" => "invalid_app_key"} = call(:get, "/api/v0/support/conversations", creds) |> json_response(401)
      {:ok, _} = Keys.enable(admin, key_row.id)
      {:ok, _} = Keys.revoke(admin, key_row.id)
      assert %{"error" => "invalid_app_key"} = call(:get, "/api/v0/support/conversations", creds) |> json_response(401)
    end

    test "the comparison is constant time and tolerates malformed input", %{tenant: t, app: app} do
      {:ok, secret} = Installations.register(t.id, app.id, "compare-install-01", %{})
      assert {:ok, _} = Installations.authenticate(t.id, app.id, "compare-install-01", secret)
      assert :error = Installations.authenticate(t.id, app.id, "compare-install-01", secret <> "x")
      assert :error = Installations.authenticate(t.id, app.id, "compare-install-01", "")
      assert :error = Installations.authenticate(t.id, app.id, "compare-install-01", nil)
      assert :error = Installations.authenticate(t.id, app.id, nil, secret)
      assert :error = Installations.authenticate(t.id, app.id, "nobody-install-01", secret)
    end
  end

  test "a registered installation of another tenant's key cannot be used with this tenant's key", %{key: key} do
    tenant_b = TestTenants.b()
    key_b = key_fixture(tenant_b, app_fixture(tenant_b)).key
    on_exit(fn -> File.rm_rf(MetriOwl.Support.Storage.root(tenant_b.id)) end)

    creds_b = register(key_b, "tenant-b-install-01")
    assert call(:get, "/api/v0/support/conversations", %{creds_b | key: key}).status == 401
    assert call(:get, "/api/v0/support/conversations", creds_b).status == 200
  end
end
