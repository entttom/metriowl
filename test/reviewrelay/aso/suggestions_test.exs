defmodule ReviewRelay.ASO.SuggestionsTest do
  @moduledoc "AI suggestions with a fake AI client: prompt facts, parsing, re-validation, storage, decisions, authorization, demo mode."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures
  import ReviewRelay.ReviewsFixtures, only: [audit_exists?: 3, all: 2]

  alias ReviewRelay.ASO.{AIClient, AsoSuggestion, Listings, Suggestions}
  alias ReviewRelay.{Fixtures, SalesFixtures, TestTenants, UserError}

  doctest ReviewRelay.ASO.Suggestions
  doctest ReviewRelay.ASO.AIClient

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Kochbuch Pro", primary_locale: "de-DE"})
    editor = SalesFixtures.actor_for(tenant, "editor")

    {:ok, _} =
      Listings.save_manual(editor, app.id, "apple", "de-DE", %{
        name: "Kochbuch Pro",
        subtitle: "Kochbuch Pro Rezepte",
        keywords: "rezepte, planer",
        description: "Plane deine Woche."
      })

    %{tenant: tenant, app: app, editor: editor}
  end

  defp answer(items), do: Jason.encode!(%{suggestions: items})
  defp item(field, text, rationale \\ "weil"), do: %{field: field, text: text, rationale: rationale}

  describe "generate/6" do
    test "stores validated proposals with checks, rationale, model and the listing hash", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      install_ai(
        answer([item("subtitle", "Rezepte, Planer, Einkauf"), item("subtitle", "Wochenplan und Einkaufsliste")])
      )

      assert {:ok, [first, second]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])

      assert %{field: "subtitle", kind: "ai", status: "proposed", model: "fake-model", rationale: "weil"} = first
      assert first.current_text == "Kochbuch Pro Rezepte"
      assert first.checks.valid?
      assert %{length: 24, bytes: 24, limit: 30, unit: "chars", violations: []} = first.checks
      assert second.suggested_text == "Wochenplan und Einkaufsliste"
      assert first.listing_hash == Listings.get(editor, app.id, "apple", "de-DE").content_hash
      assert first.requested_by == editor.user_id

      assert length(all(tenant, AsoSuggestion)) == 2
      assert audit_exists?(tenant, "aso.suggestions_generated", app.id)
      assert_received {:ai_call, "aso_suggest", _params, opts}
      assert opts[:app_id] == app.id and opts[:user_id] == editor.user_id
    end

    test "the prompt contains verified facts only and the hard rules", %{tenant: tenant, app: app, editor: editor} do
      Fixtures.create!(tenant, ReviewRelay.Intelligence.AppMetadataExpectation, %{
        app_id: app.id,
        expected_capabilities: "Wochenplaner\nEinkaufsliste",
        unsupported_capabilities: "Apple Watch"
      })

      reviews(tenant, app, [
        {5, "de", "Geheimtitel XYZ", "Streng geheimer Reviewtext, den niemand sehen darf. Der Wochenplaner ist super."}
      ])

      install_ai(answer([item("subtitle", "Wochenplan und Einkauf")]))

      assert {:ok, _} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"], variants: 1)
      assert_received {:ai_call, "aso_suggest", %{instructions: instructions, input: input}, _opts}

      assert input =~ "App: Kochbuch Pro"
      assert input =~ "Platform: iOS (App Store)"
      assert input =~ "Locale: de-DE (German)"
      assert input =~ "subtitle max 30 chars"
      assert input =~ "subtitle: Kochbuch Pro Rezepte"
      assert input =~ "- Wochenplaner"
      assert input =~ "NOT supported by the app"
      assert input =~ "- Apple Watch"
      assert input =~ "Give 1 variant(s) per field."
      assert input =~ "repeats the name" or input =~ "Problems found"
      refute input =~ "Geheimtitel" or input =~ "Streng geheimer"

      assert instructions =~ "Use ONLY the facts given"
      assert instructions =~ "Keep the brand name"
      assert instructions =~ "No unverifiable superlatives"
      assert instructions =~ "no competitor, store or platform names"
      assert instructions =~ "no price"
    end

    test "invalid output stays visible and is flagged: limits (chars and bytes), claims, brand, identical text", %{
      app: app,
      editor: editor
    } do
      install_ai(
        answer([
          item("subtitle", String.duplicate("a", 31)),
          item("subtitle", "Das beste Rezeptbuch"),
          item("subtitle", "Kochbuch Pro Rezepte"),
          item("keywords", String.duplicate("ä", 51)),
          item("keywords", "Rezepte, planer"),
          item("name", "Cookbook Deluxe")
        ])
      )

      assert {:ok, suggestions} =
               Suggestions.generate(editor, app.id, "apple", "de-DE", ["name", "subtitle", "keywords"], variants: 3)

      by_text = Map.new(suggestions, &{&1.suggested_text, &1})

      too_long = by_text[String.duplicate("a", 31)]
      refute too_long.checks.valid?

      assert [%{id: "limit_exceeded", severity: "error", data: %{"length" => 31, "limit" => 30}}] =
               too_long.checks.violations

      assert Enum.any?(by_text["Das beste Rezeptbuch"].checks.violations, &(&1.id == "prohibited_claim"))
      assert Enum.any?(by_text["Kochbuch Pro Rezepte"].checks.violations, &(&1.id == "identical_to_current"))

      bytes = by_text[String.duplicate("ä", 51)].checks
      assert %{length: 51, bytes: 102, limit: 100, unit: "bytes", valid?: false} = bytes
      assert Enum.any?(bytes.violations, &(&1.id == "limit_exceeded"))

      assert Enum.any?(by_text["Rezepte, planer"].checks.violations, &(&1.id == "keywords_space_after_comma"))
      assert Enum.any?(by_text["Cookbook Deluxe"].checks.violations, &(&1.id == "brand_missing"))
      assert Enum.all?(suggestions, & &1.checks.violations)
    end

    test "claims about unsupported or requested capabilities are detected", %{tenant: tenant, app: app, editor: editor} do
      Fixtures.create!(tenant, ReviewRelay.Intelligence.AppMetadataExpectation, %{
        app_id: app.id,
        unsupported_capabilities: "Apple Watch\nOffline-Modus"
      })

      reviews(tenant, app, for(n <- 1..3, do: {3, "de", "Wunsch #{n}", "Mir fehlt ein Dark Mode in der App."}))
      editor_ideas = ReviewRelay.ASO.KeywordIdeas.generate(editor, app.id)
      assert {:ok, [_ | _]} = editor_ideas

      install_ai(
        answer([
          item("subtitle", "Rezepte mit Apple-Watch-App"),
          item("subtitle", "Rezepte jetzt auch offline Modus"),
          item("subtitle", "Rezepte im Dark Mode")
        ])
      )

      assert {:ok, suggestions} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"], variants: 3)

      claim = fn text ->
        suggestions
        |> Enum.find(&(&1.suggested_text == text))
        |> then(&Enum.find(&1.checks.violations, fn v -> v.id == "unsupported_feature_claim" end))
      end

      assert %{severity: "error", data: %{"terms" => ["Apple Watch"], "sources" => ["unsupported"]}} =
               claim.("Rezepte mit Apple-Watch-App")

      assert %{data: %{"terms" => ["Offline-Modus"]}} = claim.("Rezepte jetzt auch offline Modus")
      assert %{data: %{"sources" => ["requested"]}} = claim.("Rezepte im Dark Mode")
      refute Enum.any?(suggestions, & &1.checks.valid?)

      install_ai(answer([item("subtitle", "Rezepte und Wochenplan")]))
      assert {:ok, [safe]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      assert safe.checks.valid? and safe.checks.violations == []
    end

    test "lenient parsing: code fences, a bare list, other fields and junk items are handled", %{
      app: app,
      editor: editor
    } do
      install_ai(
        ~s|Gern!\n```json\n[{"field":"subtitle","text":"Rezepte und Planer"},{"field":"description","text":"nicht angefragt"},{"field":"subtitle","text":""},42]\n```|
      )

      assert {:ok, [%{field: "subtitle", suggested_text: "Rezepte und Planer", rationale: nil}]} =
               Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
    end

    test "an unusable answer is an error and stores nothing", %{tenant: tenant, app: app, editor: editor} do
      for text <- [
            "Ich kann das leider nicht.",
            "{\"suggestions\": []}",
            "{\"suggestions\": [{\"field\": \"name\", \"text\": \"x\"}]}"
          ] do
        install_ai(text)
        assert {:error, %UserError{de: de}} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
        assert de =~ "KI-Antwort"
      end

      assert all(tenant, AsoSuggestion) == []
    end

    test "budget and provider errors of the AI surface as user errors", %{tenant: tenant, app: app, editor: editor} do
      budget = UserError.new("Das KI-Budget ist aufgebraucht.", "The AI budget is used up.")
      install_ai({:error, budget})
      assert {:error, ^budget} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])

      install_ai({:error, :timeout})
      assert {:error, %UserError{en: en}} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      assert en =~ "unavailable"

      Process.put(:aso_ai_configured, false)
      install_ai(answer([]))

      assert {:error, %UserError{en: "No AI access" <> _}} =
               Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])

      assert all(tenant, AsoSuggestion) == []
    end

    test "the same proposal is not stored twice", %{tenant: tenant, app: app, editor: editor} do
      install_ai(answer([item("subtitle", "Rezepte und Planer")]))
      assert {:ok, [first]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      assert {:ok, [second]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      assert first.id == second.id
      assert length(all(tenant, AsoSuggestion)) == 1
    end

    test "validates store, locale and fields", %{app: app, editor: editor} do
      install_ai(answer([]))
      assert {:error, %UserError{}} = Suggestions.generate(editor, app.id, "huawei", "de-DE", ["name"])
      assert {:error, %UserError{}} = Suggestions.generate(editor, app.id, "apple", "???", ["name"])
      assert {:error, %UserError{}} = Suggestions.generate(editor, app.id, "apple", "de-DE", [])
      assert {:error, %UserError{}} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["short_description"])
      assert {:error, %UserError{}} = Suggestions.generate(editor, app.id, "google_play", "de-DE", ["subtitle"])
      refute_received {:ai_call, _, _, _}
    end

    test "nothing is sent to a store: no HTTP request is made", %{app: app, editor: editor} do
      test_pid = self()

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        send(test_pid, {:http, conn.request_path}) && Plug.Conn.send_resp(conn, 500, "")
      end)

      install_ai(answer([item("subtitle", "Rezepte und Planer")]))
      assert {:ok, _} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      refute_received {:http, _}
    end

    test "viewers, restricted users and other tenants cannot generate", %{tenant: tenant, app: app} do
      install_ai(answer([item("subtitle", "Rezepte und Planer")]))
      viewer = SalesFixtures.actor_for(tenant, "viewer")
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [app_fixture(tenant)])
      foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

      for actor <- [viewer, restricted, foreign] do
        assert {:error, %UserError{}} = Suggestions.generate(actor, app.id, "apple", "de-DE", ["subtitle"])
      end

      refute_received {:ai_call, _, _, _}
    end
  end

  describe "demo mode" do
    test "the demo AI answers with valid JSON for aso_suggest and no request leaves the server", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      test_pid = self()

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        send(test_pid, {:http, conn.request_path}) && Plug.Conn.send_resp(conn, 500, "")
      end)

      enable_demo()

      assert AIClient.configured?(tenant.id)

      assert {:ok, suggestions} =
               Suggestions.generate(editor, app.id, "apple", "de-DE", ["name", "subtitle", "keywords", "description"])

      assert Enum.map(suggestions, & &1.field) |> Enum.uniq() == ["name", "subtitle", "keywords", "description"]
      assert Enum.all?(suggestions, &(&1.model == "demo-ki" and &1.kind == "ai"))
      assert Enum.all?(suggestions, &(&1.rationale =~ "Demo-KI"))
      assert Enum.any?(suggestions, & &1.checks.valid?)
      assert length(all(tenant, AsoSuggestion)) == length(suggestions)
      refute_received {:http, _}
    end

    test "english locale gets english texts", %{app: app, editor: editor} do
      enable_demo()
      assert {:ok, suggestions} = Suggestions.generate(editor, app.id, "apple", "en-US", ["subtitle"], variants: 1)
      assert [%{suggested_text: "Simple, clear, every day", checks: %{valid?: true}}] = suggestions
    end
  end

  describe "decide/3" do
    setup %{app: app, editor: editor} do
      install_ai(answer([item("subtitle", "Rezepte und Planer")]))
      {:ok, [suggestion]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      %{suggestion: suggestion}
    end

    test "accepting records who decided and audits; the store is not touched", %{
      tenant: tenant,
      suggestion: suggestion,
      editor: editor
    } do
      assert {:ok, %{status: "accepted", decided_by: decided_by, decided_at: %DateTime{}}} =
               Suggestions.decide(editor, suggestion.id, :accepted)

      assert decided_by == editor.user_id
      assert audit_exists?(tenant, "aso.suggestion_decided", suggestion.id)
      assert {:ok, %{status: "dismissed"}} = Suggestions.decide(editor, suggestion.id, :dismissed)
    end

    test "a suggestion that violates the rules can be dismissed but not accepted", %{app: app, editor: editor} do
      install_ai(answer([item("subtitle", String.duplicate("Rezepte ", 6))]))
      {:ok, [invalid]} = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
      assert invalid.checks.valid? == false

      assert {:error, %UserError{en: "A suggestion that violates the rules cannot be accepted."}} =
               Suggestions.decide(editor, invalid.id, :accepted)

      assert {:ok, %{status: "dismissed"}} = Suggestions.decide(editor, invalid.id, :dismissed)
    end

    test "viewers, restricted users, other tenants and unknown ids are refused", %{
      tenant: tenant,
      suggestion: suggestion,
      editor: editor
    } do
      viewer = SalesFixtures.actor_for(tenant, "viewer")
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [app_fixture(tenant)])
      foreign = SalesFixtures.actor_for(TestTenants.b(), "editor")

      for actor <- [viewer, restricted, foreign] do
        assert {:error, %UserError{}} = Suggestions.decide(actor, suggestion.id, :accepted)
      end

      assert {:error, %UserError{}} = Suggestions.decide(editor, "nope", :accepted)
      assert {:error, %UserError{}} = Suggestions.decide(editor, suggestion.id, :maybe)
      assert [%{status: "proposed"}] = Suggestions.list(editor, suggestion.app_id)
    end
  end

  describe "list/3 and compare/2" do
    test "list filters and orders newest first; inaccessible apps are empty", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      older = SalesFixtures.suggestion_fixture(tenant, app, %{field: "name", suggested_text: "A"})

      newer =
        SalesFixtures.suggestion_fixture(tenant, app, %{
          field: "subtitle",
          suggested_text: "B",
          status: "accepted",
          store: "google_play"
        })

      assert Enum.map(Suggestions.list(editor, app.id), & &1.id) == [newer.id, older.id]
      assert [%{field: "subtitle"}] = Suggestions.list(editor, app.id, status: "accepted")
      assert [%{field: "name"}] = Suggestions.list(editor, app.id, field: "name")
      assert [%{store: "google_play"}] = Suggestions.list(editor, app.id, store: "google_play")
      assert [] = Suggestions.list(editor, app.id, locale: "fr-FR")

      restricted = SalesFixtures.actor_for(tenant, "viewer", apps: [app_fixture(tenant)])
      assert Suggestions.list(restricted, app.id) == []
    end

    test "compare shows the word diff, exact sizes and the rule scores before and after" do
      comparison =
        Suggestions.compare(%{
          field: "subtitle",
          store: "apple",
          locale: "de-DE",
          current_text: "Das beste Rezeptbuch",
          suggested_text: "Rezepte und Planer"
        })

      assert comparison.current == %{length: 20, bytes: 20}
      assert comparison.suggested == %{length: 18, bytes: 18}
      assert {30, "chars"} == {comparison.limit, comparison.unit}
      assert [{:del, "Das beste Rezeptbuch"}, {:ins, "Rezepte und Planer"}] == comparison.diff
      assert comparison.score_after > comparison.score_before
      assert comparison.findings_after < comparison.findings_before

      with_umlauts =
        Suggestions.compare(%{field: "keywords", store: "apple", current_text: nil, suggested_text: "größe,ärger"})

      assert with_umlauts.suggested == %{length: 11, bytes: 14}
      assert with_umlauts.limit == 100 and with_umlauts.unit == "bytes"
    end

    test "compare with the full listing scores the whole listing" do
      listing = %{name: "Kochbuch Pro", subtitle: "Kochbuch Pro Rezepte", keywords: "rezepte,planer"}

      comparison =
        Suggestions.compare(
          %{
            field: "subtitle",
            store: "apple",
            locale: "de-DE",
            current_text: listing.subtitle,
            suggested_text: "Wochenplan und Einkauf"
          },
          listing: listing
        )

      assert comparison.score_after >= comparison.score_before
    end
  end
end
