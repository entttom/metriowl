defmodule ReviewRelayWeb.Public.EvidenceShareTest do
  @moduledoc """
  Evidence share links: `ReviewRelay.Public.EvidenceSharing` (ports the evidence-share per-client lockout check of
  `src/scripts/review-regression-test.ts`) and the public page `/share/evidence/:tenant/:token`.
  """
  use ReviewRelayWeb.ConnCase, async: true

  require Ash.Query
  alias ReviewRelay.Public.{EvidenceShareLink, EvidenceSharing, PublicRateLimit}

  setup do
    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    app = app_fixture(tenant)

    pack =
      create!(tenant, ReviewRelay.Intelligence.EvidencePack, %{
        app_id: app.id,
        entity_type: "incident",
        entity_id: "inc-1",
        title: "Login <outage>",
        body_json:
          Jason.encode!(%{
            details: %{summary: "Crash after update"},
            representativeReviews: [%{rating: 1, title: "Broken", body: "<script>alert(1)</script>"}],
            linkedExternalFeedback: [%{source_name: "Forum", body: "Same here"}]
          })
      })

    %{tenant: tenant, admin: admin, pack: pack, opts: ReviewRelay.Tenancy.system_opts(tenant.id)}
  end

  defp share!(admin, pack, attrs \\ %{}) do
    {:ok, share} = EvidenceSharing.create_share(admin, Map.merge(%{evidence_pack_id: pack.id}, attrs))
    share
  end

  defp page_conn, do: init_test_session(build_conn(), %{})

  describe "EvidenceSharing" do
    test "review-regression: wrong share passwords lock only the guessing client", %{
      tenant: tenant,
      admin: admin,
      pack: pack
    } do
      share = share!(admin, pack, %{password: "share-password-1"})

      # Parallel guesses: the hash runs under a per-client lock, so a burst cannot slip past the limit.
      1..12
      |> Task.async_stream(fn i -> EvidenceSharing.resolve(tenant.id, share.token, "wrong-#{i}", "203.0.113.7") end,
        max_concurrency: 6
      )
      |> Enum.to_list()

      assert %{status: :rate_limited} =
               EvidenceSharing.resolve(tenant.id, share.token, "share-password-1", "203.0.113.7")

      assert %{status: :ok, title: "Login <outage>"} =
               EvidenceSharing.resolve(tenant.id, share.token, "share-password-1", "198.51.100.9")
    end

    test "creates tokens with prefix, hashes passwords with Argon2id, validates input", %{
      admin: admin,
      pack: pack,
      opts: opts
    } do
      share = share!(admin, pack, %{password: "pw"})
      assert share.token =~ ~r/^rrshare_[A-Za-z0-9_-]{32}$/
      assert share.password_protected
      link = EvidenceShareLink |> Ash.read_one!(opts)
      assert link.token_hash == ReviewRelay.Crypto.sha256_hex(share.token)
      assert link.password_hash =~ "$argon2id$"

      assert {:error, %ReviewRelay.UserError{en: "Evidence pack not found."}} =
               EvidenceSharing.create_share(admin, %{evidence_pack_id: "missing"})

      assert {:error, %ReviewRelay.UserError{en: "The share password may be at most 256 characters long."}} =
               EvidenceSharing.create_share(admin, %{evidence_pack_id: pack.id, password: String.duplicate("a", 257)})

      assert {:error, %ReviewRelay.UserError{en: "The expiry date must be in the future."}} =
               EvidenceSharing.create_share(admin, %{evidence_pack_id: pack.id, expires_at: "2020-01-01T00:00"})

      assert {:ok, %{expires_at: %DateTime{}}} =
               EvidenceSharing.create_share(admin, %{evidence_pack_id: pack.id, expires_at: "2099-01-01T10:00"})
    end

    test "password flow, expiry and revocation", %{tenant: tenant, admin: admin, pack: pack, opts: opts} do
      share = share!(admin, pack, %{password: "pw-123"})
      assert %{status: :password_required} = EvidenceSharing.resolve(tenant.id, share.token)
      assert %{status: :password_invalid} = EvidenceSharing.resolve(tenant.id, share.token, "nope", "1.2.3.4")

      assert %{status: :ok, body: %{"details" => _}} =
               EvidenceSharing.resolve(tenant.id, share.token, "pw-123", "1.2.3.4")

      assert %{status: :invalid} = EvidenceSharing.resolve(tenant.id, "rrshare_unknown")
      assert %{status: :invalid} = EvidenceSharing.resolve(tenant.id, String.duplicate("a", 300))

      EvidenceSharing.resolve(tenant.id, share.token, "nope", "1.2.3.4")
      assert [_ | _] = Ash.read!(PublicRateLimit, opts)
      assert EvidenceSharing.revoke_shares(admin, pack.id) == 1
      assert %{status: :invalid} = EvidenceSharing.resolve(tenant.id, share.token, "pw-123")
      assert [] = Ash.read!(PublicRateLimit, opts)

      open = share!(admin, pack)
      link = EvidenceShareLink |> Ash.Query.filter(is_nil(revoked_at)) |> Ash.read_one!(opts)

      link
      |> Ash.Changeset.for_update(:update, %{expires_at: DateTime.add(DateTime.utc_now(), -1)})
      |> Ash.update!(opts)

      assert %{status: :invalid} = EvidenceSharing.resolve(tenant.id, open.token)
    end

    test "policies: only admins manage share links; no cross-tenant access", %{tenant: tenant, admin: admin, pack: pack} do
      editor = actor(tenant, user_fixture(tenant, role: "editor"))

      assert {:error, %ReviewRelay.UserError{en: "Not allowed."}} =
               EvidenceSharing.create_share(editor, %{evidence_pack_id: pack.id})

      share!(admin, pack)
      assert [] = Ash.read!(EvidenceShareLink, ReviewRelay.Tenancy.opts(editor))

      tenant_b = TestTenants.b()
      admin_b = actor(tenant_b, TestTenants.admin(tenant_b))
      assert [] = Ash.read!(EvidenceShareLink, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(tenant.id))

      assert {:error, %ReviewRelay.UserError{en: "Evidence pack not found."}} =
               EvidenceSharing.create_share(admin_b, %{evidence_pack_id: pack.id})

      assert %{status: :invalid} = EvidenceSharing.resolve(tenant_b.id, share!(admin, pack).token)
    end

    test "share_url uses the tenant slug", %{tenant: tenant} do
      assert EvidenceSharing.share_url(tenant.id, "rrshare_x") =~ ~r"/share/evidence/tenant-a/rrshare_x$"
    end
  end

  describe "public page" do
    test "renders the pack read-only with noindex, no-referrer and escaped content", %{admin: admin, pack: pack} do
      share = share!(admin, pack, %{expires_at: "2099-01-01T10:00"})
      conn = page_conn() |> put_req_header("accept-language", "en-US") |> get("/share/evidence/tenant-a/#{share.token}")
      html = html_response(conn, 200)
      assert html =~ "<title>Login &lt;outage&gt; · ReviewRelay</title>"
      assert html =~ ~s(<meta name="robots" content="noindex,nofollow">)
      assert html =~ "Representative reviews"
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      refute html =~ "<script>alert(1)"
      assert html =~ "Valid until Jan 1, 2099, 10:00 AM UTC"
      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(conn, "cache-control") == ["no-store, max-age=0"]
    end

    test "password form, wrong password 403, German via cookie", %{admin: admin, pack: pack} do
      share = share!(admin, pack, %{password: "pw-123"})
      conn = page_conn() |> put_req_cookie("reviewrelay_locale", "de") |> get("/share/evidence/tenant-a/#{share.token}")
      html = html_response(conn, 200)
      assert html =~ "Dieses Evidence Pack ist passwortgeschützt."
      assert html =~ ~s(name="_csrf_token")

      post_conn = fn password ->
        page_conn()
        |> put_req_cookie("reviewrelay_locale", "de")
        |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
        |> post("/share/evidence/tenant-a/#{share.token}", %{"password" => password})
      end

      assert html_response(post_conn.("wrong"), 403) =~ "Das Passwort ist nicht korrekt."
      assert html_response(post_conn.("pw-123"), 200) =~ "Vollständiger Snapshot"
    end

    test "rate limit answers 429 with Retry-After", %{admin: admin, pack: pack} do
      share = share!(admin, pack, %{password: "pw-123"})

      conn =
        Enum.reduce(1..9, nil, fn _, _ ->
          page_conn()
          |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
          |> put_req_header("x-forwarded-for", "203.0.113.9")
          |> post("/share/evidence/tenant-a/#{share.token}", %{"password" => "wrong"})
        end)

      assert html_response(conn, 429) =~ "Too many incorrect password attempts."
      [retry] = get_resp_header(conn, "retry-after")
      assert String.to_integer(retry) > 0
    end

    test "invalid links, missing token and oversized posts", %{admin: admin, pack: pack} do
      assert page_conn() |> get("/share/evidence/tenant-a/rrshare_nope") |> html_response(404) =~
               "This share link is invalid, expired or revoked."

      assert page_conn() |> get("/share/evidence/nope/rrshare_nope") |> html_response(404)

      conn = page_conn() |> get("/share/evidence/tenant-a")
      assert text_response(conn, 404) == "Evidence share link is invalid. A tenant-scoped link is required."
      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]

      share = share!(admin, pack, %{password: "pw"})

      conn =
        page_conn()
        |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
        |> put_req_header("content-length", "5000")
        |> post("/share/evidence/tenant-a/#{share.token}", %{"password" => "x"})

      assert html_response(conn, 413) =~ "Request too large."
    end

    test "cross-tenant: a token of tenant A under the slug of tenant B is invalid", %{admin: admin, pack: pack} do
      share = share!(admin, pack)
      assert page_conn() |> get("/share/evidence/tenant-b/#{share.token}") |> html_response(404)
    end
  end
end
