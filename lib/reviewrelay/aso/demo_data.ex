defmodule ReviewRelay.ASO.DemoData do
  @moduledoc """
  Synthetic ASO data for the demo workspace (store listings in several locales with deliberate weaknesses, listing
  snapshots, analyses, suggestions, keyword ideas). **Owner: ASO agent (4).** Called by `ReviewRelay.Sales.DemoData.seed/1`
  after the demo sales/engagement data exists. No outbound requests, ever; deterministic (fixed texts, dates relative
  to `ctx.now`) and fast (a few dozen rows plus the real rule analysis).

  ## What is seeded (per demo app, see `ReviewRelay.DemoSeed.Content`)

  * **Pulse Fitness** (App Store, primary `de-DE`): `de-DE` with keyword waste (spaces after commas, a duplicate, words
    already in the name), a subtitle that repeats the name and a ranking claim; `en-US` in good shape; `fr-FR` with the
    **German** texts (an untranslated locale: identical text and language mismatch).
  * **Haushaltsbuch Plus** (Google Play, `de-DE`): a title with a ranking claim, a short description with price and
    promotion terms, a manually entered **over-limit** description; `en-US` in good shape; `fr-FR` with German texts.
  * **Kochbuch Pro** (both stores, `de-AT`): good German listings; the English App Store keywords repeat singular and
    plural forms; `fr-FR` on the App Store with English texts.
  * Listing history: 2 to 3 snapshots for the main listings. The newest change of Pulse Fitness `de-DE` is observed on the
    day of the **conversion dip** of the demo engagement data (found from the first-time downloads of that app: the day
    with the largest drop of the 7-day average, otherwise 21 days before `now`), so the conversion report shows a
    change "coinciding with" the dip – observed, not proven to be the cause.
  * Analyses (the real rule analysis), static example suggestions (kind `"ai"`, model `"demo-ki"`, validated by the real
    rules; one is deliberately invalid) and keyword ideas (the real `KeywordIdeas.generate/3` on the demo reviews).
  """

  import Ecto.Query, only: [from: 2]

  alias ReviewRelay.Actor
  alias ReviewRelay.ASO.{Analyses, AsoSuggestion, KeywordIdeas, Listings, SuggestionEngine}
  alias ReviewRelay.Tenancy

  @day 86_400
  @fallback_dip_days 21

  @doc "Seeds ASO demo rows for the demo apps of `ctx` (see `ReviewRelay.DemoSeed`)."
  @spec seed(map()) :: :ok
  def seed(%{tenant_id: tenant_id, apps: %{pulse: _, budget: _, cook: _} = apps} = ctx) do
    actor = admin_actor(ctx)
    dip = dip_day(ctx, apps.pulse)

    seed_pulse(tenant_id, apps.pulse, ctx.now, dip)
    seed_budget(tenant_id, apps.budget, ctx.now)
    seed_cook(tenant_id, apps.cook, ctx.now)

    for {_key, app} <- apps do
      {:ok, _} = Analyses.run(actor, app.id)
      {:ok, _} = KeywordIdeas.generate(actor, app.id)
    end

    seed_suggestions(actor, tenant_id, apps)
    :ok
  end

  def seed(_ctx), do: :ok

  defp demo_admin_id(ctx), do: get_in(ctx, [:users, :admin, Access.key(:id)])

  defp admin_actor(ctx) do
    %Actor{
      kind: :user,
      tenant_id: ctx.tenant_id,
      tenant_slug: to_string(ctx.tenant.slug),
      user_id: demo_admin_id(ctx),
      role: "admin",
      app_ids: :all,
      financial?: true,
      label: "demo-seed"
    }
  end

  # ------------------------------------------------------------------------------------------------ the dip

  # The observation day of the newest Pulse change: the day before the largest drop of first-time downloads.
  defp dip_day(ctx, app) do
    today = DateTime.to_date(ctx.now)

    series =
      from(e in "sales_engagement",
        where: e.app_id == ^app.id and e.measure == "first_time_download",
        group_by: e.metric_date,
        select: {e.metric_date, sum(e.count)}
      )
      |> ReviewRelay.Repo.all(prefix: ctx.prefix)
      |> Map.new(fn {date, count} -> {date, to_number(count)} end)

    candidates =
      for offset <- 10..50,
          day = Date.add(today, -offset),
          before = window_mean(series, day, -7..-1),
          after_mean = window_mean(series, day, 1..7),
          before > 0,
          do: {after_mean / before, day}

    case Enum.min_by(candidates, fn {ratio, day} -> {Float.round(ratio, 6), Date.to_gregorian_days(day)} end, fn ->
           nil
         end) do
      {ratio, day} when ratio <= 0.85 -> day
      _ -> Date.add(today, -@fallback_dip_days)
    end
  end

  defp window_mean(series, day, range) do
    values = for step <- range, value = Map.get(series, Date.add(day, step)), do: value
    if length(values) == Range.size(range), do: Enum.sum(values) / length(values)
  end

  defp to_number(%Decimal{} = value), do: Decimal.to_float(value)
  defp to_number(value) when is_number(value), do: value
  defp to_number(_), do: 0

  # ------------------------------------------------------------------------------------------------ listings

  defp save(tenant_id, app, store, locale, versions, opts) do
    Enum.each(versions, fn {observed_at, fields} ->
      {:ok, _} =
        Listings.put(tenant_id, app.id, store, locale, fields,
          source: Keyword.get(opts, :source, "api"),
          version_label: Keyword.get(opts, :version_label),
          observed_at: observed_at,
          fetched_at: if(Keyword.get(opts, :source, "api") == "api", do: observed_at)
        )
    end)
  end

  defp ago(now, days), do: DateTime.add(now, -days * @day, :second)
  defp at_day(day), do: DateTime.new!(day, ~T[10:00:00], "Etc/UTC")

  # ---- Pulse Fitness (App Store)

  defp seed_pulse(tenant_id, app, now, dip) do
    label = "4.0.0 (READY_FOR_SALE)"
    de = pulse_de()

    save(
      tenant_id,
      app,
      "apple",
      "de-DE",
      [
        {ago(now, 75),
         %{
           de
           | "subtitle" => "Dein Trainingspartner",
             "keywords" => "fitness,training,laufen,workout,trainingsplan,intervalltraining,statistik",
             "promotional_text" => "Neue Trainingspläne für den Start ins Jahr.",
             "whats_new" => "Fehlerbehebungen und kleine Verbesserungen."
         }},
        {ago(now, 38), %{de | "subtitle" => "Dein Trainingspartner", "keywords" => de["keywords"]}},
        {at_day(dip), de}
      ],
      version_label: label
    )

    save(tenant_id, app, "apple", "en-US", [{ago(now, 60), pulse_en()}], version_label: label)
    save(tenant_id, app, "apple", "fr-FR", [{ago(now, 60), pulse_fr_untranslated()}], version_label: label)
  end

  defp pulse_de do
    %{
      "name" => "Pulse Fitness",
      "subtitle" => "Pulse Fitness Training",
      "keywords" => "fitness, training, pulse, laufen, workout, workout, trainingsplan, app",
      "promotional_text" => "Neu in Version 4.0: komplett neues Design und die Apple-Watch-App mit Live-Workouts.",
      "description" =>
        "Die beste Fitness-App für dein Training!\n\n" <>
          "Pulse Fitness begleitet dich beim Laufen, beim Krafttraining und beim Intervalltraining. Du wählst einen Trainingsplan, startest dein Workout und siehst danach deine Laufstatistiken.\n\n" <>
          "Funktionen:\n- Trainingspläne für Einsteiger und Fortgeschrittene\n- Intervalltraining mit Ansagen\n- Apple-Watch-App mit Live-Workouts\n- Laufstatistiken und Wochenübersicht\n- Training auch offline\n\n" <>
          "Jetzt kostenlos testen und mehr unter https://pulsefitness.demo.test/hilfe erfahren. Fragen beantwortet dir der Support in der App.",
      "whats_new" => "Komplett neues Design, Apple-Watch-App mit Live-Workouts, Intervalltraining.",
      "marketing_url" => "https://pulsefitness.demo.test",
      "support_url" => "https://pulsefitness.demo.test/hilfe"
    }
  end

  defp pulse_en do
    %{
      "name" => "Pulse Fitness",
      "subtitle" => "Plans, intervals, run stats",
      "keywords" => "workout,intervals,running,training plan,watch,stats,strength,weekly",
      "promotional_text" => "New in version 4.0: a fresh design and the Apple Watch app with live workouts.",
      "description" =>
        "Train with a plan that fits your week.\n\n" <>
          "Pulse Fitness guides you through running, strength sessions and interval training. Pick a training plan, start your workout and review your running stats afterwards.\n\n" <>
          "What you get:\n- Training plans for beginners and experienced athletes\n- Interval training with spoken cues\n- Apple Watch app with live workouts\n- Running stats and a weekly overview\n- Training offline as well\n\n" <>
          "Questions? Our support is available inside the app.",
      "whats_new" => "A fresh design, the Apple Watch app with live workouts and interval training.",
      "support_url" => "https://pulsefitness.demo.test/hilfe"
    }
  end

  # the French locale still carries the German texts: the classic missing translation
  defp pulse_fr_untranslated do
    de = pulse_de()

    %{
      de
      | "subtitle" => "Trainingspläne und Intervalle",
        "keywords" => "fitness,training,laufen,workout,trainingsplan,intervalltraining",
        "description" =>
          String.replace(
            de["description"],
            "Die beste Fitness-App für dein Training!",
            "Trainiere mit einem Plan, der zu deiner Woche passt."
          )
    }
  end

  # ---- Haushaltsbuch Plus (Google Play)

  defp seed_budget(tenant_id, app, now) do
    de = budget_de()

    save(
      tenant_id,
      app,
      "google_play",
      "de-DE",
      [
        {ago(now, 80),
         %{
           de
           | "name" => "Haushaltsbuch Plus",
             "short_description" => "Ausgaben im Blick behalten und Monat für Monat sparen",
             "description" => budget_paragraph()
         }},
        {ago(now, 26), Map.put(de, "description", budget_overlong())}
      ],
      source: "manual"
    )

    save(tenant_id, app, "google_play", "en-US", [{ago(now, 55), budget_en()}], [])
    save(tenant_id, app, "google_play", "fr-FR", [{ago(now, 55), %{de | "description" => budget_paragraph()}}], [])
  end

  defp budget_de do
    %{
      "name" => "Haushaltsbuch Plus: #1 Budget",
      "short_description" => "Die beste Haushaltsbuch-App – jetzt gratis Ausgaben verwalten!!!",
      "description" => budget_paragraph()
    }
  end

  defp budget_paragraph do
    "Behalte deine Ausgaben im Blick.\n\n" <>
      "Mit Haushaltsbuch Plus erfasst du Einnahmen und Ausgaben, scannst Belege mit dem Belegscanner und siehst in der Budgetübersicht, wie viel im Monat noch übrig ist. Die Monatsauswertung zeigt dir, wohin dein Geld geflossen ist.\n\n" <>
      "Funktionen:\n- Budgetübersicht pro Monat\n- Belegscanner\n- Monatsauswertung\n- Widget für den Startbildschirm\n- Bankanbindung über PSD2\n\n" <>
      "Bei Fragen hilft dir der Support in der App weiter."
  end

  # a pasted draft that exceeds the 4000 character limit of the Play Console
  defp budget_overlong do
    extra =
      "Alle Buchungen lassen sich Kategorien zuordnen. Wiederkehrende Zahlungen werden automatisch erkannt und im Monatsüberblick zusammengefasst. "

    budget_paragraph() <> "\n\n" <> String.duplicate(extra, 30)
  end

  defp budget_en do
    %{
      "name" => "Household Budget Plus",
      "short_description" => "Track expenses, scan receipts and review your monthly budget",
      "description" =>
        "Keep your spending in view.\n\n" <>
          "With Household Budget Plus you record income and expenses, scan receipts and see in the budget overview how much is left this month. The monthly report shows where your money went.\n\n" <>
          "Features:\n- Budget overview per month\n- Receipt scanner\n- Monthly report\n- Home screen widget\n- Bank connection via PSD2\n\n" <>
          "If you have questions, support is available inside the app."
    }
  end

  # ---- Kochbuch Pro (both stores)

  defp seed_cook(tenant_id, app, now) do
    label = "5.2.0 (READY_FOR_SALE)"
    de = cook_de()

    save(
      tenant_id,
      app,
      "apple",
      "de-AT",
      [
        {ago(now, 70),
         %{de | "promotional_text" => "Neue Herbstrezepte sind da.", "whats_new" => "Kleine Verbesserungen."}},
        {ago(now, 40), de}
      ],
      version_label: label
    )

    save(tenant_id, app, "apple", "en-US", [{ago(now, 50), cook_en()}], version_label: label)

    save(tenant_id, app, "apple", "fr-FR", [{ago(now, 50), %{cook_en() | "name" => "Kochbuch Pro"}}],
      version_label: label
    )

    save(
      tenant_id,
      app,
      "google_play",
      "de-AT",
      [{ago(now, 40), cook_google_de()}],
      []
    )

    save(tenant_id, app, "google_play", "en-US", [{ago(now, 40), cook_google_en()}], [])
  end

  defp cook_de do
    %{
      "name" => "Kochbuch Pro",
      "subtitle" => "Rezepte, Wochenplan, Einkauf",
      "keywords" => "einkaufsliste,kochen,backen,vegetarisch,mahlzeiten,menü,gerichte,zutaten",
      "promotional_text" => "Der Rezept-Import holt Rezepte von deinen Lieblingsseiten direkt in dein Kochbuch.",
      "description" =>
        "Plane deine Woche und koche, was dir schmeckt.\n\n" <>
          "Mit Kochbuch Pro sammelst du Rezepte an einem Ort, planst Mahlzeiten im Wochenplaner und erstellst daraus die Einkaufsliste. Die Schritt-für-Schritt-Ansicht führt dich durch jedes Rezept, ohne dass du scrollen musst.\n\n" <>
          "Funktionen:\n- Rezept-Import von Webseiten\n- Wochenplaner\n- Einkaufsliste, die zwischen Geräten synchronisiert wird\n- Schritt-für-Schritt-Ansicht\n\n" <>
          "Fragen oder Wünsche? Schreib uns über den Support in der App.",
      "whats_new" => "Die Einkaufsliste synchronisiert zuverlässig zwischen deinen Geräten."
    }
  end

  defp cook_en do
    %{
      "name" => "Kochbuch Pro",
      "subtitle" => "Recipes, meal plan, shopping",
      "keywords" => "recipe,recipes,meal,meals,planner,plan,cooking,baking,shopping list",
      "promotional_text" => "Import recipes from your favourite sites straight into your cookbook.",
      "description" =>
        "Plan your week and cook what you like.\n\n" <>
          "Kochbuch Pro keeps your recipes in one place, lets you plan meals in the weekly planner and turns them into a shopping list. The step-by-step view guides you through every recipe.\n\n" <>
          "Features:\n- Recipe import from websites\n- Weekly meal planner\n- Shopping list that syncs between devices\n- Step-by-step view\n\n" <>
          "Questions or wishes? Write to us through support in the app.",
      "whats_new" => "The shopping list now syncs reliably between your devices."
    }
  end

  defp cook_google_de do
    %{
      "name" => "Kochbuch Pro",
      "short_description" => "Rezepte sammeln, Woche planen, Einkaufsliste erstellen",
      "description" => cook_de()["description"]
    }
  end

  defp cook_google_en do
    %{
      "name" => "Kochbuch Pro",
      "short_description" => "Collect recipes, plan your week, build your shopping list",
      "description" => cook_en()["description"]
    }
  end

  # ------------------------------------------------------------------------------------------------ suggestions

  # Static example proposals (clearly marked: kind "ai", model "demo-ki", rationale starts with "Demo-Beispiel"). They
  # are validated by the real rules; the second one is deliberately invalid (a ranking claim).
  defp seed_suggestions(actor, tenant_id, apps) do
    ash = Tenancy.system_opts(tenant_id)

    [
      {apps.pulse, "apple", "de-DE", "subtitle", "Pläne, Intervalle, Statistik",
       "Demo-Beispiel: Der Untertitel nennt drei belegte Funktionen statt den Namen zu wiederholen."},
      {apps.pulse, "apple", "de-DE", "keywords", "laufen,workout,trainingsplan,intervall,statistik,watch",
       "Demo-Beispiel: Ohne Leerzeichen und ohne Wörter, die schon im Namen stehen."},
      {apps.budget, "google_play", "de-DE", "name", "Haushaltsbuch Plus: Beste Budget-App",
       "Demo-Beispiel: Absichtlich ungültig (Superlativ), damit die Prüfung sichtbar wird."},
      {apps.budget, "google_play", "de-DE", "short_description", "Ausgaben erfassen, Belege scannen, Monat auswerten",
       "Demo-Beispiel: Beschreibt konkret, was die App kann."},
      {apps.cook, "apple", "en-US", "keywords", "planner,cooking,baking,import,vegetarian,weekly",
       "Demo-Beispiel: Singular und Plural nur einmal, ohne Wörter aus dem Untertitel."}
    ]
    |> Enum.each(fn {app, store, locale, field, text, rationale} ->
      ctx = SuggestionEngine.context(actor, tenant_id, app, store, locale)
      current = ctx.current && Map.get(ctx.current, String.to_existing_atom(field))

      AsoSuggestion
      |> Ash.Changeset.for_create(:create, %{
        app_id: app.id,
        store: store,
        locale: locale,
        field: field,
        kind: "ai",
        current_text: current,
        suggested_text: text,
        rationale: rationale,
        checks_json: Jason.encode!(SuggestionEngine.validate(ctx, field, text)),
        status: "proposed",
        model: "demo-ki",
        listing_hash: ctx.current && ctx.current.content_hash,
        requested_by: actor.user_id
      })
      |> Ash.create!(ash)
    end)
  end
end
