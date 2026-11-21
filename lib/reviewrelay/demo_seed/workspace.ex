defmodule ReviewRelay.DemoSeed.Workspace do
  @moduledoc """
  Users, apps and workspace configuration of the demo seed. Base rows without a domain function are inserted
  directly; configuration with a domain function (guardrails, store metadata, watchlists, competitors, feedback
  sources and items, known issues, shared known issues, brand rules, release notes) goes through the areas' code
  with the demo admin as actor.
  """

  alias ReviewRelay.{Crypto, Repo, Tenancy}
  alias ReviewRelay.DemoSeed.{Content, Rand}
  alias ReviewRelay.DemoSeed.Reviews, as: R
  alias ReviewRelay.Intelligence.{FeedbackHub, ProductIntelligence, VocManagement}

  @day 86_400
  @hour 3_600

  # ------------------------------------------------------------------------------------------------ base

  @doc "Users, placeholder store connections and apps. Returns the context with `users`, `apps` and `actor`."
  def insert_base(ctx) do
    now = ctx.now
    tenant_created = R.ago(now, 118 * @day)

    R.set!(ctx, "users", ctx.users.admin.id,
      last_login_at: R.ago(now, 20 * 60),
      created_at: tenant_created,
      updated_at: tenant_created
    )

    editor =
      insert_user(ctx, "editor", "Eva Steiner", "editor@#{ctx.email_domain}", "editor", R.ago(now, 3 * @hour), 110)

    viewer =
      insert_user(ctx, "viewer", "Victor Huber", "viewer@#{ctx.email_domain}", "viewer", R.ago(now, 4 * @day), 100)

    users = %{admin: ctx.users.admin, editor: editor, viewer: viewer}

    {asc_id, gp_id} = insert_connections(ctx)
    apps = insert_apps(ctx, asc_id, gp_id)

    rows =
      for key <- [:pulse, :cook] do
        %{id: Ash.UUID.generate(), user_id: viewer.id, app_id: apps[key].id, created_at: R.ago(now, 100 * @day)}
      end

    Repo.insert_all("user_app_access", rows, prefix: ctx.prefix)

    audits = [
      audit(ctx, "user.created", "user", editor.id, :admin, 110, %{username: "editor", role: "editor"}),
      audit(ctx, "user.created", "user", viewer.id, :admin, 100, %{username: "viewer", role: "viewer"}),
      audit(ctx, "app.android_created", "app", apps.budget.id, :admin, 117, %{name: "Haushaltsbuch Plus"})
    ]

    R.insert_chunks(audits, %{ctx | users: users}, "audit_logs")

    ctx = %{ctx | users: users, apps: apps}
    Map.put(ctx, :actor, admin_actor(ctx))
  end

  defp insert_user(ctx, username, name, email, role, last_login, days) do
    id = Ash.UUID.generate()
    created = R.ago(ctx.now, days * @day)

    Repo.insert_all(
      "users",
      [
        %{
          id: id,
          username: username,
          display_name: name,
          email: email,
          password_hash: ReviewRelay.Auth.Passwords.hash(ctx.password),
          role: role,
          access_all_apps: role != "viewer",
          enabled: true,
          totp_enabled: false,
          last_login_at: last_login,
          created_at: created,
          updated_at: created
        }
      ],
      prefix: ctx.prefix
    )

    {:ok, _} = ReviewRelay.LoginDirectory.upsert(ctx.tenant_id, id, email, true)
    %{id: id, username: username}
  end

  defp admin_actor(ctx) do
    user = Ash.get!(ReviewRelay.Accounts.User, ctx.users.admin.id, Tenancy.system_opts(ctx.tenant_id))
    ReviewRelay.Auth.Access.actor_for_user(ctx.tenant, user)
  end

  defp insert_connections(ctx) do
    at = R.ago(ctx.now, 117 * @day)
    asc_id = Ash.UUID.generate()
    gp_id = Ash.UUID.generate()
    error = "Demo-Verbindung: deaktiviert, keine echten Zugangsdaten hinterlegt."

    Repo.insert_all(
      "app_store_connections",
      [
        %{
          id: asc_id,
          name: "Demo App Store Connect (Platzhalter)",
          key_type: "team",
          issuer_id: "00000000-0000-4000-8000-000000000000",
          key_id: "DEMO000000",
          private_key_encrypted: Crypto.encrypt_secret(ctx.tenant_id, "DEMO PLACEHOLDER - not a real key"),
          enabled: false,
          last_error: error,
          created_at: at,
          updated_at: at
        }
      ],
      prefix: ctx.prefix
    )

    account = Jason.encode!(%{type: "service_account", client_email: "demo@demo.test", private_key: "DEMO PLACEHOLDER"})

    Repo.insert_all(
      "google_play_connections",
      [
        %{
          id: gp_id,
          name: "Demo Google Play (Platzhalter)",
          service_account_encrypted: Crypto.encrypt_secret(ctx.tenant_id, account),
          enabled: false,
          last_error: error,
          created_at: at,
          updated_at: at
        }
      ],
      prefix: ctx.prefix
    )

    {asc_id, gp_id}
  end

  defp insert_apps(ctx, asc_id, gp_id) do
    now = ctx.now

    rows =
      Enum.map(Content.apps(), fn app ->
        ios = "IOS" in app.platforms
        android = "ANDROID" in app.platforms

        %{
          id: Ash.UUID.generate(),
          connection_id: if(ios, do: asc_id),
          apple_id: if(ios, do: app.apple_id),
          name: app.name,
          bundle_id: if(ios, do: app.bundle_id),
          primary_locale: app.primary_locale,
          enabled: true,
          support_email: app.support_email,
          support_url: "https://#{app.key}.demo.test/hilfe",
          tone: app.tone,
          addressing: app.addressing,
          known_issues: app.known_issues,
          allowed_claims: if(app.key == :pulse, do: "Offline-Training, Apple-Watch-App, Trainingspläne"),
          forbidden_claims: if(app.key == :pulse, do: "medizinische Diagnosen, Heilversprechen"),
          response_max_chars: 1500,
          requires_admin_approval: app.requires_admin_approval,
          auto_classify_reviews: true,
          sla_enabled: app.sla_enabled,
          sla_low_hours: app.sla_low,
          sla_normal_hours: app.sla_normal,
          google_play_connection_id: if(android, do: gp_id),
          google_package_name: if(android, do: app.package_name),
          google_play_enabled: android,
          google_last_polled_at: if(android, do: R.ago(now, 6 * 60)),
          last_polled_at: if(ios, do: R.ago(now, 4 * 60)),
          created_at: R.ago(now, 117 * @day),
          updated_at: R.ago(now, @day)
        }
        |> Map.put(:key, app.key)
      end)

    Repo.insert_all("apps", Enum.map(rows, &Map.delete(&1, :key)), prefix: ctx.prefix)
    Map.new(rows, &{&1.key, &1})
  end

  # ------------------------------------------------------------------------------------------------ configuration

  @doc """
  Configuration rows and domain-level setup (after the reviews exist, before the processing pass). Returns the
  context with `known_issues` (`%{watch, bank, list, login}` ids) and `feedback_items` (`[{id, link}]`).
  """
  def insert_configuration(ctx) do
    insert_templates_views_rules(ctx)
    insert_ai_rows(ctx)
    insert_preferences_and_webhook(ctx)
    insert_release_notes(ctx)
    insert_competitors(ctx)
    configure_apps(ctx)
    known_issues = insert_known_issues(ctx)
    ctx = Map.merge(ctx, %{known_issues: known_issues, feedback_items: insert_feedback(ctx)})
    # Synthetic sales, engagement, ASO listings and insights (no outbound traffic): see docs/inventory/sales.md.
    :ok = ReviewRelay.Sales.DemoData.seed(ctx)
    # Synthetic product analytics (installations, sessions, events, feature states): docs/PRODUCT_ANALYTICS.md.
    :ok = ReviewRelay.ProductAnalytics.DemoData.seed(ctx)
    ctx
  end

  defp insert_templates_views_rules(ctx) do
    %{pulse: pulse, budget: budget, cook: cook} = ctx.apps
    t = fn days -> R.ago(ctx.now, days * @day) end

    templates = [
      {nil, "Danke für 5 Sterne", "text",
       "Vielen Dank für die tolle Bewertung! Es freut uns sehr, dass dir {{app}} gefällt.", 90},
      {nil, "Bekannter Fehler", "text",
       "Danke für deine Rückmeldung! Das Problem ist uns bekannt und ein Fix ist bereits in Arbeit. Bitte halte die App aktuell.",
       80},
      {budget.id, "Bank-Sync Hilfe", "text",
       "Vielen Dank für Ihre Nachricht. Bitte trennen Sie die Bankverbindung unter Einstellungen › Konten und verbinden Sie sie erneut. Hilft das nicht, schreiben Sie uns an {{support_email}}.",
       60},
      {nil, "Empathisch bei Preis-Kritik", "ai_instruction",
       "Zeige Verständnis für die Preis-Kritik, erkläre kurz den Mehrwert von Premium, verspreche keine Rückerstattung und verweise auf reportaproblem.apple.com.",
       70},
      {cook.id, "Thanks (English)", "text", "Thanks for rating {{app}} with {{rating}} stars, {{reviewer}}!", 45}
    ]

    rows =
      Enum.map(templates, fn {app_id, name, kind, body, days} ->
        %{
          id: uid(),
          app_id: app_id,
          name: name,
          kind: kind,
          body: body,
          enabled: true,
          created_at: t.(days),
          updated_at: t.(days)
        }
      end)

    Repo.insert_all("response_templates", rows, prefix: ctx.prefix)

    crash_label = ctx.labels["crash"]

    views = [
      {:admin, "Kritisch & unzugewiesen", "scope=unassigned&rating=1", 30},
      {:admin, "Pulse Fitness · Abstürze", "app=#{pulse.id}&label=#{crash_label}", 10},
      {:editor, "Meine offenen", "scope=mine", 40},
      {:editor, "Freigabe offen", "scope=open&status=awaiting_approval", 12}
    ]

    Repo.insert_all(
      "saved_review_views",
      Enum.map(views, fn {user, name, query, days} ->
        %{
          id: uid(),
          user_id: ctx.users[user].id,
          name: name,
          query_string: query,
          created_at: t.(days),
          updated_at: t.(days)
        }
      end),
      prefix: ctx.prefix
    )

    rules = [
      %{
        name: "1★ → dringend (Support)",
        priority_order: 10,
        max_rating: 1,
        priority: "urgent",
        route: "support",
        sla_hours: 4
      },
      %{
        name: "Abstürze → Entwicklung",
        priority_order: 20,
        label_slug: "crash",
        priority: "high",
        route: "development"
      },
      %{
        name: "Login-Probleme → Support",
        priority_order: 30,
        label_slug: "login",
        priority: "high",
        route: "support",
        assign_user_id: ctx.users.editor.id
      },
      %{
        name: "Feature-Wünsche → Produkt",
        priority_order: 50,
        label_slug: "feature-request",
        priority: "low",
        route: "general"
      },
      %{
        name: "Preisfragen Haushaltsbuch",
        app_id: budget.id,
        priority_order: 60,
        label_slug: "pricing",
        priority: "normal",
        route: "support"
      }
    ]

    Repo.insert_all(
      "triage_rules",
      Enum.map(rules, fn rule ->
        Map.merge(
          %{
            id: uid(),
            app_id: nil,
            enabled: true,
            min_rating: nil,
            max_rating: nil,
            label_slug: nil,
            assign_user_id: nil,
            sla_hours: nil,
            created_at: t.(75),
            updated_at: t.(20)
          },
          rule
        )
      end),
      prefix: ctx.prefix
    )

    Repo.insert_all(
      "approval_policies",
      [
        %{
          id: uid(),
          app_id: nil,
          name: "1–2★ Antworten von Editoren freigeben",
          enabled: true,
          priority_order: 10,
          max_rating: 2,
          author_role: "editor",
          require_admin: true,
          created_at: t.(70),
          updated_at: t.(70)
        },
        %{
          id: uid(),
          app_id: cook.id,
          name: "Blockierende Qualitätsprüfung",
          enabled: true,
          priority_order: 20,
          quality_status: "block",
          require_admin: true,
          created_at: t.(40),
          updated_at: t.(40)
        }
      ],
      prefix: ctx.prefix
    )

    Repo.insert_all(
      "onboarding_flags",
      [%{id: uid(), user_id: nil, flag: "dismissed", actor_user_id: ctx.users.admin.id, created_at: t.(110)}],
      prefix: ctx.prefix
    )
  end

  defp insert_ai_rows(ctx) do
    %{pulse: pulse, budget: budget, cook: cook} = ctx.apps

    Repo.insert_all(
      "ai_privacy_settings",
      [
        %{
          id: 1,
          enabled: true,
          redact_email: true,
          redact_phone: true,
          redact_order_ids: true,
          redact_account_ids: true,
          custom_patterns: "KD-\\d{6}",
          updated_at: R.ago(ctx.now, 60 * @day)
        }
      ],
      prefix: ctx.prefix
    )

    rules = [
      {pulse.id, "preferred_term", "Training", "Workout", nil},
      {pulse.id, "forbidden_term", "garantiert", nil, nil},
      {pulse.id, "tone_rule", nil, nil, "Motivierend, per Du, maximal ein Emoji."},
      {budget.id, "required_phrase", "Ihr Haushaltsbuch-Team", nil, nil},
      {budget.id, "fact_rule", nil, nil, "Bankdaten werden nur lokal und verschlüsselt gespeichert."},
      {cook.id, "preferred_term", "Rezept", "Rezeptidee", nil}
    ]

    Repo.insert_all(
      "brand_rules",
      Enum.map(rules, fn {app_id, kind, source, replacement, instruction} ->
        at = R.ago(ctx.now, Rand.int(20, 80) * @day)

        %{
          id: uid(),
          app_id: app_id,
          kind: kind,
          source_text: source,
          replacement_text: replacement,
          instruction: instruction,
          enabled: true,
          created_at: at,
          updated_at: at
        }
      end),
      prefix: ctx.prefix
    )

    suggestions = [
      {pulse.id, "greeting",
       "Antworten mit „Hey“ statt „Hallo“ beginnen – so schreibt das Team in 70 % der veröffentlichten Antworten.", 14,
       "pending"},
      {cook.id, "sign_off", "Grußformel „Guten Appetit, dein Kochbuch-Team“ verwenden.", 9, "accepted"},
      {budget.id, "formality", "Konsequent „Sie“ verwenden; drei Entwürfe wechselten zu „du“.", 3, "rejected"}
    ]

    Repo.insert_all(
      "response_style_suggestions",
      Enum.map(suggestions, fn {app_id, key, text, count, status} ->
        at = R.ago(ctx.now, Rand.int(2, 20) * @day)

        %{
          id: uid(),
          app_id: app_id,
          key: "demo_" <> key,
          suggestion: text,
          evidence_count: count,
          status: status,
          examples_json: "[]",
          created_at: at,
          updated_at: at,
          decided_at: if(status != "pending", do: at)
        }
      end),
      prefix: ctx.prefix
    )

    insert_ai_usage(ctx)
  end

  @operations [
    {"draft", "gpt-5.6-luna", 900, 260, 40},
    {"draft_revision", "gpt-5.6-luna", 1100, 240, 12},
    {"classification", "gpt-5.4-mini", 420, 60, 30},
    {"translation", "gpt-5.4-mini", 380, 160, 10},
    {"review_enrichment", "gpt-5.4-nano", 520, 90, 20},
    {"quality_gate", "gpt-5.4-mini", 760, 120, 14},
    {"insights_analyst", "gpt-5.5", 3200, 900, 4}
  ]

  defp insert_ai_usage(ctx) do
    prices = %{
      "gpt-5.6-luna" => {1.25, 10.0},
      "gpt-5.5" => {1.25, 10.0},
      "gpt-5.4-mini" => {0.25, 2.0},
      "gpt-5.4-nano" => {0.05, 0.4}
    }

    reviews = Enum.filter(ctx.reviews, &(&1.status != "imported"))

    rows =
      for {operation, model, input, output, count} <- @operations, _ <- 1..count do
        review = Rand.pick(reviews)
        input_tokens = round(input * (0.6 + Rand.float() * 0.8))
        output_tokens = round(output * (0.6 + Rand.float() * 0.8))
        {in_price, out_price} = Map.fetch!(prices, model)

        %{
          id: uid(),
          user_id: ctx.users[Rand.pick([:admin, :editor, :editor])].id,
          app_id: review.app_id,
          review_id: if(operation != "insights_analyst", do: review.id),
          operation: operation,
          model: model,
          input_tokens: input_tokens,
          output_tokens: output_tokens,
          total_tokens: input_tokens + output_tokens,
          estimated_cost_usd: input_tokens / 1_000_000 * in_price + output_tokens / 1_000_000 * out_price,
          created_at: R.ago(ctx.now, Rand.float() * 30 * @day)
        }
      end

    R.insert_chunks(rows, ctx, "ai_usage")
  end

  defp insert_preferences_and_webhook(ctx) do
    at = R.ago(ctx.now, 90 * @day)

    prefs = [
      %{user_id: ctx.users.admin.id, email_digest_enabled: true, digest_hour: 8, new_review_max_rating: 3},
      %{user_id: ctx.users.editor.id, quiet_hours_enabled: true, new_review_max_rating: 5}
    ]

    Repo.insert_all(
      "notification_preferences",
      Enum.map(prefs, &Map.merge(%{id: uid(), created_at: at, updated_at: at}, &1)),
      prefix: ctx.prefix
    )

    Repo.insert_all(
      "webhook_endpoints",
      [
        %{
          id: uid(),
          app_id: nil,
          name: "Beispiel: Ticketsystem (deaktiviert)",
          url_encrypted: Crypto.encrypt_secret(ctx.tenant_id, "https://hooks.example.com/reviewrelay"),
          secret_encrypted: Crypto.encrypt_secret(ctx.tenant_id, Base.url_encode64(:crypto.strong_rand_bytes(24))),
          events_json: Jason.encode!(["review.created", "review.published", "incident.opened"]),
          enabled: false,
          failure_count: 0,
          created_at: at,
          updated_at: at
        }
      ],
      prefix: ctx.prefix
    )
  end

  defp insert_release_notes(ctx) do
    notes = [
      {:pulse, "app_store", "IOS", "3.9.0", 58, "Neuer Trainingsplan-Editor, schnellere Synchronisierung."},
      {:pulse, "app_store", "IOS", "3.9.1", 30, "Fehlerbehebungen: schnellerer App-Start."},
      {:pulse, "app_store", "IOS", "4.0.0", 11,
       "Komplett neues Design, Apple-Watch-App mit Live-Workouts, Intervalltraining."},
      {:budget, "google_play", "ANDROID", "2.15.0", 50, "Neue Bankanbindung über PSD2-Schnittstelle."},
      {:budget, "google_play", "ANDROID", "2.15.3", 20, "Stabilität der Bank-Synchronisierung verbessert."},
      {:cook, "app_store", "IOS", "5.2.0", 40, "Einkaufsliste synchronisiert zuverlässig zwischen Geräten."},
      {:cook, "google_play", "ANDROID", "5.2.1", 6, "Neuer Login mit Google, kleinere Fehlerbehebungen."}
    ]

    for {key, source, platform, version, days, text} <- notes do
      ReviewRelay.Reviews.ReleaseNotes.upsert(ctx.tenant_id, %{
        app_id: ctx.apps[key].id,
        source: source,
        platform: platform,
        version: version,
        version_code:
          if(source == "google_play", do: to_string(10_000 + String.to_integer(String.replace(version, ".", "")))),
        locale: "de-DE",
        notes: text,
        released_at: R.ago(ctx.now, days * @day),
        synced_at: R.ago(ctx.now, 2 * @hour)
      })
    end
  end

  @competitor_texts [
    {5, "Super Lauf-App", "Funktioniert top mit meiner Uhr."},
    {2, "Zu viele Abos", "Fast alles kostet extra."},
    {4, "Gut", "Gute Pläne, aber kein Dark Mode."},
    {1, "Sync kaputt", "Meine Workouts verschwinden ständig."},
    {3, "Okay", "Solide, aber der Akkuverbrauch ist hoch."},
    {5, "Love it", "Best tracker I have used."},
    {2, "Crashes", "Crashes when I start a run with GPS."}
  ]

  defp insert_competitors(ctx) do
    competitors = [{"RunTrack Pro", "6450009901", "de"}, {"FitBuddy", "6450009902", "us"}]

    for {name, apple_id, country} <- competitors do
      {:ok, id} =
        FeedbackHub.save_competitor(ctx.tenant_id, %{name: name, apple_id: apple_id, country: country}, ctx.actor)

      R.set!(ctx, "competitor_apps", id, last_polled_at: R.ago(ctx.now, 40 * 60))

      rows =
        for i <- 1..14 do
          {rating, title, body} = Rand.pick(@competitor_texts)

          %{
            id: uid(),
            competitor_id: id,
            external_id: "demo-#{apple_id}-#{i}",
            rating: rating,
            title: title,
            body: body,
            reviewer: Rand.pick(Content.nicknames()),
            territory: String.upcase(country),
            source_created_at: R.ago(ctx.now, Rand.float() * 45 * @day),
            created_at: R.ago(ctx.now, Rand.float() * 2 * @day)
          }
        end

      R.insert_chunks(rows, ctx, "competitor_reviews")
    end
  end

  defp configure_apps(ctx) do
    %{pulse: pulse, budget: budget, cook: cook} = ctx.apps
    actor = ctx.actor

    R.ok!(
      VocManagement.save_guardrails(
        ctx.tenant_id,
        %{app_id: pulse.id, medical_claims: true, custom_rules: "Keine Trainingspläne für Verletzungen empfehlen."},
        actor
      )
    )

    R.ok!(VocManagement.save_guardrails(ctx.tenant_id, %{app_id: budget.id}, actor))
    R.ok!(VocManagement.save_guardrails(ctx.tenant_id, %{app_id: cook.id, guarantee_promises: false}, actor))

    VocManagement.save_metadata(
      ctx.tenant_id,
      %{
        app_id: pulse.id,
        store_claims: "Offline-Training, Apple-Watch-App, Trainingspläne, Intervalltraining",
        expected_capabilities: "Dark Mode, Apple Health",
        unsupported_capabilities: "Android-App"
      },
      actor
    )

    R.ok!(
      VocManagement.save_watchlist(
        ctx.tenant_id,
        %{
          app_id: pulse.id,
          version: "4.0.0",
          topic: "Apple Watch & Workout-Start",
          keywords: ["watch", "absturz", "crash", "workout"],
          severity: "critical",
          active: true
        },
        actor
      )
    )

    R.ok!(
      VocManagement.save_watchlist(
        ctx.tenant_id,
        %{
          app_id: cook.id,
          version: "5.2.1",
          topic: "Neuer Google-Login",
          keywords: ["login", "anmelden", "google"],
          severity: "warning",
          active: true
        },
        actor
      )
    )

    :ok
  end

  defp insert_known_issues(ctx) do
    %{pulse: pulse, budget: budget, cook: cook} = ctx.apps
    t = ctx.tenant_id

    {:ok, watch} =
      ProductIntelligence.create_known_issue(
        t,
        %{
          app_id: pulse.id,
          title: "Apple-Watch-Synchronisation bricht nach watchOS-Update ab",
          description:
            "Nach dem Update auf watchOS 11.1 werden Workouts nicht mehr zuverlässig an das iPhone übertragen.",
          status: "investigating",
          severity: "warning",
          affected_versions: "3.9.1, 4.0.0",
          response_guidance: "Bekanntes Problem bestätigen, Workaround: Watch-App neu koppeln. Kein Datum versprechen."
        },
        ctx.actor
      )

    {:ok, bank} =
      ProductIntelligence.create_known_issue(
        t,
        %{
          app_id: budget.id,
          title: "Bank-Synchronisierung mit einzelnen Sparkassen schlägt fehl",
          description:
            "Seit einer API-Änderung des Bankdienstleisters bricht die tägliche Synchronisierung bei einigen Instituten ab.",
          status: "in_progress",
          severity: "critical",
          affected_versions: "2.15.0, 2.15.3",
          response_guidance:
            "Entschuldigen, auf Fix in Arbeit hinweisen, manuelles Neu-Verbinden als Workaround nennen."
        },
        ctx.actor
      )

    {:ok, list} =
      ProductIntelligence.create_known_issue(
        t,
        %{
          app_id: cook.id,
          title: "Einkaufsliste wird nicht zwischen Geräten synchronisiert",
          description: "Änderungen an der Einkaufsliste erschienen nicht auf anderen Geräten.",
          status: "fixed",
          severity: "warning",
          affected_versions: "5.1.0",
          fixed_version: "5.2.0",
          response_guidance: "Auf Version 5.2.0 verweisen, dort ist der Fehler behoben."
        },
        ctx.actor
      )

    {:ok, login} =
      ProductIntelligence.create_known_issue(
        t,
        %{
          app_id: cook.id,
          title: "Anmeldung über Google-Konto schlägt sporadisch fehl",
          description: "Betrifft Kochbuch Pro und Pulse Fitness, die denselben Login-Dienst nutzen.",
          status: "investigating",
          severity: "warning",
          affected_versions: "5.2.1",
          response_guidance: "Workaround: Anmeldung per E-Mail-Link. Fix im Login-Dienst ist in Arbeit."
        },
        ctx.actor
      )

    # Shared across apps (known issue app links).
    R.ok!(VocManagement.link_known_issue(t, login, pulse.id, ctx.actor))

    times = [{watch, 25, 3, nil}, {bank, 40, 2, nil}, {list, 70, 30, 38}, {login, 5, 1, nil}]

    for {id, created, updated, resolved} <- times do
      fields =
        [created_at: naive_days(ctx, created), updated_at: naive_days(ctx, updated)] ++
          if(resolved,
            do: [
              resolved_at: naive_days(ctx, resolved),
              verification_status: "verified",
              verification_checked_at: naive_days(ctx, 10)
            ],
            else: []
          )

      R.set!(ctx, "known_issues", id, fields)
    end

    links =
      for {issue, app_key, topic, limit} <- [
            {bank, :budget, "sync", 6},
            {list, :cook, "sync", 4},
            {login, :cook, "login", 4}
          ],
          review <-
            ctx.reviews
            |> Enum.filter(&(&1.app_key == app_key and &1.topic == topic))
            |> Enum.sort_by(&(not &1.published))
            |> Enum.take(limit) do
        %{
          id: uid(),
          known_issue_id: issue,
          review_id: review.id,
          source: "manual",
          created_at: R.earlier(DateTime.add(review.created_at, 6 * @hour, :second), ctx.now)
        }
      end

    R.insert_chunks(links, ctx, "known_issue_reviews")
    %{watch: watch, bank: bank, list: list, login: login}
  end

  defp insert_feedback(ctx) do
    %{pulse: pulse, cook: cook} = ctx.apps
    t = ctx.tenant_id

    {:ok, support} =
      FeedbackHub.save_feedback_source(
        t,
        %{app_id: pulse.id, name: "Support-Postfach", kind: "support", enabled: true},
        ctx.actor
      )

    {:ok, beta} =
      FeedbackHub.save_feedback_source(
        t,
        %{app_id: cook.id, name: "TestFlight Beta", kind: "testflight", enabled: true},
        ctx.actor
      )

    {:ok, web} =
      FeedbackHub.save_feedback_source(
        t,
        %{app_id: nil, name: "Website-Kontaktformular", kind: "website", enabled: true},
        ctx.actor
      )

    entries = [
      {support, nil, "Workout bricht ab",
       "Seit dem Update auf 4.0.0 bricht jedes Workout nach ca. 5 Minuten ab, wenn die Watch verbunden ist.", nil,
       "m.weber@example.org", "4.0.0", nil, :watch, 1.2},
      {support, nil, "Rechnung für Premium", "Ich brauche eine Rechnung mit Firmenadresse für mein Premium-Abo.", nil,
       "buchhaltung@example.org", nil, "resolved", nil, 12},
      {support, nil, "Dark Mode?", "Gibt es Pläne für einen dunklen Modus? Ich trainiere oft abends.", nil,
       "nora@example.org", nil, nil, :feature, 8},
      {support, nil, "Daten exportieren", "Wie kann ich meine Trainingsdaten exportieren? CSV wäre ideal.", nil,
       "coach.k@example.org", nil, "triaged", nil, 20},
      {beta, nil, "Beta 5.3.0 – Timer", "Der neue Koch-Timer klingelt nicht, wenn das iPhone gesperrt ist.", 3,
       "Beta-Tester 17", "5.3.0 (812)", nil, nil, 2},
      {beta, nil, "Beta 5.3.0 – Einkaufsliste", "Einkaufsliste synchronisiert jetzt zuverlässig, super!", 5,
       "Beta-Tester 4", "5.3.0 (812)", nil, :list, 4},
      {beta, nil, "Crash beim Rezept-Import", "Import von Rezept-Links stürzt in Beta 5.3.0 reproduzierbar ab.", 2,
       "Beta-Tester 9", "5.3.0 (809)", nil, nil, 6},
      {web, :budget, "Bankverbindung", "Meine Sparkasse lässt sich seit Tagen nicht mehr synchronisieren.", nil,
       "web-formular", nil, nil, :bank, 3},
      {web, :budget, "Lob", "Danke für die tolle App, nutze sie seit Jahren!", nil, "web-formular", nil, "resolved",
       nil, 15},
      {web, :cook, "Partnerschaft", "Wir sind ein Lebensmittel-Start-up und würden gerne kooperieren.", nil,
       "partner@example.org", nil, "ignored", nil, 25},
      {web, nil, "Datenschutzanfrage", "Bitte um Auskunft nach Art. 15 DSGVO über meine gespeicherten Daten.", nil,
       "web-formular", nil, "triaged", nil, 5},
      {web, :pulse, "Apple Health", "Wird es eine Apple-Health-Anbindung geben?", nil, "web-formular", nil, nil, nil,
       0.6}
    ]

    Enum.map(entries, fn {source, app_key, title, body, rating, author, version, status, link, age} ->
      {:ok, id} =
        FeedbackHub.add_manual_feedback(
          t,
          %{
            source_id: source,
            app_id: app_key && ctx.apps[app_key].id,
            title: title,
            body: body,
            rating: rating,
            author: author,
            version: version
          },
          ctx.actor
        )

      at = R.ago(ctx.now, age * @day)
      R.set!(ctx, "feedback_items", id, source_created_at: at, created_at: at, updated_at: at)

      if status, do: R.ok!(FeedbackHub.set_feedback_status(t, id, status, ctx.actor))
      {id, link}
    end)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp audit(ctx, event, entity_type, entity_id, user, days, detail) do
    %{
      id: uid(),
      event: event,
      entity_type: entity_type,
      entity_id: entity_id,
      detail: Jason.encode!(Map.put(detail, :demoSeed, true)),
      actor: "web:#{user}@#{ctx.email_domain}",
      user_id: ctx.users[user].id,
      created_at: R.ago(ctx.now, days * @day)
    }
  end

  defp naive_days(ctx, days), do: R.ago(ctx.now, days * @day)
  defp uid, do: Ash.UUID.generate()
end
