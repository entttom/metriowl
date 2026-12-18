defmodule MetriOwl.Reviews.WorkspaceTest do
  @moduledoc "Workspace operations, publishing, quality gate, templates, saved views and admin modules of the Reviews area."
  use MetriOwl.DataCase, async: false

  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{
    Approvals,
    AppSettings,
    Collaboration,
    Connections,
    DetailRequests,
    Export,
    Publishing,
    QualityGate,
    SavedViews,
    Templates,
    Workspace
  }

  setup do
    MetriOwl.ReviewsFakes.install()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant)
    {:ok, tenant: tenant, admin: admin, app: app}
  end

  defp google_review(tenant, app, attrs \\ %{}) do
    review_fixture(tenant, app, Map.merge(%{source: "google_play", external_review_id: "g-#{unique()}"}, attrs))
  end

  defp stub_google_reply(test_pid \\ self()) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      cond do
        conn.host == "oauth2.googleapis.com" ->
          Req.Test.json(conn, %{access_token: "tok", expires_in: 3600})

        String.ends_with?(conn.request_path, ":reply") ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test_pid, {:reply, Jason.decode!(body)})
          Req.Test.json(conn, %{result: %{replyText: "ok"}})

        true ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp google_app(tenant) do
    gp = google_connection_fixture(tenant)

    app_fixture(tenant, %{
      google_play_connection_id: gp.id,
      google_package_name: "com.example.gp#{unique()}",
      google_play_enabled: true
    })
  end

  describe "manual drafts and notes" do
    test "editors need the assignment; a stale edit version is rejected; the draft is versioned", %{
      tenant: tenant,
      app: app
    } do
      editor = user_fixture(tenant)
      review = review_fixture(tenant, app)
      actor = actor(tenant, editor)

      assert {:error, %{status: 409}} = Workspace.save_manual_draft(actor, review.id, 0, "Danke!")

      {:ok, review} =
        MetriOwl.Reviews.Records.claim_version(tenant.id, review.id, review.edit_version, %{
          assigned_user_id: editor.id
        })

      assert {:error, %{text: {"Dieser Review wurde inzwischen von jemand anderem geändert." <> _, _}}} =
               Workspace.save_manual_draft(actor, review.id, review.edit_version - 1, "Danke!")

      assert {:error, %{text: {"Bitte einen Antworttext eingeben.", _}}} =
               Workspace.save_manual_draft(actor, review.id, review.edit_version, "  ")

      assert {:ok, %{data: %{version_number: 1}}} =
               Workspace.save_manual_draft(actor, review.id, review.edit_version, " Danke! ")

      reloaded = reload(tenant, review)
      assert reloaded.status == "draft_ready" and reloaded.edit_version == review.edit_version + 1

      assert {:ok, %{data: %{version_number: 2}}} =
               Workspace.save_manual_draft(actor, review.id, reloaded.edit_version, "Zweite Version")

      assert Collaboration.next_draft_version(tenant.id, review.id) == 3
      assert audit_exists?(tenant, "review.web_manual_draft_created", review.id, user_id: editor.id)
    end

    test "the app limit applies (default 5970)", %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant, %{response_max_chars: 100})
      review = review_fixture(tenant, app)

      assert {:error, %{text: {"Der Antworttext ist zu lang.", _}, detail: {de, _}}} =
               Workspace.save_manual_draft(
                 actor(tenant, admin),
                 review.id,
                 review.edit_version,
                 String.duplicate("a", 101)
               )

      assert de =~ "maximal 100 Zeichen"
    end

    test "notes bump the edit version, are limited to 4000 characters and count mentions", %{
      tenant: tenant,
      app: app,
      admin: admin
    } do
      mentioned = user_fixture(tenant, %{username: "maxi#{unique()}"})
      review = review_fixture(tenant, app)
      actor = actor(tenant, admin)

      assert {:error, %{text: {"Die interne Notiz ist zu lang.", _}}} =
               Workspace.add_note(actor, review.id, String.duplicate("x", 4001))

      assert {:ok, %{data: %{mentions: 1}}} =
               Workspace.add_note(actor, review.id, "Bitte prüfen @#{mentioned.username}")

      assert reload(tenant, review).edit_version == review.edit_version + 1
      assert_received {:notify_mentions, _}
      assert audit_exists?(tenant, "review.note_added", review.id)
    end

    test "viewers cannot add notes", %{tenant: tenant, app: app} do
      viewer = user_fixture(tenant, %{role: "viewer"})
      review = review_fixture(tenant, app)
      assert {:error, %{status: 403}} = Workspace.add_note(actor(tenant, viewer), review.id, "Hallo")
    end
  end

  describe "AI drafts and templates" do
    test "an AI draft is stored with source ai_web, notifies and can be deleted while still a draft", %{
      tenant: tenant,
      app: app,
      admin: admin
    } do
      review = review_fixture(tenant, app)
      actor = actor(tenant, admin)

      assert {:ok, %{data: %{draft_id: draft_id}}} =
               Workspace.create_ai_draft(actor, review.id, review.edit_version, "kurz", false)

      draft = Ash.get!(MetriOwl.Reviews.ReviewDraft, draft_id, sys(tenant))
      assert draft.source == "ai_web" and draft.body == "KI-Antwort: kurz" and draft.human_instruction == "kurz"
      assert_received {:draft_ready, _}
      current = reload(tenant, review)
      assert current.status == "draft_ready"

      assert {:error, %{status: 409}} = Workspace.delete_ai_draft(actor, draft_id, current.edit_version - 1)
      assert {:ok, %{data: %{review_status: "new"}}} = Workspace.delete_ai_draft(actor, draft_id, current.edit_version)
      assert reload(tenant, review).status == "new"
      assert audit_exists?(tenant, "review.web_ai_draft_deleted", review.id)
    end

    test "manual drafts cannot be deleted as AI drafts", %{tenant: tenant, app: app, admin: admin} do
      review = review_fixture(tenant, app)
      draft = draft_fixture(tenant, review, %{source: "manual_web"})

      assert {:error, %{text: {"Nur KI-erstellte Entwürfe können hier gelöscht werden.", _}}} =
               Workspace.delete_ai_draft(actor(tenant, admin), draft.id, review.edit_version)
    end

    test "templates render variables case-insensitively and become a draft version", %{tenant: tenant, admin: admin} do
      app = app_fixture(tenant, %{name: "Meine App", support_email: "help@example.com"})
      review = review_fixture(tenant, app, %{reviewer_nickname: "Ana", rating: 4})
      actor = actor(tenant, admin)

      assert {:ok, _} =
               Templates.create(actor, %{
                 "name" => "Dank",
                 "kind" => "text",
                 "body" => "Hallo {{ Reviewer }}, danke für {{rating}}★ – {{APP}} {{support_email}}"
               })

      [template] = Templates.for_app(tenant.id, app.id)

      assert {:ok, %{data: %{draft_id: id}}} =
               Workspace.apply_template(actor, review.id, review.edit_version, template.id)

      draft = Ash.get!(MetriOwl.Reviews.ReviewDraft, id, sys(tenant))
      assert draft.body == "Hallo Ana, danke für 4★ – Meine App help@example.com"
      assert draft.source == "template_web"

      assert {:error, {"Die Vorlage darf nicht leer sein.", _}} =
               Templates.create(actor, %{"name" => "X", "body" => " "})
    end
  end

  describe "offline sync (/api/offline/sync)" do
    test "manual draft with the queued edit version, idempotent per operation id, conflicts on stale versions", %{
      tenant: tenant,
      app: app,
      admin: admin
    } do
      review = review_fixture(tenant, app)
      actor = actor(tenant, admin)
      op = Ash.UUID.generate()

      input = %{
        "id" => op,
        "type" => "manual_draft",
        "reviewId" => review.id,
        "body" => "Offline",
        "expectedVersion" => review.edit_version
      }

      assert {200, %{ok: true, draftId: ^op}} = Workspace.offline_sync(actor, input, "de")
      assert {200, %{duplicate: true}} = Workspace.offline_sync(actor, input, "de")

      stale = %{input | "id" => Ash.UUID.generate()}
      assert {409, %{conflict: true, currentEditVersion: version}} = Workspace.offline_sync(actor, stale, "de")
      assert version == review.edit_version + 1
      assert {400, _} = Workspace.offline_sync(actor, %{input | "id" => "nope"}, "de")

      note = %{"id" => Ash.UUID.generate(), "type" => "note", "reviewId" => review.id, "body" => "Notiz"}
      assert {200, %{ok: true, type: "note"}} = Workspace.offline_sync(actor, note, "en")
      assert audit_exists?(tenant, "review.offline_note_synced", review.id)
    end
  end

  describe "publishing" do
    test "publishes a Google Play reply, records the attempt marker lifecycle and the audit event", %{
      tenant: tenant,
      admin: admin
    } do
      stub_google_reply()
      app = google_app(tenant)
      review = google_review(tenant, app)
      draft = draft_fixture(tenant, review, %{body: "Danke für dein Feedback!"})

      assert {:ok, %{data: %{state: "published"}}} =
               Publishing.publish(tenant.id, actor(tenant, admin), review.id, draft.id,
                 edit_version: review.edit_version,
                 source: "web"
               )

      assert_received {:reply, %{"replyText" => "Danke für dein Feedback!"}}
      published = reload(tenant, review)
      assert published.status == "published" and published.published_response_body == "Danke für dein Feedback!"
      assert reload(tenant, draft).status == "submitted"
      assert audit_exists?(tenant, "review.web_published", review.id)
      assert audit_exists?(tenant, "review.quality_gate_checked", review.id)
    end

    test "a warning sends the user to the quality gate; acknowledging publishes", %{tenant: tenant, admin: admin} do
      stub_google_reply()

      Process.put(
        :fake_gate_json,
        ~s({"status":"warning","issues":[{"severity":"warning","code":"tone","message":"Ton prüfen"}]})
      )

      app = google_app(tenant)
      review = google_review(tenant, app)
      draft = draft_fixture(tenant, review)
      actor = actor(tenant, admin)

      assert {:quality_gate, %{status: "warning"}} =
               Publishing.publish(tenant.id, actor, review.id, draft.id, edit_version: review.edit_version)

      assert {:error, :quality_gate_warning} = Publishing.publish_draft(tenant.id, actor, review.id, draft.id)

      assert {:ok, _} =
               Publishing.publish(tenant.id, actor, review.id, draft.id,
                 edit_version: reload(tenant, review).edit_version,
                 acknowledge_warning: true
               )
    end

    test "a block needs an admin override with a reason of at least 8 characters", %{tenant: tenant, admin: admin} do
      stub_google_reply()
      app = google_app(tenant)
      review = google_review(tenant, app)
      draft = draft_fixture(tenant, review, %{body: "Schreib an max@private.example für Hilfe"})
      actor = actor(tenant, admin)

      assert {:quality_gate, %{status: "block", issues: issues}} =
               Publishing.publish(tenant.id, actor, review.id, draft.id)

      assert Enum.any?(issues, &(&1.code == "public_personal_email"))

      assert {:error, %{text: {"Für die Übersteuerung ist eine Begründung mit mindestens 8 Zeichen erforderlich.", _}}} =
               Publishing.publish(tenant.id, actor, review.id, draft.id, override: true, override_reason: "kurz")

      assert {:ok, _} =
               Publishing.publish(tenant.id, actor, review.id, draft.id,
                 override_reason: "Adresse ist öffentlich bekannt"
               )

      assert audit_exists?(tenant, "review.quality_gate_overridden", review.id)
    end

    test "editors needing approval submit for approval instead of publishing", %{tenant: tenant} do
      MetriOwl.ReviewsFakes.install(approval_policies: MetriOwl.ReviewsFakes.ApprovalRequired)
      app = google_app(tenant)
      editor = user_fixture(tenant)
      review = google_review(tenant, app, %{assigned_user_id: editor.id})
      draft = draft_fixture(tenant, review)

      assert {:ok, %{data: %{state: "awaiting_approval"}}} =
               Publishing.publish(tenant.id, actor(tenant, editor), review.id, draft.id,
                 edit_version: review.edit_version
               )

      assert reload(tenant, review).status == "awaiting_approval"
      assert reload(tenant, draft).status == "awaiting_approval"
      assert_received {:approval_required, _}
      assert Approvals.pending_count(actor(tenant, TestTenants.admin(tenant))) == 1
      assert Approvals.pending_count(actor(tenant, editor)) == 0
      refute Collaboration.user_can_work_on_review?(tenant.id, actor(tenant, editor), reload(tenant, review))
    end

    test "store errors remove the attempt marker, notify and audit review.publish_failed", %{
      tenant: tenant,
      admin: admin
    } do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        if conn.host == "oauth2.googleapis.com",
          do: Req.Test.json(conn, %{access_token: "tok", expires_in: 3600}),
          else: conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{error: %{message: "kaputt"}})
      end)

      app = google_app(tenant)
      review = google_review(tenant, app)
      draft = draft_fixture(tenant, review)

      assert {:error, %{status: 502}} =
               Publishing.publish(tenant.id, actor(tenant, admin), review.id, draft.id, skip_quality_gate: true)

      assert all(tenant, MetriOwl.Reviews.ReviewPublishAttempt) == []
      assert audit_exists?(tenant, "review.publish_failed", review.id)
      assert_received {:notify_user, _, "publish_error", _}
      assert reload(tenant, draft).status == "draft"
    end
  end

  describe "quality gate checks" do
    test "deterministic checks: length, forbidden claims, phone numbers, identifiers and support email", %{
      tenant: tenant
    } do
      app =
        app_fixture(tenant, %{
          response_max_chars: 120,
          forbidden_claims: "kostenlos für immer; x",
          support_email: "help@example.com"
        })

      codes = fn body -> tenant.id |> QualityGate.deterministic_issues(app, body) |> Enum.map(& &1.code) end

      assert codes.("") == ["empty_response"]
      assert "too_long" in codes.(String.duplicate("a", 121))
      assert "forbidden_claim" in codes.("Das bleibt Kostenlos für immer.")
      assert "public_phone_number" in codes.("Ruf an: +43 664 1234567")
      assert "public_identifier" in codes.("Deine Bestellung ABC12345 ist unterwegs")
      assert codes.("Schreib an help@example.com") == []
      assert "public_personal_email" in codes.("Schreib an ich@example.org")
    end

    test "invalid model output is a warning, not a crash", %{tenant: tenant, app: app} do
      Process.put(:fake_gate_json, "keine json antwort")
      review = review_fixture(tenant, app)

      assert {:ok, %{status: "warning", issues: [%{code: "semantic_check_unavailable"}]}} =
               QualityGate.run(tenant.id, review, "Danke!")

      assert {:ok, %{"status" => "pass"}} = QualityGate.parse_json(~s(```json\n{"status":"pass"}\n```))
    end
  end

  describe "saved views, detail requests, export" do
    test "saved views keep only queue keys and belong to their owner", %{tenant: tenant, admin: admin} do
      other = user_fixture(tenant)
      actor = actor(tenant, admin)
      assert SavedViews.normalize_query("?scope=all&evil=1&q=  x  &rating=") == "scope=all&q=x"
      assert {:error, _} = SavedViews.save(actor, String.duplicate("n", 81), "")
      assert {:ok, _} = SavedViews.save(actor, "Meine", "scope=mine")
      [view] = SavedViews.for_user(actor)
      assert SavedViews.for_user(actor(tenant, other)) == []
      assert {:error, _} = SavedViews.delete(actor(tenant, other), view.id)
      assert {:ok, _} = SavedViews.delete(actor, view.id)
    end

    test "follow-up question picks the missing field and language", %{tenant: tenant, app: app} do
      assert %{field: "app_version"} =
               DetailRequests.choose_question(%{
                 title: nil,
                 body: "x",
                 detected_language: "de",
                 source_locale: nil,
                 territory: nil,
                 app_version: nil
               })

      assert %{field: "device_os", question: "Thanks for the report." <> _} =
               DetailRequests.choose_question(%{
                 title: "Crash",
                 body: "It crashes",
                 detected_language: "en",
                 source_locale: nil,
                 territory: "USA",
                 app_version: "1.0"
               })

      review = review_fixture(tenant, app, %{app_version: "1.0", body: "Login geht nicht", territory: "AT"})
      result = DetailRequests.create(tenant.id, review, nil)
      assert result.missing_field == "error_message" and result.version_number == 1
      assert reload(tenant, review).status == "draft_ready"
    end

    test "CSV export cells are quoted with BOM header and CRLF" do
      assert Export.csv_cell(~s(a "b")) == ~s("a ""b""")
      assert Export.csv_cell(nil) == ~s("")
      assert String.starts_with?(Export.csv_header(), "﻿\"App\",") and String.ends_with?(Export.csv_header(), "\r\n")
      assert Export.stamp(~U[2026-10-31 14:05:00Z]) == "2026-10-31-14-05-00"
    end
  end

  describe "admin modules" do
    test "connections: PEM markers, team keys need an issuer, a failed first test saves nothing", %{
      tenant: tenant,
      admin: admin
    } do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{errors: [%{detail: "bad"}]})
      end)

      actor = actor(tenant, admin)
      pem = ec_private_key_pem()
      base = %{"name" => "Firma", "keyType" => "team", "keyId" => "K1", "issuerId" => "I1", "privateKey" => pem}

      assert {:error, {"Für einen Team API Key ist die Issuer ID erforderlich.", _}, _} =
               Connections.create(actor, Map.put(base, "issuerId", ""))

      assert {:error, {"Die .p8-Datei enthält keinen gültigen privaten Schlüssel.", _}, _} =
               Connections.create(actor, Map.put(base, "privateKey", "nope"))

      assert {:error, {"Die hochgeladene .p8-Datei ist unerwartet groß.", _}, _} =
               Connections.create(actor, base, %{name: "key.p8", size: 70_000, content: ""})

      assert {:error, {message, _}, _} = Connections.create(actor, base)
      assert message == "App Store Connect hat die Anmeldung abgelehnt. Die Verbindung wurde nicht gespeichert."
      assert Connections.list(actor) == []

      # Apple unreachable or failing is no verdict on the credentials: the connection is kept with the error.
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{errors: [%{detail: "down"}]})
      end)

      assert {:error, {"Die Verbindung wurde gespeichert, aber der Verbindungstest ist fehlgeschlagen.", _}, _} =
               Connections.create(actor, Map.put(base, "name", "Später testen"))

      [kept] = Connections.list(actor)
      assert kept.last_error not in [nil, ""]
      assert {:ok, _} = Connections.delete(actor, kept.id)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Req.Test.json(conn, %{data: []}) end)
      assert {:ok, _} = Connections.create(actor, base)
      [connection] = Connections.list(actor)
      assert is_nil(connection.last_error)
      refute connection.private_key_encrypted =~ "PRIVATE KEY"

      app_fixture(tenant, %{connection_id: connection.id, apple_id: "1"})

      assert {:error, {"„Firma“ wird noch von 1 App(s) verwendet und kann nicht gelöscht werden.", _}, _} =
               Connections.delete(actor, connection.id)
    end

    test "app settings validation", %{tenant: tenant, admin: admin, app: app} do
      actor = actor(tenant, admin)
      save = fn attrs -> AppSettings.update_app(actor, Map.merge(%{"appId" => app.id, "enabled" => "1"}, attrs)) end
      assert {:error, {"Die Support-E-Mail-Adresse ist ungültig.", _}, _} = save.(%{"supportEmail" => "nope"})
      assert {:error, {"Die Support-URL ist ungültig.", _}, _} = save.(%{"supportUrl" => "ftp://x"})
      assert {:error, {"Die maximale Antwortlänge ist ungültig.", _}, _} = save.(%{"responseMaxChars" => "50"})
      assert {:error, {"Das SLA für 1–2 Sterne ist ungültig.", _}, _} = save.(%{"slaLowHours" => "721"})
      # GitHub repositories have their own writes (`MetriOwl.Reviews.Repositories`); the form ignores the old fields.
      assert {:ok, _} =
               save.(%{
                 "supportEmail" => "Help@Example.com",
                 "githubRepo" => "nope",
                 "githubToken" => "ghp_secret",
                 "slaEnabled" => "1"
               })

      saved = reload(tenant, app)
      assert saved.support_email == "help@example.com" and saved.sla_enabled
      assert MetriOwl.Reviews.Repositories.list(tenant.id, app.id) == []

      [entry] =
        tenant |> all(MetriOwl.Accounts.AuditLog) |> Enum.filter(&(&1.event == "app.settings_updated"))

      refute entry.detail =~ "ghp_secret"
    end

    test "Google Play connection: JSON is validated, encrypted and kept when blank; deletion only when unused", %{
      tenant: tenant,
      admin: admin
    } do
      actor = actor(tenant, admin)
      json = Jason.encode!(%{"client_email" => "svc@example.test", "private_key" => "-----BEGIN PRIVATE KEY-----x"})

      assert {:error, {"Das Service-Account-JSON fehlt.", _}, _} =
               AppSettings.save_google_connection(actor, %{"name" => "GP"})

      assert {:error, {"Die Google-Service-Account-Datei ist kein gültiges JSON.", _}, _} =
               AppSettings.save_google_connection(actor, %{"name" => "GP", "serviceAccountJson" => "{"})

      assert {:ok, _} =
               AppSettings.save_google_connection(actor, %{
                 "name" => "GP",
                 "serviceAccountJson" => json,
                 "enabled" => "1"
               })

      [connection] = AppSettings.google_connections(actor)
      assert {:ok, _} = AppSettings.save_google_connection(actor, %{"connectionId" => connection.id, "name" => "GP 2"})
      assert reload(tenant, connection).service_account_encrypted == connection.service_account_encrypted

      app = app_fixture(tenant, %{connection_id: nil, apple_id: nil})

      assert {:error, {"Android-Apps ohne App Store brauchen eine Google-Play-Verbindung und einen Package-Namen.", _},
              _} =
               AppSettings.save_google_app(actor, %{"appId" => app.id})

      assert {:ok, _} =
               AppSettings.save_google_app(actor, %{
                 "appId" => app.id,
                 "googleConnectionId" => connection.id,
                 "packageName" => "com.a.b",
                 "enabled" => "1"
               })

      assert {:error, _, _} = AppSettings.delete_google_connection(actor, connection.id)
    end

    test "editors cannot change admin resources (policies)", %{tenant: tenant} do
      editor = user_fixture(tenant)
      actor = actor(tenant, editor)

      assert_raise Ash.Error.Forbidden, fn ->
        Templates.create(actor, %{"name" => "X", "body" => "Y"})
      end

      asc_connection_fixture(tenant)

      assert match?({:ok, []}, Ash.read(MetriOwl.Reviews.AppStoreConnection, MetriOwl.Tenancy.opts(actor))) or
               match?(
                 {:error, %Ash.Error.Forbidden{}},
                 Ash.read(MetriOwl.Reviews.AppStoreConnection, MetriOwl.Tenancy.opts(actor))
               )
    end
  end
end
