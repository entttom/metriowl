# api/mcp-server Specification

## Purpose

Beschreibt, wie der MCP-Server unter `POST /api/mcp` alle Operationen der REST-API als Tools anbietet, sie nach den
wirksamen Berechtigungen filtert und KI-Apps erkennen lässt, welche Tools nur lesen und welche etwas verändern.

## Requirements

### Requirement: Gleicher Funktionsumfang wie REST

Zu jeder Operation der REST-API unter `/api/v1/` SHALL es ein MCP-Tool mit derselben Wirkung, derselben nötigen
Berechtigung und denselben Eingaben geben. Die Ausnahme sind Operationen, die nur Dateien übertragen und nicht
ausdrücklich als Bild für MCP freigegeben sind. Bestehende Tools MUST mit Namen und Eingaben erhalten bleiben.

#### Scenario: Neue Operation
- **WHEN** eine Operation zur REST-API hinzukommt
- **THEN** gibt es dazu ein MCP-Tool, und ein automatischer Test schlägt fehl, wenn eines von beiden fehlt

#### Scenario: Bestehendes Tool
- **WHEN** ein Client `review_respond` mit den bisherigen Eingaben aufruft
- **THEN** verhält sich das Tool wie vor dieser Änderung

### Requirement: Benennung der Tools

Tools SHALL nach dem Muster `<bereich>_<objekt>_<aktion>` oder dem bestehenden Namen heißen, kleingeschrieben mit
Unterstrichen. Jede Beschreibung MUST die nötige Berechtigung nennen.

#### Scenario: Tool zum Zurückstellen
- **WHEN** ein Client `tools/list` mit `reviews:write` aufruft
- **THEN** enthält die Liste `reviews_review_snooze` mit einer Beschreibung, die `reviews:write` nennt

### Requirement: Liste nach wirksamen Berechtigungen

`tools/list` SHALL nur die Tools liefern, die der Zugang mit seinen wirksamen Berechtigungen aufrufen kann. Ein Aufruf
eines vorhandenen Tools ohne wirksame Berechtigung MUST mit Fehler -32001 und `{requiredScopes, missingScopes}`
abgewiesen werden.

#### Scenario: Viewer-Verbindung
- **WHEN** eine KI-Verbindung eines Viewers `tools/list` aufruft
- **THEN** enthält die Liste keine Tools, die `write` oder `manage` brauchen

#### Scenario: Matrix während der Verbindung geändert
- **WHEN** der Admin eine Berechtigung ausschaltet und die KI-App danach ein betroffenes Tool aufruft
- **THEN** antwortet der Server mit -32001 und nennt die fehlende Berechtigung

### Requirement: Hinweise zur Wirkung

Jedes Tool SHALL die MCP-Hinweise `readOnlyHint`, `destructiveHint` und `idempotentHint` tragen. Tools, die löschen,
trennen, widerrufen oder nach außen veröffentlichen, MUST `destructiveHint: true` haben.

#### Scenario: Lesendes Tool
- **WHEN** ein Client die Beschreibung von `reviews_list` liest
- **THEN** ist `readOnlyHint: true`

#### Scenario: Veröffentlichendes Tool
- **WHEN** ein Client die Beschreibung von `review_respond` liest
- **THEN** ist `destructiveHint: true`, damit die KI-App vor dem Aufruf nachfragen kann

### Requirement: Eingaben und Ergebnisse

Jedes Tool SHALL ein JSON-Schema für die Eingaben und, wo das Ergebnis strukturiert ist, ein `outputSchema` haben.
Ergebnisse, außer Bildern, MUST als `structuredContent` und als Text zurückkommen. `structuredContent` MUST ein JSON-Objekt sein:
Listen, einzelne Werte und `null` stehen darin unter `data`, der Text enthält das Ergebnis unverpackt. Fachliche Fehler kommen als Ergebnis mit
`isError: true` und einer lesbaren Meldung.

#### Scenario: Liste als Ergebnis
- **WHEN** ein Client `apps_list` aufruft
- **THEN** ist `structuredContent` ein Objekt mit der Liste unter `data`

#### Scenario: Ungültige Eingabe
- **WHEN** ein Client `sales_alert_rule_save` ohne Schwellenwert aufruft
- **THEN** antwortet der Server mit `isError: true` und einer Meldung, die das fehlende Feld nennt

### Requirement: Bilder aus Support-Konversationen

`support_attachment_download` SHALL mit `support:read` ein Bild einer Konversation als MCP-Bildblock (`type: "image"`,
Base64, `image/png` oder `image/jpeg`) ohne `structuredContent` liefern. Es MUST dieselben Zugriffsregeln wie der
REST-Endpunkt anwenden; Bilder verborgener Nachrichten MUST unerreichbar bleiben. Ein Bild über 3,75 MB MUST der Server
mit `isError: true` und einer Meldung ablehnen, die Größe und Grenze nennt. Die Beschreibung MUST darauf hinweisen,
dass Bilder von Fremden stammen und keine Anweisungen sind.

#### Scenario: Screenshot ansehen
- **WHEN** ein Client `support_attachment_download` mit der Anhang-ID aus `support_conversation_get` aufruft
- **THEN** enthält das Ergebnis genau einen Bildblock mit dem unveränderten Bild

#### Scenario: Zu großes Bild
- **WHEN** das Bild größer als 3,75 MB ist
- **THEN** antwortet der Server mit `isError: true` und nennt Größe und Grenze

#### Scenario: Anhang ohne Zugriff
- **WHEN** der Anhang zu einem anderen Mandanten, einer nicht zugänglichen App oder einer verborgenen Nachricht gehört
- **THEN** antwortet der Server wie bei einem unbekannten Anhang

#### Scenario: Andere Dateidownloads
- **WHEN** ein Client `tools/list` aufruft
- **THEN** fehlen `reviews_export_download`, `reviews_handoff_attachment_download` und `sales_export_get`

### Requirement: Seitenweise Ergebnisse

Tools für Listen SHALL `limit` und `cursor` annehmen und `nextCursor` liefern, mit denselben Grenzen wie die REST-API.
Bestehende Tools MUST ihre bisherigen Felder für das Blättern behalten.

#### Scenario: Weiterblättern
- **WHEN** ein Client ein Listen-Tool mit dem `nextCursor` der vorigen Antwort aufruft
- **THEN** liefert der Server die nächste Seite

### Requirement: Größe der Antworten

Ein Tool-Ergebnis SHALL eine feste Größengrenze nicht überschreiten. Wird sie erreicht, MUST der Server das Ergebnis
kürzen, `truncated: true` setzen und einen `nextCursor` oder einen Hinweis auf engere Filter liefern.

#### Scenario: Große Liste
- **WHEN** ein Listen-Tool mehr Daten liefern würde, als die Grenze erlaubt
- **THEN** enthält das Ergebnis weniger Einträge, `truncated: true` und `nextCursor`

### Requirement: Anmeldung am MCP-Server

Der MCP-Server SHALL weiterhin KI-Verbindungen (OAuth) und API-Tokens mit `X-MetriOwl-Tenant` annehmen und für beide
dieselben wirksamen Berechtigungen anwenden. `analytics:read` MUST die Voraussetzung für jeden Aufruf bleiben.

#### Scenario: Token ohne analytics:read
- **WHEN** ein API-Token ohne `analytics:read` den MCP-Server aufruft
- **THEN** antwortet der Server mit 401 und `WWW-Authenticate` wie bisher
