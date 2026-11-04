defmodule ReviewRelay.DemoSeed do
  @moduledoc """
  Demo data for local evaluation, the end-to-end check and the public demo (`ReviewRelay.DemoMode`). Replaces
  `npm run demo:seed` (`src/scripts/demo-seed.ts`); there is no import of Node.js data, see PORTING.md.

  Accounts (all with `password/0`: DEMO_PASSWORD or the documented local default; the password is never logged):

  | account | role |
  |---|---|
  | `server-admin@demo.test` | server administrator (`/server/login`) |
  | `admin@demo.test` | admin of "Demo Workspace" (slug `demo`) |
  | `editor@demo.test` | editor |
  | `viewer@demo.test` | viewer (Pulse Fitness and Kochbuch Pro only) |

  Content (all dates relative to now, so the demo always looks current):

  * three apps (Pulse Fitness iOS, Haushaltsbuch Plus Android, Kochbuch Pro iOS + Android) with disabled
    placeholder store connections (never contacted) and version histories;
  * about 200 reviews in German, English, Spanish and French over the last 90 days (planted crash/login/sync
    clusters, spam, rating-only reviews) in every work status, with assignments, SLA times, snoozes, labels, drafts
    in every status (approvals with quality-gate results), notes with @mentions, escalations, edited reviews,
    translations, inbox actions and publish attempts (`ReviewRelay.DemoSeed.Reviews`);
  * workspace configuration: templates, saved views, triage rules, approval policies, brand rules, guardrails,
    store metadata, watchlists, release notes, notification preferences, AI privacy settings, a disabled example
    webhook endpoint, competitors with reviews, feedback sources and items, known issues (one shared across apps),
    AI usage for the cost dashboard and style suggestions (`ReviewRelay.DemoSeed.Workspace`);
  * derived data computed by the real processing pass (`ReviewRelay.Workers.Processing.run/2` with every clock):
    triage, incidents with intelligence, feature requests with demand, release risk/gates, insight reports,
    knowledge graph, executive briefs, board packs, app health; then product decisions (incident promoted to a
    known issue, outage mode, roadmap, follow-up campaign, evidence pack, support hand-off, in-app notifications,
    audit activity) through the areas' domain functions (`ReviewRelay.DemoSeed.Derived`), a second pass, and a
    disabled example status source with events plus anomaly signals.

  OpenAI is not configured: AI-dependent results (translations, AI usage, style suggestions) are stored as
  plausible results. No external calls are made.
  """

  import Ecto.Query, only: [from: 2]

  alias ReviewRelay.DemoSeed.{Derived, Rand, Reviews, Workspace}
  alias ReviewRelay.{Repo, Tenancy}

  @default_password "ReviewRelay-Demo-2026"
  @slug "demo"

  @doc "Password of every demo account (DEMO_PASSWORD or the local default)."
  def password, do: System.get_env("DEMO_PASSWORD") || @default_password

  @doc "Slug of the demo tenant."
  def slug, do: @slug

  @doc "True when the demo tenant exists."
  def exists?, do: match?({:ok, %{}}, ReviewRelay.Tenants.get_by_slug(@slug))

  @doc """
  Seeds the demo data. Options:

    * `force: true` replaces an existing tenant with the same slug (otherwise an existing tenant raises);
    * `slug:` (default `demo`), `email_domain:` (default `demo.test`, the accounts are `admin@`, `editor@` and
      `viewer@` that domain) and `password:` (default `password/0`) – the per-visitor sandboxes of
      `ReviewRelay.DemoMode.Sandbox` pass their own slug, domain and a random password;
    * `server_admin: false` skips the server demo account (sandboxes).

  Returns `%{tenant:, apps:, reviews:, counts:}`.
  """
  def run(opts \\ []) do
    slug = opts[:slug] || @slug
    email_domain = opts[:email_domain] || "demo.test"
    password = opts[:password] || password()

    case ReviewRelay.Tenants.get_by_slug(slug) do
      {:ok, %{} = tenant} ->
        if opts[:force], do: remove(tenant), else: raise("demo tenant exists; use --force to replace it")

      _ ->
        :ok
    end

    Rand.seed!()
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    server_admin = if opts[:server_admin] != false, do: ensure_server_admin(now)

    {:ok, %{tenant: tenant, admin: admin}} =
      ReviewRelay.Tenants.create(
        %{
          name: "Demo Workspace",
          slug: slug,
          admin_display_name: "Alex Berger",
          admin_email: "admin@" <> email_domain,
          admin_password: password,
          admin_password_confirm: password
        },
        server_admin_id: server_admin && server_admin.id
      )

    ctx = tenant |> base_context(admin, now) |> Map.merge(%{email_domain: email_domain, password: password})
    ctx = Workspace.insert_base(ctx)
    reviews = ctx |> Reviews.generate() |> then(&Reviews.insert(ctx, &1))
    ctx = ctx |> Map.put(:reviews, reviews) |> Workspace.insert_configuration()

    process(tenant)
    Derived.run(ctx)
    process(tenant)
    Derived.finish(ctx)

    %{tenant: tenant, apps: map_size(ctx.apps), reviews: length(reviews), counts: counts(tenant.id)}
  end

  @counted ~w(apps users reviews review_drafts review_notes review_label_assignments review_triage_state
    review_escalations review_revisions review_translations quality_gate_results known_issues known_issue_app_links
    incidents incident_reviews incident_intelligence feature_requests feedback_sources feedback_items feedback_links
    competitor_apps competitor_reviews followup_campaigns release_watchlists outage_modes policy_guardrails
    release_notes release_risk_scores release_gates notifications audit_logs insight_reports knowledge_nodes
    knowledge_edges executive_briefs board_packs app_health_scores ai_usage brand_rules response_style_suggestions
    webhook_endpoints support_handoffs evidence_packs saved_review_views response_templates triage_rules
    triage_rule_applications product_decisions sales_sources sales_products sales_facts sales_daily sales_engagement
    sales_finance_lines sales_subscription_events sales_subscription_states sales_insights sales_alert_rules sales_reports
    aso_listings aso_listing_snapshots aso_analyses aso_suggestions aso_keyword_ideas)

  @doc "Row counts of the main demo tables (for the mix task and tests)."
  def counts(tenant_id) do
    prefix = Tenancy.prefix(tenant_id)
    Map.new(@counted, fn table -> {table, Repo.aggregate(from(r in table, select: 1), :count, prefix: prefix)} end)
  end

  # Runs the real processing pass with every clock due, except steps that leave the server (external backup,
  # restore drill, competitor/feedback polls) — the same pass the worker runs every 60 s.
  defp process(tenant) do
    clocks =
      ReviewRelay.Workers.Scheduler.clock_intervals()
      |> Map.new(fn {k, _} -> {k, true} end)
      |> Map.drop([:external_backup, :restore_check, :restore_test, :telemetry, :collaboration])

    ReviewRelay.Workers.Processing.run(tenant, Map.put(clocks, :hourly, false))
    ReviewRelay.Insights.Processing.run_tenant(tenant.id, %{hourly: true})
  end

  defp base_context(tenant, admin, now) do
    prefix = Tenancy.prefix(tenant.id)

    labels =
      from(l in "review_labels", select: {l.slug, l.id})
      |> Repo.all(prefix: prefix)
      |> Map.new()

    %{
      tenant: tenant,
      tenant_id: tenant.id,
      prefix: prefix,
      now: now,
      labels: labels,
      users: %{admin: %{id: admin.id, username: "admin"}},
      apps: %{}
    }
  end

  @doc "Drops a demo tenant (schema, login directory rows, tenant row)."
  def remove(tenant) do
    Tenancy.drop_schema!(tenant.id)
    Repo.query!("DELETE FROM login_directory WHERE tenant_id = $1", [tenant.id])
    Repo.query!("DELETE FROM tenants WHERE id = $1", [tenant.id])
  end

  defp ensure_server_admin(now) do
    case Repo.query!("SELECT id FROM server_admins WHERE email = 'server-admin@demo.test'") do
      %{rows: [[id]]} ->
        # The nightly reset also restores the password and clears 2FA of the server demo account.
        Repo.query!(
          "UPDATE server_admins SET password_hash = $1, enabled = true, totp_enabled = false, updated_at = $2 WHERE id = $3",
          [ReviewRelay.Auth.Passwords.hash(password()), DateTime.to_naive(now), id]
        )

        %{id: id}

      _ ->
        id = Ash.UUID.generate()

        Repo.insert_all("server_admins", [
          %{
            id: id,
            username: "server-admin",
            display_name: "Server Administrator",
            email: "server-admin@demo.test",
            password_hash: ReviewRelay.Auth.Passwords.hash(password()),
            enabled: true,
            totp_enabled: false,
            created_at: DateTime.add(now, -120 * 86_400, :second),
            updated_at: now
          }
        ])

        %{id: id}
    end
  end
end
