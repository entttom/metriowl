defmodule MetriOwl.ASO.AnalysesTest do
  @moduledoc "Stored analyses: per listing and overall, re-use by hash, retention, cross-locale checks, authorization."
  use MetriOwl.DataCase, async: false

  import MetriOwl.ASOFixtures, only: [reviews: 3]
  import MetriOwl.ReviewsFixtures, only: [audit_exists?: 3, all: 2]

  alias MetriOwl.ASO.{Analyses, AsoAnalysis, Listings}
  alias MetriOwl.{SalesFixtures, TestTenants, UserError}

  doctest MetriOwl.ASO.GooglePlayListings
  doctest MetriOwl.ASO.ReviewData

  @de "Plane deine Woche in wenigen Minuten und koche, was dir schmeckt. Die Einkaufsliste entsteht automatisch aus dem Wochenplan."

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Kochbuch Pro", primary_locale: "de-DE"})
    %{tenant: tenant, app: app, editor: SalesFixtures.actor_for(tenant, "editor")}
  end

  defp save(editor, app, store, locale, attrs),
    do: {:ok, _} = Listings.save_manual(editor, app.id, store, locale, attrs)

  test "analyses every listing and adds an overall result per store", %{tenant: tenant, app: app, editor: editor} do
    save(editor, app, "apple", "de-DE", %{
      name: "Kochbuch Pro",
      subtitle: "Kochbuch Pro Rezepte",
      keywords: "a, b",
      description: @de
    })

    save(editor, app, "apple", "en-US", %{name: "Kochbuch Pro", description: @de})

    save(editor, app, "google_play", "de-DE", %{
      name: "Kochbuch Pro",
      short_description: "Rezepte planen",
      description: @de
    })

    assert {:ok, analyses} = Analyses.run(editor, app.id)
    assert length(analyses) == 5
    assert Enum.count(analyses, &is_nil(&1.locale)) == 2

    de = Enum.find(analyses, &(&1.store == "apple" and &1.locale == "de-DE"))
    assert de.score in 0..100
    ids = Enum.map(de.findings, & &1.id)
    assert "subtitle_repeats_title" in ids and "keywords_space_after_comma" in ids
    assert de.listing_hash == Listings.get(editor, app.id, "apple", "de-DE").content_hash
    assert de.stats["fields"]["name"]["length"] == 12

    # cross-locale: the English listing carries the German text
    en = Enum.find(analyses, &(&1.store == "apple" and &1.locale == "en-US"))
    assert "locale_identical_text" in Enum.map(en.findings, & &1.id)
    assert "language_mismatch" in Enum.map(en.findings, & &1.id)

    assert audit_exists?(tenant, "aso.analysis_run", app.id)
  end

  test "the overall result reports missing localisations for the primary locale and review languages", %{
    tenant: tenant,
    app: app,
    editor: editor
  } do
    reviews(tenant, app, List.duplicate({4, "fr", "Bien", "Très bien."}, 6))
    save(editor, app, "apple", "en-US", %{name: "Kochbuch Pro", description: @de})

    {:ok, analyses} = Analyses.run(editor, app.id)
    overall = Enum.find(analyses, &(&1.store == "apple" and is_nil(&1.locale)))

    assert [
             %{id: "locale_missing", data: %{"reason" => "primary_locale"}},
             %{data: %{"reason" => "review_language", "language" => "fr", "review_count" => 6}}
           ] = overall.findings

    assert overall.score == 93
  end

  test "unchanged listings are not analysed twice, changes and force re-run, ten analyses are kept", %{
    tenant: tenant,
    app: app,
    editor: editor
  } do
    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", description: @de})

    {:ok, [first | _]} = Analyses.run(editor, app.id)
    {:ok, [again | _]} = Analyses.run(editor, app.id)
    assert first.id == again.id
    assert length(all(tenant, AsoAnalysis)) == 2

    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", subtitle: "Neu", description: @de})
    {:ok, [changed | _]} = Analyses.run(editor, app.id)
    refute changed.id == first.id

    for _ <- 1..12, do: Analyses.run(editor, app.id, force: true)
    rows = tenant |> all(AsoAnalysis) |> Enum.filter(&(&1.locale == "de-DE"))
    assert length(rows) == 10
    assert Enum.any?(tenant |> all(AsoAnalysis) |> Enum.filter(&is_nil(&1.locale)), fn _ -> true end)
  end

  test "latest/2 returns the newest analysis per store and locale without recomputing", %{app: app, editor: editor} do
    assert Analyses.latest(editor, app.id) == []
    assert {:ok, []} = Analyses.run(editor, app.id)

    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro"})
    {:ok, run} = Analyses.run(editor, app.id)
    latest = Analyses.latest(editor, app.id)
    assert Enum.sort_by(run, &{&1.store, &1.locale || ""}) == Enum.sort_by(latest, &{&1.store, &1.locale || ""})
    assert %{locale: "de-DE"} = Analyses.latest(editor, app.id, "apple", "de-DE")
    assert Analyses.latest(editor, app.id, "apple", "fr-FR") == nil
  end

  test "options narrow the run to a store or locale", %{app: app, editor: editor} do
    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro"})
    save(editor, app, "apple", "en-US", %{name: "Cookbook Pro"})
    save(editor, app, "google_play", "de-DE", %{name: "Kochbuch Pro"})

    assert {:ok, [%{store: "google_play", locale: "de-DE"}, %{store: "google_play", locale: nil}]} =
             Analyses.run(editor, app.id, store: "google_play")

    assert {:ok, [%{locale: "en-US"}]} = Analyses.run(editor, app.id, store: "apple", locale: "en-US")
  end

  test "extra forbidden terms (competitor names) are reported as errors", %{app: app, editor: editor} do
    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", keywords: "chefkoch,rezepte", description: @de})
    {:ok, analyses} = Analyses.run(editor, app.id, forbidden_terms: ["Chefkoch"])
    de = Enum.find(analyses, &(&1.locale == "de-DE"))
    assert Enum.any?(de.findings, &(&1.id == "competitor_or_store_name" and &1.severity == "error"))
  end

  test "viewers read but do not run analyses of their apps, restricted users and other tenants do neither", %{
    tenant: tenant,
    app: app,
    editor: editor
  } do
    save(editor, app, "apple", "de-DE", %{name: "Kochbuch Pro", description: @de})
    {:ok, _} = Analyses.run(editor, app.id)
    before = length(all(tenant, AsoAnalysis))

    viewer = SalesFixtures.actor_for(tenant, "viewer")
    assert {:error, %UserError{}} = Analyses.run(viewer, app.id, force: true)
    assert length(all(tenant, AsoAnalysis)) == before
    assert [_ | _] = Analyses.latest(viewer, app.id)

    restricted = SalesFixtures.actor_for(tenant, "viewer", apps: [app_fixture(tenant)])
    foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

    for actor <- [restricted, foreign] do
      assert {:error, %UserError{}} = Analyses.run(actor, app.id)
      assert Analyses.latest(actor, app.id) == []
    end
  end
end
