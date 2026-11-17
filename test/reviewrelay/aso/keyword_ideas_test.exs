defmodule ReviewRelay.ASO.KeywordIdeasTest do
  @moduledoc "Keyword ideas from reviews: extraction rules (de/en), classification, privacy, persistence and authorization."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures, only: [reviews: 3, install_ai: 1, enable_demo: 0]
  import ReviewRelay.ReviewsFixtures, only: [all: 2]

  alias ReviewRelay.ASO.{AsoKeywordIdea, KeywordExtractor, KeywordIdeas, Listings}
  alias ReviewRelay.{SalesFixtures, TestTenants, UserError}

  @de [
    {5, "de", "Super Planer", "Der Wochenplaner ist super. Die Einkaufsliste spart mir viel Zeit."},
    {5, "de", "Genau richtig", "Wochenplaner und Einkaufsliste, genau was ich brauchte."},
    {4, "de", "Täglich im Einsatz", "Ich nutze den Wochenplaner jeden Tag, sehr praktisch."},
    {4, "de", "Übersichtlich", "Tolle App, der Wochenplaner ist übersichtlich."},
    {4, "de", "Dark Mode", "Ein Dark Mode wäre schön, bitte hinzufügen."},
    {3, "de", "Fehlt noch", "Mir fehlt ein Dark Mode."},
    {4, "de", "Wunsch", "Ich wünsche mir einen Dark Mode."},
    {4, "de", "Praktisch", "Die Einkaufsliste nutze ich unterwegs im Supermarkt."},
    {4, "de", "Einkauf", "Unterwegs im Laden ist die Einkaufsliste Gold wert."},
    {5, "de", "Super", "Im Urlaub und unterwegs hilft mir die Einkaufsliste."},
    {1, "de", "Absturz", "Ständig Absturz beim Start, unbrauchbar."},
    {1, "de", "Absturz", "Absturz nach dem Update, schade."},
    {2, "de", "Absturz", "Wieder ein Absturz heute."},
    {5, "de", "Kontakt", "Super Rezepte. Meldet euch unter max.mustermann@example.com oder 0171 1234567 bei mir."},
    {4, "de", "Kontakt", "Gute Rezepte, mail an max.mustermann@example.com bitte."},
    {4, "de", "Kontakt", "Schöne Rezepte, siehe https://max-mustermann.example/profil."}
  ]

  @en [
    {5, "en", "Great", "The meal planner is great and the meal planner saves me time."},
    {5, "en", "Love it", "Love the meal planner, it works perfectly."},
    {4, "en", "Nice", "The meal planner is very helpful for the whole family."},
    {3, "en", "Wish", "I wish there was an Apple Watch app."},
    {4, "en", "Watch", "Would love an Apple Watch app, please add it."},
    {3, "en", "Missing", "Apple Watch support is missing."}
  ]

  defp extract(entries, opts \\ []) do
    entries
    |> Enum.with_index(1)
    |> Enum.map(fn {{rating, language, title, body}, index} ->
      %{id: "r#{index}", rating: rating, language: language, text: title <> ". " <> body}
    end)
    |> KeywordExtractor.extract(opts)
  end

  defp idea(ideas, language, term), do: Enum.find(ideas, &(&1.language == language and &1.term == term))

  describe "extraction rules" do
    test "German terms are counted per distinct review and need the minimum mentions" do
      ideas = extract(@de)
      assert %{mentions: 4, category: "strength", rating_avg: avg} = idea(ideas, "de", "wochenplaner")
      assert avg == 4.5
      assert idea(ideas, "de", "einkaufsliste")
      # fewer than 3 mentions
      assert idea(extract(@de, min_mentions: 6), "de", "einkaufsliste") == nil
      # stop words, noise words and numbers never become terms
      terms = Enum.map(ideas, & &1.term)
      refute Enum.any?(terms, &(&1 in ["und", "der", "die", "app", "super", "ist"]))
    end

    test "a wish pattern makes a requested feature, also across languages" do
      ideas = extract(@de ++ @en)
      assert %{category: "requested_feature", mentions: 3} = idea(ideas, "de", "dark mode")
      assert %{category: "requested_feature"} = idea(ideas, "en", "apple watch")
    end

    test "a capability is an existing feature only when the listing, release notes or expectations show it" do
      without_evidence = extract(@de)
      # praised a lot, but nothing in the listing proves the capability: a strength, not an existing feature
      assert idea(without_evidence, "de", "wochenplaner").category == "strength"

      from_listing = extract(@de, listing_texts: ["Mit dem Wochenplaner und der Einkaufsliste planst du die Woche."])
      assert idea(from_listing, "de", "wochenplaner").category == "existing_feature"
      assert idea(from_listing, "de", "einkaufsliste").category == "existing_feature"

      from_notes = extract(@de, release_notes: ["Der Wochenplaner merkt sich jetzt die letzte Ansicht."])
      assert idea(from_notes, "de", "wochenplaner").category == "existing_feature"

      from_expected = extract(@en, expected: ["Meal planner for the week"])
      assert idea(from_expected, "en", "meal planner").category == "existing_feature"
    end

    test "praise alone is not evidence: it makes a strength" do
      strong = for n <- 1..4, do: {5, "en", "Love #{n}", "Love the barcode scanner, it is fantastic."}
      assert %{category: "strength"} = idea(extract(strong), "en", "barcode scanner")
    end

    test "an unsupported capability is a requested feature even if it is in the listing text" do
      ideas = extract(@en, unsupported: ["Apple Watch"], listing_texts: ["Apple Watch"])
      assert %{category: "requested_feature"} = idea(ideas, "en", "apple watch")
    end

    test "use-case phrases are recognised" do
      assert %{category: "use_case", mentions: 3} = idea(extract(@de), "de", "unterwegs")
    end

    test "rating awareness drops complaint topics" do
      assert idea(extract(@de), "de", "absturz") == nil
      # unless they are a requested or existing feature
      assert %{category: "existing_feature"} = idea(extract(@de, listing_texts: ["Absturz-Bericht"]), "de", "absturz")
    end

    test "singular and plural forms are merged and a bigram replaces its unigram" do
      entries =
        for {n, word} <- Enum.with_index(["Rezept", "Rezepte", "Rezept", "Rezepte"], 1),
            do: {4, "de", "Titel #{n}", "Ich suche jeden Tag ein neues #{word} im Archiv."}

      ideas = extract(entries)
      assert [%{term: term, mentions: 4}] = Enum.filter(ideas, &String.starts_with?(&1.term, "rezept"))
      assert term in ["rezept", "rezepte"]

      assert %{mentions: 3} = idea(extract(@en), "en", "meal planner")
      assert idea(extract(@en), "en", "planner") == nil
    end

    test "evidence holds at most five review ids and no text; e-mail addresses, links and numbers never become terms" do
      ideas = extract(@de ++ @de)
      assert Enum.all?(ideas, &(length(&1.evidence) <= 5))
      assert Enum.all?(ideas, fn idea -> Enum.all?(idea.evidence, &String.starts_with?(&1, "r")) end)

      terms = ideas |> extract_terms()
      refute Enum.any?(terms, &(&1 =~ "mustermann" or &1 =~ "example" or &1 =~ "1234" or &1 =~ "@"))
    end

    test "evidence keeps the input order of the reviews (newest first), also after merging plural forms" do
      entries =
        for index <- 1..8 do
          term = if rem(index, 2) == 0, do: "Rezepte", else: "Rezept"
          {5, "de", "Eintrag #{index}", "Das #{term} Angebot hier gefällt mir sehr gut."}
        end

      assert %{evidence: evidence} = idea(extract(entries), "de", "rezept") || idea(extract(entries), "de", "rezepte")
      assert evidence == ["r1", "r2", "r3", "r4", "r5"]
    end

    test "reviews without a language are assigned by detection, then by the default language" do
      entries =
        for n <- 1..3,
            do: %{
              id: "x#{n}",
              rating: 4,
              language: nil,
              text: "The meal planner is something that I use with my family every single day."
            }

      assert Enum.any?(KeywordExtractor.extract(entries), &(&1.language == "en" and &1.term == "meal planner"))

      short = for n <- 1..3, do: %{id: "s#{n}", rating: 4, language: nil, text: "Wochenplaner"}
      assert Enum.any?(KeywordExtractor.extract(short, default_language: "de"), &(&1.language == "de"))
    end

    test "other languages use their own stop words" do
      fr =
        for n <- 1..3,
            do: %{id: "f#{n}", rating: 5, language: "fr", text: "J'adore la liste de courses, elle est très pratique."}

      assert %{language: "fr", term: term} = hd(KeywordExtractor.extract(fr))
      assert term =~ "courses" or term =~ "liste"
      assert KeywordExtractor.languages() == ~w(de en es fr it nl pt)
    end

    test "the result is deterministic" do
      assert extract(@de ++ @en) == extract(@de ++ @en)
    end
  end

  defp extract_terms(ideas), do: Enum.map(ideas, & &1.term)

  describe "generate/3, list/3, set_status/3" do
    setup do
      tenant = TestTenants.a()
      app = app_fixture(tenant, %{primary_locale: "de-DE"})
      reviews(tenant, app, @de ++ @en)
      %{tenant: tenant, app: app, editor: SalesFixtures.actor_for(tenant, "editor")}
    end

    test "stores ideas per language with evidence ids only and audits without texts", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      {:ok, _} =
        Listings.save_manual(editor, app.id, "apple", "de-DE", %{
          name: "Kochbuch",
          description: "Der Wochenplaner und die Einkaufsliste."
        })

      assert {:ok, ideas} = KeywordIdeas.generate(editor, app.id)

      assert %{category: "existing_feature", locale: "de", status: "suggested", mentions: 4} =
               Enum.find(ideas, &(&1.term == "wochenplaner"))

      assert %{category: "requested_feature"} = Enum.find(ideas, &(&1.term == "dark mode"))
      assert %{locale: "en", category: "strength"} = Enum.find(ideas, &(&1.term == "meal planner"))
      assert Enum.sort_by(ideas, &{-&1.mentions, &1.term}) == ideas

      review_ids = tenant |> all(ReviewRelay.Reviews.Review) |> MapSet.new(& &1.id)
      assert Enum.all?(ideas, fn idea -> Enum.all?(idea.evidence, &MapSet.member?(review_ids, &1)) end)

      stored = all(tenant, AsoKeywordIdea)

      refute Enum.any?(
               stored,
               &(String.contains?(&1.evidence_json, "Wochenplaner") or String.contains?(&1.term, "mustermann"))
             )

      assert ReviewRelay.ReviewsFixtures.audit_exists?(tenant, "aso.keywords_generated", app.id)
    end

    test "regenerating keeps decided statuses and removes stale undecided ideas", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      {:ok, ideas} = KeywordIdeas.generate(editor, app.id)
      planner = Enum.find(ideas, &(&1.term == "wochenplaner"))
      stale = SalesFixtures.keyword_idea_fixture(tenant, app, %{locale: "de", term: "veraltet", status: "suggested"})
      kept = SalesFixtures.keyword_idea_fixture(tenant, app, %{locale: "de", term: "gemerkt", status: "accepted"})

      assert {:ok, %{status: "accepted"}} = KeywordIdeas.set_status(editor, planner.id, "accepted")
      assert {:ok, _} = KeywordIdeas.generate(editor, app.id)

      terms = KeywordIdeas.list(editor, app.id) |> Map.new(&{&1.term, &1.status})
      assert terms["wochenplaner"] == "accepted"
      assert terms["gemerkt"] == "accepted"
      refute Map.has_key?(terms, "veraltet")
      assert is_binary(stale.id) and is_binary(kept.id)
    end

    test "list filters by locale, category and status", %{app: app, editor: editor} do
      {:ok, _} = KeywordIdeas.generate(editor, app.id)
      assert Enum.all?(KeywordIdeas.list(editor, app.id, locale: "de-DE"), &(&1.locale == "de"))

      assert Enum.all?(
               KeywordIdeas.list(editor, app.id, category: "requested_feature"),
               &(&1.category == "requested_feature")
             )

      assert KeywordIdeas.list(editor, app.id, status: "dismissed") == []
      assert length(KeywordIdeas.list(editor, app.id, limit: 2)) == 2
      assert {:ok, only_en} = KeywordIdeas.generate(editor, app.id, locale: "en")
      assert Enum.all?(only_en, &(&1.locale == "en"))
    end

    test "viewers can read but neither generate nor change the status", %{tenant: tenant, app: app, editor: editor} do
      {:ok, [first | _]} = KeywordIdeas.generate(editor, app.id)
      viewer = SalesFixtures.actor_for(tenant, "viewer")

      assert {:error, %UserError{}} = KeywordIdeas.generate(viewer, app.id)
      assert {:error, %UserError{}} = KeywordIdeas.set_status(viewer, first.id, "dismissed")
      assert KeywordIdeas.list(viewer, app.id) != []
      assert {:error, %UserError{}} = KeywordIdeas.set_status(editor, first.id, "bogus")
    end

    test "restricted users and other tenants see and change nothing", %{tenant: tenant, app: app, editor: editor} do
      {:ok, [first | _]} = KeywordIdeas.generate(editor, app.id)
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [app_fixture(tenant)])
      foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

      for actor <- [restricted, foreign] do
        assert KeywordIdeas.list(actor, app.id) == []
        assert {:error, %UserError{}} = KeywordIdeas.generate(actor, app.id)
        assert {:error, %UserError{}} = KeywordIdeas.set_status(actor, first.id, "dismissed")
      end

      assert %{status: "suggested"} = tenant |> all(AsoKeywordIdea) |> Enum.find(&(&1.id == first.id))
    end

    test "AI grouping sees only the terms and drops invented ones", %{app: app, editor: editor, tenant: tenant} do
      assert {:error, %UserError{en: "There are no keyword ideas yet."}} = KeywordIdeas.group_terms(editor, app.id)
      {:ok, _} = KeywordIdeas.generate(editor, app.id)

      install_ai(
        Jason.encode!(%{
          groups: [
            %{label: "Planung", terms: ["wochenplaner", "erfundener begriff"]},
            %{label: "Leer", terms: ["nichts"]},
            %{label: 5}
          ]
        })
      )

      assert {:ok, [%{label: "Planung", terms: ["wochenplaner"]}]} = KeywordIdeas.group_terms(editor, app.id)

      assert_received {:ai_call, "aso_keywords", %{input: input}, _opts}
      assert input =~ "wochenplaner (descriptive, 4 mentions)" or input =~ "wochenplaner (strength, 4 mentions)"
      refute input =~ "Streng" or input =~ "mustermann"

      assert {:error, %UserError{}} = KeywordIdeas.group_terms(SalesFixtures.actor_for(tenant, "viewer"), app.id)
      Application.delete_env(:reviewrelay, :aso_ai_client)
      enable_demo()
      assert {:ok, groups} = KeywordIdeas.group_terms(editor, app.id)
      assert groups != [] and Enum.all?(groups, &(&1.terms != []))
    end

    test "expectations of the app steer the classification", %{tenant: tenant, app: app, editor: editor} do
      ReviewRelay.Fixtures.create!(tenant, ReviewRelay.Intelligence.AppMetadataExpectation, %{
        app_id: app.id,
        expected_capabilities: "Wochenplaner\nEinkaufsliste",
        unsupported_capabilities: "Dark Mode"
      })

      {:ok, ideas} = KeywordIdeas.generate(editor, app.id)
      assert %{category: "existing_feature"} = Enum.find(ideas, &(&1.term == "wochenplaner"))
      assert %{category: "requested_feature"} = Enum.find(ideas, &(&1.term == "dark mode"))
    end
  end
end
