defmodule ReviewRelay.AI.StyleLearningTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{ResponseStyleSuggestion, StyleLearning}
  alias ReviewRelay.Reviews.ReviewDraft
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), opts: Tenancy.system_opts(tenant.id)}
  end

  test "suggestion keys from a draft → published edit" do
    before = "Sorry for the trouble!! Please contact our support team, we will look into it right away for you."

    assert StyleLearning.suggestion_keys(before, "We are looking into it.") ==
             ["prefer_concise", "avoid_apology_formula", "support_only_when_needed", "restrained_exclamation"]

    assert StyleLearning.suggestion_keys("Thanks for the review.", "Thanks for your review.") == []
  end

  test "process learns from published AI drafts once and accumulates evidence", %{tenant: tenant, app: app, opts: opts} do
    published = fn body ->
      review = review_fixture(tenant, app, %{published_response_body: body})

      create!(tenant, ReviewDraft, %{
        review_id: review.id,
        body: "Sorry!! Long answer with many words here",
        source: "ai_web"
      })

      review
    end

    first = published.("Thanks.")
    second = published.("Thanks, fixed.")
    unchanged = review_fixture(tenant, app, %{published_response_body: "Same"})
    create!(tenant, ReviewDraft, %{review_id: unchanged.id, body: "Same", source: "ai_telegram"})
    # manual drafts are ignored
    manual = review_fixture(tenant, app, %{published_response_body: "x"})
    create!(tenant, ReviewDraft, %{review_id: manual.id, body: "y", source: "manual"})

    assert %{processed: 3, suggestions: 6} = StyleLearning.process(tenant.id, 40)

    suggestions = Ash.read!(ResponseStyleSuggestion, opts) |> Map.new(&{&1.key, &1})
    assert Map.keys(suggestions) |> Enum.sort() == ["avoid_apology_formula", "prefer_concise", "restrained_exclamation"]
    assert suggestions["prefer_concise"].evidence_count == 2
    assert suggestions["prefer_concise"].status == "pending"
    assert length(Jason.decode!(suggestions["prefer_concise"].examples_json)) == 2

    events = audit_events(tenant, "review.style_learning_processed")
    assert Enum.map(events, & &1.entity_id) |> Enum.sort() == Enum.sort([first.id, second.id, unchanged.id])
    assert %{processed: 0} = StyleLearning.process(tenant.id, 40)
  end

  test "decide and accepted rules", %{tenant: tenant, app: app} do
    admin = actor(tenant, TestTenants.admin(tenant))

    suggestion =
      create!(tenant, ResponseStyleSuggestion, %{
        app_id: app.id,
        key: "prefer_concise",
        suggestion: "Be brief",
        evidence_count: 3
      })

    assert StyleLearning.accepted_rules(tenant.id, app.id) == ""

    assert {:ok, %{message: %UserError{de: "Stilregel übernommen."}}} =
             StyleLearning.decide(admin, suggestion.id, "accepted")

    assert StyleLearning.accepted_rules(tenant.id, app.id) == "Approved learned style rules:\n- Be brief"
    assert [%{detail: ~s({"status":"accepted"})}] = audit_events(tenant, "style_suggestion.decided")

    assert {:ok, %{message: %UserError{de: "Stilvorschlag verworfen."}}} =
             StyleLearning.decide(admin, suggestion.id, "x")

    assert StyleLearning.accepted_rules(tenant.id, app.id) == ""
    assert {:error, %UserError{en: "Style suggestion not found."}} = StyleLearning.decide(admin, "missing", "accepted")

    editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))
    assert {:error, %UserError{}} = StyleLearning.decide(editor, suggestion.id, "accepted")
  end
end
