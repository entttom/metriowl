# Tasks

Prüfbefehl für alle Gruppen im Server-Repository (aus AGENTS.md):
`mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`

## 1. Grundgerüst des Bereichs `support`

- [ ] 1.1 Ash-Domäne `MetriOwl.Support` anlegen, in `config/config.exs` eintragen, Verzeichnisse und Dateien nach AGENTS.md anlegen (`lib/metriowl/support/`, `routes/support.ex`, `support_components.ex`, `support.css`, `support.js`, `support.po`, Fixtures `test/support/fixtures/support.ex`); prüfen mit `mix compile --warnings-as-errors`
- [ ] 1.2 Resources und Mandanten-Migration für `SupportInstallation`, `Conversation`, `Message`, `Attachment`, `SupportSetting` nach design.md (Abschnitt 2) inklusive Indizes und Identities; prüfen mit `mix ash.codegen --check` und einem Migrationstest auf einem frischen Mandanten
- [ ] 1.3 Policies für alle Resources (Mitglied mit App-Zugriff liest, Editor antwortet, Admin verwaltet, System-Actor für App-Aufrufe) und Preparation für `hidden`; Tests mit `TestTenants.a/0` und `b/0`, die Zugriffe über Kreuz und auf fremde Apps abweisen
- [ ] 1.4 `docs/inventory/support.md` mit Dateien, Schnittstellen, Policies und Audit-Ereignissen anlegen und in AGENTS.md den Bereich `support` in die Liste aufnehmen; prüfen durch Review gegen die Dateiliste

## 2. Schnittstellen der anderen Bereiche

- [ ] 2.1 `ProductAnalytics.Signals.installation_context/4` (Version, Build, Plattform, OS, Funktionszustand, letzte Ereignisnamen der Sitzung, letzte Fehler) mit Tests für vorhandene, fehlende und fremde Installationen
- [ ] 2.2 Lösch-Hook: `ProductAnalytics.Privacy.erase_installation/3` und `erase_app/2` rufen `Support.Privacy`; Test, dass danach keine Support-Daten, Anhänge und Push-Tokens bleiben
- [ ] 2.3 `Intelligence.FeedbackHub.ensure_system_source/3` und `add_system_feedback/3` sowie eine Lesefunktion für öffentliche Texte bekannter Probleme und ein Ereignis bei „gelöst“; Tests in `test/metriowl/intelligence/`
- [ ] 2.4 Benachrichtigungstyp `support_message` in `notifications` (Einstellung, Standard an, Texte de/en); Test, dass Mitglieder ohne App-Zugriff nichts erhalten
- [ ] 2.5 Berechtigungen `support:read`, `support:write`, `support:manage` im Katalog mit Beschreibungen de/en; bestehende Katalog- und Matrix-Tests erweitern (Spec `api/permission-matrix`)

## 3. App-Endpunkte: Registrierung, Konversationen, Nachrichten

- [ ] 3.1 Maschinen-Routen `/api/v0/support/*` in `routes/support.ex` und Plug für App-Key plus Installationsgeheimnis (konstanter Vergleich, 401 bei falschem Geheimnis); Controller-Tests für gültige, deaktivierte und widerrufene Schlüssel
- [ ] 3.2 `POST /register` mit einmaligem Geheimnis, nur Hash gespeichert, Neuregistrierung ersetzt das Geheimnis; Tests für alle Szenarien von „Registrierung der Installation“
- [ ] 3.3 Konversationen anlegen, listen, abrufen mit Kategorien, `Idempotency-Key` und 404 für fremde Konversationen und fremde Apps; Tests für „Konversation anlegen“, „Zugriff nur mit Installationsgeheimnis“, „Mandanten- und App-Trennung“
- [ ] 3.4 Nachrichten senden mit Längengrenze und Statuswechseln (`waiting_for_user`/`resolved` → `open`), gelesen melden, bewerten; Tests für „Nachrichten in einer Konversation“ und „Bewertung nach Abschluss“
- [ ] 3.5 `DELETE /installation` und Aufbewahrung im Wartungsjob (Standard 365 Tage, einstellbar); Tests mit festem Zeitpunkt statt Kalender
- [ ] 3.6 Gettext-Texte und `UserError`-Meldungen für alle App-Fehler in `support.po`; prüfen, dass keine Upstream- oder Rohfehler in Antworten stehen (Test)

## 4. Anhänge, Diagnose, Missbrauchsschutz

- [ ] 4.1 Bild-Prüfung (Magic Bytes, nur JPEG/PNG, Größen- und Anzahlgrenzen) und Metadaten-Entfernung für JPEG und PNG; Unit-Tests mit Fixture-Bildern mit EXIF/GPS, die danach fehlen
- [ ] 4.2 Speicherung unter `tenant_files_dir/support/…`, Auslieferung `GET /api/v0/support/attachments/:id` mit Berechtigungsprüfung, `nosniff`, CSP; Tests für fremde Anhänge und Pfadausbruch
- [ ] 4.3 Diagnose-Schnappschuss an Nachrichten nach Zustimmung, sonst nur Plattform und Version; `app_state` mit Größengrenze und PII-Maskierung; Tests für „Diagnose-Kontext“ und „Eigener App-Zustand“
- [ ] 4.4 Rate-Limit-Buckets pro Installation und App-Key mit 429 und `Retry-After`; Tests für jede Grenze aus design.md (Abschnitt 5)
- [ ] 4.5 Shadow-Ban: gesperrte Installationen bekommen 201, Inhalte `hidden`, keine Benachrichtigung, kein Feedback; Tests für „Stiller Shadow-Ban“ inklusive gleicher Antwortform

## 5. Abfrage und Posteingang im Web

- [ ] 5.1 `GET /api/v0/support/state` mit Ungelesen-Zähler, Vorschau, Antwortzeit/Abwesenheit, `ETag` und 304; Tests für „Neue Nachrichten abfragen“ und „Erwartete Antwortzeit“
- [ ] 5.2 LiveView-Posteingang mit Filtern (App, Status, Kategorie, Plattform) und PubSub-Aktualisierung; LiveView-Tests für Echtzeit-Eintrag und App ohne Zugriff
- [ ] 5.3 Konversationsansicht: Antworten mit Bildern, Status, Zuweisung, interne Notizen, Diagnose-Panel mit Links zur Nutzungsanalyse; LiveView-Tests für Editor und Viewer
- [ ] 5.4 Antworthilfen: Vorlagen, KI-Entwurf über die Schnittstelle von `ai`, Übersetzung; Tests mit gemocktem HTTP (`Req.Test.stub`) und mit ausgeschalteter KI
- [ ] 5.5 Sperren und Entsperren nur für Admins, Audit-Ereignissen und Ansicht gesperrter Installationen; Tests für Admin, Editor und Audit-Details ohne Nachrichtentext
- [ ] 5.6 Support-Einstellungen pro App (`Layouts.settings`): Antwortzeit, Abwesenheitstext de/en, Aufbewahrung, Schalter für Schütteln/Screenshot/Absturz, belegter Speicher; LiveView-Tests
- [ ] 5.7 Navigation und Einstellungsnavigation ergänzen; alle neuen Seiten in hellem und dunklem Theme und in Deutsch und Englisch prüfen (Screenshots im Browser-Pane)
- [ ] 5.8 Team-Benachrichtigung bei neuer Konversation und Nachricht über `Notifications.Core`; Tests für Empfänger mit und ohne App-Zugriff und für verborgene Inhalte

## 6. Verbindung zu Intelligence

- [ ] 6.1 Feedback-Eintrag pro neuer, nicht verborgener Konversation mit Quelle „In-App“ und Link; Entfernen beim Löschen; Tests für „Feedback-Hub“
- [ ] 6.2 Verknüpfen mit bekannten Problemen, automatische Antwort und Abschlussnachricht bei „gelöst“ als Oban-Job; Tests für „Bekannte Probleme“

## 7. Ankündigungen

- [ ] 7.1 Resources `Announcement` und `AnnouncementReceipt` mit Migration und Policies (Admin verwaltet, Mitglieder lesen); Tests mit zwei Mandanten
- [ ] 7.2 Verwaltung im Web: Entwurf, Übersetzungen, Bild, Schaltfläche mit Prüfung auf HTTPS bzw. Deep Link, Zielgruppe, Zeitfenster, Veröffentlichen/Pausieren/Beenden, Audit; LiveView-Tests
- [ ] 7.3 Auslieferung über `/state` (älteste passende zuerst, Zielgruppenprüfung, Sprachfallback Englisch, gesperrte Installationen eingeschlossen) und Belege `shown`/`dismissed`/`clicked` höchstens einmal; Tests für alle Szenarien von `support/announcements`
- [ ] 7.4 Zählung im Web und Anzeige in der Ankündigungsliste; Test, dass doppelte Belege nicht doppelt zählen

## 8. Push an App-Nutzer

- [ ] 8.1 Fundament: Option `http2: true` in `ExternalHTTP.vendor_request/3` und Vendor-Hosts für APNs und FCM; Tests für HTTP/1.1 (unverändert) und HTTP/2 mit `Req.Test.stub`, Prüfung aller Bereiche mit `mix test`
- [ ] 8.2 `PushCredential` und `PushToken` mit Migration, verschlüsselten Geheimnissen (`Crypto.encrypt_secret/2`) und Einstellungsseite inkl. Test-Schaltfläche; Tests, dass Geheimnisse nie in Antworten, Logs oder Audit stehen
- [ ] 8.3 APNs-Client (JWT ES256, Zwischenspeicher) und FCM-Client (OAuth über Service-Account, Zwischenspeicher); Tests mit gemockten Antworten für Erfolg, `Unregistered` und abgelehnte Zugangsdaten
- [ ] 8.4 Push-Token-Endpunkte für die App und Versand-Job in Queue `delivery` (Antwort des Teams, Ankündigungen nur mit Option und Opt-in, Wiederholungen, Token-Entfernung, Warnung an den Zugangsdaten); Tests für alle Szenarien von `support/app-push`

## 9. REST-API und MCP

- [ ] 9.1 `MetriOwl.Support.ApiOperations` für Lesen (`support:read`), Antworten und Status (`support:write`), Sperren, Ankündigungen, Push-Einstellungen, Einstellungen, Löschen (`support:manage`); REST-Tests für alle Szenarien der Anforderung „Support“ in `api/rest-v1`
- [ ] 9.2 MCP-Tools entstehen aus den Operationen; Paritätstest REST/MCP grün, Hinweise `readOnlyHint`/`destructiveHint` korrekt (Senden und Sperren destruktiv), Anhang-Download nur REST
- [ ] 9.3 OpenAPI-Beschreibung und Dokumentation der API um Support ergänzen; prüfen mit dem bestehenden Test der maschinenlesbaren Beschreibung

## 10. Gemeinsames Protokoll für die SDKs

- [ ] 10.1 `docs/SUPPORT_PROTOCOL.md` mit allen `/api/v0/support/*`-Endpunkten, Headern, Fehlercodes, Grenzen und Beispielantworten; aufgezeichnete Beispielantworten als JSON-Fixtures, die ein Servertest gegen die echten Antworten prüft

## 11. MetriOwl SDK für Swift (Repository `metriowl-swift`)

- [ ] 11.1 Fork von `aptabase-swift` mit Verlauf anlegen, umbenennen, MIT-Lizenz mit beiden Copyright-Zeilen, Upstream-Remote; prüfen, dass `swift build` und die übernommenen Tests laufen und Ereignisse an MetriOwl ankommen
- [ ] 11.2 Module `MetriOwl`, `MetriOwlSupport`, `MetriOwlSupportUI`; Mindestversionen iOS/iPadOS/macOS 26; Kompatibilitätstest, dass die Installations-ID beim Wechsel vom Aptabase-SDK erhalten bleibt
- [ ] 11.3 Registrierung, Geheimnis im Keychain (`ThisDeviceOnly`), Offline-Warteschlange mit Idempotency-Key, Abfrage bei Start, Vordergrund und offenem Chat mit Backoff und ETag; Unit-Tests gegen die Protokoll-Fixtures
- [ ] 11.4 `SupportView` (Liste, neue Konversation mit Kategorie, Fotos, Diagnose-Schalter, Schwärzen, Neukodieren ohne Metadaten) für iPhone und iPad, hell/dunkel, de/en; Prüfung im Simulator mit Screenshots
- [ ] 11.5 `.metriowlMessenger()`: Sprechblase, animiertes Chatfenster mit Fallback bei reduzierter Bewegung, Ankündigungs-Popup mit lokalem Merken und Belegen; Prüfung im Simulator
- [ ] 11.6 Schütteln, Screenshot und Absturz-Nachfrage (abschaltbar); Push-Registrierung mit Hinweis-Screen nach Apple-Regeln (nur „Weiter“, kein „Später“, Systemabfrage sofort, Link zu Einstellungen nach Ablehnung); Prüfung im Simulator
- [ ] 11.7 README, DocC, Beispiel-App und Release über Git-Tag; prüfen, dass eine leere App das Paket per URL einbindet

## 12. MetriOwl SDK für Kotlin (Repository `metriowl-kotlin`)

- [ ] 12.1 Fork von `aptabase-kotlin` mit Verlauf, umbenennen, MIT-Lizenz mit beiden Copyright-Zeilen, Upstream-Remote; prüfen mit `./gradlew build` und Ereignissen an MetriOwl
- [ ] 12.2 Module für Kern, Support und Compose-UI; `minSdk 26`; Kompatibilitätstest für die Installations-ID beim Wechsel
- [ ] 12.3 Registrierung, Geheimnis im Android Keystore ohne Backup, Offline-Warteschlange, Abfrage mit Backoff und ETag; Unit-Tests gegen die Protokoll-Fixtures
- [ ] 12.4 Compose-Oberfläche für Support, Sprechblase, Chat-Animation (mit Fallback bei reduzierter Animation), Ankündigungs-Popup, Schwärzen, hell/dunkel, de/en, Tablet-Layout; Prüfung im Emulator mit Screenshots
- [ ] 12.5 Schütteln, Screenshot, Absturz-Nachfrage, FCM-Registrierung mit Berechtigungsabfrage ab Android 13; Prüfung im Emulator
- [ ] 12.6 README, Beispiel-App und Release über JitPack; prüfen, dass eine leere App die Bibliothek per Gradle einbindet

## 13. Dokumentation und Abschluss

- [ ] 13.1 `docs/PRODUCT_ANALYTICS_SDK.md` auf das MetriOwl SDK umstellen (Aptabase-Wrapper als Alternative behalten), neue Anleitung für Support, Ankündigungen und Push sowie Hinweise für die Datenschutzangaben im App Store und bei Google Play; Review gegen beide SDKs
- [ ] 13.2 Ende-zu-Ende-Prüfung: Beispiel-App (iOS und Android) gegen einen lokalen Server: Konversation mit Foto und Diagnose anlegen, im Web antworten, Sprechblase erscheint, Ankündigung erscheint genau einmal, Sperre wirkt still; Simulator und Emulator danach herunterfahren
- [ ] 13.3 Vollständiger Prüfbefehl aus AGENTS.md grün und `openspec validate add-in-app-support --strict` ohne Fehler

## Workflow follow-up

- Change nach Review und Umsetzung archivieren (`openspec archive add-in-app-support`), damit die Specs übernommen werden.
- Deployment auf Coolify (metriowl-app, metriowl-demo) nach dem Merge; Demo-Daten für Support ergänzen.
