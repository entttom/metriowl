defmodule ReviewRelayWeb.Public.HandoffTest do
  @moduledoc """
  Support hand-off links: `ReviewRelay.Public.Handoffs.create_link/4` (contract used by Reviews), the public help page
  `/help/:tenant/:token` and the multipart submission `POST /api/public/handoff/:tenant/:token` (no TS test existed).
  """
  use ReviewRelayWeb.ConnCase, async: true

  require Ash.Query
  alias ReviewRelay.Public.{Handoffs, SupportHandoff, SupportHandoffs, SupportHandoffSubmission}

  @png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13>>

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, name: "Weather Pro")
    review = review_fixture(tenant, app)
    editor = user_fixture(tenant, role: "editor")
    {:ok, link} = Handoffs.create_link(tenant.id, actor(tenant, editor), review.id)
    token = link.url |> String.split("/") |> List.last()

    %{
      tenant: tenant,
      app: app,
      review: review,
      editor: editor,
      link: link,
      token: token,
      opts: ReviewRelay.Tenancy.system_opts(tenant.id)
    }
  end

  # The foundation pipelines do not call fetch_session yet (see "Wünsche an das Fundament"), so requests carry a
  # test session like the ConnCase login helpers do.
  defp public_conn, do: init_test_session(build_conn(), %{})

  defp submit(conn \\ public_conn(), token, params), do: post(conn, "/api/public/handoff/tenant-a/#{token}", params)

  defp upload(bytes, name) do
    path = Path.join(System.tmp_dir!(), "handoff-test-#{System.unique_integer([:positive])}")
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: name, content_type: "application/octet-stream"}
  end

  describe "create_link/4" do
    test "creates a 14-day link with RR- code, stores only the token hash and audits", %{
      link: link,
      token: token,
      review: review,
      opts: opts
    } do
      assert link.url =~ ~r"^https?://[^/]+/help/tenant-a/[A-Za-z0-9_-]{43}$"
      assert link.display_code =~ ~r/^RR-[0-9A-F]{8}$/
      handoff = Ash.get!(SupportHandoff, link.handoff.id, opts)
      assert handoff.public_token_hash == ReviewRelay.Crypto.sha256_hex(token)
      assert handoff.state == "open"
      assert_in_delta DateTime.diff(handoff.expires_at, DateTime.utc_now(), :day), 14, 1

      assert [%{actor: "web:" <> _}] =
               ReviewRelay.Accounts.AuditLog
               |> Ash.Query.filter(event == "review.support_handoff_created" and entity_id == ^review.id)
               |> Ash.read!(opts)
    end

    test "ttl is clamped to 1..90 days", %{tenant: tenant, editor: editor, review: review} do
      {:ok, long} = Handoffs.create_link(tenant.id, actor(tenant, editor), review.id, 365)
      assert_in_delta DateTime.diff(long.expires_at, DateTime.utc_now(), :day), 90, 1
      {:ok, short} = Handoffs.create_link(tenant.id, actor(tenant, editor), review.id, 0)
      assert_in_delta DateTime.diff(short.expires_at, DateTime.utc_now(), :hour), 24, 1
    end

    test "viewers, users without app access, other tenants and unknown reviews are refused", %{
      tenant: tenant,
      review: review
    } do
      viewer = user_fixture(tenant, role: "viewer")
      assert {:error, :forbidden} = Handoffs.create_link(tenant.id, actor(tenant, viewer), review.id)

      restricted = user_fixture(tenant, role: "editor", access_all_apps: false)
      assert {:error, :forbidden} = Handoffs.create_link(tenant.id, actor(tenant, restricted), review.id)

      assert {:error, :review_not_found} =
               Handoffs.create_link(tenant.id, actor(tenant, TestTenants.admin(tenant)), "missing")

      tenant_b = TestTenants.b()
      admin_b = actor(tenant_b, TestTenants.admin(tenant_b))
      assert {:error, :forbidden} = Handoffs.create_link(tenant.id, admin_b, review.id)
      assert {:error, :review_not_found} = Handoffs.create_link(tenant_b.id, admin_b, review.id)
    end

    test "hand-offs and submissions are readable only with app access and only in the own tenant", %{
      tenant: tenant,
      review: review,
      editor: editor
    } do
      assert [_] = SupportHandoffs.for_review(actor(tenant, editor), review.id)
      restricted = user_fixture(tenant, role: "editor", access_all_apps: false)
      assert [] = SupportHandoffs.for_review(actor(tenant, restricted), review.id)

      tenant_b = TestTenants.b()
      admin_b = actor(tenant_b, TestTenants.admin(tenant_b))
      assert [] = Ash.read!(SupportHandoff, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(tenant.id))
      assert [] = Ash.read!(SupportHandoffSubmission, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(tenant.id))
    end
  end

  describe "public help page" do
    test "renders the form for an open link", %{token: token, link: link} do
      {:ok, _view, html} = live(public_conn(), "/help/tenant-a/#{token}")
      assert html =~ "Weather Pro"
      assert html =~ link.display_code
      assert html =~ ~s(action="/api/public/handoff/tenant-a/#{token}")
      assert html =~ ~s(enctype="multipart/form-data")
      assert html =~ "Was genau passiert?"
    end

    test "unknown token or tenant is a 404", %{token: token} do
      assert_error_sent 404, fn -> get(public_conn(), "/help/tenant-a/unknown") end
      assert_error_sent 404, fn -> get(public_conn(), "/help/nope/#{token}") end
    end

    test "expired link shows the warning and is marked expired", %{token: token, link: link, opts: opts} do
      Ash.get!(SupportHandoff, link.handoff.id, opts)
      |> Ash.Changeset.for_update(:update, %{expires_at: DateTime.add(DateTime.utc_now(), -60)})
      |> Ash.update!(opts)

      {:ok, _view, html} = live(public_conn(), "/help/tenant-a/#{token}")
      assert html =~ "Link nicht mehr verfügbar"
      refute html =~ "<form"
      assert Ash.get!(SupportHandoff, link.handoff.id, opts).state == "expired"
    end
  end

  describe "POST /api/public/handoff/:tenant/:token" do
    test "stores the submission with encrypted e-mail and an attachment detected by magic bytes",
         %{tenant: tenant, token: token, link: link, opts: opts} do
      conn =
        submit(token, %{
          "details" => "  App crashes when I open the radar  ",
          "email" => "user@example.com",
          "device" => "iPhone 15",
          "appVersion" => "2.4.1",
          "attachment" => upload(@png, "shot\r\n.png")
        })

      assert redirected_to(conn, 303) == "/help/tenant-a/#{token}"
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Danke. Deine Informationen wurden unter #{link.display_code} übermittelt."

      assert [submission] = SupportHandoffSubmission |> Ash.read!(opts)
      assert submission.details == "App crashes when I open the radar"
      assert {:ok, "user@example.com"} = ReviewRelay.Crypto.decrypt_secret(tenant.id, submission.email_encrypted)
      assert submission.device == "iPhone 15"
      assert submission.app_version == "2.4.1"
      assert submission.attachment_content_type == "image/png"
      assert submission.attachment_name == "shot__.png"

      assert String.starts_with?(
               submission.attachment_path,
               Path.join(ReviewRelay.Env.tenant_files_dir(tenant.id), "handoff")
             )

      assert File.read!(submission.attachment_path) == @png
      assert %{mode: mode} = File.stat!(submission.attachment_path)
      assert Bitwise.band(mode, 0o777) == 0o600
      on_exit(fn -> File.rm(submission.attachment_path) end)

      assert Ash.get!(SupportHandoff, link.handoff.id, opts).state == "submitted"
    end

    test "rejects disallowed file types and oversized attachments", %{token: token, opts: opts} do
      conn = submit(token, %{"details" => "x", "attachment" => upload("<html>hi</html>", "x.png")})
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Dieser Dateityp ist nicht erlaubt."

      big = upload(@png <> :binary.copy(<<0>>, 8 * 1024 * 1024), "big.png")
      conn = submit(token, %{"details" => "x", "attachment" => big})
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Der Anhang ist größer als 8 MB."

      assert [] = Ash.read!(SupportHandoffSubmission, opts)
    end

    test "validation errors and submission rate limits", %{token: token, opts: opts} do
      conn = submit(token, %{"details" => "   "})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Bitte beschreibe kurz, was passiert (höchstens 10.000 Zeichen)."

      conn = submit(token, %{"details" => "x", "email" => "not-an-email"})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Bitte gib eine gültige E-Mail-Adresse ein oder lass das Feld leer."

      conn = submit(token, %{"details" => "first"})
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Danke."

      # A second submission within 15 seconds is limited.
      conn = submit(token, %{"details" => "second"})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Zu viele Übermittlungen in kurzer Zeit. Bitte später erneut versuchen."

      assert [_] = Ash.read!(SupportHandoffSubmission, opts)
    end

    test "NUL bytes and invalid UTF-8 in the text fields neither crash nor leave an attachment behind",
         %{tenant: tenant, token: token, opts: opts} do
      # Details that are not valid UTF-8 at all are a validation error; the stored attachment is removed again.
      dir = ReviewRelay.Public.HandoffAttachments.dir(tenant.id)
      File.mkdir_p!(dir)
      before = File.ls!(dir)
      conn = submit(token, %{"details" => <<0xFF, 0xFE>>, "attachment" => upload(@png, "again.png")})
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Bitte beschreibe kurz"
      assert File.ls!(dir) == before
      assert [] = Ash.read!(SupportHandoffSubmission, opts)

      conn =
        submit(token, %{
          "details" => "Crash\u0000 on start",
          "device" => "iPhone\u0000 15",
          "appVersion" => <<"2.4", 0xFF>>,
          "attachment" => upload(@png, "shot.png")
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Danke."
      assert [submission] = Ash.read!(SupportHandoffSubmission, opts)
      on_exit(fn -> File.rm(submission.attachment_path) end)
      assert submission.details == "Crash on start"
      assert submission.device == "iPhone 15"
      assert submission.app_version == "2.4"
    end

    test "English flash when the locale cookie says so", %{token: token} do
      conn =
        public_conn()
        |> put_req_cookie("reviewrelay_locale", "en")
        |> submit(token, %{"details" => "x", "attachment" => upload("GIF89a", "x.gif")})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "This file type is not allowed."
    end

    test "plain-text 404, 410 and 413", %{token: token, link: link, opts: opts} do
      assert submit(token, %{}) |> Map.get(:status) == 303
      assert public_conn() |> post("/api/public/handoff/unknown/#{token}", %{}) |> text_response(404) == "Not found"
      assert submit("unknown-token", %{"details" => "x"}) |> text_response(410) == "Link expired"

      conn =
        public_conn()
        |> put_req_header("content-length", "#{9 * 1024 * 1024 + 1}")
        |> submit(token, %{"details" => "x"})

      assert text_response(conn, 413) == "Payload too large"

      Ash.get!(SupportHandoff, link.handoff.id, opts)
      |> Ash.Changeset.for_update(:update, %{state: "closed"})
      |> Ash.update!(opts)

      assert submit(token, %{"details" => "x"}) |> text_response(410) == "Link expired"
    end

    test "web-security: cross-site submissions are blocked by the request-origin check", %{token: token} do
      conn =
        public_conn()
        |> put_req_header("origin", "https://evil.example")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> submit(token, %{"details" => "x"})

      assert conn.status == 403
    end
  end
end
