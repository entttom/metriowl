defmodule ReviewRelayWeb.Aso.AsoComponentsTest do
  @moduledoc """
  ASO components and tabs rendered from hand-built maps in the documented shapes (`ASO.Listings`, `Analyses`,
  `Suggestions`, `KeywordIdeas`, `Localization`, `Conversion`): counters with byte mode, findings with field anchors,
  variant comparison with rule checks, honest labels (no search volume, nothing published automatically).
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias ReviewRelay.Sales.Availability
  alias ReviewRelayWeb.AsoComponents, as: C
  alias ReviewRelayWeb.AsoLive.Tabs

  setup do
    Gettext.put_locale(ReviewRelayWeb.Gettext, "de")
    :ok
  end

  describe "counter" do
    test "characters for titles, bytes for the Apple keyword field" do
      ok = render_component(&C.counter/1, store: "apple", field: "name", text: "Pulse")
      assert ok =~ "5"
      assert ok =~ "/ 30"
      assert ok =~ "Zeichen"
      refute ok =~ "Limit überschritten"

      # "Größe" is 5 characters and 7 bytes: the keyword field counts bytes
      bytes = render_component(&C.counter/1, store: "apple", field: "keywords", text: "Größe,Fitness")
      assert bytes =~ "/ 100"
      assert bytes =~ "Bytes"
      assert bytes =~ ">15<"
    end

    test "over the limit shows an icon and words, not only a colour; close to it warns" do
      over = render_component(&C.counter/1, store: "apple", field: "name", text: String.duplicate("a", 31))
      assert over =~ "ao-over"
      assert over =~ "Limit überschritten"
      assert over =~ "<svg"

      near = render_component(&C.counter/1, store: "apple", field: "name", text: String.duplicate("a", 28))
      assert near =~ "Fast voll"
      refute near =~ "Limit überschritten"
    end

    test "fields without a limit only count" do
      html = render_component(&C.counter/1, store: "apple", field: "support_url", text: "https://example.com")
      assert html =~ "19"
      refute html =~ "/ "
    end

    test "the textarea has the live counter hook with limit and unit and the server-side numbers" do
      html =
        render_component(&C.counted_field/1,
          id: "f",
          store: "apple",
          field: "keywords",
          name: "listing[keywords]",
          value: "tracker,fitness"
        )

      assert html =~ ~s(phx-hook="AsoCounter")
      assert html =~ ~s(data-limit="100")
      assert html =~ ~s(data-unit="bytes")
      assert html =~ ~s(for="f")
      assert html =~ "Keyword-Feld"
      assert html =~ "data-aso-count"
    end
  end

  describe "labels" do
    test "store vocabulary differs between the stores" do
      assert C.field_label("apple", "name") == "Name"
      assert C.field_label("google_play", "name") == "Titel"
      assert C.field_label("apple", "keywords") == "Keyword-Feld"
      assert C.field_label("google_play", "short_description") == "Kurzbeschreibung"
      assert C.store_name("google_play") == "Google Play"
      assert C.category_label("requested_feature") == "Gewünschte Funktion"
    end
  end

  describe "score and findings" do
    test "a missing score is not evaluated, never zero" do
      html = render_component(&C.score_meter/1, score: nil)
      assert html =~ "Nicht bewertet"
      assert html =~ "—"
      refute html =~ "aoMeter"

      assert render_component(&C.score_meter/1, score: 82) =~ "Gut"
      assert render_component(&C.score_meter/1, score: 61) =~ "Nachbesserung nötig"
      assert render_component(&C.score_meter/1, score: 20) =~ "Schwach"
    end

    test "findings are grouped by severity with the message in the locale and a link to the field" do
      findings = [
        %{
          id: "limit_exceeded",
          severity: "error",
          field: "name",
          locale: "de-DE",
          store: "apple",
          message_de: "Zu lang.",
          message_en: "Too long.",
          data: %{}
        },
        %{
          id: "empty_field",
          severity: "warning",
          field: "subtitle",
          locale: "de-DE",
          store: "apple",
          message_de: "Leer.",
          message_en: "Empty.",
          data: %{}
        },
        %{
          id: "x",
          severity: "info",
          field: nil,
          locale: nil,
          store: "apple",
          message_de: "Hinweis.",
          message_en: "Note.",
          data: %{}
        }
      ]

      html =
        render_component(&C.finding_list/1,
          findings: findings,
          locale: "de",
          anchor: fn f -> f.field && "/aso/apps/a1?tab=listing#field-#{f.field}" end
        )

      assert html =~ "Zu lang."
      assert html =~ "Leer."
      assert html =~ "Hinweis."
      assert html =~ ~s(href="/aso/apps/a1?tab=listing#field-name")
      assert html =~ "Fehler"
      assert html =~ "Warnung"
      assert html =~ "data-finding=\"limit_exceeded\""
      # errors come first
      assert :binary.match(html, "Zu lang.") < :binary.match(html, "Leer.")

      english = render_component(&C.finding_list/1, findings: findings, locale: "en")
      assert english =~ "Too long."
    end

    test "the diff marks removed and added text with elements, not colour alone" do
      html = render_component(&C.diff/1, segments: [eq: "Pulse ", del: "Tracker", ins: "Coach"])
      assert html =~ "<del>Tracker</del>"
      assert html =~ "<ins>Coach</ins>"
    end

    test "rule checks of a suggestion" do
      ok = render_component(&C.check_badges/1, checks: %{valid?: true, violations: []}, locale: "de")
      assert ok =~ "Besteht die Regelprüfung"

      violation = %{
        id: "limit_exceeded",
        severity: "error",
        field: "name",
        locale: nil,
        message_de: "Über dem Limit.",
        message_en: "Over.",
        data: %{}
      }

      bad = render_component(&C.check_badges/1, checks: %{valid?: false, violations: [violation]}, locale: "de")
      assert bad =~ "Verstößt gegen Regeln"
      assert bad =~ "Über dem Limit."
    end
  end

  # ------------------------------------------------------------------------------------------------ tabs

  defp listing(overrides \\ %{}) do
    Map.merge(
      %{
        id: "l1",
        app_id: "a1",
        store: "apple",
        locale: "de-DE",
        name: "Pulse Fitness Tracker mit Coach und Plänen",
        subtitle: "Training",
        description: "Eine App.\nMit Zeilen.",
        keywords: "fitness,training",
        promotional_text: nil,
        whats_new: "Fehler behoben",
        short_description: nil,
        marketing_url: nil,
        support_url: nil,
        version_label: "2.1 (READY_FOR_SALE)",
        source: "api",
        content_hash: "h",
        fetched_at: ~U[2026-11-03 08:00:00Z]
      },
      overrides
    )
  end

  defp view(overrides \\ %{}) do
    Map.merge(
      %{
        app: %{id: "a1", name: "Pulse", primary_locale: "de-DE", apple_id: "1", google_play_enabled: false},
        locale: "de",
        editor?: true,
        admin?: true,
        ai_configured?: true,
        busy: MapSet.new(),
        sync_summary: nil,
        listings: [listing()],
        store: "apple",
        store_locales: ["de-DE"],
        sel_locale: "de-DE",
        status: "proposed",
        category: "",
        listing: listing(),
        history: [],
        analyses: [],
        suggestions: [],
        ideas: [],
        overview: nil
      },
      overrides
    )
  end

  describe "listing tab" do
    test "fields with counters, anchors, source and the read-only promise" do
      html = render_component(&Tabs.listing_tab/1, v: view())

      assert html =~ "Nur lesend: Im Store wird nichts verändert."
      assert html =~ ~s(id="field-name")
      assert html =~ ~s(id="field-keywords")
      assert html =~ "Pulse Fitness Tracker mit Coach und Plänen"
      # 41 characters in a 30-character field
      assert html =~ "Limit überschritten"
      assert html =~ "Aus dem Store gelesen"
      assert html =~ "2.1 (READY_FOR_SALE)"
      assert html =~ "— nicht ausgefüllt"
      assert html =~ ~s(phx-click="sync")
      assert html =~ ~s(id="listing-form")
    end

    test "a listing entered by hand shows no read time (it was never read from the store)" do
      manual = listing(%{source: "manual", fetched_at: nil})
      html = render_component(&Tabs.listing_tab/1, v: view(%{listing: manual, listings: [manual]}))

      assert html =~ "Von Hand eingegeben"
      refute html =~ "Gelesen"

      assert render_component(&Tabs.listing_tab/1, v: view()) =~ "Gelesen"
    end

    test "viewers can read but get neither the sync button nor the form" do
      html = render_component(&Tabs.listing_tab/1, v: view(%{editor?: false}))

      refute html =~ ~s(phx-click="sync")
      refute html =~ "listing-form"
      assert html =~ "Nur Bearbeiter und Admins können hier Daten ändern."
    end

    test "no listing: next steps incl. the missing role" do
      html =
        render_component(&Tabs.listing_tab/1,
          v: view(%{listing: nil, listings: [], store_locales: [], sel_locale: nil})
        )

      assert html =~ "Kein Listing für diese Auswahl"
      assert html =~ "App Manager, Admin oder Developer"
      assert html =~ "Servicekonto"
    end

    test "sync summary lists skipped stores with the reason" do
      summary = %{
        apps: 1,
        listings_updated: 2,
        listings_unchanged: 1,
        snapshots_added: 1,
        skipped: [%{app_id: "a1", store: "apple", reason: %{de: "Rolle fehlt.", en: "Role missing."}}],
        errors: []
      }

      html = render_component(&Tabs.listing_tab/1, v: view(%{sync_summary: summary}))
      assert html =~ "2 Listings aktualisiert, 1 unverändert, 1 Änderungen erfasst."
      assert html =~ "App Store: Rolle fehlt."
    end

    test "history says that only the time of observation is known and shows the diff" do
      snaps = [
        %{
          id: "s2",
          app_id: "a1",
          store: "apple",
          locale: "de-DE",
          content_hash: "2",
          fields: %{"name" => "Pulse Coach"},
          observed_at: ~U[2026-11-02 08:00:00Z],
          changed_fields: ["name"]
        },
        %{
          id: "s1",
          app_id: "a1",
          store: "apple",
          locale: "de-DE",
          content_hash: "1",
          fields: %{"name" => "Pulse"},
          observed_at: ~U[2026-10-01 08:00:00Z],
          changed_fields: []
        }
      ]

      html = render_component(&Tabs.listing_tab/1, v: view(%{history: snaps}))

      assert html =~ "Wir wissen nur, wann ReviewRelay eine Änderung gesehen hat"
      assert html =~ "Gesehen am 02.11.2026"
      assert html =~ "Erster erfasster Stand."
      assert html =~ "<ins>"
    end
  end

  describe "analysis tab" do
    test "score, findings with field anchors and the honest score note" do
      finding = %{
        id: "limit_exceeded",
        severity: "error",
        field: "name",
        locale: "de-DE",
        message_de: "Der Name ist zu lang.",
        message_en: "Too long.",
        data: %{}
      }

      analyses = [
        %{
          id: "an1",
          app_id: "a1",
          store: "apple",
          locale: "de-DE",
          listing_hash: "h",
          score: 74,
          findings: [finding],
          stats: %{},
          created_at: ~U[2026-11-03 08:00:00Z]
        },
        %{
          id: "an2",
          app_id: "a1",
          store: "apple",
          locale: nil,
          listing_hash: nil,
          score: nil,
          findings: [],
          stats: %{},
          created_at: ~U[2026-11-03 08:00:00Z]
        }
      ]

      html = render_component(&Tabs.analysis_tab/1, v: view(%{analyses: analyses}))

      assert html =~ "Der Score ist die Summe der Regel-Abzüge, keine Prognose für Rankings oder Downloads."
      assert html =~ "74"
      assert html =~ "Der Name ist zu lang."
      assert html =~ ~r{href="/aso/apps/a1\?[^"]*tab=listing[^"]*#field-name"}
      assert html =~ "locale=de-DE"
      assert html =~ "Alle Sprachen"
      assert html =~ "Nicht bewertet"
      assert html =~ ~s(phx-click="analyze")
    end

    test "empty analysis tells what to do" do
      assert render_component(&Tabs.analysis_tab/1, v: view()) =~ "Noch keine Analyse"
    end
  end

  describe "suggestions tab" do
    defp suggestion(overrides \\ %{}) do
      Map.merge(
        %{
          id: "sg1",
          app_id: "a1",
          store: "apple",
          locale: "de-DE",
          field: "name",
          kind: "ai",
          current_text: "Pulse",
          suggested_text: "Pulse Fitness Coach",
          rationale: "Nennt die Hauptfunktion.",
          checks: %{valid?: true, length: 19, bytes: 19, limit: 30, unit: "chars", violations: []},
          status: "proposed",
          model: "gpt-x",
          listing_hash: "h",
          requested_by: nil,
          decided_by: nil,
          decided_at: nil,
          created_at: ~U[2026-11-03 08:00:00Z]
        },
        overrides
      )
    end

    test "the note that nothing is published is always on top" do
      html = render_component(&Tabs.suggestions_tab/1, v: view())

      assert html =~ "Vorschläge werden nicht automatisch im Store veröffentlicht."
      assert html =~ "ReviewRelay ändert deinen Store-Eintrag nie."
      assert html =~ "Keine Vorschläge"
    end

    test "variant comparison with sizes, rule checks and the manual-apply wording of accept" do
      html = render_component(&Tabs.suggestions_tab/1, v: view(%{suggestions: [suggestion()]}))

      assert html =~ "Aktuell"
      assert html =~ "Vorgeschlagen"
      assert html =~ "Pulse Fitness Coach"
      assert html =~ "19"
      assert html =~ "/ 30"
      assert html =~ "KI-Vorschlag"
      assert html =~ "Modell: gpt-x"
      assert html =~ "Besteht die Regelprüfung"
      assert html =~ "Nennt die Hauptfunktion."
      assert html =~ "Übernehmen – ich setze es manuell um"
      assert html =~ ~s(phx-value-decision="accepted")
      assert html =~ ~s(phx-value-decision="dismissed")
    end

    test "a suggestion that breaks the rules is shown with its violations and cannot be accepted" do
      violation = %{
        id: "limit_exceeded",
        severity: "error",
        field: "name",
        locale: "de-DE",
        message_de: "Über dem Limit von 30 Zeichen.",
        message_en: "Over.",
        data: %{}
      }

      bad =
        suggestion(%{
          suggested_text: String.duplicate("x", 35),
          checks: %{valid?: false, length: 35, bytes: 35, limit: 30, unit: "chars", violations: [violation]}
        })

      html = render_component(&Tabs.suggestions_tab/1, v: view(%{suggestions: [bad]}))

      assert html =~ "Verstößt gegen Regeln"
      assert html =~ "Über dem Limit von 30 Zeichen."
      assert html =~ "Limit überschritten"
      assert html =~ ~r/phx-value-decision="accepted"[^>]*disabled|disabled[^>]*phx-value-decision="accepted"/s
      assert html =~ "kann nicht übernommen werden"
    end

    test "AI state: not configured is explicit and disables generation" do
      html = render_component(&Tabs.suggestions_tab/1, v: view(%{ai_configured?: false}))

      assert html =~ "KI ist nicht eingerichtet"
      assert html =~ ~s(href="/openai")
      assert html =~ ~r/<button type="submit" class="button"[^>]*disabled/

      viewer_admin = render_component(&Tabs.suggestions_tab/1, v: view(%{ai_configured?: false, admin?: false}))
      assert viewer_admin =~ "Bitte einen Administrator, sie einzurichten."
      refute viewer_admin =~ ~s(href="/openai")
    end

    test "accepted suggestions say that the text still has to be applied by hand and offer no buttons" do
      html =
        render_component(&Tabs.suggestions_tab/1,
          v: view(%{suggestions: [suggestion(%{status: "accepted"})], status: "all"})
        )

      assert html =~ "Übernommen (manuell umsetzen)"
      refute html =~ ~s(phx-value-decision)
    end

    test "viewers see proposals but cannot generate or decide" do
      html = render_component(&Tabs.suggestions_tab/1, v: view(%{editor?: false, suggestions: [suggestion()]}))
      refute html =~ "suggest-form"
      refute html =~ "phx-value-decision"
      assert html =~ "Pulse Fitness Coach"
    end
  end

  describe "keywords tab" do
    test "ideas are labelled as suggestions without search volume; requested features are flagged" do
      ideas = [
        %{
          id: "k1",
          app_id: "a1",
          locale: "de-DE",
          term: "schrittzähler",
          category: "existing_feature",
          mentions: 12,
          rating_avg: 4.4,
          evidence: ["r1", "r2"],
          status: "suggested",
          generated_at: ~U[2026-11-01 00:00:00Z]
        },
        %{
          id: "k2",
          app_id: "a1",
          locale: "de-DE",
          term: "apple watch",
          category: "requested_feature",
          mentions: 5,
          rating_avg: nil,
          evidence: [],
          status: "accepted",
          generated_at: ~U[2026-11-01 00:00:00Z]
        }
      ]

      html = render_component(&Tabs.keywords_tab/1, v: view(%{ideas: ideas}))

      assert html =~ "Vorschlag – kein Suchvolumen oder Ranking bekannt"
      assert html =~ "schrittzähler"
      assert html =~ "Vorhandene Funktion"
      assert html =~ "Gewünschte Funktion"
      assert html =~ "Bewirb gewünschte Funktionen nicht im Listing"
      assert html =~ ~s(href="/reviews/r1")
      assert html =~ "Übernommen"
      assert html =~ ~s(phx-value-status="accepted")
      refute html =~ "Suchvolumen:"
    end

    test "empty state and read-only mode" do
      html = render_component(&Tabs.keywords_tab/1, v: view(%{editor?: false}))
      assert html =~ "Keine Keyword-Ideen"
      refute html =~ "generate_keywords"
    end
  end

  describe "localizations tab" do
    test "matrix with filled and missing fields, missing locales, duplicates and mismatches" do
      overview = %{
        locales: [
          %{
            store: "apple",
            locale: "de-DE",
            primary?: true,
            filled_fields: ["name", "subtitle"],
            missing_fields: ["keywords"],
            source: "api"
          },
          %{
            store: "apple",
            locale: "en-US",
            primary?: false,
            filled_fields: ["name"],
            missing_fields: ["subtitle"],
            source: "manual"
          }
        ],
        missing: [%{store: "apple", locale: "fr-FR", reason: "review_language", review_count: 14}],
        duplicates: [%{store: "apple", field: "name", locales: ["de-DE", "en-US"]}],
        mismatches: [
          %{store: "apple", locale: "en-US", field: "subtitle", detected_language: "de", expected_language: "en"}
        ],
        limits: %{}
      }

      html = render_component(&Tabs.localizations_tab/1, v: view(%{overview: overview}))

      assert html =~ ~s(id="matrix-apple")
      assert html =~ "Primär"
      assert html =~ "fehlt"
      assert html =~ "ausgefüllt"
      assert html =~ "fr-FR"
      assert html =~ "Kunden schreiben Reviews in dieser Sprache"
      assert html =~ "14 Reviews"
      assert html =~ "Identische Texte in mehreren Sprachen"
      assert html =~ "Textsprache passt nicht zur eingestellten Sprache"
      assert html =~ "erkannt de, erwartet en"
      assert html =~ "Heuristik"
      assert html =~ ~s(id="localize-form")
    end

    test "no data yet" do
      overview = %{locales: [], missing: [], duplicates: [], mismatches: [], limits: %{}}
      html = render_component(&Tabs.localizations_tab/1, v: view(%{overview: overview}))
      assert html =~ "Keine Lokalisierungsdaten"
    end
  end

  describe "conversion tab" do
    test "before/after with the correlation caveat, observation date and confidence" do
      report = %{
        before_after: [
          %{
            snapshot_id: "s1",
            store: "apple",
            locale: "de-DE",
            observed_at: ~U[2026-10-10 06:00:00Z],
            changed_fields: ["name", "subtitle"],
            window_days: 14,
            before: %{impressions: 1000, page_views: 200, first_downloads: 40, view_rate: 0.2, download_rate: 0.2},
            after: %{impressions: 1100, page_views: 260, first_downloads: nil, view_rate: 0.236, download_rate: nil},
            delta: %{"page_views" => 0.3, "first_downloads" => nil},
            confidence: :medium,
            caveats: [
              %{code: "overlapping_release", de: "Ein Release liegt im Fenster.", en: "A release is in the window."}
            ]
          }
        ],
        by_country: [
          %{
            country: "DE",
            impressions: 900,
            page_views: 180,
            first_downloads: 30,
            redownloads: 2,
            view_rate: 0.2,
            download_rate: 0.167
          }
        ],
        availability: %{Availability.no_source() | status: :ok, note: nil, data_through: ~D[2026-11-03]}
      }

      html = render_component(&Tabs.conversion_tab/1, v: view(), report: report)

      assert html =~ "Ein zeitliches Zusammentreffen, kein Beleg für eine Ursache"
      assert html =~ "Wir wissen nur, wann die Änderung gesehen wurde, nicht wann sie veröffentlicht wurde."
      assert html =~ "gesehen am 10.10.2026"
      assert html =~ "Mittlere Sicherheit"
      assert html =~ "Ein Release liegt im Fenster."
      assert html =~ "+30 %"
      assert html =~ "Geänderte Felder: Name, Untertitel"
      assert html =~ "Daten bis 03.11.2026"
      # a missing measure is a dash, not zero
      assert html =~ "—"
    end

    test "without analytics data there is an explanation, not an empty table" do
      report = %{
        before_after: [],
        by_country: [],
        availability: %{Availability.no_source() | status: :empty, note: nil}
      }

      html = render_component(&Tabs.conversion_tab/1, v: view(), report: report)
      assert html =~ "Keine Listing-Änderungen mit Conversion-Daten"
      assert html =~ "Apple-Analytics-Berichte"
    end
  end
end
