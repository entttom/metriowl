defmodule ReviewRelayWeb.ReviewsLiveTest do
  @moduledoc "LiveViews and controllers of the Reviews area (incl. web-security-test.ts origin check, cross-tenant access)."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.Reviews.Tools

  setup %{conn: conn} do
    ReviewRelay.ReviewsFakes.install()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, %{name: "Testapp"})
    {:ok, conn: log_in_user(conn, tenant, admin), tenant: tenant, admin: admin, app: app}
  end

  describe "work queue /reviews" do
    test "lists open reviews with scope counts, filters by search and claims", %{
      conn: conn,
      tenant: tenant,
      app: app,
      admin: admin
    } do
      review = review_fixture(tenant, app, %{title: "Überweisung kaputt", body: "Geht nicht"})
      review_fixture(tenant, app, %{title: "Alles super", status: "published"})

      {:ok, view, html} = live(conn, ~p"/reviews")
      assert html =~ "Überweisung kaputt"
      refute html =~ "Alles super"

      html = view |> form("#rqFilterForm", %{q: "überweisung"}) |> render_submit()
      assert_patched(view, "/reviews?q=%C3%BCberweisung")
      assert html =~ "Überweisung kaputt"

      view |> element("#rq-#{review.id} form.rqClaim") |> render_submit()
      assert reload(tenant, review).assigned_user_id == admin.id
    end

    test "bulk bar applies an action to the selected reviews", %{conn: conn, tenant: tenant, app: app} do
      a = review_fixture(tenant, app)
      b = review_fixture(tenant, app)
      {:ok, view, _html} = live(conn, ~p"/reviews")

      view
      |> element("#rqBulk")
      |> render_submit(%{"ids" => [a.id, b.id], "action" => "status:no_reply"})

      assert render(view) =~ "2 Reviews aktualisiert"
      assert reload(tenant, a).status == "no_reply"
      assert reload(tenant, b).status == "no_reply"
    end

    test "names the current view for the back link and restores a remembered view on a bare /reviews", %{
      conn: conn,
      app: app
    } do
      {:ok, view, html} = live(conn, ~p"/reviews?scope=all&app=#{app.id}")
      memory = view |> element("#rq-list-memory") |> render()
      assert memory =~ ~s(data-query="scope=all&amp;app=#{app.id}")
      assert memory =~ ~s(data-label="Alle · Testapp")
      refute html =~ "data-restorable"

      {:ok, view, _html} = live(conn, ~p"/reviews")
      assert view |> element("#rq-list-memory[data-restorable='1']") |> has_element?()

      render_hook(view, "restore_view", %{"query" => "scope=all&app=#{app.id}&page=1&evil=1"})
      assert_patched(view, "/reviews?scope=all&app=#{app.id}&page=1")
      assert view |> element("#rq-list-memory") |> render() =~ "Alle · Testapp"

      # once a view is chosen, a late restore no longer overrides it
      render_hook(view, "restore_view", %{"query" => "scope=mine"})
      refute_patched(view)

      {:ok, view, _html} = live(conn, ~p"/reviews")
      render_hook(view, "restore_view", %{"query" => "%zz"})
      assert_patched(view, "/reviews")
    end

    test "viewers see no bulk bar and cannot claim", %{tenant: tenant, app: app} do
      viewer = user_fixture(tenant, %{role: "viewer"})
      review_fixture(tenant, app)
      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, viewer), ~p"/reviews")
      refute html =~ "rqBulkBar"
      refute html =~ "rqClaimButton"
    end
  end

  describe "workspace /reviews/:id" do
    test "claim, save a manual draft, add a note and publish via Google Play", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        if conn.host == "oauth2.googleapis.com",
          do: Req.Test.json(conn, %{access_token: "tok", expires_in: 3600}),
          else: Req.Test.json(conn, %{result: %{}})
      end)

      gp = google_connection_fixture(tenant)

      app =
        app_fixture(tenant, %{
          google_play_connection_id: gp.id,
          google_package_name: "com.example.live",
          google_play_enabled: true
        })

      review =
        review_fixture(tenant, app, %{source: "google_play", external_review_id: "g-live", body: "\nBitte helfen  \n"})

      {:ok, view, html} = live(conn, ~p"/reviews/#{review.id}")
      # .reviewBody is pre-wrap: neither template indentation nor store whitespace may show as a leading gap
      assert html =~ ~r/class="reviewBody"[^>]*>Bitte helfen<\/p>/

      view |> form("#rd-assign-form", %{assignedUserId: admin.id}) |> render_submit()
      review = reload(tenant, review)
      assert review.assigned_user_id == admin.id

      view
      |> form("#composer-form-#{review.id}", %{body: "Danke für dein Feedback!"})
      |> render_submit(%{"intent" => "save"})

      assert render(view) =~ "Manueller Entwurf Version 1 wurde gespeichert."
      [draft] = all(tenant, ReviewRelay.Reviews.ReviewDraft)

      view |> form("#note-form-#{review.id}", %{body: "Interne Notiz"}) |> render_submit()
      assert render(view) =~ "Interne Notiz"

      view |> element("#draft-#{draft.id} form") |> render_submit()
      assert reload(tenant, review).status == "published"
      assert render(view) =~ "Antwort Version 1 wurde veröffentlicht."
    end

    test "a blocked draft navigates to the quality gate page where an admin can override", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      review = review_fixture(tenant, app)
      draft = draft_fixture(tenant, review, %{body: "Mail an privat@example.org"})
      {:ok, view, _html} = live(conn, ~p"/reviews/#{review.id}")
      view |> element("#draft-#{draft.id} form") |> render_submit()
      {path, _flash} = assert_redirect(view)
      assert path == "/reviews/#{review.id}/quality-gate?draftId=#{draft.id}"

      {:ok, gate_view, html} = live(conn, path)
      assert html =~ "public_personal_email" or html =~ "E-Mail-Adresse"
      assert html =~ "Ausnahmefreigabe"
      # An error returns to the review (TS actionFeedback target), so a retry uses the current edit version.
      {:ok, _review_view, html} =
        gate_view |> form("#override-form", %{overrideReason: "kurz"}) |> render_submit() |> follow_redirect(conn)

      assert html =~ "mindestens 8 Zeichen"
    end

    test "quality gate page: a stale edit version (409) returns to the review instead of keeping the stale form", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      review = review_fixture(tenant, app)
      draft = draft_fixture(tenant, review, %{body: "Mail an privat@example.org"})
      {:ok, view, _html} = live(conn, ~p"/reviews/#{review.id}")
      view |> element("#draft-#{draft.id} form") |> render_submit()
      {path, _flash} = assert_redirect(view)
      {:ok, gate_view, _html} = live(conn, path)
      review = ReviewRelay.ReviewsFixtures.reload(tenant, review)

      {:ok, _} =
        ReviewRelay.Reviews.Records.claim_version(tenant.id, review.id, review.edit_version, %{})

      {:ok, view, html} =
        gate_view
        |> form("#override-form", %{overrideReason: "Adresse ist öffentlich"})
        |> render_submit()
        |> follow_redirect(conn, "/reviews/#{review.id}")

      assert html =~ "inzwischen geändert"
      assert render(view) =~ "Version"
    end

    test "AI drafts are created asynchronously", %{conn: conn, tenant: tenant, app: app} do
      review = review_fixture(tenant, app)
      {:ok, view, _html} = live(conn, ~p"/reviews/#{review.id}")
      view |> form("#composer-form-#{review.id}", %{instruction: "freundlich"}) |> render_submit(%{"intent" => "ai"})
      assert render_async(view, 5_000) =~ "KI-Entwurf Version 1 wurde erstellt."
      assert render(view) =~ "KI-Antwort: freundlich"
    end

    test "a review of tenant B or of an inaccessible app is not found", %{tenant: tenant, app: app} do
      other = TestTenants.b()
      foreign = review_fixture(other, app_fixture(other))
      restricted = user_fixture(tenant, %{access_all_apps: false})
      hidden = review_fixture(tenant, app)
      conn = log_in_user(build_conn(), tenant, restricted)

      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, ~p"/reviews/#{foreign.id}") end
      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, ~p"/reviews/#{hidden.id}") end
    end
  end

  describe "review tabs" do
    test "every workspace page leads back to the list through the remembered view", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      review = review_fixture(tenant, app)

      for path <- ["", "/similar", "/tools"] do
        {:ok, view, _html} = live(conn, "/reviews/#{review.id}#{path}")
        back = view |> element("#rd-list-back[phx-hook='ReviewListBack'][phx-update='ignore'] a.pageBack") |> render()
        assert back =~ ~s(href="/reviews")
        assert back =~ "Zurück zur Liste"
      end
    end

    test "tools: labels, spam state; operations: follow-up draft; context pages render", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      label = label_fixture(tenant, %{name: "Sync"})
      review = review_fixture(tenant, app, %{body: "Login geht nicht", app_version: "1.0"})

      {:ok, view, html} = live(conn, ~p"/reviews/#{review.id}/tools")
      assert html =~ "Sync"
      view |> element("button[phx-value-label_id='#{label.id}']") |> render_click()
      assert render(view) =~ "Label „Sync“ hinzugefügt."
      view |> form("#spam-form", %{state: "spam"}) |> render_submit()
      assert reload(tenant, review).spam_state == "spam"

      {:ok, ops, _} = live(conn, ~p"/reviews/#{review.id}/operations")
      ops |> form("#detail-request-form") |> render_submit()
      assert render(ops) =~ "Rückfrage als Entwurf Version 1 erstellt."

      for path <- ["similar", "journey", "handoff"] do
        assert {:ok, _, _} = live(conn, "/reviews/#{review.id}/#{path}")
      end
    end

    test "integrations: stored translation and draft back-translation go through the AI contracts", %{
      tenant: tenant,
      app: app,
      admin: admin
    } do
      review = review_fixture(tenant, app, %{body: "Sync kaputt"})
      draft = draft_fixture(tenant, review)
      actor = actor(tenant, admin)

      assert {:ok, %{text: {"Review-Übersetzung erstellt.", _}}} =
               Tools.integration(actor, review.id, %{"action" => "translate_review"})

      assert {:ok, %{text: {"Rückübersetzung des Entwurfs erstellt.", _}}} =
               Tools.integration(actor, review.id, %{
                 "action" => "backtranslate_draft",
                 "draftId" => draft.id
               })

      assert {:error, %{text: {"Entwurf nicht gefunden.", _}}} =
               Tools.integration(actor, review.id, %{
                 "action" => "backtranslate_draft",
                 "draftId" => "x"
               })
    end

    test "similar and journey pages use the Intelligence, AI and Insights functions", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      review = review_fixture(tenant, app, %{title: "Login Fehler", body: "Login Fehler nach Update", rating: 1})

      review_fixture(tenant, app, %{
        title: "Login Fehler",
        body: "Login Fehler seit Update",
        rating: 1,
        status: "published",
        published_response_body: "Wir arbeiten am Login."
      })

      {:ok, _, html} = live(conn, ~p"/reviews/#{review.id}/similar")
      assert html =~ "Wir arbeiten am Login."
      assert html =~ "ähnlich"

      {:ok, _, html} = live(conn, ~p"/reviews/#{review.id}/journey")
      assert html =~ "Aktueller Review"
    end

    test "inbox zero decides and saved views are stored per user", %{conn: conn, tenant: tenant, app: app} do
      review = review_fixture(tenant, app, %{body: "Fokus"})
      {:ok, view, html} = live(conn, ~p"/reviews/inbox-zero")
      assert html =~ "Fokus"
      view |> element("#iz-no-reply") |> render_submit()
      assert reload(tenant, review).status == "no_reply"
      assert render(view) =~ "keine Antwort nötig"

      {:ok, views, _} = live(conn, ~p"/reviews/views?query=scope%3Dall%26rating%3D1")
      views |> form("#saved-view-form", %{name: "Einsterner"}) |> render_submit()
      assert render(views) =~ "Einsterner"
    end
  end

  describe "admin pages" do
    test "dashboard, apps, store accounts, templates render for admins", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      review_fixture(tenant, app)
      assert {:error, {:live_redirect, %{to: "/onboarding"}}} = live(conn, "/")

      for path <- [
            "/",
            "/apps",
            "/stores",
            "/stores/new",
            "/stores/new?store=apple",
            "/stores/new?store=google",
            "/templates"
          ] do
        assert {:ok, _view, _html} = live(conn, path)
      end
    end

    test "the former store settings pages redirect permanently to the store accounts", %{conn: conn, app: app} do
      redirects = [
        {"/connections", "/stores?store=apple"},
        {"/connections/abc", "/stores/apple/abc?tab=access"},
        {"/settings/google-play", "/stores?store=google"},
        {"/settings/google-play/connections/abc", "/stores/google/abc?tab=access"},
        {"/settings/google-play/apps/#{app.id}", "/apps/#{app.id}#stores"}
      ]

      for {from, to} <- redirects do
        assert redirected_to(get(conn, from), 308) == to, from
      end
    end

    test "dashboard onboarding (page.tsx): one-time redirect, setup strip with apps, backup download", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      assert {:error, {:live_redirect, %{to: "/onboarding"}}} = live(conn, ~p"/")
      review_fixture(tenant, app)
      {:ok, _view, html} = live(conn, ~p"/")
      assert html =~ "onbStrip"
      assert html =~ "dbBackup"
      assert html =~ "backup-download"
      # Chrome: a password form needs an (optionally hidden) account field
      assert html =~ ~r/<input type="text" autocomplete="username" value="[^"]+"/

      ReviewRelay.Onboarding.dismiss(tenant.id, actor(tenant, admin))
      {:ok, _view, html} = live(conn, ~p"/")
      refute html =~ "onbStrip"
    end

    test "dashboard welcome card for editors is dismissed per user", %{tenant: tenant} do
      editor = user_fixture(tenant, role: "editor")
      conn = log_in_user(build_conn(), tenant, editor)
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "onbWelcome"
      refute html =~ "dbConfig"
      view |> element(".onbWelcome button") |> render_click()
      refute render(view) =~ "onbWelcome"
      assert ReviewRelay.Onboarding.welcome_dismissed?(tenant.id, editor.id)
      {:ok, _view, html} = live(conn, ~p"/")
      refute html =~ "onbWelcome"
    end

    test "dashboard: admins fetch reviews of all stores (poll_now)", %{conn: conn, tenant: tenant, app: app} do
      asc_connection_fixture(tenant)
      review_fixture(tenant, app, %{title: "Als nächstes"})
      # The first visit may be the one-time onboarding redirect.
      _ = live(conn, ~p"/")
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "Als nächstes"
      view |> element("button[phx-click='poll_now']") |> render_click()
      assert render_async(view, 5_000) =~ "Alle Stores wurden auf neue Reviews geprüft."
    end

    test "templates and labels CRUD", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/templates")

      view
      |> form("#template-create-form", %{name: "Dank", kind: "text", body: "Danke {{reviewer}}"})
      |> render_submit()

      assert render(view) =~ "Vorlage „Dank“ wurde angelegt."
      view |> form("#label-create-form", %{name: "Sync", slug: "Sync Fehler"}) |> render_submit()
      assert render(view) =~ "Der Label-Slug ist ungültig."
      view |> form("#label-create-form", %{name: "Sync", slug: "sync"}) |> render_submit()
      assert render(view) =~ "Label „Sync“ wurde angelegt."
    end

    test "apps page saves settings and creates Android-only apps", %{conn: conn, tenant: tenant, app: app} do
      gp = google_connection_fixture(tenant)
      {:ok, view, html} = live(conn, ~p"/apps")

      # The list opens each app on its own page (slides in), the page leads back to the list (slides back).
      assert html =~ ~r/<a[^>]*href="\/apps\/#{app.id}"[^>]*data-nav-transition="forward"/
      refute html =~ "app-form-#{app.id}"
      {:ok, app_view, app_html} = live(conn, ~p"/apps/#{app.id}")
      assert app_html =~ ~r/<a[^>]*href="\/apps"[^>]*data-nav-transition="back"/
      # Slim back bar for when the header has scrolled away (shown by the StickyBack hook), not on the list itself.
      assert app_html =~ ~r/id="sticky-back"[^>]*phx-hook="StickyBack"/
      assert app_html =~ ~r/class="stickyBackLink"[^>]*data-nav-transition="back"/
      refute html =~ "sticky-back"

      app_view
      |> form("#app-form-#{app.id}", %{tone: "freundlich", enabled: "1", slaLowHours: "4", slaNormalHours: "24"})
      |> render_submit()

      assert render(app_view) =~ "wurden gespeichert"
      assert render(app_view) =~ ~s(id="app-form-#{app.id}")
      assert reload(tenant, app).tone == "freundlich"

      view
      |> form("#create-android-form", %{name: "Droid", packageName: "com.example.droid", googleConnectionId: gp.id})
      |> render_submit()

      assert render(view) =~ "Android-App „Droid“ angelegt."
    end

    test "editors and viewers (with and without an app restriction) open every member page; pages read as the user",
         %{tenant: tenant, app: app, admin: admin} do
      other_app = app_fixture(tenant, %{name: "Andere App"})
      review = review_fixture(tenant, app, %{title: "Sichtbar"})
      hidden = review_fixture(tenant, other_app, %{title: "Verborgen"})
      draft_fixture(tenant, review)
      ReviewRelay.Audit.log(tenant.id, "review.assigned", entity_type: "review", entity_id: review.id, actor: nil)

      restricted = user_fixture(tenant, %{role: "editor", access_all_apps: false})
      grant_app(tenant, restricted, app)

      users = [user_fixture(tenant, %{role: "editor"}), user_fixture(tenant, %{role: "viewer"}), restricted]

      paths =
        ~w(/ /reviews /reviews/inbox-zero /reviews/views /approvals /notifications /notification-settings /feedback
           /intelligence /intelligence/automation /intelligence/analyst /analytics /security) ++
          for(
            suffix <- ["", "/tools", "/operations", "/handoff", "/journey", "/similar"],
            do: "/reviews/#{review.id}#{suffix}"
          )

      for user <- users, path <- paths do
        case live(log_in_user(build_conn(), tenant, user), path) do
          {:ok, _view, html} -> assert html =~ "ReviewRelay", "#{user.role} #{path}"
          {:error, {kind, %{to: _}}} when kind in [:redirect, :live_redirect] -> :ok
        end
      end

      # The review's own history is visible to everyone who may open the review (the audit log page stays admin-only).
      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, restricted), "/reviews/#{review.id}")
      assert html =~ "Sichtbar"
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), tenant, restricted), "/activity")

      # A review of an app the user has no access to stays hidden.
      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
        live(log_in_user(build_conn(), tenant, restricted), "/reviews/#{hidden.id}")
      end

      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, restricted), "/reviews")
      refute html =~ "Verborgen"
      assert admin.role == "admin"
    end

    test "editors are redirected away from admin pages", %{tenant: tenant} do
      editor = user_fixture(tenant)
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), tenant, editor), ~p"/templates")
    end

    test "an app page of another tenant or an unknown app is not found", %{conn: conn} do
      foreign = app_fixture(TestTenants.b())
      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, ~p"/apps/#{foreign.id}") end
      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, ~p"/apps/unknown") end
    end

    test "editors are redirected away from app pages", %{tenant: tenant, app: app} do
      editor = user_fixture(tenant)
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), tenant, editor), ~p"/apps/#{app.id}")
    end
  end

  describe "settings subpages (templates, App Store Connect, Google Play)" do
    defp template_fixture(tenant, attrs \\ %{}) do
      ReviewRelay.Fixtures.create!(
        tenant,
        ReviewRelay.Reviews.ResponseTemplate,
        Map.merge(%{name: "Dank", kind: "text", body: "Danke {{reviewer}}"}, Map.new(attrs))
      )
    end

    defp forward_link?(html, path),
      do: html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="forward"/

    defp back_link?(html, path), do: html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="back"/

    test "templates: each template and label opens on its own page and is saved there", %{
      conn: conn,
      tenant: tenant
    } do
      template = template_fixture(tenant)
      label = label_fixture(tenant, %{name: "Sync", slug: "sync"})

      {:ok, _view, html} = live(conn, ~p"/templates")
      assert forward_link?(html, "/templates/#{template.id}")
      assert forward_link?(html, "/templates/labels/#{label.id}")
      refute html =~ "template-form-#{template.id}"
      refute html =~ "label-form-#{label.id}"

      {:ok, view, html} = live(conn, ~p"/templates/#{template.id}")
      assert back_link?(html, "/templates")
      html = view |> form("#template-form-#{template.id}", %{name: "Dank 2", body: "Danke!"}) |> render_submit()
      assert html =~ "Vorlage „Dank 2“ wurde gespeichert."
      assert html =~ ~s(id="template-form-#{template.id}")
      assert reload(tenant, template).name == "Dank 2"

      {:ok, view, html} = live(conn, ~p"/templates/labels/#{label.id}")
      assert back_link?(html, "/templates")
      html = view |> form("#label-form-#{label.id}", %{name: "Sync 2", description: "Abgleich"}) |> render_submit()
      assert html =~ ~s(id="label-form-#{label.id}")
      assert html =~ "Sync 2"
      assert reload(tenant, label).description == "Abgleich"
    end

    test "App Store Connect: each account opens on its own page; save, test and remove there", %{
      conn: conn,
      tenant: tenant
    } do
      connection = asc_connection_fixture(tenant, %{name: "Firma"})

      {:ok, _view, html} = live(conn, ~p"/stores")
      assert forward_link?(html, "/stores/apple/#{connection.id}")
      assert html =~ ~s(id="store-account-apple-#{connection.id}")
      refute html =~ "connection-form-#{connection.id}"

      {:ok, view, html} = live(conn, ~p"/stores/apple/#{connection.id}?tab=access")
      assert back_link?(html, "/stores")

      html =
        view
        |> form("#connection-form-#{connection.id}", %{name: "Firma 2", stepUpPassword: TestTenants.password()})
        |> render_submit()

      assert html =~ "Verbindung „Firma 2“ wurde gespeichert."
      assert html =~ ~s(id="connection-form-#{connection.id}")

      {:ok, _list, html} =
        view
        |> element("#connection-delete button", "Entfernen")
        |> render_click()
        |> follow_redirect(conn, ~p"/stores")

      assert html =~ "App-Store-Verbindung „Firma 2“ wurde gelöscht."
      refute html =~ ~s(href="/stores/apple/#{connection.id}")
    end

    test "Google Play: accounts open on their own page, the app mapping is on the app page", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      gp = google_connection_fixture(tenant, %{name: "Konto"})

      {:ok, _view, html} = live(conn, ~p"/stores")
      assert forward_link?(html, "/stores/google/#{gp.id}")
      refute html =~ "gp-form-#{gp.id}"
      refute html =~ "gp-app-form-#{app.id}"
      # Every app links to its own page, whose section #stores holds the mapping.
      assert html =~ ~s(href="/apps/#{app.id}#stores")

      {:ok, view, html} = live(conn, ~p"/apps/#{app.id}")
      assert back_link?(html, "/apps")
      assert has_element?(view, "#stores")

      html =
        view
        |> form("#gp-app-form-#{app.id}", %{
          googleConnectionId: gp.id,
          packageName: "com.example.testapp",
          enabled: "1"
        })
        |> render_submit()

      assert html =~ "Google-Play-Zuordnung gespeichert."
      assert html =~ ~s(id="gp-app-form-#{app.id}")
      assert reload(tenant, app).google_package_name == "com.example.testapp"

      {:ok, view, html} = live(conn, ~p"/stores/google/#{gp.id}?tab=access")
      assert back_link?(html, "/stores")
      # Still assigned to the app: no delete button.
      refute has_element?(view, "#connection-delete button")

      html =
        view
        |> form("#gp-form-#{gp.id}", %{name: "Konto 2", stepUpPassword: TestTenants.password()})
        |> render_submit()

      assert html =~ "Google-Play-Verbindung „Konto 2“ gespeichert."
      assert html =~ ~s(id="gp-form-#{gp.id}")

      unused = google_connection_fixture(tenant, %{name: "Alt"})
      {:ok, view, _html} = live(conn, ~p"/stores/google/#{unused.id}?tab=access")

      {:ok, _list, html} =
        view
        |> element("#connection-delete button", "Entfernen")
        |> render_click()
        |> follow_redirect(conn, ~p"/stores")

      assert html =~ "Google-Play-Verbindung „Alt“ gelöscht."
      refute html =~ ~s(href="/stores/google/#{unused.id}")
    end

    test "subpages of another tenant or with an unknown id are not found", %{conn: conn, tenant: tenant} do
      b = TestTenants.b()
      own_label = label_fixture(tenant)
      own_asc = asc_connection_fixture(tenant)
      own_gp = google_connection_fixture(tenant)

      paths = [
        ~p"/templates/#{template_fixture(b).id}",
        ~p"/templates/labels/#{label_fixture(b).id}",
        ~p"/stores/apple/#{asc_connection_fixture(b).id}",
        ~p"/stores/google/#{google_connection_fixture(b).id}",
        ~p"/apps/#{app_fixture(b).id}",
        # A label is not a template.
        ~p"/templates/#{own_label.id}",
        # An account is only found under its own store.
        ~p"/stores/google/#{own_asc.id}",
        ~p"/stores/apple/#{own_gp.id}",
        "/stores/other/#{own_asc.id}",
        "/templates/unknown",
        "/templates/labels/unknown",
        "/stores/apple/unknown",
        "/stores/google/unknown",
        "/apps/unknown"
      ]

      for path <- paths do
        assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, path) end
      end
    end

    test "editors are redirected away from the subpages", %{tenant: tenant, app: app} do
      editor_conn = log_in_user(build_conn(), tenant, user_fixture(tenant))
      asc = asc_connection_fixture(tenant)
      gp = google_connection_fixture(tenant)

      for path <- [
            ~p"/templates/#{template_fixture(tenant).id}",
            ~p"/apps/#{app.id}",
            ~p"/stores",
            ~p"/stores/new",
            ~p"/stores/apple/#{asc.id}",
            ~p"/stores/google/#{gp.id}"
          ] do
        assert {:error, {:redirect, %{to: "/"}}} = live(editor_conn, path)
      end
    end
  end

  describe "controllers" do
    test "CSV and JSON export stream accessible reviews only", %{conn: conn, tenant: tenant, app: app} do
      review_fixture(tenant, app, %{title: "Export \"eins\"", body: "Zeile"})
      other = TestTenants.b()
      review_fixture(other, app_fixture(other), %{title: "Fremd"})

      csv = conn |> get("/api/reviews/export?format=csv&scope=all") |> response(200)
      assert String.starts_with?(csv, "﻿\"App\",\"App Version\"")
      assert csv =~ ~s("Export ""eins""")
      refute csv =~ "Fremd"
      assert csv =~ "\r\n"

      json = conn |> get("/api/reviews/export?format=json&scope=all") |> json_response(200)
      assert json["count"] == 1
      assert [%{"app" => "Testapp"}] = json["reviews"]

      assert Enum.any?(all(tenant, ReviewRelay.Accounts.AuditLog), &(&1.event == "reviews.exported"))
    end

    test "offline sync requires JSON, a session and a same-origin request", %{conn: conn, tenant: tenant, app: app} do
      review = review_fixture(tenant, app)
      body = %{id: Ash.UUID.generate(), type: "note", reviewId: review.id, body: "Offline-Notiz"}

      resp =
        conn |> put_req_header("content-type", "application/json") |> post("/api/offline/sync", Jason.encode!(body))

      assert %{"ok" => true, "type" => "note"} = json_response(resp, 200)
      assert get_resp_header(resp, "cache-control") == ["no-store"]

      assert %{"ok" => false} =
               conn
               |> put_req_header("content-type", "text/plain")
               |> post("/api/offline/sync", "x")
               |> json_response(415)

      assert build_conn()
             |> init_test_session(%{})
             |> put_req_header("content-type", "application/json")
             |> post("/api/offline/sync", Jason.encode!(body))
             |> json_response(401)

      cross =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("origin", "https://evil.example")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> post("/api/offline/sync", Jason.encode!(body))

      assert cross.status in [403, 400]
    end

    test "handoff attachments of unknown submissions are not found", %{conn: conn} do
      assert conn |> get("/api/reviews/handoff/attachment/#{Ash.UUID.generate()}") |> response(404)
    end
  end
end
