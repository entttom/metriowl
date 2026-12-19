# Tasks

Prüfbefehl (aus AGENTS.md):
`mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`

Jede Gruppe endet grün mit diesem Befehl. Texte in Deutsch und Englisch (`support.po`, `settings.po`), Seiten in
Hell und Dunkel geprüft. HTTP in Tests nur über `Req.Test.stub(MetriOwl.ExternalHTTP, …)`.

## 1. Datenmodell

- [x] 1.1 Migration (Mandanten-Schema): `support_conversations` um `channel` (Standard `in_app`), `github_repo`, `github_issue_id`, `github_issue_number`, `github_state`, `github_labels`, `github_author`, `github_updated_at` erweitern, `installation_ref` nullable, Check-Constraint je Kanal, partieller Unique-Index auf `github_issue_id`; `support_messages` um `external_id`, `external_author` mit Unique-Index `(conversation_id, external_id)`; Test: bestehende Zeilen haben `in_app`, ein GitHub-Gespräch ohne Repository und ein In-App-Gespräch ohne Installation werden von der Datenbank abgelehnt
- [x] 1.2 Tabelle und Resource `support_github_repos` (`app_id`, `repo`, `enabled`, `synced_at`, `backfill_complete`, `last_error`, eindeutig auf `repo`) mit Policies (lesen AccessibleApp, schreiben TenantAdmin); Tests über Kreuz mit `TestTenants.a/0` und `b/0`
- [x] 1.3 Tabelle und Resource `github_user_connections` (Bereich `settings`) mit verschlüsselten Tokens (`Crypto.encrypt_secret/2`), eindeutig auf `user_id`, Policy „nur eigene Zeile, System-Actor alles“; Tests: fremde Verbindung unsichtbar, Tokens erscheinen nicht in `inspect`/Audit
- [x] 1.4 Spalten `client_secret_encrypted`, `webhook_secret_encrypted`, `webhook_last_event_at` an `github_app_config`; Feedback-Quellenart `support_github` im Check-Constraint und in `@system_kinds`; Resource-Snapshots aktualisiert, `mix ash.codegen --check` ohne Abweichung

## 2. Abgrenzung In-App gegen GitHub

- [x] 2.1 `State`, Diagnose, `Team.block/2`/`unblock/2`, Bewertung, Push an App-Nutzer, `Privacy.erase_installation`, Bild-Upload und `Retention` auf `channel` prüfen bzw. filtern; je Stelle ein Test, dass ein GitHub-Gespräch ausgeblendet oder mit `UserError` abgelehnt wird
- [x] 2.2 Posteingang: Filter „Kanal“, GitHub-Kennzeichen und `owner/repo#Nummer` in der Liste, Lesestand und Ungelesen-Zähler unverändert für beide Kanäle; LiveView-Test für Filter und Kennzeichen

## 3. GitHub-Zugang des Mandanten

- [x] 3.1 `GithubApp.manifest/2` um `hook_attributes`, `default_events`, `callback_urls` ergänzen; Umwandlung speichert `client_secret` und `webhook_secret` verschlüsselt; Test mit gestubbter Umwandlung
- [x] 3.2 Nachrüsten (`MetriOwl.Settings.GithubWebhookSetup`): `configure_webhook/2` (`PATCH /app/hook/config` mit neuem Secret, Audit `settings.github_webhook_configured` ohne Secret), Client-Secret nur schreibbar speichern, `status/2` (prüft `GET /app` Ereignisse, `GET /app/hook/config` URL, Client-Secret vorhanden, letztes Ereignis); Tests je Prüfschritt
- [x] 3.3 Seite `/github`: Abschnitt „Webhook und Konten“ mit Checkliste, Links zu den App-Einstellungen bei GitHub und Knopf „Webhook einrichten“ (nur Admin, `button` aus CoreComponents); LiveView-Test Admin/Editor
- [x] 3.4 Entfernen der GitHub App löscht Webhook-Secret, Client-Secret und alle `github_user_connections` des Mandanten; Test

## 4. Benutzerverbindung

- [x] 4.1 `MetriOwl.Settings.GithubUserAuth`: signierter Zustand (`github-user-oauth:v1`), Autorisierungs-URL, Code-Tausch (`POST github.com/login/oauth/access_token`), `GET /user`, Speichern; Tests für gültigen, fremden und abgelaufenen Zustand und für abgelehnte Zustimmung
- [x] 4.2 `GithubUserAuth.token/2` mit Erneuern per Refresh-Token unter Zeilensperre; abgelehnte Erneuerung löscht die Verbindung; Tests: gültig, erneuert, abgelehnt, zwei gleichzeitige Aufrufe erneuern nur einmal
- [x] 4.3 Controller `GET /api/github-app/oauth/start` und `/callback` (Session-Pipeline), Rücksprung zur Ausgangsseite mit Flash; Audit `settings.github_account_connected`/`_disconnected`; Controller-Tests
- [x] 4.4 Profil (persönliche Seite `/security`, LiveComponent `SettingsLive.GithubAccountComponent`): GitHub-Verbindung anzeigen, verbinden, trennen; LiveView-Test

## 5. Webhook-Empfang

- [x] 5.1 Route `POST /api/github-app/webhook/:tenant_id` ohne Session/CSRF, Rohtext selbst lesen (Grenze 1 MB, `EarlyBodyLimit`), Signaturprüfung `X-Hub-Signature-256`, einheitlich 401 bei unbekanntem Mandanten/fehlender App/falscher Signatur; Tests für alle drei Fälle und für zu große Payloads
- [x] 5.2 Felder aus `issues`- und `issue_comment`-Payloads ziehen, Oban-Job in `processing` eindeutig über `X-GitHub-Delivery` (24 h), Antwort 202; `ping` setzt nur `webhook_last_event_at`; Test: doppelte Zustellung ergibt einen Job

## 6. Abgleich (Upsert, Webhook, Polling)

- [x] 6.1 `MetriOwl.Support.GitHubChannel.upsert_issue/3` und `upsert_comment/3`, `delete_comment/3`: Kategorie aus Labels, Teamerkennung über `github_user_id` der Verbindungen, Vergleich über `updated_at`, Statusabbildung `closed` → `resolved` / `reopened` → `open`, Kommentar auf geschlossenes Issue nur ungelesen; Events und Benachrichtigung nur bei Nutzer-Inhalten und nicht im Backfill; Tests je Spec-Szenario aus „Gespräch aus einem Issue“, „Sofortige Übernahme“ und „Status in beide Richtungen“
- [x] 6.2 Job `Workers.SupportGitHubEvent` ruft die Upserts; Ereignisse aus nicht freigeschalteten oder bei der App entfernten Repositories verworfen; Mandant aktiv geprüft; Tests
- [x] 6.3 Job `Workers.SupportGitHubSync` (Queue `polling`): Modus `backfill` (offene Issues und Kommentare, Fortsetzung mit Budget) und `incremental` (`since` mit 5 min Überlappung, Pull Requests verworfen, unbekannte geschlossene Issues übersprungen); stündlich in `Workers.Scheduler`; Tests: Übernahme 3 offen/5 geschlossen/2 PRs, erneutes Einschalten ohne Duplikate, verpasster Kommentar nachgeholt
- [x] 6.4 Feedback-Hub: `FeedbackHub.github_issue_item/3` (Schnittstelle `intelligence`) und Systemquelle `support_github`; Test „Quelle ruft das Repository schon ab“ ergibt keinen zweiten Eintrag

## 7. Antworten und Status

- [x] 7.1 `Team.reply/4` für GitHub: ohne Verbindung `UserError`, Bilder abgelehnt, erst Kommentar (Benutzer-Token), dann Upsert mit `external_id`; mit `resolved` danach Schließen, Teilfehler wie im Design; Tests inklusive Webhook-Echo vor lokalem Insert
- [x] 7.2 `Team.set_status/3` für GitHub: erst `PATCH state` mit Benutzer-Token, dann lokal; Fehler lässt Status unverändert; Tests
- [x] 7.3 `KnownIssues` (automatische Antwort, Abschlussnachricht) postet bei GitHub-Gesprächen über das Installations-Token genau einmal; Test
- [x] 7.4 Ausgeschaltetes oder entferntes Repository: Antworten und Status gesperrt mit Hinweis; Test
- [x] 7.5 Gesprächsansicht: Kopf mit Repository-Link, Labels, Verfasser; Antwortfeld „Öffentlich auf GitHub“, ohne Bild-Upload, gesperrt mit „Mit GitHub verbinden“ bzw. Hinweis bei ausgeschaltetem Repository; kein Diagnose-Panel, kein Sperren; LiveView-Tests

## 8. Freischaltung

- [x] 8.1 Abschnitt „GitHub-Issues“ in `/settings/in-app-support`: Repositories der Apps mit Schalter, Stand der Übernahme und letztem Fehler; Einschalten startet `backfill`; Sperre ohne GitHub App bzw. ohne Zugriff; Ablehnung, wenn das Repository bei einer anderen App eingeschaltet ist; Audit `support.github_repo_enabled`/`_disabled`; LiveView-Tests Admin/Editor

## 9. API, MCP und Server-Auskunft

- [x] 9.1 `Support.ApiShapes`: `channel` und `github`-Objekt; Antworten/Status über die API laufen unter der Verbindung des Token-Benutzers, ohne Verbindung Validierungsfehler; Tests über REST und MCP
- [x] 9.2 Operationen `support_github_repos_list`/`_update` und `me_github_connection_get`/`_delete` mit Einträgen in der Berechtigungsmatrix; `docs/API.md` ergänzt
- [x] 9.3 `Public.Meta`: Fähigkeit `support-github` (nicht im Demo-Modus), API-Stand erhöht; `docs/MOBILE.md` ergänzt; Test für beide Modi

## 10. Dokumentation und Abschluss

- [x] 10.1 `docs/inventory/support.md` und `AGENTS.md`-Bereichstabelle (falls nötig) um Kanal GitHub, neue Tabellen, Jobs und Routen ergänzen
- [x] 10.2 Wartungsaufgabe für einen Code-Rollback: GitHub-Gespräche eines Mandanten löschen (`bin/metriowl eval`), im Inventar beschrieben und getestet
- [x] 10.3 Gesamtlauf des Prüfbefehls grün; Posteingang, Gesprächsansicht, `/github` und `/settings/in-app-support` in Hell/Dunkel und Deutsch/Englisch angesehen

## Workflow follow-up

- Deploy auf Coolify, danach auf der eigenen Instanz Webhook einrichten, Client-Secret eintragen, Ereignisse und Callback-Adresse bei GitHub setzen, `-public`-Repositories einschalten, eigenes Konto verbinden.
- Eigene Changes in den App-Repositories (iOS, Android) für die Anzeige von GitHub-Gesprächen, sobald `support-github` ausgeliefert ist.
- Change archivieren, wenn alles erledigt ist.
