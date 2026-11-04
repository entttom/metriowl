defmodule ReviewRelay.ASO.LocalizationTest do
  @moduledoc "Localisation overview (missing, duplicate, wrong-language texts, limits) and AI localisation proposals."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures
  import ReviewRelay.ReviewsFixtures, only: [audit_exists?: 3, all: 2]

  alias ReviewRelay.ASO.{AsoSuggestion, Listings, Localization}
  alias ReviewRelay.Sales.Filters
  alias ReviewRelay.{SalesFixtures, TestTenants, UserError}

  @de_description "Plane deine Woche in wenigen Minuten und koche, was dir schmeckt. Die Einkaufsliste entsteht automatisch aus dem Wochenplan."
  @en_description "Plan your week in a few minutes and cook what you like. The shopping list is created automatically from the weekly plan."

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Kochbuch Pro", primary_locale: "de-DE"})
    %{tenant: tenant, app: app, editor: SalesFixtures.actor_for(tenant, "editor")}
  end

  defp save(editor, app, store, locale, attrs),
    do: {:ok, _} = Listings.save_manual(editor, app.id, store, locale, attrs)

  describe "overview/2" do
    test "lists locales with filled/missing fields, primary flag, source and limit status", %{app: app, editor: editor} do
      save(editor, app, "apple", "de-DE", %{
        name: "Kochbuch Pro",
        subtitle: String.duplicate("a", 31),
        description: @de_description,
        keywords: String.duplicate("b", 95)
      })

      save(editor, app, "apple", "en-US", %{name: "Kochbuch Pro"})

      overview = Localization.overview(editor, app.id)
      assert [de, en] = overview.locales

      assert %{store: "apple", locale: "de-DE", primary?: true, source: "manual"} = de
      assert de.filled_fields == ["name", "subtitle", "keywords", "description"]
      assert de.missing_fields == ["promotional_text", "whats_new"]
      assert de.limit_status == %{"name" => "ok", "subtitle" => "exceeded", "keywords" => "near", "description" => "ok"}
      assert %{locale: "en-US", primary?: false, filled_fields: ["name"]} = en
      assert overview.limits["apple"]["keywords"] == %{max: 100, unit: :bytes}
      assert overview.limits["google_play"]["short_description"] == %{max: 80, unit: :chars}
    end

    test "missing locales: primary locale, review languages with enough reviews, languages of the other store", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      reviews(
        tenant,
        app,
        List.duplicate({4, "fr", "Bien", "Très bonne application."}, 6) ++
          List.duplicate({4, "es", "Bien", "Muy buena."}, 2) ++ List.duplicate({5, "en", "Great", "Great app."}, 9)
      )

      save(editor, app, "apple", "en-US", %{name: "Kochbuch Pro", description: @en_description})
      save(editor, app, "google_play", "es-ES", %{name: "Kochbuch Pro", description: "Planifica tu semana."})

      %{missing: missing} = Localization.overview(editor, app.id)

      assert %{store: "apple", locale: "de-DE", reason: "primary_locale", review_count: nil} in missing
      assert %{store: "apple", locale: "fr-FR", reason: "review_language", review_count: 6} in missing

      refute Enum.any?(
               missing,
               &(&1.store == "apple" and &1.locale in ["es-ES", "es"] and &1.reason == "review_language")
             )

      assert Enum.any?(missing, &(&1.store == "google_play" and &1.reason == "primary_locale"))
      # en is both a review language and present in the other store: reported once, as review language
      assert [%{reason: "review_language"}] =
               Enum.filter(missing, &(&1.store == "google_play" and &1.locale == "en-US"))

      assert %{store: "apple", locale: "es-ES", reason: "other_store", review_count: 2} in missing
    end

    test "identical texts in locales of different languages are duplicates, same-language locales are not", %{
      app: app,
      editor: editor
    } do
      save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", description: @de_description})
      save(editor, app, "apple", "de-AT", %{name: "Kochbuch Pro", description: @de_description})
      save(editor, app, "apple", "fr-FR", %{name: "Kochbuch Pro", description: @de_description})

      assert %{duplicates: [%{store: "apple", field: "description", locales: ["de-AT", "de-DE", "fr-FR"]}]} =
               Localization.overview(editor, app.id)

      save(editor, app, "apple", "fr-FR", %{
        name: "Kochbuch Pro",
        description: "Planifiez votre semaine en quelques minutes et cuisinez ce que vous aimez."
      })

      assert %{duplicates: []} = Localization.overview(editor, app.id)
    end

    test "texts that do not look like their locale's language are mismatches", %{app: app, editor: editor} do
      save(editor, app, "apple", "en-US", %{name: "Kochbuch Pro", description: @de_description})
      save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", description: @de_description})

      assert %{mismatches: [mismatch]} = Localization.overview(editor, app.id)

      assert mismatch == %{
               store: "apple",
               locale: "en-US",
               field: "description",
               detected_language: "de",
               expected_language: "en"
             }
    end

    test "performance by country comes from the funnel and says whether the language has a listing", %{
      app: app,
      editor: editor
    } do
      save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro"})
      Process.put(:aso_funnel_daily, fn _day -> %{impressions: 100, page_views: 40, first_downloads: 4} end)

      Process.put(:aso_funnel_countries, fn _from, _to ->
        [
          %{
            country: "DE",
            impressions: 900,
            page_views: 300,
            first_downloads: 30,
            redownloads: 1,
            view_rate: 0.33,
            download_rate: 0.1
          },
          %{
            country: "FR",
            impressions: 400,
            page_views: 100,
            first_downloads: 4,
            redownloads: 0,
            view_rate: 0.25,
            download_rate: 0.04
          },
          %{
            country: "XX",
            impressions: 5,
            page_views: 1,
            first_downloads: 0,
            redownloads: 0,
            view_rate: 0.2,
            download_rate: 0.0
          }
        ]
      end)

      listings = Listings.list(editor, app.id)
      filters = Filters.normalize_filters(%{}, today: ~D[2026-11-04])
      result = Localization.performance(editor, app, listings, filters, metrics: ReviewRelay.ASOFakeMetrics)

      assert [
               %{country: "DE", language: "de", localized?: true},
               %{country: "FR", language: "fr", localized?: false},
               %{country: "XX", language: nil, localized?: nil}
             ] = result.by_country

      assert result.availability.status == :ok
    end

    test "without Analytics data the performance part is empty (no zeros) and the rest still works", %{
      app: app,
      editor: editor
    } do
      save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro"})
      assert %{performance: %{by_country: [], availability: %{status: status}}} = Localization.overview(editor, app.id)
      assert status in [:no_source, :empty]
    end

    test "inaccessible apps and other tenants get the empty overview", %{tenant: tenant, app: app, editor: editor} do
      save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro"})
      restricted = SalesFixtures.actor_for(tenant, "viewer", apps: [app_fixture(tenant)])
      foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

      for actor <- [restricted, foreign] do
        assert %{locales: [], missing: [], duplicates: [], mismatches: [], limits: %{"apple" => _}} =
                 Localization.overview(actor, app.id)
      end

      viewer = SalesFixtures.actor_for(tenant, "viewer")
      assert [_] = Localization.overview(viewer, app.id).locales
    end
  end

  describe "suggest/6" do
    setup %{app: app, editor: editor} do
      save(editor, app, "apple", "de-DE", %{
        name: "Kochbuch Pro",
        subtitle: "Rezepte und Planer",
        description: @de_description
      })

      save(editor, app, "google_play", "de-DE", %{
        name: "Kochbuch Pro",
        short_description: "Rezepte sammeln und Woche planen",
        description: @de_description
      })

      :ok
    end

    defp answer(items), do: Jason.encode!(%{suggestions: items})

    test "translates the stored source texts per store, validates against the target limits and language", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      install_ai(
        answer([
          %{field: "subtitle", text: "Recipes and planner", rationale: "ok"},
          %{field: "description", text: @en_description, rationale: "ok"},
          %{field: "short_description", text: "Collect recipes and plan your week with ease today", rationale: "ok"}
        ])
      )

      assert {:ok, suggestions} =
               Localization.suggest(editor, app.id, "de-DE", "en-US", ["subtitle", "description", "short_description"])

      assert Enum.sort(Enum.map(suggestions, &{&1.store, &1.field})) |> Enum.uniq() ==
               [
                 {"apple", "description"},
                 {"apple", "subtitle"},
                 {"google_play", "description"},
                 {"google_play", "short_description"}
               ]
               |> Enum.filter(fn pair -> pair in Enum.map(suggestions, &{&1.store, &1.field}) end)
               |> Enum.sort()

      assert Enum.all?(suggestions, &(&1.locale == "en-US" and &1.kind == "ai" and &1.status == "proposed"))
      assert Enum.all?(suggestions, & &1.checks.valid?)
      assert length(all(tenant, AsoSuggestion)) == length(suggestions)

      assert_received {:ai_call, "aso_localize", %{input: input, instructions: instructions}, _opts}
      assert input =~ "Source locale: de-DE (German)"
      assert input =~ "Rezepte und Planer"
      assert input =~ "Locale: en-US (English)"
      assert instructions =~ "Add NOTHING"
      assert audit_exists?(tenant, "aso.localization_suggested", app.id)
    end

    test "a translation that is too long, in the wrong language or claims unsupported features is flagged", %{
      app: app,
      editor: editor
    } do
      install_ai(
        answer([
          %{field: "subtitle", text: "Recipes, planner, shopping and everything else", rationale: "x"},
          %{field: "description", text: @de_description <> " Zusätzlich gibt es den besten Planer.", rationale: "x"}
        ])
      )

      assert {:ok, suggestions} =
               Localization.suggest(editor, app.id, "de-DE", "en-US", ["subtitle", "description"], store: "apple")

      subtitle = Enum.find(suggestions, &(&1.field == "subtitle"))
      description = Enum.find(suggestions, &(&1.field == "description"))

      refute subtitle.checks.valid?
      assert Enum.any?(subtitle.checks.violations, &(&1.id == "limit_exceeded" and &1.data["limit"] == 30))
      refute description.checks.valid?
      assert Enum.any?(description.checks.violations, &(&1.id == "language_mismatch"))
      assert Enum.any?(description.checks.violations, &(&1.id == "prohibited_claim"))
    end

    test "errors: same locale, missing source text, viewers, other tenants, budget", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      install_ai(answer([%{field: "subtitle", text: "Recipes", rationale: "x"}]))

      assert {:error, %UserError{}} = Localization.suggest(editor, app.id, "de-DE", "de-DE", ["subtitle"])
      assert {:error, %UserError{de: de}} = Localization.suggest(editor, app.id, "fr-FR", "en-US", ["subtitle"])
      assert de =~ "kein Text gespeichert"
      assert {:error, %UserError{}} = Localization.suggest(editor, app.id, "de-DE", "en-US", [])

      assert {:error, %UserError{}} =
               Localization.suggest(editor, app.id, "de-DE", "en-US", ["short_description"], store: "apple")

      for actor <- [
            SalesFixtures.actor_for(tenant, "viewer"),
            SalesFixtures.actor_for(TestTenants.b(), "admin"),
            SalesFixtures.actor_for(tenant, "editor", apps: [app_fixture(tenant)])
          ] do
        assert {:error, %UserError{}} = Localization.suggest(actor, app.id, "de-DE", "en-US", ["subtitle"])
      end

      refute_received {:ai_call, _, _, _}

      budget = UserError.new("Budget aufgebraucht.", "Budget used up.")
      install_ai({:error, budget})
      assert {:error, ^budget} = Localization.suggest(editor, app.id, "de-DE", "en-US", ["subtitle"], store: "apple")
    end

    test "demo mode answers aso_localize without a request", %{app: app, editor: editor} do
      enable_demo()

      assert {:ok, [suggestion | _] = suggestions} =
               Localization.suggest(editor, app.id, "de-DE", "en-US", ["subtitle", "description"], store: "apple")

      assert Enum.map(suggestions, & &1.field) |> Enum.uniq() == ["subtitle", "description"]
      assert suggestion.model == "demo-ki" and suggestion.locale == "en-US"
      assert suggestion.rationale =~ "Demo AI"
    end
  end
end
