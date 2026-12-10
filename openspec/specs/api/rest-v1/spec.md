# api/rest-v1 Specification

## Purpose

Beschreibt die REST-API unter `/api/v1/`: gemeinsame Regeln für Anmeldung, Formate, Fehler, Grenzwerte und
Protokollierung sowie die Endpunkte, mit denen sich alle Funktionen der Weboberfläche außer Server-Verwaltung, Backups
und Wiederherstellung bedienen lassen.

## Requirements

### Requirement: Anmeldung an der REST-API

Jeder Endpunkt unter `/api/v1/` SHALL einen API-Token (`Authorization: Bearer mo_…`) zusammen mit
`X-MetriOwl-Tenant: <slug>` verlangen. Fehlt der Zugang oder ist er ungültig, MUST das System mit 401 und
`{error: "unauthorized", detail}` antworten.

#### Scenario: Gültiger Token
- **WHEN** ein Aufruf einen gültigen Token und den passenden Mandanten-Header trägt
- **THEN** führt das System ihn mit den Rechten des Token-Benutzers und den wirksamen Berechtigungen aus

#### Scenario: Token eines anderen Mandanten
- **WHEN** ein Token von Mandant A mit dem Header von Mandant B gesendet wird
- **THEN** antwortet das System mit 401 und gibt keine Daten von B preis

### Requirement: Prüfung von Berechtigung, Rolle und App-Zugriff

Jeder Endpunkt SHALL genau die Berechtigungen aus dem Katalog verlangen, die in der OpenAPI-Beschreibung stehen. Danach
MUST das System dieselben Regeln wie die Weboberfläche anwenden: Rolle, App-Zugriff, Zuweisung, Freigaberegeln,
Quality Gate und Demo-Modus.

#### Scenario: Fehlende Berechtigung
- **WHEN** ein Token ohne `reviews:write` ein Review zuweist
- **THEN** antwortet das System mit 403 `{error: "missing_permission", requiredPermissions: ["reviews:write"]}`

#### Scenario: Review einer fremden App
- **WHEN** ein Token eines Benutzers ohne Zugriff auf App X ein Review von App X ändert
- **THEN** antwortet das System mit 403 `forbidden`, wie die bestehenden Endpunkte für Notizen und Antworten

#### Scenario: Review eines anderen Bearbeiters
- **WHEN** ein Editor-Token ein Review bearbeitet, das einem anderen Benutzer zugewiesen ist
- **THEN** antwortet das System mit 403 `forbidden` und dem Grund in `detail`

### Requirement: Einheitliche Formate

Neue Endpunkte SHALL JSON mit Feldnamen in camelCase verwenden: Einzelobjekte als `{data: {...}}`, Listen als
`{data: [...], nextCursor}`, mit `limit` (1 bis 200, Standard 50) und `cursor`. Bestehende Endpunkte MUST ihr Format
behalten.

#### Scenario: Blättern
- **WHEN** eine Liste mehr Einträge hat als `limit`
- **THEN** enthält die Antwort `nextCursor`, und ein Aufruf mit `cursor=<nextCursor>` liefert die folgende Seite ohne Doppelungen

#### Scenario: Bestehender Endpunkt
- **WHEN** `GET /api/v1/reviews` aufgerufen wird
- **THEN** antwortet das System im bisherigen Format mit `nextBefore`

### Requirement: Fehler und Sprache

Fehler SHALL als `{error: <code>, detail: <text>}` mit passendem HTTP-Status zurückkommen; Validierungsfehler als 422
mit `fields`. `detail` MUST bei `Accept-Language: de` deutsch, sonst englisch sein und darf nie rohe Ausnahmen,
Antworten fremder Dienste oder Geheimnisse enthalten.

#### Scenario: Ungültige Eingabe
- **WHEN** eine Warnregel ohne Schwellenwert gespeichert wird
- **THEN** antwortet das System mit 422 `validation_failed` und `fields: {threshold: "…"}`

#### Scenario: Fehler eines fremden Dienstes
- **WHEN** der Test einer Store-Verbindung bei Apple scheitert
- **THEN** enthält `detail` eine bereinigte Beschreibung ohne Zugangsdaten und ohne die rohe Antwort

### Requirement: Geheimnisse sind nur schreibbar

Felder mit Geheimnissen (Schlüssel, Passwörter, Tokens, Webhook-Secrets) SHALL über die API gesetzt, aber nie
zurückgegeben werden. Antworten MUST stattdessen angeben, ob ein Wert gesetzt ist, und höchstens dessen Präfix.

#### Scenario: SMTP-Einstellungen lesen
- **WHEN** ein Token mit `notifications:manage` die SMTP-Einstellungen abruft
- **THEN** enthält die Antwort `passwordConfigured: true`, aber nicht das Passwort

### Requirement: Grenzwerte für Anfragen

Schreibende Anfragen SHALL `Content-Type: application/json` verlangen (sonst 415) und eine Größengrenze haben (sonst
413); Datei-Uploads haben eigene Grenzen. Pro Zugang MUST es zusätzlich zu den bestehenden Grenzen eine engere Grenze
für schreibende Aufrufe geben.

#### Scenario: Zu viele schreibende Aufrufe
- **WHEN** ein Token innerhalb einer Minute mehr schreibende Aufrufe sendet, als die Grenze erlaubt
- **THEN** antwortet das System mit 429, `Retry-After` und `{error: "rate_limited"}`

### Requirement: Wiederholbare Anlage

POST-Anfragen, die etwas anlegen oder auslösen, SHALL den optionalen Header `Idempotency-Key` unterstützen. Eine
Wiederholung mit gleichem Schlüssel und gleichem Inhalt innerhalb von 24 Stunden MUST die erste Antwort zurückgeben,
ohne die Aktion erneut auszuführen.

#### Scenario: Netzfehler und Wiederholung
- **WHEN** ein Skript eine Antwort mit gleichem `Idempotency-Key` zweimal sendet
- **THEN** wird die Antwort nur einmal veröffentlicht und beide Aufrufe erhalten dasselbe Ergebnis

#### Scenario: Gleicher Schlüssel, anderer Inhalt
- **WHEN** ein Aufruf denselben `Idempotency-Key` mit anderem Inhalt sendet
- **THEN** antwortet das System mit 409 `idempotency_conflict`

### Requirement: Maschinenlesbare Beschreibung

Das System SHALL unter `GET /api/v1/openapi.json` eine OpenAPI-3.1-Beschreibung aller Endpunkte liefern, mit
Eingaben, Antworten, Fehlercodes und der nötigen Berechtigung je Endpunkt. Der Abruf MUST ohne Token möglich sein.

#### Scenario: Beschreibung abrufen
- **WHEN** jemand ohne Token `GET /api/v1/openapi.json` aufruft
- **THEN** antwortet das System mit der vollständigen Beschreibung und enthält keine Daten eines Mandanten

### Requirement: Apps und Store-Verbindungen

Die API SHALL Apps lesen (`apps:read`) und mit `apps:manage` verwalten: App-Einstellungen ändern, Apps zusammenführen,
Android-Apps anlegen und aus Google Play übernehmen, Store-Verbindungen und Verkaufsquellen anlegen, ändern, testen,
synchronisieren, trennen und löschen sowie einen Abruf starten.

#### Scenario: App-Einstellungen ändern
- **WHEN** ein Token mit `apps:manage` `PATCH /api/v1/apps/<id>` mit neuen Antwortregeln sendet
- **THEN** speichert das System sie wie die App-Seite im Web und antwortet mit der geänderten App

#### Scenario: Google-Play-Konto mit Schlüsseldatei
- **WHEN** ein Token mit `apps:manage` eine Google-Play-Verbindung mit Dienstkonto-JSON anlegt
- **THEN** speichert das System den Schlüssel verschlüsselt und gibt ihn in keiner Antwort zurück

### Requirement: Review-Workflow

Die API SHALL Reviews mit allen Filtern der Weboberfläche lesen (`reviews:read`) und mit `reviews:write` bearbeiten:
zuweisen an sich, freigeben, Status, Zurückstellen, Labels, Priorität, Bulk, Inbox Zero, KI- und Vorlagenentwürfe,
Entwürfe löschen, Klassifizieren, Eskalieren, Tickets, GitHub-Issues, Detailanfragen, Support-Links, Ansichten.

#### Scenario: Review zurückstellen
- **WHEN** ein Editor-Token `POST /api/v1/reviews/<id>/snooze` mit `until` sendet
- **THEN** wird das Review wie im Web zurückgestellt und taucht bis dahin nicht in der Arbeitsliste auf

#### Scenario: Bulk-Aktion
- **WHEN** ein Token mit `reviews:write` `POST /api/v1/reviews/bulk` mit 50 IDs und `action: "label_add"` sendet
- **THEN** wendet das System die Aktion auf alle erlaubten Reviews an und meldet pro ID Erfolg oder Grund

#### Scenario: KI-Entwurf anfordern
- **WHEN** ein Token mit `reviews:write` einen KI-Entwurf anfordert und das KI-Budget erschöpft ist
- **THEN** antwortet das System mit 422 und derselben Meldung wie das Web

### Requirement: Antworten, Freigaben, Vorlagen und Labels

Die API SHALL mit `responses:write` Antworten nach den Freigaberegeln speichern und veröffentlichen, mit
`reviews:publish` wartende Antworten freigeben und das Quality Gate übersteuern, und mit `reviews:manage` Vorlagen
und Labels verwalten sowie Reviews anderen zuweisen.

#### Scenario: Freigabe erteilen
- **WHEN** ein Admin-Token mit `reviews:publish` `POST /api/v1/approvals/<draft-id>/approve` sendet
- **THEN** veröffentlicht das System die Antwort wie die Freigabeseite im Web

#### Scenario: Vorlage anlegen
- **WHEN** ein Token mit `reviews:manage` eine Vorlage mit Variablen anlegt
- **THEN** steht sie im Web und in `GET /api/v1/templates` zur Verfügung

### Requirement: Intelligence, Feedback und Insights

Die API SHALL Incidents, bekannte Probleme, Releases, Signale, Feedback und Analysen lesen (`incidents:read`,
`analytics:read`), Feedback mit `intelligence:write` bearbeiten und alle Admin-Aktionen von Intelligence, Automatisierung
und Analyst mit `intelligence:manage` bzw. `analytics:manage` ausführen.

#### Scenario: Incident auflösen
- **WHEN** ein Token mit `intelligence:manage` einen Incident auf „gelöst“ setzt
- **THEN** ändert das System den Status wie im Web und protokolliert es

#### Scenario: Feedback erfassen
- **WHEN** ein Editor-Token mit `intelligence:write` manuelles Feedback anlegt
- **THEN** erscheint es im Feedback-Posteingang

### Requirement: Verkaufsdaten

Die API SHALL Verkaufsübersicht, Apps, Länder, Plattformen, Produkte, Abos, Hinweise, Berichte und Release-Wirkung mit
`sales:read` liefern. Beträge und Auszahlungen MUST nur mit wirksamem `sales:financial` erscheinen. Hinweise
bearbeiten braucht `sales:write`, Finanzfreigaben, Warnregeln, Ziele und Teamwährung brauchen `sales:manage`.

#### Scenario: Übersicht ohne Finanzberechtigung
- **WHEN** ein Token mit `sales:read`, aber ohne wirksames `sales:financial` die Übersicht abruft
- **THEN** enthält die Antwort Stückzahlen und Abos, aber keine Felder mit Beträgen

#### Scenario: Auszahlungen ohne Finanzberechtigung
- **WHEN** derselbe Token `GET /api/v1/sales/payouts` aufruft
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `sales:financial`

### Requirement: ASO

Die API SHALL ASO-Analysen, Vorschläge, Keywords, Lokalisierung und Konversion mit `aso:read` liefern und mit
`aso:write` Metadaten abgleichen, Listings speichern, Analysen starten, Vorschläge erzeugen und entscheiden, Keywords
erzeugen und bewerten und Lokalisierungen vorschlagen.

#### Scenario: Vorschlag annehmen
- **WHEN** ein Editor-Token mit `aso:write` einen Vorschlag mit `decision: "accepted"` entscheidet
- **THEN** wird er wie im Web als angenommen gespeichert

### Requirement: Nutzungsanalyse verwalten

Zusätzlich zu den bestehenden Lese-Endpunkten SHALL die API mit `usage:manage` App-Schlüssel anlegen, ändern,
deaktivieren, aktivieren, widerrufen und rotieren, Funktionen und Feature-Flags pflegen, Einstellungen ändern und
Nutzungsdaten einer Installation oder App löschen.

#### Scenario: Schlüssel rotieren
- **WHEN** ein Token mit `usage:manage` einen App-Schlüssel rotiert
- **THEN** gibt das System den neuen Schlüssel genau einmal zurück

#### Scenario: Daten einer App löschen
- **WHEN** ein Token mit `usage:manage` die Nutzungsdaten einer App löscht
- **THEN** verlangt der Aufruf `confirm: "<app-id>"` im Inhalt und löscht sonst nichts

### Requirement: Dashboards

Die API SHALL mit `dashboards:write` die eigene Startseite, eigene Verkaufs- und Nutzungsdashboards, angeheftete
Diagramme und die eigene Währung lesen und ändern, und mit `dashboards:manage` Vorlagen veröffentlichen, löschen und als
Standard setzen.

#### Scenario: Eigenes Dashboard anlegen
- **WHEN** ein Token mit `dashboards:write` ein Verkaufsdashboard anlegt
- **THEN** gehört es dem Token-Benutzer und ist im Web für ihn sichtbar

### Requirement: Beträge in Benachrichtigungen

Verkaufs-Warnungen und Verkaufsberichte im Posteingang SHALL über die API nur mit wirksamem `sales:financial`
Titel und Text mit Beträgen zeigen; sonst MUST der Text zurückgehalten werden (`textWithheld: true`).

#### Scenario: Posteingang ohne Finanzberechtigung
- **WHEN** ein Admin-Token nur mit `notifications:read` den Posteingang abruft, in dem eine Umsatzwarnung liegt
- **THEN** enthält die Antwort die Warnung ohne Beträge, mit `textWithheld: true`

### Requirement: Benachrichtigungen, Zustellung und Integrationen

Die API SHALL den eigenen Posteingang und die eigenen Einstellungen lesen (`notifications:read`) und ändern
(`notifications:write`), E-Mail-Versand, Web-Push und Telegram mit `notifications:manage` sowie Webhooks, Slack, Teams
und weitere Integrationen mit `integrations:manage` verwalten und testen.

#### Scenario: Alles gelesen
- **WHEN** ein Token mit `notifications:write` `POST /api/v1/notifications/read-all` sendet
- **THEN** sind alle Einträge im Posteingang des Token-Benutzers gelesen und die anderer Benutzer unverändert

#### Scenario: Webhook anlegen
- **WHEN** ein Token mit `integrations:manage` einen Webhook auf eine private IP-Adresse anlegt
- **THEN** lehnt das System das Ziel ab wie im Web

### Requirement: KI-Einstellungen

Die API SHALL mit `ai:manage` Anbieter, Schlüssel, Modell, Budget, Datenschutz, Preise, Markenregeln und Stil-Lernen
lesen und ändern sowie Kosten abrufen. Vom Server festgelegte Werte MUST auch über die API unveränderbar bleiben.

#### Scenario: Vom Server festgelegtes Budget
- **WHEN** ein Token mit `ai:manage` das Budget ändert, das der Server-Admin für den Mandanten festgelegt hat
- **THEN** antwortet das System mit 403 `forbidden` und ändert nichts

### Requirement: Benutzer, Sicherheit und Protokoll

Die API SHALL mit `users:manage` Benutzer anlegen, ändern, deaktivieren und mit Telegram verknüpfen, mit
`security:manage` Tokens, KI-Verbindungen und SSO verwalten, und mit `audit:read` das Aktivitätsprotokoll seitenweise
mit Filtern liefern.

#### Scenario: Benutzer anlegen
- **WHEN** ein Token mit `users:manage` einen Benutzer mit Rolle Editor und Zugriff auf zwei Apps anlegt (Admins entstehen nur im Web)
- **THEN** legt das System ihn an, protokolliert die Aktion und gibt kein Passwort zurück

#### Scenario: Letzten Admin herabstufen
- **WHEN** ein Token den letzten aktiven Admin zum Editor macht
- **THEN** lehnt das System ab wie im Web

#### Scenario: Eigene Rolle ändern
- **WHEN** ein Token mit `users:manage` die Rolle seines eigenen Benutzers ändert
- **THEN** lehnt das System mit 403 `permission_escalation` ab

### Requirement: Einrichtung und Diagnose

Die API SHALL mit `settings:manage` den Einrichtungsstand und Konfigurationswarnungen liefern, Einrichtungsschritte
überspringen und wieder aufnehmen und die Diagnosetests der Weboberfläche ausführen (E-Mail, Telegram, KI, App Store,
Abruf, Release-Notizen, Verarbeitung).

#### Scenario: Abruf starten
- **WHEN** ein Token mit `settings:manage` `POST /api/v1/diagnostics/poll` sendet
- **THEN** stößt das System den Store-Abruf des Mandanten an und antwortet mit 202

### Requirement: Ausgeschlossene Funktionen

Die API SHALL keine Endpunkte für Server-Verwaltung, Laufzeiteinstellungen, Ersteinrichtung, Backups,
Backup-Einstellungen und Wiederherstellung anbieten. Ebenso MUST sie keine Endpunkte für eigene Anmeldedaten
(Passwort, 2FA, Passkeys, Sitzungen), OAuth-Zustimmung, Registrierung der GitHub App und Demo-Modus anbieten.

#### Scenario: Backup über die API
- **WHEN** ein Token mit allen Berechtigungen ein Backup anfordert
- **THEN** gibt es keinen Endpunkt dafür und das System antwortet mit 404

### Requirement: Support

Die API SHALL In-App-Konversationen, Nachrichten, Diagnose-Kontext, Ankündigungen und deren Zählung mit
`support:read` liefern, mit `support:write` antworten, Status setzen, zuweisen, Notizen anlegen und mit bekannten
Problemen verknüpfen und mit `support:manage` Installationen sperren, Ankündigungen und Push-Zugangsdaten verwalten,
Einstellungen ändern und Konversationen löschen.

#### Scenario: Konversationen einer App lesen
- **WHEN** ein Token mit `support:read` `GET /api/v1/support/conversations?app_id=<id>` aufruft
- **THEN** antwortet das System mit den nicht verborgenen Konversationen dieser App, seitenweise und nur für Apps, auf die der Benutzer Zugriff hat

#### Scenario: Antwort über die API
- **WHEN** ein Editor-Token mit `support:write` eine Antwort an eine Konversation sendet
- **THEN** verhält sich das System wie bei einer Antwort im Web, inklusive Push und Protokoll mit dem Token als Akteur

#### Scenario: Sperren ohne Verwalten
- **WHEN** ein Token ohne `support:manage` eine Installation sperren will
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `support:manage`

#### Scenario: Push-Zugangsdaten lesen
- **WHEN** ein Token mit `support:manage` die Push-Einstellungen einer App abruft
- **THEN** enthält die Antwort Key-ID, Team-ID, Bundle-ID, Umgebung und ob FCM eingerichtet ist, aber keine geheimen Werte

#### Scenario: Gesperrte Installationen
- **WHEN** ein Token mit `support:manage` die Liste gesperrter Installationen abruft
- **THEN** enthält die Antwort diese Installationen mit ihren verborgenen Konversationen; ohne `support:manage` gibt es diese Liste nicht

#### Scenario: Anhang herunterladen
- **WHEN** ein Token mit `support:read` einen Anhang einer Konversation abruft
- **THEN** liefert das System die Bilddatei; ein MCP-Tool dafür gibt es nicht, weil die Operation nur eine Datei überträgt
