defmodule MetriOwlWeb.IntelI18n do
  @moduledoc """
  Render-time localisation of text that the intelligence modules generate and STORE (port of `src/lib/intel-i18n.ts`):
  incident hypotheses and summaries, suggested actions, cross-app / watchlist / abuse summaries, response-audit issues,
  briefs and intelligence notifications. German is the canonical stored form; pages call `text(value, locale)` /
  `value(json, locale)` when rendering. Unknown text passes through unchanged.

  Keep these patterns in sync with the generators when changing their wording.
  """

  defp decimal(value), do: String.replace(value, ",", ".", global: false)

  # Compiled on first use and cached (regexes cannot live in module attributes on OTP 28+).
  defp rules do
    case :persistent_term.get({__MODULE__, :rules}, nil) do
      nil ->
        rules = build_rules()
        :persistent_term.put({__MODULE__, :rules}, rules)
        rules

      rules ->
        rules
    end
  end

  defp build_rules do
    [
      # support area: titles of `support_message` notifications (MetriOwl.Support.Events)
      {~r"^Neue Support-Konversation: "u, "New support conversation: "},
      {~r"^Neue Support-Nachricht: "u, "New support message: "},
      # advanced-intelligence.ts: incident hypothesis + suggested actions
      {~r"Betroffene Funktion: (.+?)\.(?=\s|$)"u, "Affected feature: \\1."},
      {~r"Starke Häufung in Version (.+?) \((\d+)%\)\."u, "Strong concentration in version \\1 (\\2%)."},
      {~r"Häufige Begriffe: (.+?)\.(?=\s|$)"u, "Frequent terms: \\1."},
      {~r"Noch zu wenig strukturierte Evidenz für eine Root-Cause-Hypothese\."u,
       "Not enough structured evidence for a root-cause hypothesis yet."},
      {~r"^Engineering prüfen$"u, "Review with engineering"},
      {~r"^Regression prüfen$"u, "Check for a regression"},
      {~r"^Store-Metadaten prüfen$"u, "Review store metadata"},
      {~r"^Support-FAQ\/Antwortleitfaden aktualisieren$"u, "Update support FAQ / response guide"},
      {~r"^Known Issue anlegen oder aktualisieren$"u, "Create or update a known issue"},
      {~r"^Release engmaschig beobachten$"u, "Monitor the release closely"},
      # advanced-intelligence.ts: watchlist + cross-app signals
      {~r"(\d+) passende Reviews in den letzten 7 Tagen für Version (.+?)\."u,
       "\\1 matching reviews in the last 7 days for version \\2."},
      {~r"(\d+) passende Reviews in den letzten 7 Tagen\."u, "\\1 matching reviews in the last 7 days."},
      {~r"App-übergreifendes Muster: "u, "Cross-app pattern: "},
      {~r"(\d+) negative Reviews in (\d+) Apps innerhalb von 7 Tagen\."u,
       "\\1 negative reviews across \\2 apps within 7 days."},
      # advanced-intelligence.ts: draft quality warnings
      {~r"Antwort ist relativ lang\."u, "Response is relatively long."},
      {~r"Entschuldigung wirkt bei positiver Bewertung möglicherweise unnötig\."u,
       "An apology may seem unnecessary for a positive rating."},
      {~r"Antwort spiegelt die konfigurierte freundliche Tonalität nur schwach wider\."u,
       "Response only weakly reflects the configured friendly tone."},
      {~r"Antwort wirkt lockerer als die konfigurierte Tonalität\."u,
       "Response sounds more casual than the configured tone."},
      {~r"Antwort ähnelt stark bereits veröffentlichten Antworten\."u,
       "Response closely resembles previously published responses."},
      # product-intelligence.ts: incident summary + GitHub notifications
      {~r"(\d+) negative Reviews in den letzten 7 Tagen · Ø (\d+,\d+) Sterne"u,
       fn _m, n, avg -> "#{n} negative reviews in the last 7 days · avg #{decimal(avg)} stars" end},
      {~r" · Version noch nicht zugeordnet\."u, " · version not mapped yet."},
      {~r"(avg [\d.]+ stars) · Version "u, "\\1 · version "},
      {~r"^GitHub geschlossen: "u, "GitHub closed: "},
      {~r"^GitHub wieder geöffnet: "u, "GitHub reopened: "},
      {~r"Das verknüpfte GitHub-Issue wurde geschlossen\. Prüfe betroffene Reviews und aktualisiere bei Bedarf die öffentliche Antwort\."u,
       "The linked GitHub issue was closed. Check affected reviews and update the public response if needed."},
      {~r"Das verknüpfte GitHub-Issue wurde wieder geöffnet\."u, "The linked GitHub issue was reopened."},
      # v7-governance.ts: adaptive incident threshold action
      {~r"^Adaptiver Schwellenwert: (\d+) Reviews in 7 Tagen$"u, "Adaptive threshold: \\1 reviews in 7 days"},
      # knowledge-graph.ts: known-issue fact sentence
      {~r"^Known Issue „(.+?)“: behoben in Version (\S+?)\.(?=\s|$)"u, "Known issue “\\1”: fixed in version \\2."},
      {~r"^Known Issue „(.+?)“: behoben\."u, "Known issue “\\1”: fixed."},
      {~r"^Known Issue „(.+?)“: (wird untersucht|in Bearbeitung)(?:, Fix für Version (\S+?) vorgesehen)?\.(?=\s|$)"u,
       &known_issue_state/4},
      # predictive-intelligence.ts: response effectiveness disclaimer
      {~r"Nur beobachtete Korrelation; MetriOwl randomisiert keine Nutzer und behauptet keine Kausalität\."u,
       "Observational correlation only; MetriOwl does not randomize users or claim causality."},
      # predictive-intelligence.ts: investigation briefs, executive briefs, response audits, alert fatigue
      {~r"Ist das Problem reproduzierbar\?"u, "Is the problem reproducible?"},
      {~r"Ist es auf eine Version\/Region\/Plattform begrenzt\?"u, "Is it limited to a version/region/platform?"},
      {~r"Gibt es passende Backend-\/Crash-\/Support-Signale\?"u, "Are there matching backend/crash/support signals?"},
      {~r"^Hoher Issue Cost: "u, "High issue cost: "},
      {~r"^Mindestens ein Release mit erhöhtem Risiko$"u, "At least one release with elevated risk"},
      {~r"^1 priorisierte unbeantwortete Frage$"u, "1 prioritized unanswered question"},
      {~r"^(\d+) priorisierte unbeantwortete Fragen$"u, "\\1 prioritized unanswered questions"},
      {~r"Antwort könnte '(.+?)' als unterstützt darstellen, obwohl es als nicht unterstützt hinterlegt ist\."u,
       "Response may present '\\1' as supported although it is recorded as unsupported."},
      {~r"Antwort ähnelt einem abgelaufenen Fakt: (.+?)\."u, "Response resembles an expired fact: \\1."},
      {~r"Antwort enthält Release-\/Fix-Aussagen und ist deutlich älter als die aktuellsten Release Notes\."u,
       "Response contains release/fix statements and is much older than the latest release notes."},
      {~r"^Schwellenwert erhöhen oder Kanal reduzieren$"u, "Raise the threshold or reduce channels"},
      # v7-governance.ts
      {~r"Offizielle Antworten enthalten widersprüchliche Aussagen zu „(.+?)“ \((\d+) positiv \/ (\d+) negativ\)\."u,
       "Official responses contain contradictory statements about “\\1” (\\2 positive / \\3 negative)."},
      {~r"Der neue monatliche Board Pack ist in Product Intelligence verfügbar\."u,
       "The new monthly board pack is available in Product Intelligence."},
      # abuse-detection.ts
      {~r"Ungewöhnlicher Anstieg negativer Reviews erkannt; dies ist ein Anomalie-Signal und kein Beweis für Manipulation\."u,
       "Unusual increase in negative reviews detected; this is an anomaly signal, not proof of manipulation."},
      {~r"Mehrere stark identische Review-Texte in kurzer Zeit erkannt; als möglicher externer Kampagnenhinweis markieren, nicht als bestätigten Angriff\."u,
       "Several near-identical review texts detected in a short time; treat as a possible external campaign indicator, not a confirmed attack."},
      {~r"Ungewöhnlich starke Länder-\/Regionen-Konzentration negativer Reviews erkannt\."u,
       "Unusually strong country/region concentration of negative reviews detected."},
      # insight-engine.ts: report titles + notifications
      {~r" · 7-Tage Release Review$"u, " · 7-day release review"},
      {~r"^Wochenbericht: "u, "Weekly report: "},
      # bundled weekly announcement (Notifications.Bundle): title, rating changes, "and N more"
      {~r"^Wochenbericht KW (\d+) · 1 App mit Aktivität$"u, "Weekly report CW \\1 · 1 app with activity"},
      {~r"^Wochenbericht KW (\d+) · (\d+) Apps mit Aktivität$"u, "Weekly report CW \\1 · \\2 apps with activity"},
      {~r"(\d+) Bewertungsänderungen"u, "\\1 rating changes"},
      {~r"1 Bewertungsänderung"u, "1 rating change"},
      {~r"… und 1 weitere App$"u, "… and 1 more app"},
      {~r"… und (\d+) weitere Apps$"u, "… and \\1 more apps"},
      {~r"^(\d+) Reviews · Ø ([\d.]+)★ · (\d+) priorisierte Feature-Wünsche$"u,
       "\\1 reviews · avg \\2★ · \\3 prioritized feature requests"},
      {~r"^Fix möglicherweise unvollständig: "u, "Fix possibly incomplete: "},
      {~r"Nach dem als behoben markierten Problem wurden (\d+) neue passende 1–3★-Reviews erkannt\."u,
       "After the issue was marked fixed, \\1 new matching 1–3★ reviews were detected."},
      # analytics.ts: trend alerts (also stored as notifications)
      {~r"^Bewertungstrend bei "u, "Rating trend for "},
      {~r"Ø (\d+,\d+) Sterne in den letzten 7 Tagen gegenüber Ø (\d+,\d+) in den 28 Tagen davor\."u,
       fn _m, a, b -> "Avg #{decimal(a)} stars in the last 7 days vs. avg #{decimal(b)} in the 28 days before." end},
      {~r"^(.+) nimmt bei (.+) zu$"u, "\\1 is increasing for \\2"},
      {~r"(\d+) Reviews in den letzten 7 Tagen; vorheriger 4-Wochen-Schnitt: (\d+,\d+) pro Woche\."u,
       fn _m, n, avg -> "#{n} reviews in the last 7 days; previous 4-week average: #{decimal(avg)} per week." end},
      # feedback/feature-requests.ts default title
      {~r"^Feature-Wunsch$"u, "Feature request"},
      # product-analyst.ts deterministic fallback answer
      {~r"Höchster aktueller Incident: (.+?) \((\d+) Reviews, Confidence (\d+)\/100\)\."u,
       "Top current incident: \\1 (\\2 reviews, confidence \\3/100)."},
      {~r"Höchster Feature-Demand: (.+?) \((\d+)\/100\)\."u, "Highest feature demand: \\1 (\\2/100)."},
      {~r"(\d+) passende Reviews wurden gefunden\."u, "\\1 matching reviews were found."},
      {~r"Keine direkt passenden Reviews gefunden\."u, "No directly matching reviews found."},
      {~r"Deterministische Fallback-Antwort; semantische Analysten-KI war nicht verfügbar\."u,
       "Deterministic fallback answer; the semantic analyst AI was not available."},
      # notifications/core.ex, review_alerts.ex, escalations.ex: inbox titles and bodies
      {~r"^(\d)★ Review für "u, "\\1★ review for "},
      {~r"^Review zugewiesen: "u, "Review assigned: "},
      {~r"^(\d)★ · Bewertung ohne Text$"u, "\\1★ · Rating without text"},
      {~r"^KI-Entwurf fertig: "u, "AI draft ready: "},
      {~r"^(\d)★ Review · Entwurf Version (\d+) ist bereit zur Prüfung\.$"u,
       "\\1★ review · draft version \\2 is ready for review."},
      {~r"^(\d)★ Review ist bereit zur Prüfung\.$"u, "\\1★ review is ready for review."},
      {~r"^Du wurdest erwähnt: "u, "You were mentioned: "},
      {~r"^Veröffentlichung fehlgeschlagen: "u, "Publishing failed: "},
      {~r"^Freigabe erforderlich: "u, "Approval required: "},
      {~r"^(.+) hat einen Antwortentwurf für einen (\d)★ Review zur Freigabe eingereicht\.$"u,
       "\\1 submitted a response draft for a \\2★ review for approval."},
      {~r"^Support-Eskalation: "u, "Support escalation: "},
      {~r"^Entwicklung-Eskalation: "u, "Engineering escalation: "},
      {~r"^(.+) hat einen (\d)★ Review eskaliert\."u, "\\1 escalated a \\2★ review."},
      {~r"^SLA überschritten: "u, "SLA breached: "},
      {~r"^(\d)★ Review ist seit (.+) fällig\.$"u, "\\1★ review has been due since \\2."},
      {~r"^SLA bald fällig: "u, "SLA due soon: "},
      {~r"^(\d)★ Review ist spätestens um (.+) zu bearbeiten\.$"u, "\\1★ review must be handled by \\2."}
    ]
  end

  defp known_issue_state(_m, title, state, version) do
    label = if state == "in Bearbeitung", do: "in progress", else: "under investigation"
    suffix = if version in [nil, ""], do: "", else: ", fix planned for version #{version}"
    "Known issue “#{title}”: #{label}#{suffix}."
  end

  @doc "Localises one stored German intelligence text (`locale` \"en\"); German and empty values pass through."
  def text(value, "en") when is_binary(value) and value != "" do
    Enum.reduce(rules(), value, fn {pattern, replacement}, acc -> Regex.replace(pattern, acc, replacement) end)
  end

  def text(value, _locale), do: value

  @doc "Deep variant for parsed JSON bodies (briefs, suggested actions, evidence): localises every string value."
  def value(value, "en") when is_binary(value), do: text(value, "en")
  def value(list, "en") when is_list(list), do: Enum.map(list, &value(&1, "en"))

  def value(%{} = map, "en") when not is_struct(map),
    do: Map.new(map, fn {key, item} -> {key, value(item, "en")} end)

  def value(other, _locale), do: other
end
