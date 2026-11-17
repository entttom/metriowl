defmodule ReviewRelay.Insights.AnalystTest do
  @moduledoc "Product analyst (product-analyst.ts) and the `ReviewRelay.Insights.Analyst` contract used by MCP."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Insights.{Analyst, AnalystActions, ProductAnalyst}

  defmodule FakeAI do
    @moduledoc false
    def configured?(_tenant_id), do: true

    def respond(_tenant_id, operation, params, _opts) do
      send(self(), {:ai_call, operation, params})

      case Process.get({:fake_ai, operation}) do
        nil -> {:error, :unavailable}
        text -> {:ok, %{text: text, model: "fake", usage: %{}}}
      end
    end
  end

  setup do
    previous = Application.get_env(:reviewrelay, :insights_ai)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:reviewrelay, :insights_ai, previous),
        else: Application.delete_env(:reviewrelay, :insights_ai)
    end)

    tenant = TestTenants.a()
    app!(tenant, "an-a", "Alpha Notes")
    app!(tenant, "an-b", "Beta Tasks")

    review!(tenant, "an-a", "an-r1",
      rating: 1,
      title: "Sync kaputt",
      body: "Sync kaputt seit Update, ich kündige",
      territory: "DE"
    )

    review!(tenant, "an-a", "an-r2", rating: 5, title: "Super", body: "Alles gut", territory: "AT")
    review!(tenant, "an-b", "an-r3", rating: 1, title: "Sync kaputt", body: "Sync kaputt auch hier", territory: "DE")
    %{tenant: tenant}
  end

  defp fake_ai(answers) do
    Application.put_env(:reviewrelay, :insights_ai, FakeAI)
    for {operation, text} <- answers, do: Process.put({:fake_ai, operation}, text)
  end

  test "fallbackPlan: stars, version, days, country, store, churn, billing, question and quoted keywords" do
    apps = [%{id: "an-a", name: "Alpha Notes"}]

    plan =
      ProductAnalyst.fallback_plan(
        "Alpha Notes 1-2 Sterne version 4.2 letzten 30 Tage Deutschland android kündig abo frage „sync kaputt“",
        apps
      )

    assert plan["appId"] == "an-a"
    assert plan["minRating"] == 1 and plan["maxRating"] == 2
    assert plan["version"] == "4.2"
    assert plan["territory"] == "DE"
    assert plan["source"] == "google_play"
    assert plan["churnMin"] == 50
    assert plan["billing"] == true
    assert plan["question"] == true
    assert plan["keywords"] == ["sync kaputt"]
    assert {:ok, _, _} = DateTime.from_iso8601(plan["since"])

    single = ProductAnalyst.fallback_plan("3 stars from the app store", apps)
    assert single["minRating"] == 3 and single["maxRating"] == 3
    assert single["source"] == "app_store"
    assert single["keywords"] == []
  end

  test "cleanPlan: only allowed apps, valid ranges, ISO dates, deduplicated keywords" do
    plan =
      ProductAnalyst.clean_plan(
        %{
          "appId" => "other-tenant-app",
          "minRating" => "2",
          "maxRating" => 9,
          "territory" => "deu",
          "source" => "web",
          "since" => "2026-01-01",
          "until" => "not a date",
          "keywords" => ["Sync", "sync", "x", 42],
          "churnMin" => 120,
          "billing" => "yes",
          "question" => false,
          "status" => "new"
        },
        ["an-a"]
      )

    assert plan == %{
             "minRating" => 2,
             "territory" => "DEU",
             "since" => "2026-01-01T00:00:00.000Z",
             "keywords" => ["sync", "42"],
             "question" => false,
             "status" => "new"
           }
  end

  test "searchReviewsNaturalLanguage: AI plan merged over the fallback, never outside the accessible apps", %{
    tenant: tenant
  } do
    fake_ai(%{"review_query_plan" => "```json\n{\"maxRating\": 2, \"keywords\": [\"sync\"], \"appId\": \"an-b\"}\n```"})

    result = ProductAnalyst.search_reviews(tenant.id, "Sync Probleme", ["an-a"], 100)
    assert result.plan["maxRating"] == 2
    refute Map.has_key?(result.plan, "appId")
    assert Enum.map(result.reviews, & &1["id"]) == ["an-r1"]
    assert_received {:ai_call, "review_query_plan", %{max_output_tokens: 400}}

    assert %{plan: %{}, reviews: []} = ProductAnalyst.search_reviews(tenant.id, "Sync", [], 10)
  end

  test "regex fallback search when the AI is not configured (churn + territory filters)", %{tenant: tenant} do
    review!(tenant, "an-a", "an-r4", rating: 2, body: "Ich werde kündigen", territory: "DE")
    ReviewRelay.Insights.Advanced.enrich_review_insights(tenant.id, 50)

    result = ProductAnalyst.search_reviews(tenant.id, "kündigen in Deutschland", ["an-a", "an-b"], 100)
    assert result.plan["churnMin"] == 50
    assert result.plan["territory"] == "DE"
    assert result.reviews |> Enum.map(& &1["id"]) |> Enum.sort() == ["an-r1", "an-r4"]
  end

  test "askProductAnalyst: evidence is limited to supplied type:id pairs and gets its link", %{tenant: tenant} do
    fake_ai(%{
      "review_query_plan" => "{}",
      "product_analyst" =>
        Jason.encode!(%{
          answer: "Sync ist das Hauptproblem.",
          evidence: [
            %{type: "review", id: "an-r1", label: "Kündigung wegen Sync"},
            %{type: "review", id: "an-r3", label: "other app"},
            %{type: "incident", id: "invented", label: "made up"}
          ],
          caveats: ["Nur Korrelation", 3]
        })
    })

    answer = ProductAnalyst.ask(tenant.id, "Was sagen Nutzer zu Sync?", ["an-a"], "de")
    assert answer.answer == "Sync ist das Hauptproblem."
    assert [%{type: "review", id: "an-r1", label: "Kündigung wegen Sync", href: "/reviews/an-r1"}] = answer.evidence
    assert answer.caveats == ["Nur Korrelation", "3"]
    assert_received {:ai_call, "product_analyst", %{input: input, max_output_tokens: 1400}}
    refute input =~ "an-r3"
  end

  test "askProductAnalyst: deterministic, localised fallback answer without the AI", %{tenant: tenant} do
    de = ProductAnalyst.ask(tenant.id, "sync", ["an-a"], "de")
    assert de.answer =~ "passende Reviews wurden gefunden."
    assert de.caveats == ["Deterministische Fallback-Antwort; semantische Analysten-KI war nicht verfügbar."]

    en = ProductAnalyst.ask(tenant.id, "nothing matches „xyz“", ["an-a"], "en")
    assert en.answer =~ "No directly matching reviews found."
    assert en.caveats == ["Deterministic fallback answer; the semantic analyst AI was not available."]
  end

  test "MCP contract: ask/search_reviews work on the actor's apps only and refuse other tenants", %{tenant: tenant} do
    {_user, viewer} = restricted_actor(tenant, ["an-a"])

    assert {:ok, %{plan: _, reviews: reviews}} = Analyst.search_reviews(tenant.id, viewer, "sync", 50)
    assert Enum.all?(reviews, &(&1["app_id"] == "an-a"))

    assert {:ok, %{answer: _, evidence: evidence, caveats: _}} = Analyst.ask(tenant.id, viewer, "sync")
    refute Enum.any?(evidence, &(&1.id == "an-r3"))

    assert {:error, :empty} = Analyst.ask(tenant.id, viewer, "   ")
    assert {:error, :forbidden} = Analyst.search_reviews(TestTenants.b().id, viewer, "sync")
    assert {:error, :forbidden} = Analyst.graph(TestTenants.b().id, viewer, "decision", "d1")
  end

  test "draft quality: brand voice, diversity and warnings; score_draft_quality contract", %{tenant: tenant} do
    sql!(tenant, "UPDATE apps SET tone='freundlich und locker' WHERE id='an-a'")

    review!(tenant, "an-a", "an-pub",
      rating: 4,
      published_response_body: "Danke für dein Feedback zur Sync Funktion wir prüfen das"
    )

    review = %{id: "an-r2", app_id: "an-a", rating: 5}
    quality = Analyst.draft_quality(tenant.id, review, "Sorry, das tut uns leid.")
    assert quality.brand_voice_score == 80
    assert "Entschuldigung wirkt bei positiver Bewertung möglicherweise unnötig." in quality.warnings
    assert "Antwort spiegelt die konfigurierte freundliche Tonalität nur schwach wider." in quality.warnings

    copy = Analyst.draft_quality(tenant.id, review, "Danke für dein Feedback zur Sync Funktion wir prüfen das")
    assert copy.diversity_score == 0
    assert "Antwort ähnelt stark bereits veröffentlichten Antworten." in copy.warnings

    assert Analyst.score_draft_quality(tenant.id, review, "Vielen Dank!") == 100
    assert Analyst.score_draft_quality(tenant.id, %{id: "x", app_id: "missing", rating: 1}, "Hi") == nil

    sql!(
      tenant,
      "INSERT INTO review_drafts (id,review_id,body,status,version_number,source,created_at,updated_at) VALUES ('an-d1','an-r2','Sorry!','draft',1,'ai',$1,$1)",
      [NaiveDateTime.utc_now()]
    )

    assert Analyst.score_draft_quality(tenant.id, review, %{id: "an-d1", body: "Sorry!"}) == 80
    assert value!(tenant, "SELECT brand_voice_score FROM draft_quality_scores WHERE draft_id='an-d1'") == 80
  end

  test "policy/SLA simulations are historical only and stored as simulation runs (admins only)", %{tenant: tenant} do
    admin = admin_actor(tenant)

    assert {:ok, result} =
             AnalystActions.policy_simulation(admin, %{
               "appId" => "an-a",
               "maxRating" => "2",
               "requireAdmin" => "1",
               "days" => ""
             })

    assert result.affected == 1
    assert result.totalReviews == 2
    assert result.additionalAdminApprovals == 1
    assert result.periodDays == 90

    assert {:ok, sla} = AnalystActions.sla_simulation(admin, %{"appId" => "an-a", "hours" => "12"})
    assert sla.eligible == 2 and sla.unanswered == 2 and sla.targetHours == 12
    assert sla.currentAdaptiveThreshold.threshold >= 3

    assert value!(tenant, "SELECT COUNT(*) FROM simulation_runs") == 2
    assert value!(tenant, "SELECT config_json FROM simulation_runs WHERE simulation_type='policy'") =~ "\"maxRating\":2"

    {_user, editor} = restricted_actor(tenant, ["an-a"], "editor")
    assert {:error, :forbidden} = AnalystActions.policy_simulation(editor, %{"appId" => "an-a"})
    assert_raise Ash.Error.Forbidden, fn -> ProductAnalyst.simulate_approval_policy(editor, %{app_id: "an-a"}) end
  end

  test "facts: save with provenance, reject by admin only, confidence defaults to 100", %{tenant: tenant} do
    admin = admin_actor(tenant)

    assert {:ok, id} =
             AnalystActions.save_fact(admin, %{
               "appId" => "an-a",
               "factKey" => " support.sla ",
               "value" => " 24h ",
               "confidence" => ""
             })

    row = hd(sql!(tenant, "SELECT * FROM knowledge_facts WHERE id=$1", [id]))
    assert row["fact_key"] == "support.sla"
    assert row["value"] == "24h"
    assert row["confidence"] == 100
    assert row["source_type"] == "manual"
    assert row["source_id"] == "manual:#{admin.user_id}"

    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='knowledge.fact_saved' AND entity_id=$1", [id]) ==
             1

    {_user, viewer} = restricted_actor(tenant, ["an-a"])
    assert {:error, :forbidden} = AnalystActions.save_fact(viewer, %{"factKey" => "x", "value" => "y"})
    assert {:error, :forbidden} = AnalystActions.reject_fact(viewer, id)
    assert {:ok, :rejected} = AnalystActions.reject_fact(admin, id)
    assert value!(tenant, "SELECT status FROM knowledge_facts WHERE id=$1", [id]) == "rejected"
  end

  test "facts: saving a workspace-wide fact again updates it instead of adding a duplicate", %{tenant: tenant} do
    admin = admin_actor(tenant)
    params = %{"appId" => "", "factKey" => "support.hours", "value" => "9-17", "confidence" => "80"}

    assert {:ok, id} = AnalystActions.save_fact(admin, params)
    assert {:ok, ^id} = AnalystActions.save_fact(admin, %{params | "value" => "8-18"})

    assert sql!(tenant, "SELECT id,app_id,value,confidence FROM knowledge_facts WHERE fact_key='support.hours'") ==
             [%{"id" => id, "app_id" => nil, "value" => "8-18", "confidence" => 80}]

    # The audit entries point at the stored fact.
    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='knowledge.fact_saved' AND entity_id=$1", [id]) ==
             2
  end

  test "facts: key and value are required", %{tenant: tenant} do
    admin = admin_actor(tenant)

    assert {:error, %ReviewRelay.UserError{en: "Please enter the fact's key and value."}} =
             AnalystActions.save_fact(admin, %{"factKey" => " ", "value" => "x"})

    assert {:error, %ReviewRelay.UserError{}} = AnalystActions.save_fact(admin, %{"factKey" => "k", "value" => ""})
    assert value!(tenant, "SELECT COUNT(*) FROM knowledge_facts WHERE source_type='manual'") == 0
  end
end
