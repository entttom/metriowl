defmodule ReviewRelay.ASO.RulesTest do
  @moduledoc "Rule catalogue of `ASO.Rules`: every finding id positive and negative, limits in characters and bytes."
  use ExUnit.Case, async: true

  alias ReviewRelay.ASO.{Language, Rules, Text}
  alias ReviewRelay.ASO.Rules.Keywords

  doctest ReviewRelay.ASO.Text
  doctest ReviewRelay.ASO.Rules
  doctest ReviewRelay.ASO.Rules.Copy
  doctest ReviewRelay.ASO.Rules.Keywords

  @description_de """
  Plane deine Woche in wenigen Minuten und koche, was dir schmeckt.

  Mit Kochbuch Pro findest du Rezepte für jeden Tag. Du speicherst deine Favoriten und teilst sie mit deiner Familie.
  Die Einkaufsliste entsteht automatisch aus dem Wochenplan. Das spart Zeit und verhindert doppelte Einkäufe.

  Funktionen:
  - Wochenplaner mit Drag and Drop
  - Einkaufsliste für alle Zutaten
  - Rezepte offline lesen
  - Nährwerte pro Portion

  Wir freuen uns über dein Feedback. Schreib uns über den Support, wenn du Fragen hast.
  """

  defp good_apple do
    %{
      store: "apple",
      locale: "de-DE",
      name: "Kochbuch Pro",
      subtitle: "Rezepte, Planer und Einkauf",
      keywords: "wochenplan,mahlzeiten,vegan,schnell,gesund,backen,einkaufsliste,zutaten",
      promotional_text: "Neue Rezepte für den Herbst sind da.",
      description: @description_de,
      whats_new: "Der Wochenplaner merkt sich jetzt deine letzte Ansicht."
    }
  end

  defp good_google do
    %{
      store: "google_play",
      locale: "de-DE",
      name: "Kochbuch Pro",
      short_description: "Wochenplaner, Rezepte und Einkaufsliste für deine Küche",
      description: @description_de
    }
  end

  defp ids(analysis), do: analysis.findings |> Enum.map(& &1.id) |> Enum.uniq()
  defp ids_for(analysis, field), do: analysis.findings |> Enum.filter(&(&1.field == field)) |> Enum.map(& &1.id)
  defp finding(analysis, id), do: Enum.find(analysis.findings, &(&1.id == id))

  describe "baseline" do
    test "a clean Apple listing has no errors or warnings and a high score" do
      result = Rules.analyze(good_apple())
      assert Enum.filter(result.findings, &(&1.severity in ["error", "warning"])) == []
      assert result.score >= 90

      assert result.stats["fields"]["name"] == %{
               "filled" => true,
               "length" => 12,
               "bytes" => 12,
               "limit" => 30,
               "unit" => "chars"
             }

      assert result.stats["keyword_count"] == 8
      assert result.stats["language"] == "de"
    end

    test "a clean Google Play listing has no errors or warnings" do
      result = Rules.analyze(good_google())
      assert Enum.filter(result.findings, &(&1.severity in ["error", "warning"])) == []
    end

    test "analysis is idempotent and deterministic" do
      listing = Map.merge(good_apple(), %{keywords: "a, a ,rezepte,rezept,app", name: "KOCHBUCH PRO #1"})
      assert Rules.analyze(listing) == Rules.analyze(listing)
      assert Rules.analyze(Rules.normalize(listing)) == Rules.analyze(listing)
    end

    test "findings carry id, severity, field, both messages and are sorted by severity" do
      result =
        Rules.analyze(%{store: "apple", locale: "de-DE", name: "KOCHBUCH PRO #1", keywords: String.duplicate("ä", 51)})

      for f <- result.findings do
        assert is_binary(f.id) and f.severity in ["error", "warning", "info"]
        assert is_binary(f.message_de) and f.message_de != "" and is_binary(f.message_en) and f.message_en != ""
        assert is_map(f.data)
      end

      ranks = Enum.map(result.findings, &Enum.find_index(["error", "warning", "info"], fn s -> s == &1.severity end))
      assert ranks == Enum.sort(ranks)
    end

    test "unknown store yields no score" do
      assert %{score: nil, findings: [], stats: %{"fields" => %{}}} = Rules.analyze(%{name: "x"})
      assert %{score: nil} = Rules.analyze(%{name: "x"}, store: "nope")
    end

    test "score is 100 minus penalties (error 15, warning 6, info 1), 0 for an empty listing" do
      result = Rules.analyze(%{store: "google_play", name: "Foo", short_description: "Kurz", description: "x"})
      penalty = result.findings |> Enum.map(&%{"error" => 15, "warning" => 6, "info" => 1}[&1.severity]) |> Enum.sum()
      assert result.score == max(0, 100 - penalty)
      assert Rules.analyze(%{store: "apple"}).score == 0
    end
  end

  describe "limits" do
    test "limit table per store" do
      assert Rules.limits("apple")["keywords"] == %{max: 100, unit: :bytes}
      assert Rules.limits("google_play")["short_description"] == %{max: 80, unit: :chars}
      assert Rules.stores() == ["apple", "google_play"]
      assert Rules.fields("google_play") == ~w(name short_description description)
    end

    test "limit_exceeded counts characters for names and bytes for keywords (umlauts and emoji)" do
      assert ids_for(Rules.analyze(%{store: "apple", name: String.duplicate("ä", 30)}), "name") == ["near_limit"]
      refute "limit_exceeded" in ids(Rules.analyze(%{store: "apple", name: String.duplicate("ä", 30)}))
      assert "limit_exceeded" in ids(Rules.analyze(%{store: "apple", name: String.duplicate("ä", 31)}))

      # 50 umlauts = 100 bytes fit, 51 umlauts = 102 bytes do not
      assert Rules.validate_field("apple", "keywords", String.duplicate("ä", 50)) == []

      assert [%{id: "limit_exceeded", data: %{"length" => 102, "unit" => "bytes"}}] =
               Rules.validate_field("apple", "keywords", String.duplicate("ä", 51))

      # an emoji is one character but 4 bytes
      emoji = String.duplicate("😀", 26)
      assert Rules.measure(emoji, :chars) == 26 and Rules.measure(emoji, :bytes) == 104
      assert [%{id: "limit_exceeded"}] = Rules.validate_field("apple", "keywords", emoji, limit_only: true)
      assert Rules.validate_field("apple", "name", String.duplicate("😀", 30), limit_only: true) == []
    end

    test "Google Play short description limit is 80 characters" do
      assert Rules.validate_field("google_play", "short_description", String.duplicate("a", 80)) == []

      assert [%{id: "limit_exceeded"}] =
               Rules.validate_field("google_play", "short_description", String.duplicate("a", 81))

      assert "limit_exceeded" in Enum.map(
               Rules.validate_field("google_play", "description", String.duplicate("a", 4001)),
               & &1.id
             )
    end

    test "near_limit and field_underused" do
      assert "near_limit" in ids(Rules.analyze(%{store: "apple", name: String.duplicate("a", 28)}))
      refute "near_limit" in ids(Rules.analyze(%{store: "apple", name: "Kurz"}))
      assert "field_underused" in ids(Rules.analyze(%{store: "apple", name: "Kochbuch", subtitle: "Rezepte"}))

      refute "field_underused" in ids(
               Rules.analyze(%{store: "apple", name: "Kochbuch", subtitle: "Rezepte, Planer und Einkauf"})
             )
    end

    test "empty_field severity depends on the field" do
      result = Rules.analyze(%{store: "apple", locale: "de-DE", name: "Kochbuch"})
      sev = Map.new(Enum.filter(result.findings, &(&1.id == "empty_field")), &{&1.field, &1.severity})

      assert sev == %{
               "subtitle" => "warning",
               "keywords" => "warning",
               "promotional_text" => "info",
               "description" => "error",
               "whats_new" => "info"
             }

      assert "empty_field" not in ids_for(result, "name")
      assert %{severity: "error"} = finding(Rules.analyze(%{store: "google_play", description: "x"}), "empty_field")
    end

    test "blank strings and control characters count as empty / are removed" do
      assert ids_for(Rules.analyze(%{store: "apple", name: "   \n"}), "name") == ["empty_field"]
      assert Rules.normalize(%{name: "  Foo\u0000 "}).name == "Foo"
    end
  end

  describe "keyword field" do
    defp kw(keywords, extra \\ %{}),
      do: Rules.analyze(Map.merge(%{store: "apple", locale: "de-DE", keywords: keywords}, extra))

    test "keywords_space_after_comma counts the wasted bytes" do
      result = kw("rezepte, planer , einkauf")
      assert %{data: %{"wasted_bytes" => 3}} = finding(result, "keywords_space_after_comma")
      refute "keywords_space_after_comma" in ids(kw("rezepte,planer,einkauf"))
      assert result.stats["wasted_bytes"] == 3
    end

    test "keywords_empty_term" do
      assert "keywords_empty_term" in ids(kw("rezepte,,planer,"))
      refute "keywords_empty_term" in ids(kw("rezepte,planer"))
    end

    test "keywords_duplicate" do
      result = kw("rezepte,planer,Rezepte")
      assert %{data: %{"terms" => ["Rezepte"], "wasted_bytes" => 8}} = finding(result, "keywords_duplicate")
      refute "keywords_duplicate" in ids(kw("rezepte,planer"))
    end

    test "keywords_duplicate_of_title and keywords_duplicate_of_subtitle" do
      result = kw("kochbuch,planer,einkauf", %{name: "Kochbuch Pro", subtitle: "Planer und Einkauf"})
      assert %{data: %{"terms" => ["kochbuch"]}} = finding(result, "keywords_duplicate_of_title")
      assert %{data: %{"terms" => terms}} = finding(result, "keywords_duplicate_of_subtitle")
      assert terms == ["planer", "einkauf"]
      refute "keywords_duplicate_of_title" in ids(kw("planer", %{name: "Kochbuch Pro"}))
      refute "keywords_duplicate_of_subtitle" in ids(kw("planer", %{subtitle: "Einkauf"}))
    end

    test "keywords_plural_singular" do
      assert %{data: %{"pairs" => [["rezept", "rezepte"]]}} =
               finding(kw("rezept,rezepte,planer"), "keywords_plural_singular")

      refute "keywords_plural_singular" in ids(kw("rezept,planer"))
      assert Keywords.plural_pair?("category", "categories", "en")
      refute Keywords.plural_pair?("rezept", "rezept", "de")
    end

    test "keywords_short_term (each keyword needs more than 2 characters)" do
      assert %{data: %{"terms" => ["ab", "x"]}} = finding(kw("ab,rezepte,x"), "keywords_short_term")
      refute "keywords_short_term" in ids(kw("abc,rezepte"))
    end

    test "keywords_generic_term" do
      assert %{data: %{"terms" => ["app", "und"]}} = finding(kw("app,rezepte,und"), "keywords_generic_term")
      refute "keywords_generic_term" in ids(kw("rezepte,planer"))
    end

    test "keywords_unused_bytes" do
      assert %{data: %{"free_bytes" => 93}} = finding(kw("rezepte"), "keywords_unused_bytes")
      refute "keywords_unused_bytes" in ids(kw(String.duplicate("abcdefghi,", 9) <> "abcdefghi"))
    end

    test "keyword rules are not applied to Google Play (no keyword field)" do
      refute Enum.any?(
               ids(Rules.analyze(%{store: "google_play", name: "x", keywords: "a, a"})),
               &String.starts_with?(&1, "keywords_")
             )
    end
  end

  describe "name and subtitle" do
    test "title_stuffing" do
      assert "title_stuffing" in ids(Rules.analyze(%{store: "apple", name: "Rezepte, Kochen, Backen"}))
      assert "title_stuffing" in ids(Rules.analyze(%{store: "apple", name: "Koch - Back - Plan"}))
      assert "title_stuffing" in ids(Rules.analyze(%{store: "apple", name: "Das große Buch der guten Rezepte"}))
      refute "title_stuffing" in ids(Rules.analyze(%{store: "apple", name: "Kochbuch Pro - Rezepte"}))
    end

    test "title_repeated_term" do
      assert "title_repeated_term" in ids(Rules.analyze(%{store: "apple", name: "Rezepte Rezepte"}))
      refute "title_repeated_term" in ids(Rules.analyze(%{store: "apple", name: "Rezepte Planer"}))
    end

    test "subtitle_repeats_title (Apple) and short_description_repeats_title (Google Play)" do
      assert "subtitle_repeats_title" in ids(
               Rules.analyze(%{store: "apple", name: "Kochbuch Pro", subtitle: "Kochbuch Pro Rezepte"})
             )

      refute "subtitle_repeats_title" in ids(
               Rules.analyze(%{store: "apple", name: "Kochbuch Pro", subtitle: "Rezepte und Planer"})
             )

      assert "short_description_repeats_title" in ids(
               Rules.analyze(%{store: "google_play", name: "Kochbuch", short_description: "kochbuch"})
             )

      refute "short_description_repeats_title" in ids(
               Rules.analyze(%{store: "google_play", name: "Kochbuch", short_description: "Rezepte planen"})
             )
    end

    test "all_caps" do
      assert "all_caps" in ids_for(Rules.analyze(%{store: "apple", name: "KOCHBUCH"}), "name")
      assert "all_caps" in ids_for(Rules.analyze(%{store: "apple", subtitle: "MEGA REZEPTE"}), "subtitle")

      refute "all_caps" in ids_for(
               Rules.analyze(%{store: "apple", name: "Kochbuch Pro", subtitle: "Rezepte für alle"}),
               "name"
             )

      refute "all_caps" in ids_for(Rules.analyze(%{store: "apple", name: "ZDF"}), "name")

      long =
        "Plane deine Woche. Das ist GRATIS und SUPER und TOLL und EINFACH für alle Köche, die gern planen und kochen."

      assert "all_caps" in ids_for(Rules.analyze(%{store: "apple", description: long}), "description")
    end

    test "emoji (error in a Google Play title)" do
      assert %{severity: "warning"} = finding(Rules.analyze(%{store: "apple", name: "Koch 🍳 Buch"}), "emoji")

      assert %{severity: "error", field: "name"} =
               finding(Rules.analyze(%{store: "google_play", name: "Koch 🍳 Buch"}), "emoji")

      refute "emoji" in ids(Rules.analyze(%{store: "apple", name: "Koch Buch", description: "Lecker 🍳 kochen"}))
    end

    test "special_characters and repeated characters" do
      assert "special_characters" in ids(Rules.analyze(%{store: "apple", name: "Koch★Buch™"}))
      assert "special_characters" in ids(Rules.analyze(%{store: "apple", name: "Kochbuch!!!"}))
      refute "special_characters" in ids(Rules.analyze(%{store: "apple", name: "Kochbuch: Pro & Plan"}))
    end

    test "url_in_text severity depends on the field" do
      result =
        Rules.analyze(%{
          store: "apple",
          name: "Koch www.koch.de",
          description: "Mehr auf https://koch.example/info lesen"
        })

      sev = Map.new(Enum.filter(result.findings, &(&1.id == "url_in_text")), &{&1.field, &1.severity})
      assert sev == %{"name" => "warning", "description" => "info"}
      refute "url_in_text" in ids(Rules.analyze(%{store: "apple", name: "Kochbuch"}))
    end
  end

  describe "claims" do
    test "prohibited_claim: rankings and superlatives" do
      for text <- [
            "#1 Kochbuch",
            "Nr. 1 Kochbuch",
            "Number one recipes",
            "Beste Rezepte",
            "The best recipe app",
            "Marktführer",
            "Award-winning cooking"
          ] do
        assert "prohibited_claim" in ids_for(Rules.analyze(%{store: "apple", name: text}), "name"), text
      end

      refute "prohibited_claim" in ids(
               Rules.analyze(%{store: "apple", name: "Kochbuch Pro", subtitle: "Rezepte und Planer"})
             )

      refute "prohibited_claim" in ids(Rules.analyze(%{store: "apple", name: "Bestellung Plan"}))
    end

    test "prohibited_claim severity: error for Google Play titles, info for 'best' in a description" do
      assert %{severity: "error"} =
               finding(Rules.analyze(%{store: "google_play", name: "#1 Kochbuch"}), "prohibited_claim")

      assert %{severity: "warning"} = finding(Rules.analyze(%{store: "apple", name: "#1 Kochbuch"}), "prohibited_claim")
      result = Rules.analyze(%{store: "apple", description: "Wir wollen die besten Rezepte zeigen."})
      assert %{severity: "info", field: "description"} = finding(result, "prohibited_claim")
    end

    test "price_or_promotion_term" do
      for text <- ["Kochbuch gratis", "Kochbuch FREE", "Rezepte kostenlos", "50% off", "Nur 0,99 €", "Sale"] do
        assert "price_or_promotion_term" in ids(Rules.analyze(%{store: "apple", subtitle: text})), text
      end

      assert %{severity: "error"} =
               finding(Rules.analyze(%{store: "google_play", name: "Kochbuch Free"}), "price_or_promotion_term")

      refute "price_or_promotion_term" in ids(Rules.analyze(%{store: "apple", subtitle: "Rezepte und Planer"}))
      # promotional text exists to announce offers
      refute "price_or_promotion_term" in ids(Rules.analyze(%{store: "apple", promotional_text: "Jetzt 20% Rabatt"}))
    end

    test "competitor_or_store_name: other platform, own store, extra forbidden terms" do
      assert %{severity: "warning"} =
               finding(
                 Rules.analyze(%{store: "apple", description: "Auch für Android erhältlich"}),
                 "competitor_or_store_name"
               )

      assert %{severity: "warning"} =
               finding(
                 Rules.analyze(%{store: "google_play", description: "Jetzt im App Store"}),
                 "competitor_or_store_name"
               )

      refute "competitor_or_store_name" in ids(
               Rules.analyze(%{store: "apple", description: "Funktioniert auf iPhone und iPad"})
             )

      result = Rules.analyze(%{store: "apple", keywords: "chefkoch,rezepte"}, forbidden_terms: ["Chefkoch"])

      assert %{severity: "error", field: "keywords", data: %{"kind" => "forbidden"}} =
               finding(result, "competitor_or_store_name")

      refute "competitor_or_store_name" in ids(
               Rules.analyze(%{store: "apple", keywords: "rezepte"}, forbidden_terms: ["Chefkoch"])
             )
    end
  end

  describe "description" do
    test "description_too_short" do
      assert "description_too_short" in ids(Rules.analyze(%{store: "apple", description: "Kurz."}))
      refute "description_too_short" in ids(Rules.analyze(good_apple()))
    end

    test "description_short_first_paragraph and description_long_first_paragraph" do
      body = String.duplicate("Das ist ein Satz über Rezepte und Planung. ", 10)

      assert "description_short_first_paragraph" in ids(
               Rules.analyze(%{store: "apple", description: "Hallo!\n\n" <> body})
             )

      assert "description_long_first_paragraph" in ids(
               Rules.analyze(%{store: "apple", description: String.duplicate("Das ist ein Satz über Rezepte. ", 20)})
             )

      refute "description_short_first_paragraph" in ids(Rules.analyze(good_apple()))
      refute "description_long_first_paragraph" in ids(Rules.analyze(good_apple()))
    end

    test "description_long_sentences" do
      long =
        String.duplicate(
          "Diese Anwendung hilft dir dabei, jeden einzelnen Tag der Woche so zu planen, dass du immer genau weißt, was auf den Tisch kommt, ohne lange nachdenken zu müssen. ",
          4
        )

      result = Rules.analyze(%{store: "apple", locale: "de-DE", description: long})
      assert %{data: %{"average" => avg}} = finding(result, "description_long_sentences")
      assert avg > 20
      refute "description_long_sentences" in ids(Rules.analyze(good_apple()))
    end

    test "description_low_readability (German, Amstad)" do
      hard =
        String.duplicate(
          "Die Weiterentwicklungsmöglichkeiten verschiedenartigster Ernährungsgewohnheiten erfordern differenzierteste Betrachtungsweisen. ",
          6
        )

      assert Text.reading_ease(hard, "de") < 30
      assert "description_low_readability" in ids(Rules.analyze(%{store: "apple", locale: "de-DE", description: hard}))
      refute "description_low_readability" in ids(Rules.analyze(good_apple()))
      assert Text.reading_ease("zu kurz", "de") == nil
      assert Text.reading_ease(String.duplicate("It is a good app. ", 12), "en") > 60
    end

    test "description_repetition" do
      filler = "Das ist toll für dich und deine Familie, wenn du gern etwas Neues kochen möchtest. "
      repeated = String.duplicate("Rezepte Rezepte Rezepte Rezepte. ", 3) <> String.duplicate(filler, 8)

      assert %{data: %{"term" => "rezepte", "count" => 12}} =
               finding(
                 Rules.analyze(%{store: "apple", locale: "de-DE", description: repeated}),
                 "description_repetition"
               )

      refute "description_repetition" in ids(Rules.analyze(good_apple()))
    end

    test "description_no_structure" do
      assert "description_no_structure" in ids(
               Rules.analyze(%{store: "apple", description: String.duplicate("Ein Satz über Rezepte. ", 50)})
             )

      refute "description_no_structure" in ids(Rules.analyze(good_apple()))
    end

    test "description statistics" do
      stats = Rules.analyze(good_apple()).stats
      assert stats["words"] > 60 and stats["sentences"] >= 8 and stats["paragraphs"] == 4

      assert stats["first_paragraph_length"] ==
               String.length("Plane deine Woche in wenigen Minuten und koche, was dir schmeckt.")
    end
  end

  describe "language and locales" do
    test "language_mismatch: English text in a German locale, wrong script, unknown locale language" do
      en = "This is the easiest way to plan your meals and to save time with all of your recipes."
      result = Rules.analyze(%{store: "apple", locale: "de-DE", description: en <> String.duplicate(" ", 1)})

      assert %{data: %{"expected_language" => "de", "detected_language" => "en"}, field: "description"} =
               finding(result, "language_mismatch")

      assert "language_mismatch" in ids(Rules.analyze(%{store: "apple", locale: "ja", description: en}))
      assert "language_mismatch" in ids(Rules.analyze(%{store: "apple", locale: "sv-SE", description: en}))
      refute "language_mismatch" in ids(Rules.analyze(%{store: "apple", locale: "en-US", description: en}))
      refute "language_mismatch" in ids(Rules.analyze(good_apple()))
      # too short to judge
      refute "language_mismatch" in ids(
               Rules.analyze(%{store: "apple", locale: "de-DE", promotional_text: "Fresh recipes"})
             )
    end

    test "language detection knows de en fr es it pt nl and answers nil when unsure" do
      samples = %{
        "de" => "Das ist die beste Art, deine Woche zu planen und dabei Zeit zu sparen.",
        "en" => "This is the easiest way to plan your week and to save time with it.",
        "fr" => "C'est la meilleure façon de planifier vos repas et de gagner du temps avec nous.",
        "es" => "Esta es la mejor manera de planificar tus comidas y de ahorrar tiempo con ella.",
        "it" => "Questo è il modo migliore per pianificare i tuoi pasti e per risparmiare tempo con noi.",
        "pt" => "Esta é a melhor maneira de planejar as suas refeições e de economizar tempo com ela.",
        "nl" => "Dit is de beste manier om je maaltijden te plannen en tijd te besparen met ons."
      }

      for {code, text} <- samples, do: assert(Language.detect_code(text) == code, code)
      assert Language.detect_code("Kochbuch Pro") == nil
      assert Language.detect_code(nil) == nil
      assert Language.languages() == ~w(de en es fr it nl pt)
    end

    test "locale_identical_text appears for a sibling of another language only" do
      text = "Plane deine Woche in wenigen Minuten und koche, was dir schmeckt."

      siblings = [
        %{locale: "en-US", description: text},
        %{locale: "de-AT", description: text},
        %{locale: "fr-FR", description: "Autre texte"}
      ]

      result = Rules.analyze(%{store: "apple", locale: "de-DE", description: text}, siblings: siblings)
      assert %{data: %{"locales" => ["en-US"]}, field: "description"} = finding(result, "locale_identical_text")

      refute "locale_identical_text" in ids(
               Rules.analyze(%{store: "apple", locale: "de-DE", description: text},
                 siblings: [%{locale: "de-AT", description: text}]
               )
             )

      refute "locale_identical_text" in ids(Rules.analyze(%{store: "apple", locale: "de-DE", description: text}))
      # brand names are expected to be identical
      refute "locale_identical_text" in ids(
               Rules.analyze(%{store: "apple", locale: "de-DE", name: "Kochbuch Pro"},
                 siblings: [%{locale: "en-US", name: "Kochbuch Pro"}]
               )
             )
    end

    test "locale_missing in analyze_set for the primary locale and for review languages" do
      listings = [%{locale: "en-US"}]

      result =
        Rules.analyze_set(listings,
          store: "apple",
          primary_locale: "de-DE",
          review_languages: %{"fr" => 12, "es" => 2, "en" => 40}
        )

      assert [
               %{severity: "warning", data: %{"reason" => "primary_locale", "language" => "de"}},
               %{
                 severity: "info",
                 data: %{"reason" => "review_language", "language" => "fr", "review_count" => 12, "locale" => "fr-FR"}
               }
             ] =
               result.findings

      assert result.score == 93

      complete =
        Rules.analyze_set([%{locale: "de-DE"}, %{locale: "en-US"}],
          primary_locale: "de-DE",
          review_languages: %{"en" => 9}
        )

      assert complete.findings == [] and complete.score == 100
      assert %{score: nil, findings: []} = Rules.analyze_set([], primary_locale: "de-DE")
    end
  end

  describe "validate_field/4 content rules" do
    test "suggestions are checked against limits and content rules with the other fields as context" do
      context = %{name: "Kochbuch Pro", subtitle: "Rezepte und Planer"}

      ids = fn text ->
        "keywords" |> then(&Rules.validate_field("apple", &1, text, context: context)) |> Enum.map(& &1.id)
      end

      assert ids.("kochbuch,wochenplan") == ["keywords_duplicate_of_title"]
      assert ids.("wochenplan,einkauf") == []
      assert [%{id: "prohibited_claim"}] = Rules.validate_field("apple", "name", "Das beste Kochbuch")
      assert [] = Rules.validate_field("apple", "name", "Kochbuch Pro")

      mismatch =
        Rules.validate_field(
          "apple",
          "description",
          "This is the easiest way to plan your meals and to save time with it.",
          locale: "de-DE"
        )

      assert "language_mismatch" in Enum.map(mismatch, & &1.id)
      assert Rules.validate_field("apple", "unknown_field", String.duplicate("x", 9999)) == []
    end
  end

  describe "text helpers" do
    test "fold removes diacritics and sharp s; language_of takes the base language" do
      assert Text.fold("Größe ÄÖÜ café") == "grosse aou cafe"
      assert Text.language_of("zh-Hans") == "zh" and Text.language_of("es_419") == "es" and Text.language_of("") == nil
    end

    test "script share recognises text in the wrong script" do
      assert Text.script_share("これは日本語のテキストです", "ja") == 1.0
      assert Text.script_share("This is English", "ja") == 0.0
      assert Text.script_share("This is English", "en") == 1.0
    end
  end
end
