defmodule ReviewRelay.DemoSeed do
  @moduledoc """
  Demo data for local evaluation and the end-to-end check (replaces `npm run demo:seed`; there is no import of
  Node.js data, see PORTING.md).

  Creates a server admin (`server-admin@demo.test`), the tenant "Demo Workspace" (slug `demo`) with an admin, an
  editor and a viewer (`admin@demo.test`, `editor@demo.test`, `viewer@demo.test`), three apps (two App Store apps,
  one Android-only app), about 200 reviews in German, English, Spanish and French with every work status, drafts,
  notes, labels, templates, saved views, triage rules, known issues and an approval policy, and then runs one
  processing pass so derived data (triage, incidents, feature requests, insights …) exists.

  All accounts use DEMO_PASSWORD (env) or the documented local default. The password is never printed.
  """

  import Ecto.Query, only: [from: 2]
  alias ReviewRelay.{Repo, Tenancy}

  @default_password "ReviewRelay-Demo-2026"
  @slug "demo"

  def password, do: System.get_env("DEMO_PASSWORD") || @default_password

  @doc "Seeds the demo data. `force: true` replaces an existing demo tenant."
  def run(opts \\ []) do
    case ReviewRelay.Tenants.get_by_slug(@slug) do
      {:ok, %{} = tenant} ->
        if opts[:force], do: remove(tenant), else: raise("demo tenant exists; use --force to replace it")

      _ ->
        :ok
    end

    server_admin = ensure_server_admin()

    {:ok, %{tenant: tenant, admin: admin}} =
      ReviewRelay.Tenants.create(
        %{
          name: "Demo Workspace",
          slug: @slug,
          admin_display_name: "Demo Admin",
          admin_email: "admin@demo.test",
          admin_password: password(),
          admin_password_confirm: password()
        },
        server_admin_id: server_admin.id
      )

    prefix = Tenancy.prefix(tenant.id)
    now = DateTime.utc_now()
    editor = insert_user(tenant, "editor", "Eva Editor", "editor@demo.test", "editor", now)
    viewer = insert_user(tenant, "viewer", "Vic Viewer", "viewer@demo.test", "viewer", now)
    apps = insert_apps(prefix, now)
    reviews = insert_reviews(prefix, apps, editor, now)
    insert_work(prefix, reviews, admin, editor, now)
    insert_configuration(prefix, apps, admin, editor, now)

    Repo.insert_all("user_app_access", [%{id: uuid(), user_id: viewer.id, app_id: hd(apps).id, created_at: now}],
      prefix: prefix
    )

    clocks = Map.new(ReviewRelay.Workers.Scheduler.clock_intervals(), fn {k, _} -> {k, true} end)
    ReviewRelay.Workers.Processing.run(tenant, Map.drop(clocks, [:external_backup, :restore_check]))

    %{tenant: tenant, apps: length(apps), reviews: length(reviews)}
  end

  defp remove(tenant) do
    Tenancy.drop_schema!(tenant.id)
    Repo.query!("DELETE FROM login_directory WHERE tenant_id = $1", [tenant.id])
    Repo.query!("DELETE FROM tenants WHERE id = $1", [tenant.id])
  end

  defp ensure_server_admin do
    case Repo.query!("SELECT id FROM server_admins WHERE email = 'server-admin@demo.test'") do
      %{rows: [[id]]} ->
        %{id: id}

      _ ->
        id = uuid()
        now = DateTime.utc_now()

        Repo.insert_all("server_admins", [
          %{
            id: id,
            username: "server-admin",
            display_name: "Server Admin",
            email: "server-admin@demo.test",
            password_hash: ReviewRelay.Auth.Passwords.hash(password()),
            enabled: true,
            totp_enabled: false,
            created_at: now,
            updated_at: now
          }
        ])

        %{id: id}
    end
  end

  defp insert_user(tenant, username, name, email, role, now) do
    id = uuid()

    Repo.insert_all(
      "users",
      [
        %{
          id: id,
          username: username,
          display_name: name,
          email: email,
          password_hash: ReviewRelay.Auth.Passwords.hash(password()),
          role: role,
          access_all_apps: role != "viewer",
          enabled: true,
          totp_enabled: false,
          created_at: now,
          updated_at: now
        }
      ],
      prefix: Tenancy.prefix(tenant.id)
    )

    {:ok, _} = ReviewRelay.LoginDirectory.upsert(tenant.id, id, email, true)
    %{id: id}
  end

  defp insert_apps(prefix, now) do
    apps = [
      %{
        id: uuid(),
        name: "Wanderlust Maps",
        bundle_id: "at.reviewrelay.demo.maps",
        apple_id: "1600000001",
        primary_locale: "de-DE",
        support_email: "support@demo.test",
        support_url: "https://demo.test/help",
        tone: "freundlich",
        addressing: "du",
        response_max_chars: 1500,
        requires_admin_approval: false,
        auto_classify_reviews: true,
        sla_enabled: true,
        sla_low_hours: 12,
        sla_normal_hours: 48,
        last_polled_at: now
      },
      %{
        id: uuid(),
        name: "Budget Buddy",
        bundle_id: "at.reviewrelay.demo.budget",
        apple_id: "1600000002",
        primary_locale: "en-US",
        support_email: "help@demo.test",
        tone: "professional",
        addressing: "you",
        requires_admin_approval: true,
        auto_classify_reviews: true,
        sla_enabled: true,
        sla_low_hours: 4,
        sla_normal_hours: 24,
        last_polled_at: now
      },
      %{
        id: uuid(),
        name: "Fit Streak (Android)",
        bundle_id: nil,
        google_package_name: "at.reviewrelay.demo.fit",
        google_play_enabled: true,
        primary_locale: "de-DE",
        sla_enabled: false,
        google_last_polled_at: now
      }
    ]

    rows =
      Enum.map(apps, fn app ->
        Map.merge(
          %{
            enabled: true,
            requires_admin_approval: false,
            auto_classify_reviews: false,
            sla_enabled: false,
            sla_low_hours: 4,
            sla_normal_hours: 24,
            google_play_enabled: false,
            created_at: now,
            updated_at: now
          },
          app
        )
      end)

    Repo.insert_all("apps", rows, prefix: prefix)
    rows
  end

  @texts [
    {"de", 1, "Stürzt ständig ab", "Seit dem letzten Update stürzt die App beim Start ab. Bitte schnell beheben!"},
    {"de", 1, "Login geht nicht", "Ich kann mich nicht mehr anmelden, das Passwort wird immer abgelehnt."},
    {"de", 2, "Zu langsam", "Die Karten laden extrem langsam und der Akku ist sofort leer."},
    {"de", 2, "Abo zu teuer", "Das Abo ist viel zu teuer für die paar Funktionen. Ich kündige."},
    {"de", 3, "Ganz ok", "Funktioniert meistens, aber ein Offline-Modus wäre toll."},
    {"de", 4, "Gute App", "Sehr praktisch, ich wünsche mir noch einen Dark Mode."},
    {"de", 5, "Super!", "Beste App ihrer Art, vielen Dank an das Team!"},
    {"de", 5, "Top", "Alles läuft flüssig, der Support hat mir schnell geholfen."},
    {"en", 1, "Crashes on launch", "The app crashes every time I open it after the update. Please fix."},
    {"en", 2, "Sync broken", "My data does not sync between iPhone and iPad anymore."},
    {"en", 3, "Missing export", "Would be great if I could export my budget as CSV."},
    {"en", 4, "Nice", "Clean design, but please add widgets."},
    {"en", 5, "Love it", "Exactly what I needed to keep track of my spending."},
    {"es", 1, "No funciona", "La aplicación se cierra sola desde la última actualización."},
    {"fr", 2, "Trop de pubs", "Il y a beaucoup trop de publicités dans la version gratuite."}
  ]

  @statuses ~w(new new new notified draft_ready published published published ignored no_reply snoozed awaiting_approval pending_publish imported error)

  defp insert_reviews(prefix, apps, editor, now) do
    reviews =
      for i <- 1..201 do
        app = Enum.at(apps, rem(i, 3))
        {lang, rating, title, body} = Enum.at(@texts, rem(i * 7, length(@texts)))
        status = Enum.at(@statuses, rem(i * 5, length(@statuses)))
        created = DateTime.add(now, -(i * 3 * 3600 + rem(i * 37, 3600)), :second)
        google = app.google_play_enabled

        %{
          id: uuid(),
          app_id: app.id,
          apple_review_id: if(google, do: "google:demo-#{i}", else: "demo-#{i}"),
          source: if(google, do: "google_play", else: "app_store"),
          external_review_id: if(google, do: "demo-#{i}", else: nil),
          rating: rating,
          title: title,
          body: body,
          reviewer_nickname: "reviewer#{rem(i, 60)}",
          territory: Enum.at(~w(AUT DEU CHE USA GBR ESP FRA), rem(i, 7)),
          app_version: "3.#{rem(div(i, 40), 4)}.#{rem(i, 3)}",
          platform: if(google, do: "android", else: "ios"),
          detected_language: lang,
          spam_state: if(rem(i, 97) == 0, do: "spam", else: "clean"),
          status: status,
          snoozed_until: if(status == "snoozed", do: DateTime.add(now, 86_400, :second)),
          assigned_user_id: if(rem(i, 4) == 0, do: editor.id),
          assigned_at: if(rem(i, 4) == 0, do: now),
          edit_version: 0,
          apple_created_at: created,
          notification_generated_at: if(status != "imported", do: created),
          published_response_body:
            if(status in ["published", "pending_publish"], do: "Danke für dein Feedback! Wir kümmern uns darum."),
          published_response_state:
            if(status == "published", do: "PUBLISHED", else: if(status == "pending_publish", do: "PENDING_PUBLISH")),
          sla_due_at: if(app.sla_enabled, do: DateTime.add(created, if(rating <= 2, do: 12, else: 48) * 3600, :second)),
          error: if(status == "error", do: "Demo: store temporarily unavailable"),
          created_at: created,
          updated_at: created
        }
      end

    reviews |> Enum.chunk_every(100) |> Enum.each(&Repo.insert_all("reviews", &1, prefix: prefix))
    reviews
  end

  defp insert_work(prefix, reviews, admin, editor, now) do
    drafts =
      reviews
      |> Enum.filter(&(&1.status in ["draft_ready", "awaiting_approval", "published", "pending_publish"]))
      |> Enum.map(fn review ->
        status =
          case review.status do
            "awaiting_approval" -> "awaiting_approval"
            "draft_ready" -> "draft"
            _ -> "submitted"
          end

        %{
          id: uuid(),
          review_id: review.id,
          body:
            if(review.detected_language == "de",
              do: "Hallo! Danke für deine Rückmeldung. Wir haben das Problem an unser Team weitergegeben.",
              else: "Hi! Thanks for your feedback. We have passed the issue on to our team."
            ),
          status: status,
          version_number: 1,
          source: "ai_web",
          created_by_user_id: editor.id,
          approval_requested_by_user_id: if(status == "awaiting_approval", do: editor.id),
          approval_requested_at: if(status == "awaiting_approval", do: now),
          created_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all("review_drafts", drafts, prefix: prefix)

    notes =
      reviews
      |> Enum.take_every(9)
      |> Enum.take(22)
      |> Enum.map(fn review ->
        %{
          id: uuid(),
          review_id: review.id,
          user_id: Enum.random([admin.id, editor.id]),
          body: "@editor bitte prüfen – betrifft vermutlich Version #{review.app_version}.",
          created_at: now
        }
      end)

    Repo.insert_all("review_notes", notes, prefix: prefix)

    labels =
      from(l in "review_labels", select: {l.slug, l.id})
      |> Repo.all(prefix: prefix)
      |> Map.new()

    assignments =
      reviews
      |> Enum.with_index()
      |> Enum.flat_map(fn {review, i} ->
        slug =
          cond do
            review.body =~ ~r/abstürz|crash|cierra/i -> "crash"
            review.body =~ ~r/anmelden|login/i -> "login"
            review.body =~ ~r/langsam|slow|Akku/i -> "performance"
            review.body =~ ~r/Abo|teuer|publicit/i -> "pricing"
            review.body =~ ~r/wäre toll|wünsche|would be great|add widgets/i -> "feature-request"
            review.rating >= 5 -> "praise"
            true -> nil
          end

        if slug && labels[slug] && rem(i, 10) != 0,
          do: [%{id: uuid(), review_id: review.id, label_id: labels[slug], source: "ai", created_at: now}],
          else: []
      end)

    assignments |> Enum.chunk_every(100) |> Enum.each(&Repo.insert_all("review_label_assignments", &1, prefix: prefix))
  end

  defp insert_configuration(prefix, [maps, budget | _], admin, editor, now) do
    Repo.insert_all(
      "response_templates",
      [
        %{
          id: uuid(),
          app_id: nil,
          name: "Danke",
          kind: "text",
          body: "Danke für deine Bewertung, {{reviewer}}!",
          enabled: true,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: maps.id,
          name: "Absturz",
          kind: "ai_instruction",
          body: "Entschuldige dich kurz und verweise auf {{support_url}}.",
          enabled: true,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: budget.id,
          name: "Thanks",
          kind: "text",
          body: "Thanks for rating {{app}} with {{rating}} stars!",
          enabled: true,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: nil,
          name: "Support",
          kind: "text",
          body: "Bitte melde dich unter {{support_email}}.",
          enabled: false,
          created_at: now,
          updated_at: now
        }
      ],
      prefix: prefix
    )

    Repo.insert_all(
      "saved_review_views",
      [
        %{
          id: uuid(),
          user_id: admin.id,
          name: "Kritisch & offen",
          query_string: "scope=open&rating=1",
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          user_id: editor.id,
          name: "Mir zugewiesen",
          query_string: "scope=mine",
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          user_id: editor.id,
          name: "Abstürze",
          query_string: "scope=open&label=crash",
          created_at: now,
          updated_at: now
        }
      ],
      prefix: prefix
    )

    Repo.insert_all(
      "triage_rules",
      [
        %{
          id: uuid(),
          app_id: nil,
          name: "1★ dringend",
          enabled: true,
          priority_order: 10,
          max_rating: 1,
          priority: "urgent",
          route: "support",
          sla_hours: 4,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: maps.id,
          name: "Abstürze an Entwicklung",
          enabled: true,
          priority_order: 20,
          label_slug: "crash",
          priority: "high",
          route: "development",
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: nil,
          name: "Preisfragen an Support",
          enabled: true,
          priority_order: 30,
          label_slug: "pricing",
          priority: "normal",
          route: "support",
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: budget.id,
          name: "Lob automatisch",
          enabled: true,
          priority_order: 50,
          min_rating: 5,
          priority: "low",
          route: "general",
          created_at: now,
          updated_at: now
        }
      ],
      prefix: prefix
    )

    Repo.insert_all(
      "known_issues",
      [
        %{
          id: uuid(),
          app_id: maps.id,
          title: "Absturz beim Start (3.2)",
          description: "Crash nach Update auf 3.2.x",
          status: "in_progress",
          severity: "critical",
          affected_versions: "3.2.0,3.2.1",
          response_guidance: "Fix kommt mit 3.2.2.",
          verification_status: "not_checked",
          recurrence_count: 0,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: maps.id,
          title: "Hoher Akkuverbrauch",
          status: "investigating",
          severity: "warning",
          verification_status: "not_checked",
          recurrence_count: 0,
          created_at: now,
          updated_at: now
        },
        %{
          id: uuid(),
          app_id: budget.id,
          title: "Sync iPad",
          status: "fixed",
          severity: "warning",
          fixed_version: "3.1.0",
          verification_status: "monitoring",
          recurrence_count: 0,
          created_at: now,
          updated_at: now,
          resolved_at: now
        },
        %{
          id: uuid(),
          app_id: budget.id,
          title: "Login-Fehler",
          status: "investigating",
          severity: "critical",
          verification_status: "not_checked",
          recurrence_count: 0,
          created_at: now,
          updated_at: now
        }
      ],
      prefix: prefix
    )

    Repo.insert_all(
      "approval_policies",
      [
        %{
          id: uuid(),
          app_id: nil,
          name: "Kritische Bewertungen",
          enabled: true,
          priority_order: 10,
          max_rating: 2,
          author_role: "editor",
          require_admin: true,
          created_at: now,
          updated_at: now
        }
      ],
      prefix: prefix
    )
  end

  defp uuid, do: Ash.UUID.generate()
end
