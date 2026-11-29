# Tasks

Jede Gruppe endet mit grünem `mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict
&& mix sobelow --exit && mix test`. Tests mit zwei Mandanten nutzen `MetriOwl.TestTenants.a/0` und `b/0`. HTTP wird
mit `Req.Test.stub` gemockt.

## 1. Datenmodell (Fundament)

- [x] 1.1 Migration für die Mandantentabellen `api_permissions` (`permission`, `role`, `allowed`, `updated_by`, `updated_at`, eindeutig `(permission, role)`) und `api_idempotency_keys` (`credential_id`, `key_hash`, `request_hash`, `status`, `body`, `expires_at`) sowie die Spalte `api_tokens.created_via` mit Standard `web` anlegen; prüfen mit `mix ecto.migrate` und `mix ecto.rollback` auf einer frischen Testdatenbank
- [x] 1.2 Ash-Resources `MetriOwl.Auth.ApiPermission` und `MetriOwl.Public.IdempotencyKey` mit Policies (lesen: Mitglied, schreiben: Admin bzw. System) und `created_via` an `ApiToken` ergänzen; Kreuztest mit Mandant A und B, der fremde Zeilen weder liest noch schreibt

## 2. Katalog und Matrix (Auth)

- [x] 2.1 `MetriOwl.Auth.Permissions` mit allen Einträgen aus `specs/api/permission-matrix` (Name, Bereich, Stufe, Mindestrolle, Standardrollen, Texte) anlegen; Test, dass die sieben bisherigen Scopes enthalten sind und kein Standard unter der Mindestrolle liegt
- [x] 2.2 `Permissions.matrix/1` (Standard plus Abweichungen) und `Permissions.set_matrix/3` mit Step-up, Ablehnung unterhalb der Mindestrolle und Audit `api_permissions.updated` umsetzen; Tests für Standard, Abweichung, Zurücksetzen, fehlenden Step-up und Editor als Akteur
- [x] 2.3 Reiter `/settings/api/permissions` in `SettingsLive.Api` mit gruppierter Tabelle, deaktivierten Feldern samt Erklärung, „Auf Standard zurücksetzen“ und Step-up-Feldern bauen; LiveView-Test für Speichern, Ablehnung und Zugriff durch Editor, Sichtprüfung in Hell und Dunkel, Deutsch und Englisch
- [x] 2.4 Texte in `priv/gettext/de/LC_MESSAGES/auth.po` übersetzen; prüfen, dass `mix gettext.extract --check-up-to-date` für die Domäne `auth` keine fehlenden Einträge meldet

## 3. Wirksame Berechtigungen und Zugänge (Auth, Fundament)

- [x] 3.1 `ApiTokens.authenticate/1` mit wirksamen Berechtigungen (gewährt ∩ Matrix ∩ Mindestrolle, `sales:financial` nur mit Finanzzugriff, `manage` nur mit Ablaufdatum) und `denied`-Gründen bauen; `authenticate/2` darauf umstellen; Tests für alle Szenarien von „Wirksame Berechtigungen“
- [x] 3.2 `MetriOwl.Actor` um `denied` und `credential_confirmed?` erweitern und `financial?/1` für `:api_token` mit `sales:financial` umsetzen; Tests für Admin, Editor mit und ohne Freigabe sowie Token ohne Berechtigung
- [x] 3.3 `OAuth.grantable_scopes/1` und die Prüfung pro Aufruf auf die Matrix umstellen; bei `manage` Step-up bei der Zustimmung erzwingen und `absolute_expires_at` auf höchstens 90 Tage setzen; Tests in `test/metriowl_web/auth/oauth_test.exs`
- [x] 3.4 `ApiTokens.create/2` auf den Katalog umstellen: Auswahl gegen die Matrix der Rolle, `manage` nur für Admins mit Pflicht-Ablauf von höchstens 90 Tagen, `created_via`; Tests für alle Szenarien von „Berechtigungen beim Anlegen“ und „Bestätigung für Tokens mit Verwalten“
- [x] 3.5 Token-Dialog und Zustimmungsseite auf gruppierte, gefilterte Berechtigungen mit Vorauswahl umbauen; LiveView-Tests für Editor, Viewer und Admin mit `manage`, Sichtprüfung in beiden Themes und Sprachen
- [x] 3.6 Klausel in `StepUp.verify/3` für bestätigte API-Zugänge mit Audit `security.step_up_credential` ergänzen; Test, dass unbestätigte und über die API angelegte Tokens weiterhin scheitern
- [x] 3.7 Regressionstests: vor dem Update angelegte Tokens und KI-Verbindungen arbeiten mit allen bisherigen v1-Endpunkten und MCP-Tools unverändert

## 4. Verzeichnis der Operationen, REST und MCP (Public)

- [x] 4.1 `MetriOwl.Public.Operation` und `MetriOwl.Public.Operations` (Sammeln aus `MetriOwl.<Bereich>.APIOperations`) bauen; Test für eindeutige Namen und Pfade, bekannte Berechtigungen und `min_role` nicht unter der Mindestrolle
- [x] 4.2 `MetriOwl.Public.Schema` für die Teilmenge von JSON Schema aus Entscheidung 5 umsetzen; Unit-Tests je Schlüsselwort, Fehler als `fields`
- [x] 4.3 `MetriOwlWeb.API.V1.OperationController` und die Routenerzeugung in `routes/public.ex` umsetzen: Anmeldung, Berechtigungen, `min_role`, Inhalt, Validierung, Fehlerabbildung, Formate, Cursor, 202; Tests mit einer Testoperation für jeden Fehlercode aus `specs/api/rest-v1`
- [x] 4.4 Idempotenz mit Advisory-Lock und Aufräumjob in der Queue `maintenance` umsetzen; Tests für Wiederholung, anderen Inhalt (409) und parallele Aufrufe
- [x] 4.5 Grenze `write_credential` in `MachineRateLimit` und im MCP-Controller für nicht lesende Tools ergänzen; Test für 429 mit `Retry-After`
- [x] 4.6 `MetriOwl.Public.MCP` auf das Verzeichnis umstellen (bestehende Tools als Operationen, `annotations`, `outputSchema`, Kürzung mit `truncated`); bestehende Tests in `test/metriowl_web/public/mcp_test.exs` und `mcp_reviews_test.exs` bleiben grün, neue Tests für Filterung, Hinweise und Kürzung
- [x] 4.7 `GET /api/v1/permissions/catalog`, `/permissions/me` und `/permissions/matrix` als Operationen anlegen; Tests für Sprache, Gründe und fehlendes `security:manage`
- [x] 4.8 `MetriOwl.Public.OpenAPI` und `GET /api/v1/openapi.json` umsetzen; Test, dass die Ausgabe gültiges OpenAPI 3.1 ist, jede Operation mit Pfad enthält und keine Mandantendaten liefert
- [x] 4.9 Generische Tests über das ganze Verzeichnis: ohne Berechtigung 403, Mandant B sieht keine Daten von A, Viewer auf `write` und `manage` 403, kein `writeOnly`-Feld in Antworten, jede Operation mit Pfad ist ein MCP-Tool
- [x] 4.10 `docs/API.md` (Anmeldung, Formate, Fehler, Idempotenz, Grenzen, Verweis auf OpenAPI) anlegen und `docs/MCP.md` um Matrix und neue Tools erweitern; prüfen, dass die Beispielaufrufe gegen eine lokale Instanz funktionieren

## 5. Apps und Store-Verbindungen (Reviews, Sales)

- [x] 5.1 Prüfungen aus `AppsLive`, `StoresLive.*` und `Sales.SourceSetup` in den Domänencode ziehen; Domänentests für Viewer, Editor und Admin
- [x] 5.2 `MetriOwl.Reviews.APIOperations` für Apps lesen und ändern, Zusammenführen, Android anlegen und übernehmen, Apple- und Google-Verbindungen (anlegen, ändern, testen, synchronisieren, löschen) und Abruf starten anlegen; Controller- und MCP-Tests inklusive Schlüsseldatei als JSON und keiner Rückgabe von Geheimnissen
- [x] 5.3 Operationen für Verkaufsquellen (verbinden, ändern, Zugriff prüfen, neu synchronisieren, Analysen anfordern, trennen, löschen) in `MetriOwl.Sales.APIOperations` anlegen; Tests für `apps:manage` und Mandant B

## 6. Review-Workflow, Antworten, Vorlagen (Reviews, Notifications)

- [ ] 6.1 Lesende Operationen: Liste mit allen Filtern der Arbeitsliste, Detail mit Entwürfen, Notizen, Verlauf und Quality Gate, Kontext (ähnliche Reviews, Journey, Eskalationen, Tickets, Übersetzungen), gespeicherte Ansichten, Inbox Zero, zuweisbare Benutzer; Tests für App-Zugriff
- [ ] 6.2 Schreibende Operationen mit `reviews:write`: zuweisen an sich, freigeben, Status, Zurückstellen, Labels, Priorität, Bulk mit Ergebnis pro ID, Inbox-Zero-Entscheidung, KI- und Vorlagenentwurf, Entwurf löschen, Klassifizieren, Eskalieren und Lösen, Ticket, Detailanfrage, GitHub-Issue, Support-Link, Ansichten speichern und löschen; Tests inklusive Zuweisungsregel und erschöpftem KI-Budget
- [ ] 6.3 `reviews:manage` (Zuweisen an andere, Übernehmen, Vorlagen, Labels) und `reviews:publish` (Freigaben in `MetriOwl.Notifications.APIOperations`, Übersteuern des Quality Gates) anlegen; Tests für Editor ohne Recht und Admin
- [ ] 6.4 REST-only-Operationen für den CSV-Export der Reviews und für Anhänge von Support-Übergaben anlegen; Tests für Inhaltstyp, App-Zugriff und fehlende Berechtigung

## 7. Intelligence, Feedback und Insights

- [ ] 7.1 Admin- und Editor-Prüfungen aus `IntelligenceLive.Actions` in die Domänenfunktionen ziehen; Domänentests je Endpunkt und Aktion
- [ ] 7.2 `MetriOwl.Intelligence.APIOperations`: Lesen (Incidents, bekannte Probleme, Releases, Signale, Feedback, Automatisierung) mit `incidents:read`, Feedback mit `intelligence:write`, alle Admin-Aktionen mit `intelligence:manage`; Controller- und MCP-Tests
- [ ] 7.3 `MetriOwl.Insights.APIOperations`: Analysen, Trends, Berichte, Analyst-Listen mit `analytics:read`; Analysen starten, Aktualisieren, Fakten, Simulationen und Freigabelinks mit `analytics:manage`; Tests für Viewer und Admin

## 8. Verkaufsdaten

- [x] 8.1 Lesende Operationen in `MetriOwl.Sales.APIOperations` (Übersicht, Apps, Länder, Plattformen, Produkte, Abos, Funnel, Release-Wirkung, Hinweise, Berichte) mit Entfernen aller Betragsfelder ohne wirksames `sales:financial`; Test, der die Antworten mit und ohne Finanzberechtigung auf Betragsfelder vergleicht
- [x] 8.2 Auszahlungen mit `sales:financial`, Hinweise bestätigen, erledigen und erklären mit `sales:write`, Finanzfreigaben, Warnregeln, Ziele und Teamwährung mit `sales:manage`; Tests inklusive 403 und Finanzfreigabe für einen Editor

## 9. ASO und Nutzungsanalyse

- [x] 9.1 Editor-Prüfung aus `AsoLive.App` in den Domänencode ziehen und `MetriOwl.ASO.APIOperations` für Lesen und alle Aktionen mit `aso:write` anlegen; Tests für Viewer und Editor
- [x] 9.2 `MetriOwl.ProductAnalytics.APIOperations`: bestehende Usage-Tools übernehmen, dazu Schlüssel, Funktionen, Flags, Einstellungen und Löschen mit `confirm` und `usage:manage`; Tests für einmalige Rückgabe des Schlüssels und fehlendes `confirm`

## 10. Dashboards und Benachrichtigungen

- [ ] 10.1 Operationen für eigene Startseite, Verkaufs- und Nutzungsdashboards, angeheftete Diagramme und eigene Währung mit `dashboards:write` sowie Vorlagen mit `dashboards:manage`; Tests, dass Layouts nur dem Token-Benutzer gehören
- [x] 10.2 `MetriOwl.Notifications.APIOperations` für Posteingang und eigene Einstellungen (`notifications:read`/`write`) sowie SMTP, Web-Push und Telegram (`notifications:manage`, Geheimnisse nur schreibbar); Tests für Isolation zwischen Benutzern und `passwordConfigured`

## 11. Integrationen, KI, Benutzer, Sicherheit, Einrichtung

- [x] 11.1 Operationen für Webhooks, Slack und Teams, Support-, Issue-, Telemetrie- und Statusintegrationen sowie GitHub App prüfen und entfernen mit `integrations:manage`; Tests für SSRF-Ablehnung über `MetriOwl.TestDNS`
- [x] 11.2 `MetriOwl.AI.APIOperations` für Anbieter, Schlüssel, Budget, Datenschutz, Preise, Markenregeln, Stil-Lernen und Kosten mit `ai:manage`; Test, dass vom Server festgelegte Werte 403 ergeben
- [x] 11.3 Benutzer (`users:manage`), Tokens, KI-Verbindungen inklusive Ausschalten und SSO (`security:manage`), eigener Token-Widerruf und Aktivitätsprotokoll (`audit:read`) in `MetriOwl.Auth.APIOperations`; Tests für Rechteausweitung, `manage` über die API, letzten Admin, eigene Rolle und Einschalten der KI-Verbindungen
- [x] 11.4 `MetriOwl.Settings.APIOperations` für Einrichtungsstand, Warnungen, Schritte und Diagnosetests mit `settings:manage`; Tests für 202 beim Abruf und Ablehnung ohne Berechtigung
- [x] 11.5 Test, dass es für Server-Verwaltung, Backups, Wiederherstellung, eigene Anmeldedaten, OAuth-Zustimmung, GitHub-App-Registrierung und Demo-Modus weder Endpunkt noch Tool gibt

## 12. Integration

- [ ] 12.1 Ende-zu-Ende-Lauf gegen eine lokale Instanz: Matrix im Web ändern, Token anlegen, über REST und MCP (Claude Code mit `claude mcp add`) je Bereich eine lesende und eine schreibende Operation ausführen, Matrix einschränken und die Ablehnung beobachten; Ergebnis in der PR-Beschreibung festhalten
- [ ] 12.2 Sicherheitsprüfung der neuen Angriffsfläche mit `/security-review` und `mix sobelow --exit`; alle Befunde behoben oder begründet dokumentiert

## Workflow follow-up

- Nach Review und Merge die Change mit `openspec-archive-change` archivieren, damit die Specs nach `openspec/specs/api/` übernommen werden.
