defmodule ReviewRelay.ASO.DemoDataTest do
  @moduledoc "The ASO demo seed: listings with deliberate weaknesses, history aligned with the dip, analyses, suggestions, ideas."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures, only: [reviews: 3]
  import ReviewRelay.ReviewsFixtures, only: [all: 2]

  alias ReviewRelay.ASO.{AsoAnalysis, AsoKeywordIdea, AsoListing, AsoListingSnapshot, AsoSuggestion, DemoData}
  alias ReviewRelay.{SalesFixtures, Tenancy, TestTenants}

  @now ~U[2026-11-04 09:00:00Z]

  defp ctx(tenant) do
    admin = TestTenants.admin(tenant)

    apps = %{
      pulse: app_fixture(tenant, %{name: "Pulse Fitness", primary_locale: "de-DE", apple_id: "6450000101"}),
      budget: app_fixture(tenant, %{name: "Haushaltsbuch Plus", primary_locale: "de-DE"}),
      cook: app_fixture(tenant, %{name: "Kochbuch Pro", primary_locale: "de-AT", apple_id: "6450000303"})
    }

    for {_key, app} <- apps do
      reviews(
        tenant,
        app,
        List.duplicate({5, "de", "Super", "Der Trainingsplan ist super und die Übersicht ist klar."}, 4) ++
          List.duplicate({3, "de", "Wunsch", "Mir fehlt ein Dark Mode."}, 3)
      )
    end

    %{
      tenant: tenant,
      tenant_id: tenant.id,
      prefix: Tenancy.prefix(tenant.id),
      now: @now,
      users: %{admin: %{id: admin.id, username: "admin"}},
      apps: apps
    }
  end

  defp listings(tenant, ctx) do
    names = Map.new(ctx.apps, fn {_key, app} -> {app.id, app.name} end)

    tenant
    |> all(AsoListing)
    |> Enum.map(&{names[&1.app_id], &1.store, &1.locale, &1.content_hash})
    |> Enum.sort()
  end

  test "seeds listings in several locales per demo app, with deliberate weaknesses" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    assert :ok = DemoData.seed(ctx)

    by_app = tenant |> all(AsoListing) |> Enum.group_by(& &1.app_id)
    assert Enum.all?(by_app, fn {_app, rows} -> length(rows) in 3..5 end)
    assert map_size(by_app) == 3

    {stores, locales} = tenant |> all(AsoListing) |> Enum.map(&{&1.store, &1.locale}) |> Enum.unzip()
    assert Enum.sort(Enum.uniq(stores)) == ["apple", "google_play"]
    assert Enum.all?(~w(de-DE en-US fr-FR de-AT), &(&1 in locales))

    # the over-limit description is a manual entry
    over =
      tenant
      |> all(AsoListing)
      |> Enum.find(&(&1.store == "google_play" and &1.locale == "de-DE" and String.length(&1.description) > 4000))

    assert over.source == "manual"
  end

  test "the analyses find the planted weaknesses" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    :ok = DemoData.seed(ctx)

    analyses = all(tenant, AsoAnalysis)
    assert Enum.all?(analyses, &(&1.score in 0..100))

    ids = fn app, store, locale ->
      row = Enum.find(analyses, &(&1.app_id == app.id and &1.store == store and &1.locale == locale))
      row.findings_json |> Jason.decode!() |> Enum.map(& &1["id"])
    end

    pulse = ids.(ctx.apps.pulse, "apple", "de-DE")

    for id <-
          ~w(keywords_space_after_comma keywords_duplicate keywords_duplicate_of_title keywords_generic_term subtitle_repeats_title prohibited_claim price_or_promotion_term url_in_text),
        do: assert(id in pulse, id)

    pulse_fr = ids.(ctx.apps.pulse, "apple", "fr-FR")
    assert "language_mismatch" in pulse_fr and "locale_identical_text" in pulse_fr

    budget = ids.(ctx.apps.budget, "google_play", "de-DE")
    assert "limit_exceeded" in budget and "prohibited_claim" in budget and "price_or_promotion_term" in budget

    assert "keywords_plural_singular" in ids.(ctx.apps.cook, "apple", "en-US")
    assert "language_mismatch" in ids.(ctx.apps.cook, "apple", "fr-FR")

    # a good listing stays good
    good = Enum.find(analyses, &(&1.app_id == ctx.apps.pulse.id and &1.locale == "en-US"))
    assert good.score >= 85
  end

  test "listing history: baseline plus changes, the newest Pulse change falls back to 21 days before now without engagement data" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    :ok = DemoData.seed(ctx)

    snapshots =
      tenant
      |> all(AsoListingSnapshot)
      |> Enum.filter(&(&1.app_id == ctx.apps.pulse.id and &1.locale == "de-DE"))
      |> Enum.sort_by(& &1.observed_at, {:desc, DateTime})

    assert length(snapshots) == 3
    assert DateTime.to_date(hd(snapshots).observed_at) == Date.add(DateTime.to_date(@now), -21)
    assert length(tenant |> all(AsoListingSnapshot) |> Enum.filter(&(&1.app_id == ctx.apps.cook.id))) >= 5
  end

  test "the newest Pulse change is observed the day before the dip of the first-time downloads" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    source = SalesFixtures.source_fixture(tenant)
    today = DateTime.to_date(@now)
    dip_start = Date.add(today, -30)

    for offset <- 70..1//-1 do
      day = Date.add(today, -offset)
      count = if Date.compare(day, dip_start) == :lt, do: 100, else: 40

      SalesFixtures.engagement_fixture(tenant, source, ctx.apps.pulse, %{
        metric_date: day,
        measure: "first_time_download",
        count: count
      })
    end

    :ok = DemoData.seed(ctx)

    newest =
      tenant
      |> all(AsoListingSnapshot)
      |> Enum.filter(&(&1.app_id == ctx.apps.pulse.id and &1.locale == "de-DE"))
      |> Enum.max_by(& &1.observed_at, DateTime)

    assert DateTime.to_date(newest.observed_at) == Date.add(dip_start, -1)
  end

  test "static example suggestions are validated by the real rules, one is deliberately invalid" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    :ok = DemoData.seed(ctx)

    suggestions = all(tenant, AsoSuggestion)
    assert length(suggestions) == 5

    assert Enum.all?(
             suggestions,
             &(&1.model == "demo-ki" and &1.kind == "ai" and &1.status == "proposed" and &1.rationale =~ "Demo-Beispiel")
           )

    valid = Enum.map(suggestions, &Jason.decode!(&1.checks_json)["valid?"])
    assert Enum.count(valid, & &1) >= 3
    assert Enum.any?(valid, &(not &1))
    invalid = Enum.find(suggestions, &(not Jason.decode!(&1.checks_json)["valid?"]))
    assert Enum.any?(Jason.decode!(invalid.checks_json)["violations"], &(&1["id"] == "prohibited_claim"))
  end

  test "keyword ideas come from the real extraction over the demo reviews and carry review ids only" do
    tenant = TestTenants.a()
    ctx = ctx(tenant)
    :ok = DemoData.seed(ctx)

    ideas = all(tenant, AsoKeywordIdea)
    assert Enum.any?(ideas, &(&1.term == "dark mode" and &1.category == "requested_feature"))
    review_ids = tenant |> all(ReviewRelay.Reviews.Review) |> MapSet.new(& &1.id)

    assert Enum.all?(ideas, fn idea ->
             idea.evidence_json |> Jason.decode!() |> Enum.all?(&MapSet.member?(review_ids, &1))
           end)
  end

  test "no outbound request and a deterministic result" do
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      send(test_pid, {:http, conn.request_path}) && Plug.Conn.send_resp(conn, 500, "")
    end)

    a = TestTenants.a()
    b = TestTenants.b()
    ctx_a = ctx(a)
    ctx_b = ctx(b)
    :ok = DemoData.seed(ctx_a)
    :ok = DemoData.seed(ctx_b)

    assert listings(a, ctx_a) == listings(b, ctx_b)
    refute_received {:http, _}
  end

  test "seeding does nothing for contexts without the demo apps" do
    assert :ok = DemoData.seed(%{})
  end
end
