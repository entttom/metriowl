defmodule ReviewRelay.AI.BrandRulesTest do
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{BrandRule, BrandRules, DraftExplanations}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), admin: actor(tenant, TestTenants.admin(tenant))}
  end

  test "save validates kinds and required texts, then audits", %{tenant: tenant, app: app, admin: admin} do
    assert {:error, %UserError{en: "The rule type is invalid."}} =
             BrandRules.save(admin, %{"appId" => app.id, "kind" => "x"})

    assert {:error, %UserError{en: "A preferred term needs a source text and a preferred replacement."}} =
             BrandRules.save(admin, %{"appId" => app.id, "kind" => "preferred_term", "sourceText" => "Abo"})

    assert {:error, %UserError{en: "Please enter a source text or an instruction."}} =
             BrandRules.save(admin, %{"appId" => app.id, "kind" => "tone_rule", "sourceText" => "  "})

    assert {:error, %UserError{en: "The app was not found."}} =
             BrandRules.save(admin, %{"appId" => "nope", "kind" => "tone_rule", "instruction" => "x"})

    assert {:ok, rule, _} =
             BrandRules.save(admin, %{
               "appId" => app.id,
               "kind" => "preferred_term",
               "sourceText" => " Subscription ",
               "replacementText" => "Abo",
               "enabled" => "on"
             })

    assert {rule.source_text, rule.replacement_text, rule.instruction, rule.enabled} ==
             {"Subscription", "Abo", nil, true}

    assert [_] = audit_events(tenant, "operations.brand_rule_saved")

    # update by id keeps the row; unchecked "enabled" disables it
    assert {:ok, updated, _} =
             BrandRules.save(admin, %{
               "id" => rule.id,
               "appId" => app.id,
               "kind" => "forbidden_term",
               "sourceText" => "gratis"
             })

    assert updated.id == rule.id
    refute updated.enabled

    assert {:ok, _} = BrandRules.delete(admin, rule.id)
    assert BrandRules.list(tenant.id, app.id) == []
    assert [_] = audit_events(tenant, "operations.brand_rule_deleted")
  end

  test "editors cannot write brand rules", %{tenant: tenant, app: app} do
    editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))

    assert {:error, %UserError{en: "You do not have permission for this action."}} =
             BrandRules.save(editor, %{"appId" => app.id, "kind" => "tone_rule", "instruction" => "x"})
  end

  test "prompt context lines per kind (enabled only, ordered by kind)", %{tenant: tenant, app: app} do
    rule = fn attrs -> create!(tenant, BrandRule, Map.put(attrs, :app_id, app.id)) end
    rule.(%{kind: "tone_rule", instruction: "Warm, no slang"})
    rule.(%{kind: "preferred_term", source_text: "Subscription", replacement_text: "Abo"})
    rule.(%{kind: "forbidden_term", source_text: "gratis"})
    rule.(%{kind: "required_phrase", instruction: "Dein Team"})
    rule.(%{kind: "fact_rule", source_text: "Sync is free"})
    rule.(%{kind: "tone_rule", instruction: "disabled", enabled: false})

    assert BrandRules.context(tenant.id, app.id) ==
             Enum.join(
               [
                 "Brand voice and terminology rules:",
                 "Verified app fact/rule: Sync is free",
                 "Never use this term/phrase publicly: “gratis”.",
                 "Terminology: use “Abo” instead of “Subscription”.",
                 "Required public phrase when applicable: “Dein Team”.",
                 "Brand voice rule: Warm, no slang"
               ],
               "\n"
             )

    assert BrandRules.context(tenant.id, app_fixture(tenant).id) == ""
  end

  test "violations for the quality gate", %{tenant: tenant, app: app} do
    rule = fn attrs -> create!(tenant, BrandRule, Map.put(attrs, :app_id, app.id)) end
    rule.(%{kind: "forbidden_term", source_text: "Gratis"})
    rule.(%{kind: "preferred_term", source_text: "subscription", replacement_text: "Abo"})
    rule.(%{kind: "required_phrase", source_text: "Dein Team"})
    rule.(%{kind: "forbidden_term", source_text: "disabled", enabled: false})

    issues = BrandRules.violations(tenant.id, app.id, "Die Subscription ist GRATIS. disabled")

    assert Enum.sort_by(issues, & &1.type) == [
             %{
               type: "brand_forbidden_term",
               message: "Verbotener Begriff verwendet: Gratis",
               message_en: "Forbidden term used: Gratis",
               blocking: true
             },
             %{
               type: "brand_preferred_term",
               message: "Bevorzugte Terminologie: „Abo“ statt „subscription“.",
               message_en: "Preferred terminology: “Abo” instead of “subscription”.",
               blocking: false
             },
             %{
               type: "brand_required_phrase",
               message: "Erforderliche Formulierung fehlt: Dein Team",
               message_en: "Required phrase missing: Dein Team",
               blocking: false
             }
           ]

    assert BrandRules.violations(tenant.id, app.id, "Das Abo (subscription) – dein team") == []
  end

  test "draft explanation facts and backfill", %{tenant: tenant, app: app} do
    opts = Tenancy.system_opts(tenant.id)

    app =
      Ash.update!(Ash.Changeset.for_update(app, :update, %{tone: "warm", support_url: "https://help.example"}), opts)

    review = review_fixture(tenant, app, %{app_version: "2.0", detected_language: "fr"})
    create!(tenant, BrandRule, %{app_id: app.id, kind: "preferred_term", source_text: "A", replacement_text: "B"})

    issue =
      create!(tenant, ReviewRelay.Intelligence.KnownIssue, %{
        app_id: app.id,
        title: "Login loop",
        status: "in_progress",
        severity: "warning"
      })

    create!(tenant, ReviewRelay.Intelligence.KnownIssueReview, %{
      known_issue_id: issue.id,
      review_id: review.id,
      source: "manual"
    })

    create!(tenant, ReviewRelay.Reviews.ReleaseNote, %{
      app_id: app.id,
      source: "google_play",
      version: "2.0",
      locale: "de",
      notes: String.duplicate("n", 600),
      synced_at: DateTime.utc_now()
    })

    integration =
      create!(tenant, ReviewRelay.Settings.ServiceStatusIntegration, %{name: "Status", url: "https://status.example"})

    create!(tenant, ReviewRelay.Settings.ServiceStatusEvent, %{
      integration_id: integration.id,
      state: "major",
      title: "API down"
    })

    facts = DraftExplanations.facts_for_review(tenant.id, review.id)

    assert Enum.map(facts, &{&1.kind, &1.label, &1.value}) == [
             {"review", "Review language", "fr"},
             {"review", "Rating", "2/5"},
             {"review", "App version", "2.0"},
             {"brand", "Configured tone", "warm"},
             {"app_fact", "Support URL", "https://help.example"},
             {"known_issue", "Known issue (in_progress)", "Login loop"},
             {"release_note", "Release note google_play/de", String.duplicate("n", 500)},
             {"brand", "preferred_term", "A → B"},
             {"service_status", "Service status: Status", "API down (major)"}
           ]

    ai = create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{review_id: review.id, body: "x", source: "ai_web"})

    telegram =
      create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{
        review_id: review.id,
        body: "x",
        source: "unknown",
        telegram_message_id: "5"
      })

    _manual =
      create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{
        review_id: review.id,
        body: "x",
        source: "manual_web",
        telegram_message_id: "6"
      })

    assert %{created: 2, checked: 2} = DraftExplanations.backfill(tenant.id, 100)
    assert %{created: 0} = DraftExplanations.backfill(tenant.id, 100)
    assert %{facts: [_ | _]} = DraftExplanations.for_draft(opts, ai.id)
    assert %{facts: [_ | _]} = DraftExplanations.for_draft(opts, telegram.id)
    assert DraftExplanations.facts_for_review(tenant.id, "missing") == []
  end
end
