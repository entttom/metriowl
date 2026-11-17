defmodule ReviewRelay.AI.DraftsTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{AIUsage, Drafts, ResponseStyleSuggestion, VocContext}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    configure_openai(tenant, %{system_prompt: "System rules"})
    privacy(tenant)

    app =
      app_fixture(tenant, %{
        name: "Pulse",
        bundle_id: "com.example.pulse",
        support_email: "help@pulse.example",
        tone: "warm",
        allowed_claims: "Sync is free",
        response_max_chars: 400,
        ai_prompt: "Mention the help center",
        model_override: " gpt-5.4 "
      })

    review =
      review_fixture(tenant, app, %{
        rating: 1,
        title: "Sync kaputt",
        body: "Seit dem Update geht nichts, schreibt mir an max@example.com",
        reviewer_nickname: "max",
        territory: "AUT",
        app_version: "4.0.0",
        platform: "IOS",
        source: "app_store"
      })

    %{tenant: tenant, app: app, review: review}
  end

  defp position!(input, marker) do
    case :binary.match(input, marker) do
      {pos, _} -> pos
      :nomatch -> flunk("#{inspect(marker)} missing in prompt:\n#{input}")
    end
  end

  test "draft prompt keeps the TS order and redacts user text", %{tenant: tenant, app: app, review: review} do
    create!(tenant, ReviewRelay.AI.BrandRule, %{app_id: app.id, kind: "tone_rule", instruction: "Stay calm"})

    create!(tenant, ResponseStyleSuggestion, %{
      app_id: app.id,
      key: "prefer_concise",
      suggestion: "Prefer short answers",
      status: "accepted"
    })

    create!(tenant, ReviewRelay.Reviews.ReleaseNote, %{
      app_id: app.id,
      source: "app_store",
      version: "4.0.0",
      locale: "de-DE",
      notes: "Neue Synchronisation",
      synced_at: DateTime.utc_now()
    })

    review_fixture(tenant, app, %{
      title: "Sync kaputt",
      body: "Seit dem Update geht nichts mehr",
      published_response_body: "Danke, wir prüfen das."
    })

    stub_openai("Danke für dein Feedback!")

    assert {:ok, %{body: "Danke für dein Feedback!", model: "gpt-5.4"}} =
             Drafts.generate(tenant.id, review.id, instruction: "Antworte an max@example.com", previous_draft: "Alt")

    assert_received {:openai_request,
                     %{"input" => input, "instructions" => "System rules", "max_output_tokens" => 1200}}

    markers = [
      "Store: Apple App Store",
      "App: Pulse",
      "Bundle ID: com.example.pulse",
      "App version: 4.0.0 (IOS)",
      "Rating: 1/5",
      "Territory: AUT",
      "Reviewer: max",
      "Review title: Sync kaputt",
      "Review body: Seit dem Update geht nichts, schreibt mir an [EMAIL]",
      "Structured app knowledge:\nSupport email: help@pulse.example",
      "Maximum response length: 400 characters",
      "Brand voice and terminology rules:\nBrand voice rule: Stay calm",
      "Official release notes (authoritative only for what they explicitly state):\n- app_store 4.0.0 de-DE: Neue Synchronisation",
      "Approved learned style rules:\n- Prefer short answers",
      "Approved response memory.",
      "Human instruction:\nAntworte an [EMAIL]",
      "Previous draft to improve:\nAlt"
    ]

    positions = Enum.map(markers, &position!(input, &1))
    assert positions == Enum.sort(positions)
    refute input =~ "max@example.com"

    assert [%{operation: "draft_revision", model: "gpt-5.4", app_id: app_id, review_id: review_id}] =
             Ash.read!(AIUsage, Tenancy.system_opts(tenant.id))

    assert {app_id, review_id} == {app.id, review.id}
  end

  test "response memory examples of other reviews go through the privacy filter",
       %{tenant: tenant, app: app, review: review} do
    review_fixture(tenant, app, %{
      title: nil,
      body: "Seit dem Update geht nichts, bitte an anna@example.com schreiben",
      published_response_body: "Hallo Anna, wir haben dir an anna@example.com geschrieben."
    })

    stub_openai("Danke!")
    assert {:ok, _} = Drafts.generate(tenant.id, review.id)
    assert_received {:openai_request, %{"input" => input}}

    assert input =~ "Approved response memory."
    assert input =~ "Review: Seit dem Update geht nichts, bitte an [EMAIL] schreiben"
    assert input =~ "Published response: Hallo Anna, wir haben dir an [EMAIL] geschrieben."
    refute input =~ "anna@example.com"
  end

  test "drafts longer than response_max_chars and empty drafts are rejected", %{tenant: tenant, review: review} do
    stub_openai(String.duplicate("a", 401))

    assert {:error, %UserError{en: "OpenAI response exceeds configured maximum of 400 characters."}} =
             Drafts.generate(tenant.id, review)

    stub_openai("  ")
    assert {:error, %UserError{en: "OpenAI returned an empty draft."}} = Drafts.generate(tenant.id, review)
  end

  test "drafts and translations cut off at max_output_tokens are rejected, the tokens are still billed",
       %{tenant: tenant, review: review} do
    truncated =
      "Danke für dein Feedback, wir"
      |> response()
      |> Map.merge(%{"status" => "incomplete", "incomplete_details" => %{"reason" => "max_output_tokens"}})

    stub_openai(fn _ -> {200, truncated} end)

    assert {:error, %UserError{en: "The AI response was cut off at the output limit" <> _}} =
             Drafts.generate(tenant.id, review)

    assert {:error, %UserError{en: "The AI response was cut off" <> _}} = Drafts.translate_review(tenant.id, review)

    assert {:error, %UserError{en: "The AI response was cut off" <> _}} =
             Drafts.translate_review_to(tenant.id, review.id, "English")

    # Nothing half-translated is stored (it would be reused forever).
    assert [] = ReviewRelay.AI.Enrichment.translations_for_review(Tenancy.system_opts(tenant.id), review.id)

    ops = Ash.read!(AIUsage, Tenancy.system_opts(tenant.id)) |> Enum.map(& &1.operation) |> Enum.sort()
    assert ops == ["draft", "review_translation", "translation"]
  end

  test "Google Play store label, no body and default prompt", %{tenant: tenant, app: app} do
    Ash.update!(
      Ash.Changeset.for_update(ReviewRelay.AI.OpenAI.settings(tenant.id), :update, %{system_prompt: ""}),
      Tenancy.system_opts(tenant.id)
    )

    review = review_fixture(tenant, app, %{source: "google_play", body: nil, title: nil, reviewer_nickname: nil})
    stub_openai("ok")
    assert {:ok, _} = Drafts.generate(tenant.id, review.id)
    assert_received {:openai_request, %{"input" => input, "instructions" => instructions}}
    assert input =~ "Store: Google Play"
    assert input =~ "Review body: (no written text)"
    refute input =~ "Review title:"
    assert instructions == ReviewRelay.AI.OpenAI.default_system_prompt()
  end

  test "classification: only enabled known slugs, at most 5, fenced JSON accepted", %{tenant: tenant, review: review} do
    stub_openai(~s(```json\n["bug","bug","nope","crash","login","performance","pricing","ui"]\n```))
    assert {:ok, ["bug", "crash", "login", "performance", "pricing"]} = Drafts.classify(tenant.id, review)
    assert_received {:openai_request, %{"input" => input, "max_output_tokens" => 300, "instructions" => instructions}}
    assert input =~ "Available labels:\nbug: Bug — Fehler oder fehlerhaftes Verhalten"
    assert instructions =~ "Return ONLY a JSON array of slug strings"

    stub_openai(~s(Sure: ["praise"] hope that helps))
    assert {:ok, ["praise"]} = Drafts.classify(tenant.id, review)

    stub_openai(~s({"labels": ["bug"]}))

    assert {:error, %UserError{en: "OpenAI returned an invalid label classification."}} =
             Drafts.classify(tenant.id, review)
  end

  test "classification without enabled labels returns [] without a call", %{tenant: tenant, review: review} do
    ReviewRelay.AI.ReviewLabel
    |> Ash.read!(Tenancy.system_opts(tenant.id))
    |> Enum.each(&Ash.update!(Ash.Changeset.for_update(&1, :update, %{enabled: false}), Tenancy.system_opts(tenant.id)))

    stub_openai("[]")
    assert {:ok, []} = Drafts.classify(tenant.id, review)
    refute_received {:openai_request, _}
  end

  test "translate_review (operation translation) to German and English", %{tenant: tenant, review: review} do
    stub_openai("Sync broken")
    assert {:ok, %{body: "Sync broken", language: "en", title: nil}} = Drafts.translate_review(tenant.id, review, "en")
    assert_received {:openai_request, %{"instructions" => instructions, "input" => input}}
    assert instructions =~ "faithfully into English"
    assert input =~ "Title: Sync kaputt\nReview: "
    assert {:ok, %{language: "de"}} = Drafts.translate_review(tenant.id, review)
    ops = Ash.read!(AIUsage, Tenancy.system_opts(tenant.id)) |> Enum.map(& &1.operation)
    assert ops == ["translation", "translation"]
  end

  test "store_draft_explanation stores facts for the draft", %{tenant: tenant, review: review} do
    draft = create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{review_id: review.id, body: "x", source: "ai_web"})
    assert :ok = Drafts.store_draft_explanation(tenant.id, draft)

    assert %{facts: [%{"label" => "Review language", "value" => "AUT"} | _]} =
             ReviewRelay.AI.DraftExplanations.for_draft(Tenancy.system_opts(tenant.id), draft.id)
  end

  test "VoC context format follows voc-context.ts" do
    text =
      VocContext.format(%{
        context: %{
          known_issues: [
            %{
              title: "Login loop",
              status: "investigating",
              severity: "critical",
              shared: true,
              affected_versions: "4.0",
              response_guidance: "Apologize"
            },
            %{title: "Own only", status: "fixed", severity: "info", shared: false}
          ],
          outage: %{title: "Backend down", guidance: nil, sla_hours: 4},
          guardrails: %{refund_promises: true, pii_publication: true, custom_rules: "forbid: kostenlos\n\nNo ETAs"}
        },
        metadata: %{store_claims: "Offline mode", expected_capabilities: nil, unsupported_capabilities: "Web app"},
        insight: %{
          severity_score: 72,
          churn_risk: 40,
          billing_sensitive: true,
          expectation_gap_json: ~s(["offline"]),
          metadata_feedback_json: nil
        },
        provenance: "Fact provenance register. X"
      })

    assert text ==
             Enum.join(
               [
                 "Shared known issues (authoritative across linked apps):\n- Login loop; status=investigating; severity=critical; affected=4.0; guidance=Apologize",
                 "Active outage mode (authoritative): Backend down. Acknowledge the incident without inventing an ETA. Internal SLA 4h; do not expose internal SLA unless explicitly instructed.",
                 "Policy guardrails:\n- Do not promise refunds or reimbursements.\n- Do not publish personal identifiers.\n- Forbidden wording: kostenlos\n- No ETAs",
                 "Store claims: Offline mode\nUnsupported capabilities: Web app",
                 "Review intelligence (signals, not facts): severity=72/100, churn-risk=40/100, billing-sensitive=true, expectation/metadata signals=offline. Treat these as routing hints, not product facts.",
                 "Fact provenance register. X\nConfidence policy: facts below 80/100 confidence are supporting context only; do not state them as certain. Stale facts may only be described historically. If the answer depends on uncertain context, explicitly use cautious wording instead of inventing certainty."
               ],
               "\n\n"
             )

    assert VocContext.format(%{context: %{known_issues: [], outage: nil, guardrails: nil}}) == ""
  end

  test "known-issue register keeps open issues and fixed issues of the review version" do
    issues = [
      %{app_id: "a", title: "Open", status: "investigating", severity: "warning", description: "Facts"},
      %{app_id: "a", title: "Fixed other", status: "fixed", severity: "info", affected_versions: "3.0"},
      %{
        app_id: "a",
        title: "Fixed same",
        status: "fixed",
        severity: "info",
        affected_versions: "4.0.0, 4.0.1",
        fixed_version: "4.0.2"
      },
      %{app_id: "b", title: "Other app", status: "investigating", severity: "info"}
    ]

    assert VocContext.format_register(issues, "a", "4.0.1") ==
             "ReviewRelay known-issue register (authoritative factual context; do not infer anything beyond these entries):\n" <>
               "- Open; status=investigating; severity=warning; facts=Facts\n" <>
               "- Fixed same; status=fixed; severity=info; affected versions=4.0.0, 4.0.1; fixed in=4.0.2"

    assert VocContext.format_register([], "a", nil) == ""
  end
end
