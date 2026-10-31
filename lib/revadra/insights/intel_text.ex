defmodule Revadra.Insights.IntelText do
  @moduledoc """
  Render-time localisation of the German canonical text that the intelligence jobs store (port of
  `src/lib/intel-i18n.ts`, used by the Insights pages). German is the stored form; `localize/2` turns it into
  English for `locale == "en"`. Unknown text passes through unchanged.
  """

  defp decimal(value), do: String.replace(value, ",", ".", global: false)

  defp rules do
    [
      {~r/Betroffene Funktion: (.+?)\.(?=\s|$)/u, "Affected feature: \\1."},
      {~r/Starke Häufung in Version (.+?) \((\d+)%\)\./u, "Strong concentration in version \\1 (\\2%)."},
      {~r/Häufige Begriffe: (.+?)\.(?=\s|$)/u, "Frequent terms: \\1."},
      {~r/Noch zu wenig strukturierte Evidenz für eine Root-Cause-Hypothese\./u,
       "Not enough structured evidence for a root-cause hypothesis yet."},
      {~r/^Engineering prüfen$/u, "Review with engineering"},
      {~r/^Regression prüfen$/u, "Check for a regression"},
      {~r/^Store-Metadaten prüfen$/u, "Review store metadata"},
      {~r/^Support-FAQ\/Antwortleitfaden aktualisieren$/u, "Update support FAQ / response guide"},
      {~r/^Known Issue anlegen oder aktualisieren$/u, "Create or update a known issue"},
      {~r/^Release engmaschig beobachten$/u, "Monitor the release closely"},
      {~r/(\d+) passende Reviews in den letzten 7 Tagen für Version (.+?)\./u,
       "\\1 matching reviews in the last 7 days for version \\2."},
      {~r/(\d+) passende Reviews in den letzten 7 Tagen\./u, "\\1 matching reviews in the last 7 days."},
      {~r/App-übergreifendes Muster: /u, "Cross-app pattern: "},
      {~r/(\d+) negative Reviews in (\d+) Apps innerhalb von 7 Tagen\./u,
       "\\1 negative reviews across \\2 apps within 7 days."},
      {~r/Antwort ist relativ lang\./u, "Response is relatively long."},
      {~r/Entschuldigung wirkt bei positiver Bewertung möglicherweise unnötig\./u,
       "An apology may seem unnecessary for a positive rating."},
      {~r/Antwort spiegelt die konfigurierte freundliche Tonalität nur schwach wider\./u,
       "Response only weakly reflects the configured friendly tone."},
      {~r/Antwort wirkt lockerer als die konfigurierte Tonalität\./u,
       "Response sounds more casual than the configured tone."},
      {~r/Antwort ähnelt stark bereits veröffentlichten Antworten\./u,
       "Response closely resembles previously published responses."},
      {~r/(\d+) negative Reviews in den letzten 7 Tagen · Ø (\d+,\d+) Sterne/u,
       fn _, n, avg -> "#{n} negative reviews in the last 7 days · avg #{decimal(avg)} stars" end},
      {~r/ · Version noch nicht zugeordnet\./u, " · version not mapped yet."},
      {~r/(avg [\d.]+ stars) · Version /u, "\\1 · version "},
      {~r/^GitHub geschlossen: /u, "GitHub closed: "},
      {~r/^GitHub wieder geöffnet: /u, "GitHub reopened: "},
      {~r/Das verknüpfte GitHub-Issue wurde geschlossen\. Prüfe betroffene Reviews und aktualisiere bei Bedarf die öffentliche Antwort\./u,
       "The linked GitHub issue was closed. Check affected reviews and update the public response if needed."},
      {~r/Das verknüpfte GitHub-Issue wurde wieder geöffnet\./u, "The linked GitHub issue was reopened."},
      {~r/^Adaptiver Schwellenwert: (\d+) Reviews in 7 Tagen$/u, "Adaptive threshold: \\1 reviews in 7 days"},
      {~r/^Known Issue „(.+?)“: behoben in Version (\S+?)\.(?=\s|$)/u, "Known issue “\\1”: fixed in version \\2."},
      {~r/^Known Issue „(.+?)“: behoben\./u, "Known issue “\\1”: fixed."},
      {~r/^Known Issue „(.+?)“: (wird untersucht|in Bearbeitung)(?:, Fix für Version (\S+?) vorgesehen)?\.(?=\s|$)/u,
       fn _, title, state, version ->
         state_text = if state == "in Bearbeitung", do: "in progress", else: "under investigation"
         version_text = if version in [nil, ""], do: "", else: ", fix planned for version #{version}"
         "Known issue “#{title}”: #{state_text}#{version_text}."
       end},
      {~r/Nur beobachtete Korrelation; ReviewRelay randomisiert keine Nutzer und behauptet keine Kausalität\./u,
       "Observational correlation only; ReviewRelay does not randomize users or claim causality."},
      {~r/Ist das Problem reproduzierbar\?/u, "Is the problem reproducible?"},
      {~r/Ist es auf eine Version\/Region\/Plattform begrenzt\?/u, "Is it limited to a version/region/platform?"},
      {~r/Gibt es passende Backend-\/Crash-\/Support-Signale\?/u, "Are there matching backend/crash/support signals?"},
      {~r/^Hoher Issue Cost: /u, "High issue cost: "},
      {~r/^Mindestens ein Release mit erhöhtem Risiko$/u, "At least one release with elevated risk"},
      {~r/^(\d+) priorisierte unbeantwortete Fragen$/u, "\\1 prioritized unanswered questions"},
      {~r/Antwort könnte '(.+?)' als unterstützt darstellen, obwohl es als nicht unterstützt hinterlegt ist\./u,
       "Response may present '\\1' as supported although it is recorded as unsupported."},
      {~r/Antwort ähnelt einem abgelaufenen Fakt: (.+?)\./u, "Response resembles an expired fact: \\1."},
      {~r/Antwort enthält Release-\/Fix-Aussagen und ist deutlich älter als die aktuellsten Release Notes\./u,
       "Response contains release/fix statements and is much older than the latest release notes."},
      {~r/^Schwellenwert erhöhen oder Kanal reduzieren$/u, "Raise the threshold or reduce channels"},
      {~r/Offizielle Antworten enthalten widersprüchliche Aussagen zu „(.+?)“ \((\d+) positiv \/ (\d+) negativ\)\./u,
       "Official responses contain contradictory statements about “\\1” (\\2 positive / \\3 negative)."},
      {~r/Der neue monatliche Board Pack ist in Product Intelligence verfügbar\./u,
       "The new monthly board pack is available in Product Intelligence."},
      {~r/Ungewöhnlicher Anstieg negativer Reviews erkannt; dies ist ein Anomalie-Signal und kein Beweis für Manipulation\./u,
       "Unusual increase in negative reviews detected; this is an anomaly signal, not proof of manipulation."},
      {~r/Mehrere stark identische Review-Texte in kurzer Zeit erkannt; als möglicher externer Kampagnenhinweis markieren, nicht als bestätigten Angriff\./u,
       "Several near-identical review texts detected in a short time; treat as a possible external campaign indicator, not a confirmed attack."},
      {~r/Ungewöhnlich starke Länder-\/Regionen-Konzentration negativer Reviews erkannt\./u,
       "Unusually strong country/region concentration of negative reviews detected."},
      {~r/ · 7-Tage Release Review$/u, " · 7-day release review"},
      {~r/^Wochenbericht: /u, "Weekly report: "},
      {~r/^(\d+) Reviews · Ø ([\d.]+)★ · (\d+) priorisierte Feature-Wünsche$/u,
       "\\1 reviews · avg \\2★ · \\3 prioritized feature requests"},
      {~r/^Fix möglicherweise unvollständig: /u, "Fix possibly incomplete: "},
      {~r/Nach dem als behoben markierten Problem wurden (\d+) neue passende 1–3★-Reviews erkannt\./u,
       "After the issue was marked fixed, \\1 new matching 1–3★ reviews were detected."},
      {~r/^Bewertungstrend bei /u, "Rating trend for "},
      {~r/Ø (\d+,\d+) Sterne in den letzten 7 Tagen gegenüber Ø (\d+,\d+) in den 28 Tagen davor\./u,
       fn _, a, b -> "Avg #{decimal(a)} stars in the last 7 days vs. avg #{decimal(b)} in the 28 days before." end},
      {~r/^(.+) nimmt bei (.+) zu$/u, "\\1 is increasing for \\2"},
      {~r/(\d+) Reviews in den letzten 7 Tagen; vorheriger 4-Wochen-Schnitt: (\d+,\d+) pro Woche\./u,
       fn _, n, avg -> "#{n} reviews in the last 7 days; previous 4-week average: #{decimal(avg)} per week." end},
      {~r/^Feature-Wunsch$/u, "Feature request"},
      {~r/Höchster aktueller Incident: (.+?) \((\d+) Reviews, Confidence (\d+)\/100\)\./u,
       "Top current incident: \\1 (\\2 reviews, confidence \\3/100)."},
      {~r/Höchster Feature-Demand: (.+?) \((\d+)\/100\)\./u, "Highest feature demand: \\1 (\\2/100)."},
      {~r/(\d+) passende Reviews wurden gefunden\./u, "\\1 matching reviews were found."},
      {~r/Keine direkt passenden Reviews gefunden\./u, "No directly matching reviews found."},
      {~r/Deterministische Fallback-Antwort; semantische Analysten-KI war nicht verfügbar\./u,
       "Deterministic fallback answer; the semantic analyst AI was not available."}
    ]
  end

  @doc "Localises one stored German intelligence text."
  def localize(text, "en") when is_binary(text) and text != "" do
    Enum.reduce(rules(), text, fn {pattern, replacement}, acc -> Regex.replace(pattern, acc, replacement) end)
  end

  def localize(text, _locale), do: text

  @doc "Deep variant for decoded JSON bodies: localises every string value."
  def localize_value(value, "en") when is_binary(value), do: localize(value, "en")
  def localize_value(value, "en") when is_list(value), do: Enum.map(value, &localize_value(&1, "en"))

  def localize_value(value, "en") when is_map(value) and not is_struct(value),
    do: Map.new(value, fn {k, v} -> {k, localize_value(v, "en")} end)

  def localize_value(value, _locale), do: value
end
