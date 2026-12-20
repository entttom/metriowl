# Spec Delta

## ADDED Requirements

### Requirement: Interne Notizen und Wiedereröffnen von Reviews

Die API SHALL interne Notizen an einem Review als Operation mit Kennung anbieten (`reviews_review_note_add`, Recht
`notes:write`) und ein als erledigt markiertes Review wieder öffnen können (`reviews_review_reopen`, Recht
`reviews:write`), damit die Apps „Erledigt“ rückgängig machen können. Beide MUST dieselben Regeln wie im Web
befolgen (App-Zugriff, Bearbeiter, Protokoll).

#### Scenario: Notiz über die Operation
- **WHEN** ein Editor über `reviews_review_note_add` eine Notiz an ein Review seiner App schreibt
- **THEN** erscheint die Notiz im Web und in der Detailansicht des Reviews

#### Scenario: Erledigt rückgängig
- **WHEN** ein Editor ein Review als erledigt markiert und es direkt danach über `reviews_review_reopen` wieder öffnet
- **THEN** steht das Review wieder in der Warteschlange mit dem Status vor dem Markieren

#### Scenario: Viewer
- **WHEN** ein Viewer eine der beiden Operationen aufruft
- **THEN** antwortet die API mit 403

### Requirement: Sprache und Gerät in der Arbeitsliste

Die Arbeitsliste (`reviews_queue_list`, `reviews_queue_summary`) SHALL nach der Sprache eines Reviews filtern können
(Parameter `language`, Hauptsprache wie `de`, die auch `de-AT` und `de_DE` trifft) und in der Zusammenfassung die
vorkommenden Sprachen nennen (`languages`). Ein Review MUST das Gerät der schreibenden Person ausliefern (`device`),
wenn der Store eines meldet; Google Play liefert Hersteller, Modell und Android-Version, Apple keines.

#### Scenario: Nach Sprache filtern
- **WHEN** eine Person die Arbeitsliste mit `language=de` abruft
- **THEN** enthält sie die Reviews in Deutsch einschließlich regionaler Varianten und keine in anderen Sprachen

#### Scenario: Gerät aus Google Play
- **WHEN** Google Play zu einer Bewertung Hersteller, Modell und Android-Version meldet
- **THEN** zeigt das Review dieses Gerät, etwa „Google Pixel 8 · Android 14“

### Requirement: Sternverteilung

Die API SHALL für eine App und einen Zeitraum die Verteilung der Sterne von 1 bis 5 liefern
(`insights_rating_distribution_get`, Recht `analytics:read`), nur für Apps, auf die die Person Zugriff hat.

#### Scenario: Sternverteilung
- **WHEN** ein Gerät die Sternverteilung einer App für 30 Tage abruft
- **THEN** enthält die Antwort für jede Sternzahl die Anzahl der Reviews und die Summe ist die Zahl aller Reviews des Zeitraums

#### Scenario: Fremde App
- **WHEN** eine Person ohne Zugriff auf eine App deren Sternverteilung abruft
- **THEN** antwortet die API mit 404

### Requirement: Nutzungszahlen einer App

Die API SHALL die Nutzungszahlen einer App als Operationen mit Kennung liefern: Überblick mit aktiven Installationen
und Sitzungen, Verteilung der Versionen und häufigste Fehler (`usage_app_overview_get`, `usage_app_versions_get`,
`usage_app_errors_list`, Recht `usage:read`). Ist für die App keine Nutzungsanalyse eingerichtet, MUST die Antwort das
sagen statt leerer Zahlen.

#### Scenario: App ohne Nutzungsanalyse
- **WHEN** ein Gerät den Nutzungsüberblick einer App ohne eingerichtete Nutzungsanalyse abruft
- **THEN** antwortet die API mit 200 und `configured: false`

#### Scenario: Fremde App
- **WHEN** eine Person ohne Zugriff auf eine App deren Nutzung abruft
- **THEN** antwortet die API mit 404

### Requirement: Auffälligkeiten zur Kenntnis nehmen

Editoren und Admins SHALL eine offene Auffälligkeit bei Bewertungen über die API als zur Kenntnis genommen markieren
können (`intelligence_anomaly_acknowledge`, Recht `intelligence:write`), ohne ein Verwaltungsrecht. Andere Zustände
MUST weiterhin nur über `intelligence_anomaly_state_set` mit Verwaltungsrecht gesetzt werden.

#### Scenario: Editor nimmt zur Kenntnis
- **WHEN** ein Editor eine offene Auffälligkeit über `intelligence_anomaly_acknowledge` markiert
- **THEN** gilt sie auch im Web als zur Kenntnis genommen

#### Scenario: Viewer
- **WHEN** ein Viewer die Operation aufruft
- **THEN** antwortet die API mit 403

### Requirement: Zielfortschritt ohne Verwaltungsrecht

Personen mit Finanzzugriff SHALL den Fortschritt zum Umsatzziel für einen Zeitraum lesen können
(`sales_goal_progress_get`, Recht `sales:read`), in der Währung, die die Person gewählt hat. Ziele ändern MUST
weiterhin ein Verwaltungsrecht verlangen.

#### Scenario: Mit Finanzzugriff
- **WHEN** eine Person mit Finanzzugriff den Zielfortschritt abruft
- **THEN** enthält die Antwort Ziel, erreichten Umsatz und Anteil

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff den Zielfortschritt abruft
- **THEN** enthält die Antwort keinen Betrag

#### Scenario: Kein Ziel
- **WHEN** für den Zeitraum kein Ziel gesetzt ist
- **THEN** antwortet die API mit 200 und ohne Ziel

### Requirement: Support für die Apps

Die API SHALL die Nachrichten einer Konversation seitenweise liefern, neueste zuerst, mit Verweis auf ältere
(`support_conversation_messages_list`), und für den Arbeitsbereich angeben, in welchen Apps der Person Support
eingerichtet ist (`support_apps_list`). Bestehende Antworten von `support_conversation_get` MUST unverändert bleiben.

#### Scenario: Ältere Nachrichten
- **WHEN** eine Konversation 120 Nachrichten hat und ein Gerät die erste Seite mit 50 Einträgen abruft
- **THEN** enthält die Antwort die 50 neuesten Nachrichten und einen Cursor für die nächsten älteren

#### Scenario: Kein Support eingerichtet
- **WHEN** in keiner App der Person Support eingerichtet ist
- **THEN** liefert `support_apps_list` eine leere Liste

### Requirement: Einstellbare kompakte Übersicht

`GET /api/v1/home/summary` SHALL optional `app_ids` (bis zu 50, durch Kommas getrennt), `rating_days` (7, 30, 90,
365), `top_scope` (`auto`, `mine`, `open`) und `top_limit` (1 bis 6) annehmen. Ohne sie MUST die Antwort unverändert
bleiben. Eine nicht zugängliche App in `app_ids` ergibt „nicht gefunden“, ein ungültiger Wert einen Eingabefehler.

#### Scenario: Mehrere Apps
- **WHEN** ein Gerät `app_ids` mit zwei zugänglichen Apps abruft
- **THEN** zählen alle Blöcke nur diese zwei Apps

#### Scenario: Bewertung über 90 Tage
- **WHEN** ein Gerät `rating_days=90` abruft
- **THEN** beziehen sich Durchschnitt, Zahl und Antwortquote im Block `rating` auf 90 Tage und `days` ist 90

### Requirement: Frei gewählte Verkaufskennzahl

Mit `figure_metric` und `figure_period` SHALL die kompakte Übersicht einen Block `figure` mit Kennzahl, Zeitraum,
Wert, Wert des Zeitraums davor, Veränderung, Währung bei Beträgen und Verlauf enthalten. Betrags-Kennzahlen MUST ohne
Finanzzugriff durch eine Stückzahl ersetzt werden; der Block nennt die gelieferte Kennzahl.

#### Scenario: Kennzahl und Zeitraum
- **WHEN** ein Gerät `figure_metric=downloads&figure_period=30d` abruft
- **THEN** enthält `figure` die Downloads der letzten 30 gelieferten Tage, die der 30 Tage davor, die Veränderung und
  30 Tageswerte

#### Scenario: Betrag ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff `figure_metric=earnings` abruft
- **THEN** enthält `figure` eine Stückzahl-Kennzahl und keinen Betrag

