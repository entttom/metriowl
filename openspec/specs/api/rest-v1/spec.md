# api/rest-v1 Specification

## Purpose

Beschreibt die REST-API unter `/api/v1/`: gemeinsame Regeln für Anmeldung, Formate, Fehler, Grenzwerte und
Protokollierung sowie die Endpunkte, mit denen sich alle Funktionen der Weboberfläche außer Server-Verwaltung, Backups
und Wiederherstellung bedienen lassen.

## Requirements

### Requirement: Anmeldung an der REST-API

Jeder Endpunkt unter `/api/v1/` außer der maschinenlesbaren Beschreibung und der öffentlichen Auskunft
(`GET /api/v1/meta`) SHALL einen Zugang verlangen: entweder einen API-Token (`Authorization: Bearer mo_…`) zusammen
mit `X-MetriOwl-Tenant: <slug>` oder das Zugriffstoken einer Geräte-Sitzung (`Authorization: Bearer mo_app_at_…`),
das seinen Arbeitsbereich selbst festlegt. Fehlt der Zugang oder ist er ungültig, MUST das System mit 401 und
`{error: "unauthorized", detail}` antworten.

#### Scenario: Gültiger Token
- **WHEN** ein Aufruf einen gültigen Token und den passenden Mandanten-Header trägt
- **THEN** führt das System ihn mit den Rechten des Token-Benutzers und den wirksamen Berechtigungen aus

#### Scenario: Token eines anderen Mandanten
- **WHEN** ein Token von Mandant A mit dem Header von Mandant B gesendet wird
- **THEN** antwortet das System mit 401 und gibt keine Daten von B preis

#### Scenario: Gültige Geräte-Sitzung
- **WHEN** ein Aufruf das gültige Zugriffstoken einer Geräte-Sitzung ohne Mandanten-Header trägt
- **THEN** führt das System ihn im Arbeitsbereich der Sitzung mit den Rechten der angemeldeten Person aus

#### Scenario: Geräte-Sitzung mit fremdem Mandanten-Header
- **WHEN** ein Zugriffstoken einer Geräte-Sitzung von Mandant A mit dem Header von Mandant B gesendet wird
- **THEN** antwortet das System mit 401 und gibt keine Daten von B preis

#### Scenario: Abgelaufenes Zugriffstoken
- **WHEN** ein Gerät ein Zugriffstoken sendet, das älter als eine Stunde ist
- **THEN** antwortet das System mit 401, und das Gerät kann mit seinem Erneuerungstoken ein neues holen

#### Scenario: Zugriffstoken einer KI-Verbindung
- **WHEN** ein Zugriffstoken, das für den MCP-Endpunkt ausgestellt wurde, an der REST-API gesendet wird
- **THEN** antwortet das System mit 401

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
(Passwort, 2FA, Passkeys, Web-Sitzungen), OAuth-Zustimmung, die Bestätigung eines Geräts, Registrierung der GitHub
App und Demo-Modus anbieten.

#### Scenario: Backup über die API
- **WHEN** ein Token mit allen Berechtigungen ein Backup anfordert
- **THEN** gibt es keinen Endpunkt dafür und das System antwortet mit 404

#### Scenario: Gerät über die API bestätigen
- **WHEN** ein Zugang ein Gerät ohne die Bestätigungsseite im Browser anmelden will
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

### Requirement: Grenzwerte je Gerät

Die Grenzwerte pro Zugang SHALL für Geräte-Sitzungen je Gerät gelten, mit denselben Werten wie für einen API-Token.

#### Scenario: Zwei Geräte einer Person
- **WHEN** das Telefon einer Person die Grenze für Aufrufe erreicht
- **THEN** erhält das Telefon 429 mit `Retry-After`, und ihr Tablet kann weiter aufrufen

### Requirement: Geräte der mobilen Apps

Die API SHALL einer Geräte-Sitzung ohne weitere Berechtigung die eigenen Geräteangaben liefern, sie ändern, das
Gerät abmelden und sein Push-Ziel anmelden oder entfernen lassen (`/api/v1/devices/self`). Mit `security:manage`
MUST sie API-Tokens und KI-Verbindungen die Geräte des Arbeitsbereichs auflisten und einzelne entfernen lassen sowie
den Schalter „Mobile Apps erlauben“ lesen und ausschalten lassen.

#### Scenario: Eigene Angaben
- **WHEN** ein Gerät `GET /api/v1/devices/self` aufruft
- **THEN** enthält die Antwort Name, Plattform, Versionen, den Arbeitsbereich, die Person und den öffentlichen Absenderschlüssel für Push, aber keine Tokens

#### Scenario: API-Token ruft die Selbstauskunft auf
- **WHEN** ein API-Token `GET /api/v1/devices/self` aufruft
- **THEN** antwortet das System mit 403 `forbidden`, weil der Zugang kein Gerät ist

#### Scenario: Gerät listet fremde Geräte
- **WHEN** das Gerät eines Admins `GET /api/v1/devices` aufruft
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `security:manage`

### Requirement: Antworthilfen im Support

Die API SHALL mit `support:read` die Antwortvorlagen einer App liefern und mit `support:write` zu einer Konversation
einen KI-Entwurf erzeugen und Text in die Sprache des Nutzers oder des Teams übersetzen. KI-Entwurf und Übersetzung
MUST den Datenschutz- und Budgeteinstellungen des Arbeitsbereichs folgen und nur Text zurückgeben, ohne etwas zu
senden.

#### Scenario: Vorlagen abrufen
- **WHEN** ein Zugang mit `support:read` die Vorlagen einer App abruft, auf die die Person Zugriff hat
- **THEN** enthält die Antwort dieselben Vorlagen wie im Web

#### Scenario: KI-Entwurf
- **WHEN** ein Zugang mit `support:write` einen Entwurf zu einer Konversation anfordert und KI eingerichtet ist
- **THEN** enthält die Antwort einen Entwurf, und in der Konversation steht keine neue Nachricht

#### Scenario: KI nicht verfügbar
- **WHEN** KI im Arbeitsbereich nicht eingerichtet oder das Budget erschöpft ist
- **THEN** antwortet das System mit 409 und dem Grund in `detail`

#### Scenario: Konversation einer fremden App
- **WHEN** ein Zugang einen Entwurf zu einer Konversation einer App anfordert, auf die die Person keinen Zugriff hat
- **THEN** antwortet das System wie bei einer nicht vorhandenen Konversation mit 404

### Requirement: Bilder in Support-Antworten

Die API SHALL mit `support:write` Bilder für eine Support-Antwort entgegennehmen (`POST /api/v1/support/attachments`,
nur über REST) und eine Antwort mit den Kennungen hochgeladener Bilder senden lassen. Es MUST dieselben Regeln wie im
Web gelten: nur JPEG und PNG, dieselben Größen- und Mengengrenzen, Bereinigung vor dem Speichern.

#### Scenario: Antwort mit Bild
- **WHEN** ein Zugang ein PNG hochlädt und danach eine Antwort mit dessen Kennung sendet
- **THEN** sieht der Nutzer in seiner App die Antwort mit dem Bild, wie nach einer Antwort im Web

#### Scenario: Falsches Dateiformat
- **WHEN** eine Datei hochgeladen wird, die kein JPEG oder PNG ist
- **THEN** antwortet das System mit 422 `validation_failed` und speichert nichts

#### Scenario: Zu große Datei
- **WHEN** ein Bild die Größengrenze überschreitet
- **THEN** antwortet das System mit 413

#### Scenario: Bild einer anderen Person
- **WHEN** eine Antwort die Kennung eines Bildes nennt, das eine andere Person hochgeladen hat
- **THEN** antwortet das System mit 422 und sendet nichts

#### Scenario: Nicht verwendetes Bild
- **WHEN** ein hochgeladenes Bild eine Stunde lang in keiner Antwort verwendet wurde
- **THEN** löscht das System es

### Requirement: Lesestand im Support

Die API SHALL in Liste und Einzelansicht der Konversationen angeben, ob eine Konversation für die Person des Zugangs
ungelesen ist, die Zähler um die Zahl der ungelesenen ergänzen und eine Konversation mit `support:read` als gelesen
markieren lassen.

#### Scenario: Ungelesen in der Liste
- **WHEN** ein Nutzer eine neue Nachricht geschrieben hat und ein Zugang die Konversationen abruft
- **THEN** trägt diese Konversation `unread: true`

#### Scenario: Als gelesen markieren
- **WHEN** ein Zugang `PUT /api/v1/support/conversations/<id>/read` sendet
- **THEN** ist die Konversation für diese Person gelesen und für andere Personen unverändert

#### Scenario: Filter
- **WHEN** ein Zugang die Konversationen mit `unread=true` abruft
- **THEN** enthält die Antwort nur Konversationen, die für diese Person ungelesen sind

### Requirement: Kompakte Übersicht

Die API SHALL unter `GET /api/v1/home/summary` in einem Aufruf liefern, was Startseite und Widgets brauchen: offene
Reviews, wartende Freigaben und Support mit Anzahl und den bis zu drei dringendsten Einträgen, Bewertung und
Antwortquote der letzten 30 Tage sowie Verkäufe des letzten Tages, wahlweise für eine App. Jeder Block MUST nur mit
der passenden Lese-Berechtigung erscheinen und nur Apps berücksichtigen, auf die die Person Zugriff hat.

#### Scenario: Vollständige Übersicht
- **WHEN** ein Gerät einer Person mit Finanzzugriff die Übersicht abruft
- **THEN** enthält die Antwort alle Blöcke und den Zeitpunkt der Erstellung

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff die Übersicht abruft
- **THEN** enthält der Block für Verkäufe Stückzahlen, aber keinen Betrag, `amountsWithheld` ist `true`, und die übrigen Blöcke sind vorhanden

#### Scenario: Token ohne Support-Berechtigung
- **WHEN** ein API-Token ohne `support:read` die Übersicht abruft
- **THEN** fehlt der Support-Block, und die Antwort ist trotzdem 200

#### Scenario: Dringendste Einträge
- **WHEN** einer Person fünf Reviews zugewiesen sind
- **THEN** nennt der Block für Reviews die Zahl fünf und die ersten drei in der Reihenfolge der Arbeitsliste, jeweils mit Kennung, App, Sternen und einer kurzen Vorschau

#### Scenario: Freigaben ohne Freigaberecht
- **WHEN** eine Person, die keine Antworten freigeben darf, die Übersicht abruft
- **THEN** fehlt der Block für Freigaben

#### Scenario: Unveränderter Stand
- **WHEN** ein Aufruf mit `If-None-Match` den `ETag` der letzten Antwort sendet und sich nichts geändert hat
- **THEN** antwortet das System mit 304 ohne Inhalt

### Requirement: Verläufe in der kompakten Übersicht

Die kompakte Übersicht SHALL für Bewertung und Verkäufe je einen Verlauf der letzten 14 Tage enthalten. Der Verlauf
der Beträge MUST nur mit Finanzzugriff erscheinen; ohne ihn enthält die Antwort den Verlauf der Stückzahlen.

#### Scenario: Verlauf der Bewertung
- **WHEN** eine Person die Übersicht abruft
- **THEN** enthält der Block für die Bewertung 14 Tageswerte, auch für Tage ohne neue Reviews

#### Scenario: Verlauf ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff die Übersicht abruft
- **THEN** enthält der Block für Verkäufe 14 Tageswerte der Stückzahlen und keinen Betrag

#### Scenario: Letzter Tag noch nicht geliefert
- **WHEN** der Store den Bericht für gestern noch nicht geliefert hat
- **THEN** endet der Verlauf am letzten gelieferten Tag, und die Antwort nennt dessen Datum

### Requirement: Suche und Filter im Support-Posteingang

Die API SHALL die Liste der Konversationen zusätzlich nach Text (`q`) und nach „mir zugewiesen“ (`assigned=me`)
filtern. Die Textsuche MUST Nachrichten und interne Notizen nur der Konversationen durchsuchen, die die Person
sehen darf, und verborgene Inhalte gesperrter Installationen nie finden.

#### Scenario: Text finden
- **WHEN** ein Zugang mit `support:read` die Konversationen mit `q=rechnung` abruft
- **THEN** enthält die Antwort die Konversationen, in denen eine Nachricht oder Notiz dieses Wort enthält, ohne Beachtung der Groß- und Kleinschreibung

#### Scenario: Fremde App
- **WHEN** der Suchtext nur in einer Konversation einer App vorkommt, auf die die Person keinen Zugriff hat
- **THEN** ist die Antwort leer

#### Scenario: Gesperrte Installation
- **WHEN** der Suchtext nur in einer verborgenen Konversation einer gesperrten Installation vorkommt
- **THEN** ist die Antwort leer

#### Scenario: Mir zugewiesen
- **WHEN** ein Zugang die Konversationen mit `assigned=me` abruft
- **THEN** enthält die Antwort nur Konversationen, die der Person des Zugangs zugewiesen sind

#### Scenario: Kombination
- **WHEN** ein Aufruf `q`, `assigned=me` und `status=open` zusammen sendet
- **THEN** erfüllt jede Konversation der Antwort alle drei Bedingungen

#### Scenario: Zu kurzer Suchtext
- **WHEN** `q` weniger als zwei Zeichen hat
- **THEN** antwortet das System mit 422 `validation_failed`

### Requirement: GitHub-Repositories einer App über die API

Die API SHALL die Repositories einer App in `apps_app_get` und `apps_list` als `githubRepositories` liefern
(`id`, `repo`, `role`, `label`, `isDefault`, `tokenStored`) und mit `apps_repository_add`, `apps_repository_update`
und `apps_repository_remove` verwalten lassen, mit demselben Recht wie `apps_app_update`. Der MCP-Server MUST dieselben
Felder in `apps_list` liefern.

#### Scenario: Repository über die API hinzufügen
- **WHEN** ein Token mit dem Recht für `apps_app_update` `apps_repository_add` mit `repo: "acme/server"` und `role: "server"` aufruft
- **THEN** liefert `apps_app_get` danach beide Repositories in `githubRepositories`

#### Scenario: Token wird nicht ausgeliefert
- **WHEN** ein Repository mit Zugriffstoken über die API gelesen wird
- **THEN** enthält die Antwort `tokenStored: true` und nicht den Token

### Requirement: Abwärtskompatibles Feld githubRepo

Das Feld `githubRepo` SHALL erhalten bleiben und das Standard-Repository bedeuten. Schreiben von `githubRepo` MUST
das Standard-Repository setzen.

#### Scenario: Bestehender Client
- **WHEN** ein Client wie bisher nur `githubRepo` liest und schreibt
- **THEN** funktioniert er unverändert und arbeitet mit dem Standard-Repository

### Requirement: Ziel-Repository bei Issue-Operationen

Die Operationen zum Anlegen eines GitHub-Issues SHALL einen optionalen Parameter `repository` annehmen und in der
Antwort `githubRepository` nennen.

#### Scenario: Issue über die API im Server-Repository
- **WHEN** `intelligence_incident_github_create` mit `repository: "acme/server"` für eine App mit diesem Repository aufgerufen wird
- **THEN** entsteht das Issue in `acme/server` und die Antwort nennt `githubRepository: "acme/server"`
