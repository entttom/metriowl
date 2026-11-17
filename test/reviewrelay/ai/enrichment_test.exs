defmodule ReviewRelay.AI.EnrichmentTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  require Ash.Query

  alias ReviewRelay.AI.{Enrichment, ReviewTranslation}
  alias ReviewRelay.Reviews.{Review, ReviewDraft}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    configure_openai(tenant)
    %{tenant: tenant, app: app_fixture(tenant), opts: Tenancy.system_opts(tenant.id)}
  end

  defp reload(review, opts), do: Ash.get!(Review, review.id, opts)

  test "near-identical reviews are marked duplicate without an AI call", %{tenant: tenant, app: app, opts: opts} do
    text = "Die Synchronisation mit dem Server bricht ständig ab und Daten fehlen"
    original = review_fixture(tenant, app, %{title: nil, body: text})
    copy = review_fixture(tenant, app, %{title: nil, body: text <> "!"})
    stub_openai("never")

    assert {:ok, %{state: "duplicate", language: nil, score: score}} = Enrichment.enrich_review(tenant.id, copy.id)
    assert score >= 0.92
    refute_received {:openai_request, _}
    updated = reload(copy, opts)
    assert updated.spam_state == "duplicate"
    assert updated.spam_reason == "Sehr ähnlich zu Review #{original.id}"
  end

  test "AI enrichment stores state, score, language, reason and audits", %{tenant: tenant, app: app, opts: opts} do
    review = review_fixture(tenant, app, %{body: "Mon numéro 0664 1234567 ne marche pas"})
    privacy(tenant)

    stub_openai(~s(```json\n{"language":"fr","state":"weird","score":3,"reason":"ok"}\n```))

    assert {:ok, %{language: "fr", state: "clean", score: 1.0}} = Enrichment.enrich_review(tenant.id, review.id)
    assert_received {:openai_request, %{"input" => input, "max_output_tokens" => 300}}
    assert input =~ "[PHONE]"
    updated = reload(review, opts)

    assert {updated.spam_state, updated.spam_score, updated.detected_language, updated.spam_reason} ==
             {"clean", 1.0, "fr", "ok"}

    assert [%{detail: detail}] = audit_events(tenant, "review.ai_enriched")
    assert Jason.decode!(detail) == %{"state" => "clean", "score" => 1.0, "language" => "fr"}
  end

  test "process_review_enrichment skips imports and translates foreign reviews to German", %{
    tenant: tenant,
    app: app,
    opts: opts
  } do
    imported = review_fixture(tenant, app, %{status: "imported", body: "alt"})
    french = review_fixture(tenant, app, %{body: "Application géniale"})

    stub_openai(fn
      %{"instructions" => "Analyze" <> _} -> ~s({"language":"fr-FR","state":"clean","score":0.1,"reason":"fine"})
      %{"instructions" => "Translate" <> _} -> "Großartige App"
    end)

    assert %{completed: 1, failed: 0} = Enrichment.process_review_enrichment(tenant.id, 8)
    assert reload(imported, opts).spam_state == "unchecked"

    assert [%ReviewTranslation{kind: "review_translation", target_language: "German", body: "Großartige App"}] =
             Enrichment.translations_for_review(opts, french.id)

    # stored translation is reused
    assert {:ok, %ReviewTranslation{body: "Großartige App"}} = Enrichment.translate_review_to(tenant.id, french.id)
  end

  test "a review whose AI answer stays unusable is given up after three paid attempts", %{
    tenant: tenant,
    app: app,
    opts: opts
  } do
    broken = review_fixture(tenant, app, %{body: "Alles kaputt"})
    stub_openai("Sorry, I cannot help with that.")

    for _ <- 1..3 do
      assert %{completed: 0, failed: 1} = Enrichment.process_review_enrichment(tenant.id, 8)
      assert_received {:openai_request, _}
    end

    assert [_, _, _] = audit_events(tenant, "review.ai_enrichment_failed")

    # No fourth paid call for the same review; it stays unchecked for a manual decision.
    assert %{completed: 0, failed: 0} = Enrichment.process_review_enrichment(tenant.id, 8)
    refute_received {:openai_request, _}
    assert reload(broken, opts).spam_state == "unchecked"

    # Other reviews are still processed, and transport errors (no usable answer, nothing billed) do not count.
    other = review_fixture(tenant, app, %{body: "Tolle App"})
    stub_openai(fn _ -> {503, %{"error" => %{"message" => "overloaded"}}} end)
    assert %{failed: 1} = Enrichment.process_review_enrichment(tenant.id, 8)
    assert [_, _, _] = audit_events(tenant, "review.ai_enrichment_failed")

    stub_openai(~s({"language":"de","state":"clean","score":0.1,"reason":"ok"}))
    assert %{completed: 1, failed: 0} = Enrichment.process_review_enrichment(tenant.id, 8)
    assert reload(other, opts).spam_state == "clean"

    # Failures older than the window no longer count (e.g. after a model change): the review is tried again.
    old = DateTime.add(DateTime.utc_now(), -(ReviewRelay.AI.Candidates.enrichment_failure_window_days() + 1), :day)

    ReviewRelay.Repo.query!(
      "UPDATE #{ReviewRelay.Tenancy.prefix(tenant.id)}.audit_logs SET created_at = $1 " <>
        "WHERE event = 'review.ai_enrichment_failed'",
      [old]
    )

    assert %{completed: 1, failed: 0} = Enrichment.process_review_enrichment(tenant.id, 8)
    assert reload(broken, opts).spam_state == "clean"
  end

  # Port of review-regression-test.ts "backtranslation queue not starved by de/en drafts": five German drafts and one
  # French draft, limit 5 → exactly one backtranslation attempt.
  test "review-regression-test: backtranslation queue is not starved by German/English drafts", %{
    tenant: tenant,
    app: app,
    opts: opts
  } do
    for i <- 0..5 do
      review = review_fixture(tenant, app, %{detected_language: if(i < 5, do: "de", else: "fr")})

      create!(tenant, ReviewDraft, %{
        review_id: review.id,
        body: "Antwort",
        status: "draft",
        created_at: DateTime.new!(~D[2026-01-01], Time.new!(i, 0, 0), "Etc/UTC")
      })
    end

    stub_openai("Answer")
    result = Enrichment.process_draft_backtranslations(tenant.id, 5)
    assert result.completed + result.failed == 1

    assert [%{kind: "draft_backtranslation", target_language: "German"}] =
             ReviewTranslation |> Ash.Query.filter(kind == "draft_backtranslation") |> Ash.read!(opts)

    # a second run finds nothing left to do
    assert %{completed: 0, failed: 0} = Enrichment.process_draft_backtranslations(tenant.id, 5)
  end

  test "foreign_language?/1" do
    refute Enrichment.foreign_language?(nil)
    refute Enrichment.foreign_language?("de-AT")
    refute Enrichment.foreign_language?("EN")
    assert Enrichment.foreign_language?("fr")
  end
end
