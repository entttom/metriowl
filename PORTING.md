# ReviewRelay – Port nach Elixir / Phoenix / Ash: Paritätsmatrix und Fortschritt

> **Historisches Dokument.** Die Portierung ist abgeschlossen; Parität zur Node-Version ist kein Ziel mehr. Maßgeblich
> ist die Elixir-App selbst, neue Funktionen und bewusste Abweichungen sind erlaubt (siehe [`AGENTS.md`](AGENTS.md)).
> Der folgende Text hält den Stand und die Entscheidungen der Portierung fest und ist keine Vorgabe.

Quelle der Wahrheit für das Verhalten ist die Next.js-Anwendung im Repository-Root (unverändert). Dieses Dokument
hält fest, was portiert ist, damit eine neue Session jederzeit übernehmen kann. Arbeitsweise und Regeln für alle
Bereiche: [`AGENTS.md`](AGENTS.md). Phase-0-Inventare mit Details zu jedem Bereich: [`docs/inventory/`](docs/inventory/).

Status: ⬜ offen · 🟡 teilweise (z. B. Ash-Resource generiert, Aktionen/Policies fehlen) · ✅ fertig und getestet

## Stand

| Phase | Inhalt | Status |
|---|---|---|
| 0 | Inventar (6 Explore-Agenten) → `docs/inventory/*.md`, Matrix unten | ✅ |
| 1 | Fundament: Projekt, Repo, Schema pro Mandant, alle 127 Ash-Resources + Migrationen + Trigger, Crypto, Passwörter (Argon2id), Session/Auth-Plugs, Policy-Grundgerüst, zentrales HTTP-Modul mit SSRF-Schutz, Layout/Navigation/CSS/PWA/Gettext, Oban-Konfiguration, Health-Endpunkt, Testhilfen | ✅ |
| 2 | Fachbereiche parallel (Auth, Reviews, Notifications, AI, Intelligence, Insights, Settings, Public), zusammengeführt und integriert (Abschnitt Integration) | ✅ |
| 3 | Integration: Worker-Takte (Scheduler + Oban-Worker), Demo-Seed + Demo-Modus (Abschnitt Demo), Docker/Compose (`/api/health` 200 verifiziert), Umbenennung → ReviewRelay, README mit Benchmark | ✅ |
| 4 | Unabhängige Sicherheits- und Paritäts-Reviews (`docs/reviews/`), alle Findings behoben (Paritäts-Fixes: Abschnitt Integration → „Phase 4“), Abschlussprüfung: alle Gates grün, Browser-E2E (Login → Review → KI-Entwurf → Veröffentlichen) mit Dev-Mocks, Docker Compose, Benchmark (README) | ✅ |

## Entscheidungen und Abweichungen

1. **Datenübernahme aus der Node-Version per Import** (ursprünglich „keine Migration“, revidiert durch das Projekt-Briefing):
   `mix reviewrelay.import_sqlite --data-dir <pfad>` bzw. im Release `bin/import-sqlite`
   (`ReviewRelay.Release.import_sqlite/1`, Kern `ReviewRelay.SQLiteImport`) übernimmt Kontroll-DB und alle
   Mandanten-DBs vollständig (Abschnitt „Import“ der Matrix). Folgen:
   * Tabellen/Spalten 1:1 (gleicher Generator), Typen pro Postgres-Spalte (0/1 → boolean, ISO-Text → timestamp UTC);
     Mandanten-IDs und alle Primärschlüssel bleiben (API-Tokens, Links gelten weiter). Mandantenzeile erst deaktiviert,
     nach dem Datenimport wie in der Quelle aktiviert; Mandantenschema über `Tenancy.create_schema!/1` ohne Seeds.
   * Je Mandant eine Transaktion mit deaktivierten User-Triggern (`rr_set_tenant_user_triggers/2`, Migration
     `20261031160000_import_helper_functions.exs`), FK-Reihenfolge per topologischer Sortierung, Selbstreferenzen
     erst NULL, dann gesetzt; `ON CONFLICT (<PK>) DO NOTHING` macht den Import idempotent. Am Ende Zeilenzählung je
     Tabelle (Kontrolltabellen: vorhandene Quellzeilen per PK, weil dort schon andere Mandanten liegen können).
   * Secrets (`v2t.`/`v2c.`, auch eingebettet in JSON wie `recovery_codes_json`) werden mit dem Quellschlüssel
     entschlüsselt und mit dem aktuellen `APP_ENCRYPTION_KEY` neu verschlüsselt; `login_directory.email_digest`
     wird neu berechnet.
   * Passwörter: neue Hashes nur Argon2id; importierte scrypt-Hashes (`scrypt2$…`, Legacy `scrypt$…`) prüft eine
     Rust-NIF (`native/rr_scrypt`, Dirty-CPU-Scheduler, max. 2 parallel FIFO, Parametergrenzen wie
     `validScryptParams`), nach erfolgreichem Passwort-Login (Mandant und Server-Admin) Rehash auf Argon2id. Kein
     Rehash bei Step-up/Passwortprüfungen in laufenden Sitzungen: der neue Hash würde die Session-Version und damit
     die laufende Sitzung beenden (die TS-App rehasht ebenfalls nur beim Login). Der Docker-Build-Stage installiert
     dafür eine Rust-Toolchain (rustup, gepinnt 1.88.0); das Laufzeit-Image enthält nur die `.so`.
   * Passwortgeschützte Evidence-Share-Links der Node-Version (scrypt mit Salt-String) werden weiter geprüft.
   * Keine Wiederherstellung von RRBK3/RRSRK3; Backups nur im neuen, eigenen Format. Sessions werden neu ausgestellt
     (Session-Secret der Quelle wird nicht übernommen).
2. **Name ReviewRelay** (Vorgabe des Nutzers am 2026-10-31, öffentliche Adresse `https://app.reviewrelay.org`):
   OTP-App `:reviewrelay`, Module `ReviewRelay`/`ReviewRelayWeb`, Mix-Tasks `reviewrelay.*`, Cookies `reviewrelay_*`,
   Header `X-ReviewRelay-*`. Umgebungsvariablen nur mit Präfix `REVIEWRELAY_` (kein Fallback auf `REVADRA_`), dazu
   die unpräfixierten `APP_ENCRYPTION_KEY`, `SESSION_SECRET`, `DATABASE_URL`, `ALLOW_*`, `EXTERNAL_HTTP_TIMEOUT_MS`,
   `PORT`. Schlüsselableitung `HMAC-SHA256(APP_ENCRYPTION_KEY, "reviewrelay:tenant:<id>")` bzw.
   `"reviewrelay:control"`, Format `v2t.`/`v2c.`. (Während Phase 1–2 hieß der Code kurzzeitig „Revadra“; die
   Umbenennung zurück erfolgte mechanisch nach dem Merge.)
3. **Schema pro Mandant**: `tenant_<uuid mit _ statt ->` (Bindestriche sind in Schemanamen unhandlich). Health liefert
   `tenantIsolation: "schema"` statt `"physical"`.
4. **Datentypen**: `*_at`/`*_until` → `utc_datetime_usec`, 0/1-Spalten → `boolean`, JSON-Spalten (`*_json`) bleiben
   Text (Jason im Code), Strings ohne Trimmen/Leer-zu-nil (`allow_empty?: true, trim?: false`), `COLLATE NOCASE` → `citext`.
   Tabellen, Spalten, Indizes (inkl. partieller und Ausdrucks-Indizes) und CHECK-Constraints wurden per Generator aus dem
   SQLite-Schema übernommen (Ergebnis in `lib/reviewrelay/<domain>/`). Die vier
   SQLite-Trigger sind als PL/pgSQL-Migration portiert (`priv/repo/tenant_migrations/*_tenant_triggers.exs`).
5. **Gepinnte HTTP-Requests über Mint**: `ReviewRelay.ExternalHTTP.request/3` verbindet sich per Mint direkt mit der
   geprüften IP (TLS-SNI und Zertifikatsprüfung mit dem Hostnamen), weil Finch-Pools Verbindungen pro Host
   wiederverwenden und nicht pro Request auf eine IP festgelegt werden können. Feste Vendor-APIs laufen über Req/Finch
   (`vendor_request/3`). Kein anderer Code ruft Req, Finch oder Mint direkt auf.
6. **Web Push**: `web_push_encryption` zieht `httpoison` und kollidiert mit Swoosh; verwendet wird `web_push_elixir`
   nur für die Verschlüsselung/VAPID, der Versand läuft über `ReviewRelay.ExternalHTTP` (Notifications-Bereich).
7. **Session-Cookie**: Name hängt von der Konfiguration ab (`__Host-reviewrelay_session`, wenn `REVIEWRELAY_BASE_URL` mit
   `https://` beginnt oder `secure_cookies: true`, sonst `reviewrelay_session`) statt pro Request, weil der LiveView-Socket
   die Cookie-Optionen beim Start braucht. Das Cookie ist signiert und verschlüsselt.
8. **Credo**: Komplexitätsschwellen für portierte Fachlogik angehoben (CyclomaticComplexity 25, Nesting 4,
   FunctionArity 10, AliasUsage erst ab Verschachtelung > 2 und > 2 Aufrufen, MaxLineLength 130 statt 120 wegen der längeren Modulnamen nach der Umbenennung); alle anderen `--strict`-Checks aktiv.
9. **Sobelow** läuft ohne Ausnahmen: Schemas werden über die geprüfte SQL-Funktion `rr_drop_tenant_schema()` gelöscht,
   Icons kommen aus `priv/static/icons.svg` statt aus Raw-HTML.
10. **Sicherheits-Review (Phase 4)**, bewusste Abweichungen von der TS-App (Details und Tests:
    `docs/reviews/security-review.md`): offene LiveViews prüfen die Sitzung bei jedem Event; Step-up zusätzlich für
    ausgehende Ziele/Zugangsdaten und Server-Aktionen; X-Forwarded-* nur von vertrauenswürdigen Proxys
    (`REVIEWRELAY_TRUSTED_PROXIES`); Rate-Limits für die Maschinen-API; OIDC verknüpft keine bestehenden Admins/2FA-Konten
    und braucht erlaubte Domains; generische Meldung bei vergebener E-Mail; Webhooks zusätzlich mit
    `X-ReviewRelay-Timestamp` + `X-ReviewRelay-Timestamp-Signature`; optional `REVIEWRELAY_SETUP_TOKEN` für `/setup`.
11. **Sprachnamen** (Review-Detail, „erkannte Sprache“): statt `Intl.DisplayNames` (alle CLDR-Sprachen) eine feste
    Tabelle mit den ~45 Sprachen von App Store/Google Play (CLDR-Namen de/en); andere Codes erscheinen als Code. Keine
    CLDR-Abhängigkeit (Phase-4-Review P3).
12. **Tagesgrenzen in UTC** („heute erledigt“ in Inbox Zero, Tages-Buckets der Auswertungen): die TS-App rechnete mit der
    Zeitzone des Node-Prozesses, und das Docker-Image läuft ohne `TZ`, also in UTC – das Verhalten ist im Betrieb gleich.
    Kein `tz`-Paket; nutzerbezogene Zeitzonen (Ruhezeiten, Digest-Stunde) rechnet weiterhin
    `ReviewRelay.Notifications.LocalTime` mit der IANA-Datenbank von PostgreSQL (Phase-4-Review P3).
13. **Reihenfolge im Verarbeitungslauf**: die Schritte laufen pro Bereich gebündelt (`AI.Processing` → `Intelligence.run_base`
    → Trend-Alerts → Settings-Automation → Insights → periodische Intelligence-Schritte → Collaboration) statt exakt in der
    Reihenfolge von `processTenantWork`. Alle Abhängigkeiten bleiben erhalten (Klassifizierung vor Triage, Triage/Incidents/
    Feature-Requests vor Trend-Alerts, Advanced Intelligence vor Severity-SLA, geplante Insights vor Wettbewerber-/Feedback-
    Polls); die übrigen Schritte sind voneinander unabhängig (Phase-4-Review P3).
14. **KI-Kategorisierung auf der Tools-Seite** übernimmt nur aktivierte Labels (wie `classifyAndStoreReview`); die TS-Route
    `/api/reviews/labels/classify` nahm auch ein deaktiviertes Label, falls die KI dessen Slug trotzdem lieferte.
15. **Mehrere Knoten**: nur der Oban-Leader (Peer-Wahl über PostgreSQL) plant Jobs und betreibt die Telegram-Poller
    (`ReviewRelay.Workers.Scheduler`); andere Knoten stoppen übrig gebliebene Poller. Ein Knoten ist immer Leader.
16. **Wiederherstellung im Betrieb** über Release-Befehle statt npm-Skripte: `bin/restore-server`, `bin/restore-tenant`,
    `bin/db-check` (`ReviewRelay.Release`). Die Sicherheitskopie vor dem Überschreiben ist ein verschlüsselter Export im neuen
    Format (`<Datenverzeichnis>/restore-safety/*.pre-restore-<Zeit>.rvsrk|.rvbk`, gleiche Passphrase) statt einer
    SQLite-Dateikopie; die Mandanten-Wiederherstellung ist eine einzige Transaktion (Daten + Login-Verzeichnis), ein Fehler
    im Login-Verzeichnis rollt alles zurück.
17. **Zeitstempel der REST-API/MCP** mit Millisekunden wie die gespeicherten TS-Strings; der `nextBefore`-Cursor behält die
    volle Mikrosekunden-Genauigkeit (sonst würden beim Blättern Zeilen übersprungen). Ein nicht parsebarer `before`-Wert
    wird wie in TS als Text verglichen.
18. **KI-Zugang des Servers und eigene Anbieter** (neue Funktion, nicht in der TS-App): Der Server-Admin hinterlegt unter
    `/server/ai` einen Zugang für alle Mandanten ohne eigenen Anbieter (`ReviewRelay.AI.ServerAccess`, Tabellen
    `ai_server_settings` und `tenant_ai_policies`): Anbieter, Schlüssel, Modell, Modell für Hintergrundaufgaben, Preise,
    Standard-Kostenlimit und pro Mandant Freigabe und Limit (Standard, eigenes, keins). Mandanten wählen unter `/openai`
    Server-Zugang oder eigenen OpenAI-kompatiblen Anbieter (OpenAI, Anthropic, OpenRouter, eigene HTTPS-URL;
    `ReviewRelay.AI.Providers`, Responses API oder Chat Completions, `ReviewRelay.AI.Transport`). Neue Spalten in
    `openai_settings`: `access_mode`, `provider`, `base_url`, `api_style`, `fast_model`. Regeln: kein automatischer Wechsel
    vom eigenen auf den Server-Schlüssel; der Server-Schlüssel geht nie an eine URL des Mandanten; ein Wechsel von Anbieter
    oder URL verlangt den Schlüssel neu (und damit die Bestätigung); beim Server-Zugang gelten immer die Server-Modelle
    und das Limit des Server-Admins, das der Mandant nicht ändern kann. Audio-Transkription nur mit OpenAI.

## Bereiche und Zuständigkeiten (Phase 2)

| Bereich | Ash-Domain(s) / Ordner | Routen-Datei | Inventar |
|---|---|---|---|
| Auth | `ReviewRelay.Accounts`, Auth-Tabellen in `ReviewRelay.Control`, `lib/reviewrelay/auth/` | `routes/auth.ex` | `docs/inventory/auth.md` |
| Reviews | `ReviewRelay.Reviews` | `routes/reviews.ex` | `docs/inventory/reviews.md` |
| Notifications | `ReviewRelay.Notifications`, `lib/reviewrelay/telegram/` | `routes/notifications.ex` | `docs/inventory/notifications.md` |
| AI | `ReviewRelay.AI` | `routes/ai.ex` | `docs/inventory/intelligence.md` (AI-Zeilen) |
| Intelligence | `ReviewRelay.Intelligence` | `routes/intelligence.ex` | `docs/inventory/intelligence.md` |
| Insights | `ReviewRelay.Insights` | `routes/insights.ex` | `docs/inventory/intelligence.md` |
| Settings | `ReviewRelay.Settings`, Tenant/Runtime in `ReviewRelay.Control` | `routes/settings.ex` | `docs/inventory/server.md` |
| Public | `ReviewRelay.Public` | `routes/public.ex` | `docs/inventory/public.md` |

## Paritätsmatrix

### Fundament

<!-- section:Fundament – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/client-ip.ts | ReviewRelay.Auth.ClientIP | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/request-limits.ts | ReviewRelayWeb.Plugs.BodyLimit | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/request-origin.ts | ReviewRelayWeb.Plugs.RequestOrigin | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/return-to.ts | ReviewRelayWeb.ReturnTo | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/scrypt-params.ts | ReviewRelay.Auth.Scrypt (Rust-NIF `native/rr_scrypt`, Dirty-CPU, `Scrypt.Limiter`: max. 2 parallel, FIFO; Grenzen wie `validScryptParams`) | ✅ | test/reviewrelay/auth/scrypt_test.exs |
| lib | src/lib/user-error.ts | ReviewRelay.UserError | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/ui-labels.ts | ReviewRelayWeb.UILabels | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/action-response.ts | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/async-lock.ts | ReviewRelay.KeyLock (pg_advisory_xact_lock) | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/crypto.ts | ReviewRelay.Crypto | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/data-dir.ts | ReviewRelay.Env / DataDir | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db.ts | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/busy-retry.ts | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/connection.ts | obsolete → ReviewRelay.Tenancy | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/integrity.ts | ReviewRelay.Settings.DbStatus (Diagnose-Seite) + ReviewRelay.Settings.DbCheck (`bin/db-check`, Phase 4) | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/performance-indexes.ts | obsolete → tenant migration indexes | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/schema-v1.ts | obsolete → Ash resources + tenant migrations | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/seed.ts | ReviewRelay.Tenancy.Seeds | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/db/triggers.ts | tenant migration triggers | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/external-http.ts | ReviewRelay.ExternalHTTP | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/flash.ts | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/format.ts | ReviewRelayWeb.Format | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/i18n.ts | Gettext + ReviewRelayWeb.Plugs.Locale | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/runtime-secrets.ts | ReviewRelay.RuntimeSecrets (von `config/runtime.exs` aufgerufen, Phase 4) | ✅ | test/reviewrelay/runtime_secrets_test.exs |
| lib | src/lib/schema.ts | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/settings-nav.ts | ReviewRelayWeb.SettingsNav | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/tenant-context.ts | obsolete → Ash tenant + on_mount | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| lib | src/lib/tenant-extensions.ts | obsolete → tenant migrations | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| table | control_schema_version | obsolete | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | src/components/ServerNav.tsx | Layouts server nav | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | src/app/settings/_components/ui.tsx | ReviewRelayWeb.SettingsComponents | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | src/app/settings/_components/SettingsSubnav.tsx | SettingsComponents.subnav | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| route | src/app/api/health/route.ts | ReviewRelayWeb.HealthController | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | public/manifest.webmanifest + icons | priv/static | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | PwaRegister.tsx | assets/js/app.js | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |
| component | NetworkStatus.tsx | component + hook | ✅ | test/reviewrelay/crypto_test.exs, test/reviewrelay/external_http_test.exs, test/reviewrelay/tenancy_test.exs, test/reviewrelay_web/foundation_web_test.exs |

**Integration (2026-10-31):** `ReviewRelayWeb.LiveHooks` abonniert für angemeldete Mandanten-Benutzer
`ReviewRelay.Notifications.Inbox.subscribe/2` und hält das Assign `nav_counts` (`ReviewRelayWeb.NavData.counts/1`) aktuell;
`Layouts.app/1` und `Layouts.settings/1` reichen es als `nav_counts` an `Nav.tenant_nav` weiter (Badge ohne
Seitenwechsel). Views, die die Nachricht selbst brauchen, rufen `LiveHooks.forward_notifications_changed/1`.
`Layouts.settings/1` zeigt die „Zurück zur Einrichtung“-Leiste vor dem Seitenkopf. `NavData` ruft die
Bereichsfunktionen direkt auf. `ReviewRelay.Settings.TokenCache` läuft unter der Supervision.
<!-- end:Fundament -->

### Auth

<!-- section:Auth – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/activity/page.tsx | ReviewRelayWeb.ActivityLive.Index | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay/auth/access_audit_test.exs |
| page | src/app/login/page.tsx | ReviewRelayWeb.AuthLive.Login | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| page | src/app/login/verify/page.tsx | ReviewRelayWeb.AuthLive.LoginVerify | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| page | src/app/security/page.tsx | ReviewRelayWeb.SecurityLive.Index | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/security_controller_test.exs |
| page | src/app/server/login/page.tsx | ReviewRelayWeb.ServerAuthLive.Login | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| page | src/app/server/login/verify/page.tsx | ReviewRelayWeb.ServerAuthLive.LoginVerify | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| page | src/app/server/security/page.tsx | ReviewRelayWeb.ServerLive.Security (Recovery-Kit-Formular postet an `/api/server/recovery/export` des Settings-Bereichs) | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/security_controller_test.exs |
| page | src/app/settings/api/page.tsx | ReviewRelayWeb.SettingsLive.Api (+ ReviewRelay.Auth.Integrations für Webhooks/Kanäle) | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay/auth/api_tokens_test.exs |
| page | src/app/settings/sso/page.tsx | ReviewRelayWeb.SettingsLive.Sso | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay/auth/oidc_test.exs |
| page | src/app/users/page.tsx | ReviewRelayWeb.UsersLive.Index | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay/auth/users_test.exs |
| route | src/app/api/auth/login/route.ts | ReviewRelayWeb.SessionController.create + ReviewRelay.Auth.Login | ✅ | test/reviewrelay_web/auth/session_controller_test.exs, test/reviewrelay_web/auth/web_security_test.exs |
| route | src/app/api/auth/login/verify/route.ts | SessionController.verify_mfa | ✅ | test/reviewrelay_web/auth/session_controller_test.exs, test/reviewrelay_web/auth/web_security_test.exs |
| route | src/app/api/auth/logout/route.ts | SessionController.delete | ✅ | test/reviewrelay_web/auth/session_controller_test.exs, test/reviewrelay_web/auth/web_security_test.exs |
| route | src/app/api/auth/oidc/callback/route.ts | ReviewRelayWeb.OidcController.callback | ✅ | test/reviewrelay_web/auth/web_security_test.exs, test/reviewrelay/auth/oidc_test.exs |
| route | src/app/api/auth/oidc/start/route.ts | OidcController.start | ✅ | test/reviewrelay_web/auth/web_security_test.exs, test/reviewrelay/auth/oidc_test.exs |
| route | src/app/api/auth/passkey/options/route.ts | ReviewRelayWeb.PasskeyController.login_options | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/passkey/verify/route.ts | PasskeyController.login_verify | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/options/route.ts | ReviewRelayWeb.ServerPasskeyController.login_options | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/verify/route.ts | ServerPasskeyController.login_verify | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server/login/route.ts | SessionController.create_server | ✅ | test/reviewrelay_web/auth/session_controller_test.exs |
| route | src/app/api/auth/server/login/verify/route.ts | SessionController.verify_server_mfa | ✅ | test/reviewrelay_web/auth/session_controller_test.exs |
| route | src/app/api/security/passkeys/delete/route.ts | SecurityLive.Index "delete_passkey" | ✅ | test/reviewrelay_web/auth/live_test.exs |
| route | src/app/api/security/passkeys/register/options/route.ts | PasskeyController.register_options | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/passkeys/register/verify/route.ts | PasskeyController.register_verify | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/password/route.ts | ReviewRelayWeb.SecurityController.password (Controller: stellt das Session-Cookie neu aus) | ✅ | test/reviewrelay_web/auth/security_controller_test.exs, test/reviewrelay/auth/regression_test.exs |
| route | src/app/api/security/sessions/route.ts | SecurityController.sessions (others/all, Epoch + PubSub) | ✅ | test/reviewrelay_web/auth/security_controller_test.exs, test/reviewrelay/auth/regression_test.exs |
| route | src/app/api/security/totp/route.ts | SecurityController.totp (start/confirm/disable) | ✅ | test/reviewrelay_web/auth/security_controller_test.exs, test/reviewrelay/auth/totp_test.exs |
| route | src/app/api/server/security/passkeys/delete/route.ts | ServerLive.Security "delete_passkey" | ✅ | test/reviewrelay/auth/passkeys_test.exs, test/reviewrelay_web/auth/live_test.exs |
| route | src/app/api/server/security/passkeys/register/options/route.ts | ServerPasskeyController.register_options | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/server/security/passkeys/register/verify/route.ts | ServerPasskeyController.register_verify | ✅ | test/reviewrelay_web/auth/passkey_controller_test.exs |
| route | src/app/api/users/create/route.ts | UsersLive.Index "create" → ReviewRelay.Auth.Users.create/3 | ✅ | test/reviewrelay/auth/users_test.exs, test/reviewrelay_web/auth/live_test.exs |
| route | src/app/api/users/telegram-link/route.ts | UsersLive.Index "telegram_link" → Users.telegram_link/2 | ✅ | test/reviewrelay/auth/users_test.exs, test/reviewrelay_web/auth/live_test.exs |
| route | src/app/api/users/update/route.ts | UsersLive.Index "update" → Users.update/3 | ✅ | test/reviewrelay/auth/users_test.exs, test/reviewrelay_web/auth/live_test.exs |
| lib | src/lib/access.ts | ReviewRelay.Auth.Access + Policy-Checks | ✅ | test/reviewrelay/auth/access_audit_test.exs, test/reviewrelay/auth/policies_test.exs |
| lib | src/lib/api-tokens.ts | ReviewRelay.Auth.ApiTokens (`authenticate/2`, Header `X-ReviewRelay-Tenant`); der Plug für /api/v1 + MCP gehört Public | ✅ | test/reviewrelay/auth/api_tokens_test.exs |
| lib | src/lib/audit.ts | ReviewRelay.Audit (Fundament) + ReviewRelay.Auth.EventLabels | ✅ | test/reviewrelay/auth/access_audit_test.exs |
| lib | src/lib/auth.ts | ReviewRelay.Auth.Session + ReviewRelay.Auth.Tokens + ReviewRelayWeb.UserAuth + ReviewRelayWeb.AuthCookies | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay_web/auth/session_controller_test.exs, test/reviewrelay_web/auth/web_security_test.exs |
| lib | src/lib/ip-throttle-http.ts | ReviewRelayWeb.ThrottleResponses | ✅ | test/reviewrelay_web/auth/session_controller_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| lib | src/lib/login-throttle.ts | ReviewRelay.Auth.LoginThrottle + ReviewRelay.Auth.IpThrottle | ✅ | test/reviewrelay/auth/security_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| lib | src/lib/oidc.ts | ReviewRelay.Auth.OIDC | ✅ | test/reviewrelay/auth/oidc_test.exs, test/reviewrelay_web/auth/web_security_test.exs |
| lib | src/lib/passkeys.ts | ReviewRelay.Auth.Passkeys + ReviewRelay.Auth.WebAuthn (wax_) | ✅ | test/reviewrelay/auth/passkeys_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| lib | src/lib/password-change.ts | ReviewRelay.Auth.PasswordChange | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay_web/auth/security_controller_test.exs |
| lib | src/lib/passwords.ts | ReviewRelay.Auth.Passwords (neue Hashes Argon2id; verifiziert importierte `scrypt2$`/`scrypt$`-Hashes, Rehash auf Argon2id beim Login in `Auth.Login`) | ✅ | test/reviewrelay/auth/scrypt_test.exs, test/reviewrelay/sqlite_import_test.exs, test/reviewrelay/auth/regression_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| lib | src/lib/security-step-up.ts | ReviewRelay.Auth.StepUp (+ SecurityComponents.step_up_fields/1) | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay/auth/users_test.exs, test/reviewrelay_web/auth/live_test.exs |
| lib | src/lib/server-passkeys.ts | ReviewRelay.Auth.ServerPasskeys | ✅ | test/reviewrelay/auth/passkeys_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| lib | src/lib/session-revocation.ts | ReviewRelay.Auth.Session (revoke/bump_epoch/revoked?) | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay_web/auth/security_controller_test.exs |
| lib | src/lib/totp.ts | ReviewRelay.Auth.TOTP (NimbleTOTP) | ✅ | test/reviewrelay/auth/totp_test.exs, test/reviewrelay/auth/regression_test.exs |
| table | users | ReviewRelay.Accounts.User (Aktionen update_account/set_telegram/update_security/record_login) | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/users_test.exs |
| table | user_app_access | ReviewRelay.Accounts.UserAppAccess | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/access_audit_test.exs |
| table | audit_logs | ReviewRelay.Accounts.AuditLog (append-only) | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/access_audit_test.exs |
| table | oidc_settings | ReviewRelay.Accounts.OidcSetting | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/oidc_test.exs |
| table | oidc_states | ReviewRelay.Accounts.OidcState | ✅ | test/reviewrelay/auth/oidc_test.exs |
| table | api_tokens | ReviewRelay.Accounts.ApiToken (revoke/touch) | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/api_tokens_test.exs |
| table | webauthn_credentials | ReviewRelay.Accounts.WebauthnCredential | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/tenancy_auth_test.exs, test/reviewrelay/auth/passkeys_test.exs |
| table | webauthn_challenges | ReviewRelay.Accounts.WebauthnChallenge | ✅ | test/reviewrelay/auth/passkeys_test.exs |
| table | oidc_identities | ReviewRelay.Accounts.OidcIdentity | ✅ | test/reviewrelay/auth/oidc_test.exs |
| table | server_admins | ReviewRelay.Control.ServerAdmin (update_security/record_login) | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay_web/auth/session_controller_test.exs |
| table | login_directory | ReviewRelay.Control.LoginDirectory (Fundament) | ✅ | test/reviewrelay/auth/tenancy_auth_test.exs, test/reviewrelay/auth/security_test.exs |
| table | control_audit_log | ReviewRelay.Control.ControlAuditLog (Fundament) | ✅ | test/reviewrelay_web/auth/session_controller_test.exs |
| table | login_throttles | ReviewRelay.Control.LoginThrottle | ✅ | test/reviewrelay/auth/security_test.exs, test/reviewrelay/auth/policies_test.exs |
| table | server_webauthn_credentials | ReviewRelay.Control.ServerWebauthnCredential | ✅ | test/reviewrelay/auth/policies_test.exs, test/reviewrelay/auth/passkeys_test.exs |
| table | server_webauthn_challenges | ReviewRelay.Control.ServerWebauthnChallenge | ✅ | test/reviewrelay/auth/passkeys_test.exs, test/reviewrelay/auth/policies_test.exs |
| table | mfa_totp_replay_guard | ReviewRelay.Control.MfaTotpReplayGuard | ✅ | test/reviewrelay/auth/totp_test.exs, test/reviewrelay/auth/policies_test.exs |
| table (lazy) | revoked_sessions | ReviewRelay.Control.RevokedSession | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay/auth/policies_test.exs |
| table (lazy) | account_session_epoch | ReviewRelay.Control.AccountSessionEpoch | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay/auth/policies_test.exs |
| table (lazy) | ip_throttles | ReviewRelay.Control.IpThrottle | ✅ | test/reviewrelay/auth/security_test.exs, test/reviewrelay/auth/policies_test.exs |
| table (lazy) | security_step_up_windows | ReviewRelay.Control.SecurityStepUpWindow | ✅ | test/reviewrelay/auth/regression_test.exs, test/reviewrelay/auth/policies_test.exs |
| component | src/components/PasskeyLogin.tsx | hook PasskeyLogin (`assets/js/hooks/auth.js`) + SecurityComponents.passkey_login/1 | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| component | src/components/ServerPasskeyLogin.tsx | same hook, `data-endpoint=/api/auth/server-passkey` | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| component | src/components/PasskeyRegister.tsx | hook PasskeyRegister + SecurityComponents.passkey_register/1 | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay_web/auth/passkey_controller_test.exs |
| component | src/components/StepUpFields.tsx | SecurityComponents.step_up_fields/1 | ✅ | test/reviewrelay_web/auth/live_test.exs, test/reviewrelay/auth/users_test.exs |

Testfälle aus den TS-Skripten (der Testname nennt den Fall): `security-test` (Throttle 9/10/clear, Client-IP,
Per-IP-Limits, Step-up-IP-Bucket, Kontrolltabellen, zweisprachiger UserError) → `security_test.exs`;
`web-security-test` (Login-CSRF, Seiten-CSP vs. API, `__Host-`-Cookies, Pending-Login bei Sessionstart verworfen,
OIDC-State-Cookie-Pfad, Flash statt URL, OIDC-Fehler nicht gespiegelt, SSO-Start ununterscheidbar) →
`web_security_test.exs`; `tenancy-test` (Login-Directory eindeutig, doppelte E-Mail abgelehnt, keine Klartext-E-Mails,
Passkeys isoliert, nur v2t/v2c, WebAuthn-Tabellen pro Mandant) → `tenancy_auth_test.exs` (der Restore-Fall gehört dem
Settings-Bereich); `review-regression-test` (MFA-Begin/Confirm vs. Session-Version, paralleler Step-up-Throttle,
Passwortwechsel, jti-/Epoch-Revocation, Sudo-Fenster) → `regression_test.exs`.

Entscheidungen des Auth-Bereichs:

* **Pending-MFA-Login** liegt signiert (`ReviewRelay.Auth.Tokens`, 10 min, an die Versionsprüfsumme gebunden) im
  verschlüsselten Session-Cookie (`__Host-reviewrelay_session` über HTTPS) statt in einem eigenen Cookie; der Sessionstart
  verwirft ihn. Grund: die Verify-LiveViews sehen nur die Session. Das **OIDC-State-Cookie** bleibt ein eigenes Cookie
  (`__Host-reviewrelay_oidc_state`, Path=/ über HTTPS; `reviewrelay_oidc_state`, Path=/api/auth/oidc über HTTP).
* Passwort-, Sitzungs- und TOTP-Formulare posten wie in der TS-App an `/api/security/{password,sessions,totp}`
  (`ReviewRelayWeb.SecurityController`), weil sie das Session-Cookie neu ausstellen oder beenden; offene LiveViews des Kontos
  bekommen `:sessions_revoked`. Passkey-Entfernen und alle Benutzer-, API- und SSO-Formulare sind LiveView-Events.
* Neue API-Tokens und Webhook-Secrets werden einmalig auf der Seite angezeigt (statt auf einer eigenen HTML-Seite).
* WebAuthn mit `wax_`: Optionen und Antworten im WebAuthn-JSON-Format (base64url), eigener Hook statt
  `@simplewebauthn/browser`; Public Keys als JSON-COSE-Map gespeichert; ein Zähler-Rückschritt wird abgelehnt.
  Umgebungsvariablen `REVIEWRELAY_WEBAUTHN_ORIGIN` / `REVIEWRELAY_WEBAUTHN_RP_ID`.
* Step-up: das 10-Minuten-Fenster gilt nur für Mandanten-Sessions (`security_step_up_windows`: gehashte jti + Konto);
  Server-Admins werden pro Aktion geprüft (`StepUp.verify/3` akzeptiert `stepUpPassword`/`stepUpCode` oder
  `password`/`code`).
* Der API-Token-Header heißt `X-ReviewRelay-Tenant`. Der Passwort-Rehash beim Login entfällt (nur Argon2id).
* `ReviewRelayWeb.Plugs.Session` (in `session_config.ex`, gehört Auth) holt die Session jetzt sofort (`fetch_session`):
  vorher scheiterte jede Anfrage über `:browser`/`:session_api` ohne vorhandene Test-Session an „session not fetched“
  (`fetch_live_flash`/`fetch_flash`).
* Nicht im Browser-Fenster geprüft (nur ExUnit/LiveViewTest): Darstellung/CSS der Seiten und der echte WebAuthn-Dialog
  (der Ablauf ist mit einem Software-Authenticator Ende zu Ende getestet).

#### Wünsche an das Fundament

1. **Body-Limits vor dem Parsen**: `Plug.Parsers` im Endpoint liest bis 27 MB, bevor die Routen-Limits greifen. Die
   Auth-Endpunkte prüfen Content-Length (16 KB Login/MFA/Passwort, 4 KB Sitzungen, 16/64 KB Passkeys); chunked Bodies
   sind aber nur durch das globale Limit begrenzt. Bitte pfadabhängige Längen im `body_reader` (z. B. 64 KB für
   `/api/auth/`, `/api/security/`, `/api/server/security/`) oder einen eigenen Parser-Plug pro Pipeline.
2. **Revocation-Redirect für Server-Admins**: `ReviewRelayWeb.LiveHooks` leitet bei `:sessions_revoked` immer nach `/login`;
   für `kind: :server_admin` bitte nach `/server/login`.
3. **Client-IP in LiveViews**: `connect_info` liefert nur `x-*`-Header und `peer_data`; ein über
   `REVIEWRELAY_CLIENT_IP_HEADER` konfigurierter Header (z. B. `cf-connecting-ip`) fehlt dort. Bitte die beim HTTP-Request
   ermittelte Client-IP in die Session legen (z. B. `"client_ip"` per Plug in `:browser`) oder den Header in
   `connect_info` aufnehmen; der Step-up in LiveViews nutzt bis dahin X-Forwarded-For/peer.
4. **Notifications-Vertrag** für den Knopf „Test-Review senden“ (TS `sendReviewToCollaboration`):
   `ReviewRelay.Notifications.Collaboration.send_review(tenant_id, review_id) :: {:ok, %{sent: n, failed: n}}` als
   dokumentierte Stub-Funktion; `SettingsLive.Api` ruft sie, sobald es sie gibt (bis dahin Fehlermeldung).
5. `ReviewRelay.Actor.audit_label/1` schreibt `web:<email>`, die TS-Admin-Routen schrieben `web:<username>`; bitte
   entscheiden, ob das angeglichen werden soll (die Aktivitätsseite löst `user_id` ohnehin auf).
6. `mix credo --strict` meldet schon im Fundament-Stand zwei Fremddateien (`lib/reviewrelay/notifications/core.ex:9`,
   `lib/reviewrelay/reviews/quality_gate.ex:9`, „More than 3 quotes“).


**Integration (2026-10-31):** `ReviewRelay.Auth.Integrations` delegiert an `ReviewRelay.Notifications.Webhooks.save_endpoint/2`,
`delete_endpoint/2` (benannte Aktionen, Audit `webhook.*` dort) und an `ReviewRelay.Insights.CollaborationChannels`
(Kanäle, Zuordnung, `collab_test` über `ReviewRelay.Notifications.Collaboration.send_review/2`). Eigene Validierung,
Verschlüsselung und Audit-Duplikate entfernt. Wünsche: 1 (`ReviewRelayWeb.Plugs.EarlyBodyLimit` vor `Plug.Parsers` +
Routengrenzen), 2 (`/server/login` bei Revocation), 3 (`ReviewRelayWeb.Plugs.ClientIPSession` legt die Client-IP in die
Session), 4 und 6 erledigt; 5 (`web:<email>` statt `web:<username>`) ist eine Entscheidung des Fundaments (offen gelassen).
<!-- end:Auth -->

### Reviews

<!-- section:Reviews – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/apps/page.tsx | ReviewRelayWeb.AppsLive.Index | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| page | src/app/connections/page.tsx | ReviewRelayWeb.ConnectionsLive.Index | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| page | src/app/page.tsx | ReviewRelayWeb.DashboardLive (+ Onboarding-Weiterleitung, SetupCard/SetupStrip, WelcomeCard, Konfigurationshinweise, Backup-Button) | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/work_queue_test.exs |
| page | src/app/reviews/[id]/handoff/page.tsx | ReviewRelayWeb.ReviewsLive.Handoff | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/journey/page.tsx | ReviewRelayWeb.ReviewsLive.Journey | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/page.tsx | ReviewRelayWeb.ReviewsLive.Show | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/quality-gate/page.tsx | ReviewRelayWeb.ReviewsLive.QualityGate | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/similar/page.tsx | ReviewRelayWeb.ReviewsLive.Similar | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/tools/page.tsx | ReviewRelayWeb.ReviewsLive.Tools | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/inbox-zero/page.tsx | ReviewRelayWeb.ReviewsLive.InboxZero | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/work_queue_test.exs |
| page | src/app/reviews/page.tsx | ReviewRelayWeb.ReviewsLive.Index | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/work_queue_test.exs |
| page | src/app/reviews/views/page.tsx | ReviewRelayWeb.ReviewsLive.SavedViews | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| page | src/app/templates/page.tsx | ReviewRelayWeb.TemplatesLive.Index | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/apps/create-android/route.ts | AppsLive.Index "create_android" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/stores_test.exs |
| route | src/app/api/apps/update/route.ts | AppsLive.Index "save_app" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/connections/create/route.ts | ConnectionsLive.Index "create" → ReviewRelay.Reviews.Connections (.p8 ≤64KB, read in the browser) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/connections/delete/route.ts | ConnectionsLive.Index "delete" → ReviewRelay.Reviews.Connections | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/connections/sync/route.ts | ConnectionsLive.Index "sync" → ReviewRelay.Reviews.Connections/AppStore.sync_apps | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/connections/update/route.ts | ConnectionsLive.Index "update" → ReviewRelay.Reviews.Connections | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/assign/route.ts | ReviewsLive.Show/Index "assign"/"claim" → ReviewRelay.Reviews.Actions | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/bulk/route.ts | ReviewsLive.Index "bulk" → ReviewRelay.Reviews.Bulk | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/escalate/route.ts | ReviewsLive.Tools "escalate" → ReviewRelay.Reviews.Tools | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/export/route.ts | ReviewRelayWeb.ReviewExportController | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/handoff/attachment/[submissionId]/route.ts | ReviewRelayWeb.HandoffAttachmentController | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/handoff/route.ts | ReviewsLive.Handoff "create_link" (link shown once in the page, never in the URL) | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/inbox-zero/route.ts | ReviewsLive.InboxZero "decide" → ReviewRelay.Reviews.InboxZero | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/integrations/route.ts | ReviewsLive.Tools "integration" (translate_review/backtranslate_draft/support_ticket/spam_set) | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/notes/route.ts | ReviewsLive.Show "add_note" → ReviewRelay.Reviews.Workspace | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/poll/route.ts | DashboardLive "poll_now" → ReviewRelay.Reviews.Poller.poll_tenant/2 | ✅ | test/reviewrelay/reviews/stores_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/templates/use/route.ts | ReviewsLive.Show "compose" (intent template) → Workspace.apply_template | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/views/create/route.ts | ReviewsLive.SavedViews "save" | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/views/delete/route.ts | ReviewsLive.SavedViews "delete" | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/ai/route.ts | ReviewsLive.Show "compose" (intent ai, start_async) → Workspace.create_ai_draft | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/draft/delete/route.ts | ReviewsLive.Show "delete_draft" → Workspace.delete_ai_draft | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/manual/route.ts | ReviewsLive.Show "compose" (intent save) → Workspace.save_manual_draft | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/publish/route.ts | ReviewsLive.Show/QualityGate "publish" → ReviewRelay.Reviews.Publishing | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/create/route.ts | TemplatesLive.Index "create_template" → ReviewRelay.Reviews.Templates | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/update/route.ts | TemplatesLive.Index "update_template" → ReviewRelay.Reviews.Templates | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| lib | src/lib/android-apps.ts | ReviewRelay.Reviews.AndroidApps | ✅ | test/reviewrelay/reviews/stores_test.exs |
| lib | src/lib/appstore.ts | ReviewRelay.Reviews.AppStore + Publishing.send_to_store/reconcile_attempts | ✅ | test/reviewrelay/reviews/stores_test.exs |
| lib | src/lib/detail-requests.ts | ReviewRelay.Reviews.DetailRequests | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| lib | src/lib/google-play.ts | ReviewRelay.Reviews.GooglePlay + token cache (:persistent_term per tenant+connection+fingerprint) | ✅ | test/reviewrelay/reviews/stores_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| lib | src/lib/inbox-zero.ts | ReviewRelay.Reviews.InboxZero | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| lib | src/lib/quality-gate.ts | ReviewRelay.Reviews.QualityGate | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| lib | src/lib/release-notes.ts | ReviewRelay.Reviews.ReleaseNotes | ✅ | test/reviewrelay/reviews/stores_test.exs |
| lib | src/lib/review-actions.ts | ReviewRelay.Reviews.Actions | ✅ | test/reviewrelay/reviews/work_queue_test.exs |
| lib | src/lib/review-bulk.ts | ReviewRelay.Reviews.Bulk | ✅ | test/reviewrelay/reviews/work_queue_test.exs |
| lib | src/lib/review-display.ts | ReviewRelay.Reviews.Display + ReviewRelayWeb.ReviewComponents | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-service.ts | ReviewRelay.Reviews.Poller (poll, snoozes, pending refresh); Telegram bot part → Notifications | ✅ | test/reviewrelay/reviews/stores_test.exs |
| lib | src/lib/review-work-queue.ts | ReviewRelay.Reviews.WorkQueue | ✅ | test/reviewrelay/reviews/work_queue_test.exs |
| lib | src/lib/saved-views.ts | ReviewRelay.Reviews.SavedViews (+ SavedReviewView owner policy) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| lib | src/lib/store-links.ts | ReviewRelay.Reviews.StoreLinks | ✅ | test/reviewrelay/reviews/stores_test.exs |
| lib | src/lib/templates.ts | ReviewRelay.Reviews.Templates | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | app_store_connections | ReviewRelay.Reviews.AppStoreConnection (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay/reviews/stores_test.exs |
| table | google_play_connections | ReviewRelay.Reviews.GooglePlayConnection (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay/reviews/stores_test.exs |
| table | apps | ReviewRelay.Reviews.App (+ real policies) | ✅ | test/reviewrelay/reviews/stores_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| table | reviews | ReviewRelay.Reviews.Review (+ real policies) | ✅ | test/reviewrelay/reviews/work_queue_test.exs, test/reviewrelay/reviews/stores_test.exs |
| table | review_notes | ReviewRelay.Reviews.ReviewNote (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | review_label_assignments | ReviewRelay.Reviews.ReviewLabelAssignment (+ real policies) | ✅ | test/reviewrelay/reviews/work_queue_test.exs |
| table | response_templates | ReviewRelay.Reviews.ResponseTemplate (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | review_deliveries | ReviewRelay.Reviews.ReviewDelivery (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | review_drafts | ReviewRelay.Reviews.ReviewDraft (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs, test/reviewrelay/reviews/stores_test.exs |
| table | saved_review_views | ReviewRelay.Reviews.SavedReviewView (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | review_revisions | ReviewRelay.Reviews.ReviewRevision (+ real policies) | ✅ | test/reviewrelay/reviews/stores_test.exs |
| table | quality_gate_results | ReviewRelay.Reviews.QualityGateResult (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | release_notes | ReviewRelay.Reviews.ReleaseNote (+ real policies) | ✅ | test/reviewrelay/reviews/stores_test.exs |
| table | review_external_tickets | ReviewRelay.Reviews.ReviewExternalTicket (+ real policies) | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| table | inbox_actions | ReviewRelay.Reviews.InboxAction (+ real policies) | ✅ | test/reviewrelay/reviews/work_queue_test.exs |
| table | review_detail_requests | ReviewRelay.Reviews.ReviewDetailRequest (+ real policies) | ✅ | test/reviewrelay/reviews/workspace_test.exs |
| table | review_publish_attempts | ReviewRelay.Reviews.ReviewPublishAttempt (+ real policies) | ✅ | test/reviewrelay/reviews/stores_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| component | src/components/reviews/ReviewComposer.tsx | ReviewsLive.Show composer | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/reviews/ComposerLoadButton.tsx | JS.dispatch "composer:load" + ComposerText hook | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewAiDrafts.tsx | ReviewsLive.Show (start_async + PubSub reload of open sessions) | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBulkSelection.tsx | BulkPageToggle/BulkBar hooks + phx-submit "bulk" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewClickableRow.tsx | RowLink hook | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/InboxZeroKeys.tsx | InboxZeroKeys hook | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/MentionTextarea.tsx | MentionTextarea hook | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewWorkspaceHeader.tsx | ReviewComponents.workspace_header/1 | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBits.tsx | ReviewComponents helpers | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| component | src/components/ConfirmSubmitButton.tsx | data-confirm | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-collaboration.ts | ReviewRelay.Reviews.Collaboration | ✅ | test/reviewrelay/reviews/stores_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/reviews/escalations/resolve/route.ts | ReviewsLive.Tools "resolve_escalation" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/operations/page.tsx | ReviewRelayWeb.ReviewsLive.Operations | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/classify/route.ts | ReviewsLive.Tools "classify" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/set/route.ts | ReviewsLive.Tools "set_label" | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/operations/route.ts | ReviewsLive.Operations "operation" → ReviewRelay.Reviews.Tools | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| lib | src/lib/dashboard.ts | ReviewRelay.Reviews.Dashboard | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs |
| page | src/app/settings/google-play/page.tsx | ReviewRelayWeb.SettingsLive.GooglePlay | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| route | src/app/api/offline/sync/route.ts | ReviewRelayWeb.OfflineSyncController | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| lib | src/lib/offline-queue-client.ts | assets/js/hooks/reviews.js (OfflineComposer, IndexedDB "reviewrelay-offline") | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |
| component | OfflineReviewComposer.tsx + offline queue | hook OfflineComposer | ✅ | test/reviewrelay_web/reviews/reviews_live_test.exs, test/reviewrelay/reviews/workspace_test.exs |

**Integration (2026-10-31):** Übersicht komplett wie `page.tsx` (einmalige Weiterleitung nach `/onboarding` über
`ReviewRelay.Onboarding.claim_redirect/3`, `SettingsComponents.setup_card/1`/`setup_strip/1`/`welcome_card/1` + Event
`welcome_dismiss`, Konfigurationshinweise aus `ReviewRelay.Settings.ConfigStatus.warnings/2`, `backup_button/1` mit
Step-up); Labels über `ReviewRelay.AI.Labels`; Rückübersetzung/Review-Übersetzung über `ReviewRelay.AI.Drafts.backtranslate_draft/3`
bzw. `translate_review_to/3` (gespeichert wie `translateReviewTo`); Eskalation immer über `Escalations.create/6`;
Quality Gate: Brand-Regeln über `ReviewRelay.AI.BrandRules.violations/3`/`context/2`, Kontexttexte aus
`ReviewRelay.Intelligence.Context.for_app/3` und `ReviewRelay.AI.VocContext.for_review/2`, Review-Text und Kandidat mit
`ReviewRelay.AI.Privacy.redact_text/2` geschwärzt (wie `redactForAi`); ähnliche Reviews/Antwortbeispiele/Reviewer-Verlauf
über `ReviewRelay.Intelligence.Analytics.similar_reviews/4`, `ReviewRelay.AI.ResponseMemory.similar_published_responses/4` und
`ReviewRelay.Insights.Advanced.reviewer_journey/2` (`ReviewRelay.Reviews.Similarity` entfernt). `ReviewsLive.NotFound` heißt
`NotFoundError`. Alle Wünsche dieses Abschnitts sind erledigt (1: `test_helper.exs` wärmt die Migrationen vor).

**Umsetzung / Abweichungen (Reviews):**

* Lesen immer mit dem Actor (`ReviewRelay.Tenancy.opts/1`): die Policies filtern nach App-Zugriff vor LIMIT/COUNT
  (Review/App/ReleaseNote: `AccessibleApp`, alle Review-Kindtabellen: `ReviewRelay.Reviews.Checks.AccessibleReview`,
  Verbindungen: nur Admins, Vorlagen: lesen Mitglieder/schreiben Admins, gespeicherte Ansichten: nur eigene Zeilen).
  Schreibende Fachfunktionen prüfen Rolle/Zuweisung wie die TS-Routen und schreiben danach als System
  (optimistisches Locking über `ReviewRelay.Reviews.Records.claim_version/4` = atomarer `bulk_update` mit Filter auf
  `edit_version`).
* Verträge anderer Bereiche werden über `ReviewRelay.Reviews.Deps` (Laufzeit-Auflösung) aufgerufen, damit Tests sie
  ersetzen können und der Code gegen die dokumentierten Rückgabewerte geschrieben ist.
* Texte: `ReviewRelayWeb.ReviewComponents.tx/2,3` (Makro → `dgettext("reviews", en)`, Deutsch steht daneben) und `txc/4`
  (mit Kontext); `reviews.po` wird aus diesen Aufrufen erzeugt.
* Offline-Queue: online laufen Entwurf/Notiz über LiveView-Events (gleiche Prüfungen/Audit wie die TS-Routen); nur
  offline werden sie in IndexedDB `reviewrelay-offline` vorgemerkt und beim Wiederverbinden über `POST /api/offline/sync`
  synchronisiert.
* .p8-Upload: die Datei wird im Browser gelesen (≤ 64 KB, `.p8`, Hook `P8File`) und als Schlüsseltext gesendet; der
  Server prüft PEM-Marker und Größe wie bisher (keine LiveView-Uploads, keine Dateien auf dem Server).
* Support-Link: wird einmalig in der Seite angezeigt statt als eigene no-store-HTML-Antwort (nie in der URL).
* Ähnliche Reviews, Antwortbeispiele und Reviewer-Verlauf kommen von den Eigentümern (Intelligence, AI, Insights);
  Brand-Regeln über `ReviewRelay.AI.BrandRules` (siehe Integration oben).
* Google-Play-Token-Cache: `:persistent_term` je Mandant+Verbindung mit Fingerprint des verschlüsselten Credentials
  (nur ~1 Schreibzugriff pro Stunde und Verbindung; 401 verwirft den Eintrag).
* Google-Play-Reviews werden wie in der TS-App nicht an Telegram gemeldet (`notify_new_review` nur für neue
  App-Store-Reviews und abgelaufene Snoozes); die In-App-Benachrichtigungen erzeugt der Delivery-Pass.

**Wünsche an das Fundament (Reviews):**

1. `test/test_helper.exs` / `ReviewRelay.TestTenants.ensure!/0`: vor dem Anlegen der Testmandanten den
   `AshPostgres.MigrationCompileCache` mit langem Timeout vorwärmen (der 5-s-Agent-Call läuft auf ausgelasteten
   Maschinen ab) und einen halb angelegten Mandanten (Exit statt Exception in `ReviewRelay.Tenants.create/2`) wieder
   entfernen. Ich habe meine Testdatenbank mit einem Skript vorbereitet, das genau das tut.
2. `ReviewRelay.AI.Drafts.backtranslate_draft(tenant_id, draft, target_language)` als Vertrag (Tools-Tab „Rückübersetzen“
   ruft ihn auf, solange er fehlt, erscheint „Die Rückübersetzung ist derzeit nicht verfügbar.“).
3. `ReviewRelay.Notifications.Escalations.create/6` mit Optionen `send_support_email:`/`create_github_issue:` (Formular der
   Übergabe); Rückgabe-Map mit `support_email_sent_at`, `github_issue_number`, `delivery_errors`. Bis dahin wird
   `create/5` ohne diese Optionen aufgerufen.
4. Brand-Regeln als Vertrag des AI-Bereichs (`ReviewRelay.AI.Brand.violations/3`, `context/2`) und ähnliche Reviews /
   Antwort-Gedächtnis / Reviewer-Verlauf als Verträge von Intelligence/Insights, damit Reviews diese Daten nicht selbst
   liest bzw. nachbaut.
5. Onboarding-/Dashboard-Verträge von Settings bzw. Auth für die Übersicht: `ReviewRelay.Onboarding.dashboard(actor)`
   (Weiterleitung, SetupCard/SetupStrip, WelcomeCard), Konfigurationshinweise (`configurationWarnings`) und eine
   Backup-Download-Komponente.
6. `ReviewRelay.Intelligence.Context.for_app/2`: Form von `guardrails` festlegen (erwartet wird eine Map/Struct mit
   `refund_promises`, `guarantee_promises`, `liability_admissions`, `medical_claims`, `custom_rules`).
7. `credo --strict` meldet im Fundament-Stand `lib/reviewrelay/auth/step_up.ex:12` und `lib/reviewrelay/notifications/core.ex:9`
   („More than 3 quotes … use a sigil“); bitte dort beheben, sonst ist `credo --strict` in keinem Bereich grün.
<!-- end:Reviews -->

### Notifications

<!-- section:Notifications – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/telegram-access.ts | ReviewRelay.Telegram.Access (+ ReviewRelay.Telegram.Authorization für die Telegram-Teile von review-collaboration.ts) | ✅ | test/reviewrelay/telegram/access_test.exs |
| page | src/app/approvals/page.tsx | ReviewRelayWeb.ApprovalsLive.Index | ✅ | test/reviewrelay_web/notifications/admin_pages_test.exs |
| page | src/app/notification-settings/page.tsx | ReviewRelayWeb.NotificationsLive.Settings | ✅ | test/reviewrelay_web/notifications/settings_live_test.exs, test/reviewrelay/notifications/personal_settings_test.exs |
| page | src/app/notifications/page.tsx | ReviewRelayWeb.NotificationsLive.Index | ✅ | test/reviewrelay_web/notifications/inbox_live_test.exs, test/reviewrelay/notifications/core_test.exs |
| page | src/app/settings/delivery/page.tsx | ReviewRelayWeb.SettingsLive.Delivery | ✅ | test/reviewrelay_web/notifications/admin_pages_test.exs, test/reviewrelay/notifications/smtp_settings_test.exs, test/reviewrelay/notifications/delivery_test.exs |
| page | src/app/telegram/page.tsx | ReviewRelayWeb.SettingsLive.Telegram (`/telegram` Liste, `/telegram/bots/:id`, `/telegram/targets/:id` Unterseiten; + ReviewRelay.Telegram.Admin) | ✅ | test/reviewrelay_web/notifications/admin_pages_test.exs, test/reviewrelay/notifications/telegram_admin_test.exs |
| route | src/app/api/collaboration/action/route.ts | ReviewRelayWeb.CollaborationController :confirm (GET) / :perform (POST) | ✅ | test/reviewrelay_web/notifications/collaboration_controller_test.exs, test/reviewrelay/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/[channelId]/route.ts | ReviewRelayWeb.CollaborationController :slack | ✅ | test/reviewrelay_web/notifications/collaboration_controller_test.exs, test/reviewrelay/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/route.ts | CollaborationController :slack_missing_channel | ✅ | test/reviewrelay_web/notifications/collaboration_controller_test.exs |
| route | src/app/api/notifications/preferences/route.ts | NotificationsLive.Settings "save" → ReviewRelay.Notifications.PersonalSettings.save/3 | ✅ | test/reviewrelay/notifications/personal_settings_test.exs, test/reviewrelay_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/read/route.ts | NotificationsLive.Index "mark_read" → ReviewRelay.Notifications.Inbox.mark_read/2 | ✅ | test/reviewrelay_web/notifications/inbox_live_test.exs, test/reviewrelay/notifications/core_test.exs, test/reviewrelay/notifications/policies_test.exs |
| route | src/app/api/notifications/retry-delivery/route.ts | NotificationsLive.Index "retry" (push/telegram) → Inbox.retry/3 | ✅ | test/reviewrelay_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/retry-email/route.ts | NotificationsLive.Index "retry" (email) → Inbox.retry/3 | ✅ | test/reviewrelay_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/smtp/route.ts | SettingsLive.Delivery "save_smtp" → ReviewRelay.Notifications.SmtpSettings.save/2 | ✅ | test/reviewrelay/notifications/smtp_settings_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-email/route.ts | SettingsLive.Delivery "test_email" → SmtpSettings.test_email/2 (DebugLive des Server-Bereichs kann dieselbe Funktion nutzen) | ✅ | test/reviewrelay/notifications/smtp_settings_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-push/route.ts | NotificationsLive.Settings "test_push" → PersonalSettings.test_push/1 | ✅ | test/reviewrelay/notifications/personal_settings_test.exs, test/reviewrelay_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/web-push/route.ts | SettingsLive.Delivery "generate_vapid"/"toggle_push" → ReviewRelay.Notifications.WebPush.generate/2, set_enabled/2 | ✅ | test/reviewrelay/notifications/delivery_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/push/subscribe/route.ts | ReviewRelayWeb.PushController :subscribe | ✅ | test/reviewrelay_web/notifications/push_controller_test.exs, test/reviewrelay/notifications/security_test.exs |
| route | src/app/api/push/unsubscribe/route.ts | PushController :unsubscribe | ✅ | test/reviewrelay_web/notifications/push_controller_test.exs |
| route | src/app/api/telegram/bots/create/route.ts | SettingsLive.Telegram "create_bot" → ReviewRelay.Telegram.Admin | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/delete/route.ts | SettingsLive.Telegram "delete_bot" | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/update/route.ts | SettingsLive.Telegram "update_bot" | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/create/route.ts | SettingsLive.Telegram "create_target" | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/delete/route.ts | SettingsLive.Telegram "delete_target" | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/update/route.ts | SettingsLive.Telegram "update_target" | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay_web/notifications/admin_pages_test.exs |
| lib | src/lib/approval-policies.ts | ReviewRelay.Notifications.ApprovalPolicies (`decide/4`, `save/2`, `delete/2`; Ash-Aktionen ApprovalPolicy :save/:edit/:remove) | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| lib | src/lib/collaboration.ts | ReviewRelay.Notifications.Collaboration (Ash-Aktionen CollaborationChannel :save/:edit/:remove, CollaborationUserLink :link/:remove) | ✅ | test/reviewrelay/notifications/collaboration_test.exs, test/reviewrelay_web/notifications/collaboration_controller_test.exs |
| lib | src/lib/draft-notifications.ts | ReviewRelay.Notifications.DraftReady | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| lib | src/lib/email.ts | ReviewRelay.Notifications.Mailer | ✅ | test/reviewrelay/notifications/security_test.exs, test/reviewrelay/notifications/delivery_test.exs |
| lib | src/lib/escalations.ts | ReviewRelay.Notifications.Escalations | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| lib | src/lib/notifications.ts | ReviewRelay.Notifications.Core, Preferences, Inbox, ReviewAlerts (neue Reviews, SLA), EmailDelivery (E-Mail, Digest), LocalTime | ✅ | test/reviewrelay/notifications/core_test.exs, test/reviewrelay/notifications/delivery_test.exs, test/reviewrelay/notifications/workflow_test.exs |
| lib | src/lib/telegram-approval.ts | ReviewRelay.Telegram.Approval | ✅ | test/reviewrelay/telegram/handler_test.exs |
| lib | src/lib/telegram-notifications.ts | ReviewRelay.Notifications.TelegramDelivery | ✅ | test/reviewrelay/notifications/delivery_test.exs |
| lib | src/lib/telegram.ts | ReviewRelay.Telegram.API | ✅ | test/reviewrelay/telegram/review_messages_test.exs, test/reviewrelay/telegram/handler_test.exs |
| lib | src/lib/trend-notifications.ts | ReviewRelay.Notifications.TrendAlerts | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| lib | src/lib/web-push.ts | ReviewRelay.Notifications.WebPush (RFC 8291 aes128gcm + RFC 8292 VAPID) | ✅ | test/reviewrelay/notifications/security_test.exs, test/reviewrelay/notifications/delivery_test.exs |
| lib | src/lib/webhooks.ts | ReviewRelay.Notifications.Webhooks (Ash-Aktionen WebhookEndpoint :save/:edit/:remove) | ✅ | test/reviewrelay/notifications/webhooks_test.exs, test/reviewrelay/notifications/security_test.exs |
| lib | src/lib/review-service.ts (Telegram: processTelegramUpdate, Menüs, Entwürfe, notifyReview) | ReviewRelay.Telegram.Handler, HandlerMenus, HandlerDrafts, ReviewMessages, Debug | ✅ | test/reviewrelay/telegram/handler_test.exs, test/reviewrelay/telegram/review_messages_test.exs |
| lib | src/lib/v7-governance.ts (processCollaborationNotifications) | Collaboration.process_notifications/2 über `Delivery.run_collaboration/1` | ✅ | test/reviewrelay/notifications/collaboration_test.exs |
| worker | src/worker.ts runDelivery / runTelegramLoop / ensureTelegramLoops | `ReviewRelay.Notifications.Delivery.run_tenant/1`, `ReviewRelay.Telegram.Poller` (GenServer je Bot), `ReviewRelay.Telegram.Bots.reconcile/1` | ✅ | test/reviewrelay/notifications/delivery_test.exs, test/reviewrelay/telegram/poller_test.exs |
| table | telegram_bots | ReviewRelay.Notifications.TelegramBot (:register/:edit/:remove, Admin) | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs, test/reviewrelay/notifications/policies_test.exs |
| table | telegram_targets | ReviewRelay.Notifications.TelegramTarget (:register/:edit/:remove, Admin) | ✅ | test/reviewrelay/notifications/telegram_admin_test.exs |
| table | notification_preferences | ReviewRelay.Notifications.NotificationPreference (:save_own, nur eigene Zeile) | ✅ | test/reviewrelay/notifications/policies_test.exs, test/reviewrelay/notifications/personal_settings_test.exs |
| table | notification_channel_preferences | ReviewRelay.Notifications.NotificationChannelPreference (:set, nur eigene Zeile) | ✅ | test/reviewrelay/notifications/schema_test.exs, test/reviewrelay/notifications/core_test.exs |
| table | smtp_settings | ReviewRelay.Notifications.SmtpSetting (:save/:edit, Admin) | ✅ | test/reviewrelay/notifications/smtp_settings_test.exs, test/reviewrelay/notifications/policies_test.exs |
| table | web_push_settings | ReviewRelay.Notifications.WebPushSetting (:save/:edit, Admin) | ✅ | test/reviewrelay/notifications/delivery_test.exs |
| table | push_subscriptions | ReviewRelay.Notifications.PushSubscription (:subscribe/:unsubscribe, nur eigene Zeile) | ✅ | test/reviewrelay/notifications/policies_test.exs, test/reviewrelay_web/notifications/push_controller_test.exs |
| table | notifications | ReviewRelay.Notifications.Notification (:mark_read/:requeue, nur eigene Zeile; Erzeugen nur System) | ✅ | test/reviewrelay/notifications/policies_test.exs, test/reviewrelay/notifications/core_test.exs |
| table | review_escalations | ReviewRelay.Notifications.ReviewEscalation (:open/:resolve, Editor+) | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| table | trend_alert_state | ReviewRelay.Notifications.TrendAlertState (lesen Admin, schreiben System) | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| table | webhook_endpoints | ReviewRelay.Notifications.WebhookEndpoint (:save/:edit/:remove, Admin, auditiert) | ✅ | test/reviewrelay/notifications/webhooks_test.exs |
| table | webhook_deliveries | ReviewRelay.Notifications.WebhookDelivery (lesen Admin, schreiben System) | ✅ | test/reviewrelay/notifications/webhooks_test.exs, test/reviewrelay/notifications/policies_test.exs |
| table | approval_policies | ReviewRelay.Notifications.ApprovalPolicy (:save/:edit/:remove, Admin, auditiert) | ✅ | test/reviewrelay/notifications/workflow_test.exs |
| table | collaboration_channels | ReviewRelay.Notifications.CollaborationChannel (:save/:edit/:remove, Admin) | ✅ | test/reviewrelay/notifications/collaboration_test.exs, test/reviewrelay/notifications/schema_test.exs |
| table | collaboration_actions | ReviewRelay.Notifications.CollaborationAction (lesen Admin, schreiben System) | ✅ | test/reviewrelay/notifications/collaboration_test.exs |
| table | collaboration_user_links | ReviewRelay.Notifications.CollaborationUserLink (:link/:remove, Admin) | ✅ | test/reviewrelay/notifications/collaboration_test.exs, test/reviewrelay/notifications/schema_test.exs |
| component | src/components/PushControls.tsx | JS-Hook PushControls (assets/js/hooks/notifications.js) + PushController | ✅ | test/reviewrelay_web/notifications/push_controller_test.exs, test/reviewrelay_web/notifications/settings_live_test.exs |
| component | src/components/NotificationMatrix.tsx | `<.notification_matrix>` + JS-Hook NotificationMatrix | ✅ | test/reviewrelay_web/notifications/settings_live_test.exs |
| component | public/sw.js (push, notificationclick) | priv/static/sw.js (Fundament-Kopie; Payload `{title, body, url, tag: "reviewrelay-<id>"}` passt) | ✅ | test/reviewrelay/notifications/security_test.exs |
| component | src/app/notification-settings/AccountEmailField.tsx | NotificationsLive.Settings (phx-change) | ✅ | test/reviewrelay_web/notifications/settings_live_test.exs |
| component | src/components/Nav.tsx unread badge | `ReviewRelay.Notifications.Inbox.unread_count/1` (+ PubSub-Topic `Inbox.topic/2`) | ✅ | test/reviewrelay/notifications/core_test.exs |
| route | src/app/api/push/public-key/route.ts | ReviewRelayWeb.PushController :public_key | ✅ | test/reviewrelay_web/notifications/push_controller_test.exs |

Port der Prüfungen aus `src/scripts/*-test.ts` (Testname nennt den TS-Fall): security-test.ts (SMTP-Pinning + requireTLS,
SMTP-Host/Port-Guards, Push-Endpoint-SSRF, gepinnter/zeitbegrenzter Push, zweisprachiger Webhook-URL-Fehler) →
`security_test.exs`, `smtp_settings_test.exs`, `push_controller_test.exs`; review-regression-test.ts (Collaboration-Token
claim/release/replay, Bulk-Zuweisung benachrichtigt, Notification-Index-Guards) → `collaboration_test.exs`,
`workflow_test.exs`, `schema_test.exs`; db-test.ts (CHECK der Kanal-Präferenzen, Collaboration-FK) → `schema_test.exs`;
web-security-test.ts (Slack-Callback ohne CSRF/Origin/Session) → `collaboration_controller_test.exs`. Die übrigen
genannten Regression-Fälle (draftStaleReason, Severity-SLA, Onboarding-Schritt) gehören Reviews, Intelligence und Settings.

**Schnittstellen dieses Bereichs** (Signaturen unverändert): `Core.notify_user/4`, `notify_mentions/4`,
`notify_assignment/4`, `notify_approval_required/4`, `notify_draft_ready/3` (geben `:ok` zurück; `Core.create/4` und
`Core.mention_ids/4` liefern die erzeugten IDs, `Core.notify_publish_error/3` für den Store-Publish-Fehler),
`ApprovalPolicies.decide/4`, `Escalations.create/5` (optional 6. Argument `send_support_email:`, `create_github_issue:`)
und `resolve/3`, `Inbox.unread_count/1`, `Delivery.run_tenant/1`, `notify_new_review/2` (`:ok` oder
`{:error, %UserError{}}`; der Poller setzt dann `reviews.error`), `run_collaboration/1`, `run_trend_alerts/1`,
`Telegram.Bots.reconcile/1`. Für andere Bereiche zusätzlich: `Webhooks.save_endpoint/2`, `delete_endpoint/2`,
`emit/4`, `ApprovalPolicies.save/2`, `delete/2`, `list/1`, `Collaboration.save_channel/2`, `link_user/4`,
`list_channels/1`, `send_review/2`, `Telegram.API.send_message/5` (Debug-Seite). Die Ash-Aktionen validieren selbst
(URL-Guard, Verschlüsselung, Audit) und liefern Fehler als `ReviewRelay.Notifications.InvalidInput` (zweisprachig,
`InvalidInput.user_error/1`).

**Entscheidungen und Abweichungen**

1. Zeitzonen (Ruhezeiten, Digest-Stunde) rechnet PostgreSQL (`AT TIME ZONE`, gültige Namen aus `pg_timezone_names`),
   weil das Projekt keine Elixir-Zeitzonendatenbank hat (`ReviewRelay.Notifications.LocalTime`). Unbekannte Zone →
   Europe/Vienna wie in der TS-App.
2. Web Push: Verschlüsselung (RFC 8291, `aes128gcm`) und VAPID-JWT (ES256 über JOSE) sind selbst implementiert.
   `web_push_elixir` kann nur das veraltete `aesgcm` und liest die VAPID-Schlüssel aus globaler Konfiguration (pro
   Mandant unbrauchbar); es wird nicht verwendet. Versand über `ExternalHTTP.request(..., mode: :public)`.
3. SMTP: gen_smtp begrenzt nur den Verbindungsaufbau (10 s); Greeting/Socket (10 s/20 s in Node) werden durch eine
   Gesamtfrist von 40 s pro SMTP-Vorgang ersetzt. STARTTLS ist ohne implizites TLS Pflicht (`tls: :always`), TLS prüft
   Zertifikat und Hostname (SNI) gegen den Hostnamen, verbunden wird mit der geprüften IP.
4. Texte mit „ReviewRelay“ heißen „ReviewRelay“ (E-Mail-Betreff `[ReviewRelay] …`, Telegram-Befehle, Push-Tag `reviewrelay-<id>`,
   Webhook-Header `X-ReviewRelay-Event|Signature|Delivery`, `User-Agent: ReviewRelay-Webhooks/1`).
5. Generische `create`/`update`-Aktionen der Notification-Ressourcen sind nur für den System-Actor; Benutzer und
   Admins schreiben nur über die benannten Aktionen mit Policies (eigene Zeile bzw. Admin).
6. Ein fehlschlagender Schritt des Zustelldurchlaufs wird geloggt, die folgenden Schritte laufen weiter (TS brach den
   ganzen Durchlauf ab).
7. Aufrufe von Schnittstellen anderer Bereiche laufen über `ReviewRelay.Notifications.Ext.call/3` (verhindert
   Typprüfer-Warnungen gegen die Stubs; Tests ersetzen Module mit `Ext.put_override/2`).
8. `localizeIntelText` (Übersetzung gespeicherter deutscher Intelligence-Texte beim Anzeigen) gehört Intelligence und
   ist noch nicht portiert; der Posteingang zeigt Titel/Text so, wie sie gespeichert sind.
9. Freigabe auf `/approvals` ruft `ReviewRelay.Reviews.Publishing.publish_draft/5` direkt und zeigt das Ergebnis als Flash
   (TS lief über die Web-Publish-Route).
10. Der Telegram-Poller ist ein GenServer pro `{tenant, bot}` (Registry-Key `{:telegram_poller, tenant_id, bot_id}`),
    `getUpdates` mit Timeout 30 s (HTTP-Frist 45 s), Offset vor der Verarbeitung gespeichert, Retry 5 s; er beendet
    sich selbst, sobald Mandant oder Bot deaktiviert ist. `debug:ai` nutzt einen eigenen kurzen Prompt über
    `ReviewRelay.AI.OpenAI.respond/4` (der Standard-Systemprompt liegt im AI-Bereich).

**Wünsche an das Fundament**

1. Navigation: das Unread-Badge aktualisiert sich erst bei der nächsten Navigation. Bitte in `ReviewRelayWeb.LiveHooks`
   (oder Nav) für Tenant-Benutzer `ReviewRelay.Notifications.Inbox.subscribe(tenant_id, user_id)` abonnieren und bei der
   Nachricht `:notifications_changed` die Nav-Zähler neu berechnen (z. B. Assign `nav_counts`, das `Nav.tenant_nav`
   liest). Der Bereich sendet die Nachricht bei jeder neuen Benachrichtigung und beim Als-gelesen-Markieren.
2. `mix credo --strict` meldet zwei Fundament-Stubs (in jeder Arbeitskopie): `lib/reviewrelay/auth/step_up.ex:12` und
   `lib/reviewrelay/reviews/quality_gate.ex:9` („More than 3 quotes found inside string literal“). Bitte die `@doc`-Strings
   als `~S|…|` schreiben (oder die Eigentümer Auth/Reviews beim Ersetzen der Stubs).
3. Integration (Phase 3): `ReviewRelay.Workers.Scheduler` muss `Delivery.run_tenant/1` alle 15 s, `Delivery.run_collaboration/1`
   alle 5 min und `Delivery.run_trend_alerts/1` im 60-s-Verarbeitungsdurchlauf aufrufen sowie
   `ReviewRelay.Telegram.Bots.reconcile(enabled_tenant_ids)` alle 10 s (Discovery wie `TELEGRAM_DISCOVERY_MS`).
4. Optional: eine Elixir-Zeitzonendatenbank (`{:tz, "~> 0.28"}` + `config :elixir, :time_zone_database, Tz.TimeZoneDatabase`)
   würde die DB-Abfrage in `LocalTime` ersetzen; nicht nötig.

**Integration (2026-10-31):** Auth, Insights und Intelligence schreiben Webhooks, Kanäle, Benutzer-Zuordnungen und
Freigaberegeln nur noch über `Webhooks`, `Collaboration` und `ApprovalPolicies` (benannte Aktionen). Neu:
`ReviewRelay.Telegram.Debug.send_test/2` (Telegram-Test der Debug-Seite). Wünsche 1 (Live-Badge über `ReviewRelayWeb.LiveHooks`),
2 und 3 (`ReviewRelay.Workers.Scheduler`/`Processing`/`Delivery`) erledigt; 4 (Zeitzonendatenbank) bleibt optional.
`NotificationsLive.Index` abonniert nicht mehr selbst, sondern lässt sich die Nachricht vom Hook weiterreichen.
<!-- end:Notifications -->

### AI

<!-- section:AI – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/openai/page.tsx | ReviewRelayWeb.AILive.Settings (`/openai`, live session `:tenant_admin`) | ✅ | test/reviewrelay_web/ai/settings_live_test.exs |
| route | src/app/api/labels/create/route.ts | `ReviewRelay.AI.Labels.create/2` → Action `ReviewLabel :create` (TemplatesLive.Index "label_create" ruft sie auf) | ✅ | test/reviewrelay/ai/labels_test.exs, test/reviewrelay/ai/policies_test.exs |
| route | src/app/api/labels/update/route.ts | `ReviewRelay.AI.Labels.update/2` → Action `ReviewLabel :update` (TemplatesLive.Index "label_update") | ✅ | test/reviewrelay/ai/labels_test.exs |
| route | src/app/api/openai/save/route.ts | AILive.Settings "save_openai" → `ReviewRelay.AI.Settings.save_openai/2` (auch für OnboardingLive) | ✅ | test/reviewrelay/ai/processing_test.exs, test/reviewrelay_web/ai/settings_live_test.exs |
| route | src/app/api/platform/route.ts (privacy_save, ai_price_save, style_decide) | AILive.Settings "privacy_save" / "ai_price_save" / "style_decide" | ✅ | test/reviewrelay_web/ai/settings_live_test.exs, test/reviewrelay/ai/privacy_test.exs, test/reviewrelay/ai/style_learning_test.exs |
| route | src/app/api/operations/route.ts (brand_save, brand_delete) | AILive.Settings "brand_save" / "brand_delete" → `ReviewRelay.AI.BrandRules` | ✅ | test/reviewrelay/ai/brand_rules_test.exs, test/reviewrelay_web/ai/settings_live_test.exs |
| route | src/app/api/debug/openai/route.ts | `ReviewRelay.AI.OpenAI.test_connection/2`, `test_connection_feedback/2`, `transcribe/3` (SettingsLive.Debug ruft sie auf) | ✅ | test/reviewrelay/ai/openai_test.exs |
| lib | src/lib/ai-budget.ts | ReviewRelay.AI.Budget | ✅ | test/reviewrelay/ai/budget_test.exs |
| lib | src/lib/ai-privacy.ts | ReviewRelay.AI.Privacy | ✅ | test/reviewrelay/ai/privacy_test.exs |
| lib | src/lib/ai-usage.ts | ReviewRelay.AI.Usage | ✅ | test/reviewrelay/ai/budget_test.exs, test/reviewrelay/ai/policies_test.exs |
| lib | src/lib/brand-rules.ts | ReviewRelay.AI.BrandRules | ✅ | test/reviewrelay/ai/brand_rules_test.exs |
| lib | src/lib/draft-explanations.ts | ReviewRelay.AI.DraftExplanations | ✅ | test/reviewrelay/ai/brand_rules_test.exs, test/reviewrelay/ai/drafts_test.exs |
| lib | src/lib/openai-models.ts | ReviewRelay.AI.Models | ✅ | test/reviewrelay/ai/budget_test.exs, test/reviewrelay_web/ai/settings_live_test.exs |
| lib | src/lib/openai.ts | ReviewRelay.AI.OpenAI + ReviewRelay.AI.Drafts | ✅ | test/reviewrelay/ai/openai_test.exs, test/reviewrelay/ai/drafts_test.exs |
| lib | src/lib/response-memory.ts | ReviewRelay.AI.ResponseMemory | ✅ | test/reviewrelay/ai/drafts_test.exs |
| lib | src/lib/review-enrichment.ts | ReviewRelay.AI.Enrichment | ✅ | test/reviewrelay/ai/enrichment_test.exs |
| lib | src/lib/review-labels.ts | ReviewRelay.AI.Classification (+ ReviewRelay.AI.Labels) | ✅ | test/reviewrelay/ai/classification_test.exs |
| lib | src/lib/style-learning.ts | ReviewRelay.AI.StyleLearning | ✅ | test/reviewrelay/ai/style_learning_test.exs |
| lib | src/lib/voc-context.ts | ReviewRelay.AI.VocContext | ✅ | test/reviewrelay/ai/drafts_test.exs |
| lib | src/worker.ts (AI-Schritte), extension-automation.ts (Draft-Erklärungen) | ReviewRelay.AI.Processing.run_tenant/2 | ✅ | test/reviewrelay/ai/processing_test.exs |
| table | openai_settings | ReviewRelay.AI.OpenaiSetting | ✅ | test/reviewrelay/ai/policies_test.exs |
| table | review_labels | ReviewRelay.AI.ReviewLabel | ✅ | test/reviewrelay/ai/labels_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | response_style_suggestions | ReviewRelay.AI.ResponseStyleSuggestion | ✅ | test/reviewrelay/ai/style_learning_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | ai_privacy_settings | ReviewRelay.AI.AIPrivacySetting | ✅ | test/reviewrelay/ai/privacy_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | ai_usage | ReviewRelay.AI.AIUsage | ✅ | test/reviewrelay/ai/budget_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | ai_model_prices | ReviewRelay.AI.AIModelPrice | ✅ | test/reviewrelay/ai/budget_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | review_translations | ReviewRelay.AI.ReviewTranslation | ✅ | test/reviewrelay/ai/enrichment_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | brand_rules | ReviewRelay.AI.BrandRule | ✅ | test/reviewrelay/ai/brand_rules_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | ai_draft_explanations | ReviewRelay.AI.AIDraftExplanation | ✅ | test/reviewrelay/ai/brand_rules_test.exs, test/reviewrelay/ai/policies_test.exs |
| table | review_classification_state | ReviewRelay.AI.ReviewClassificationState | ✅ | test/reviewrelay/ai/classification_test.exs, test/reviewrelay/ai/policies_test.exs |

Portierte TS-Testfälle: review-regression-test.ts „backtranslation queue not starved by de/en drafts“ →
`test/reviewrelay/ai/enrichment_test.exs` („review-regression-test: backtranslation queue …“). Budget und Datenschutzfilter
hatten in der TS-App keine Tests; die Fälle in `budget_test.exs`/`privacy_test.exs` sind aus der TS-Logik abgeleitet.

**Öffentliche Schnittstellen des Bereichs (für andere Bereiche)**

* `ReviewRelay.AI.Drafts`: `generate/3` (`{:ok, %{body, model}}`, Optionen `:instruction`, `:previous_draft`, `:actor`),
  `translate_review/3` (Operation `translation`, nicht gespeichert), `classify/2`, `store_draft_explanation/2`.
* `ReviewRelay.AI.OpenAI`: `respond/4` (`{:ok, %{text, model, usage}}`, `text` getrimmt, evtl. leer – Aufrufer prüfen),
  `configured?/1`, `settings/1`, `default_model/1`, `default_system_prompt/0`, `test_connection/2`,
  `test_connection_feedback/2` (Flash der Debug-Seite), `transcribe/3`. Aufrufer schwärzen Nutzertext vorher mit
  `ReviewRelay.AI.Privacy.redact_text/2` bzw. `redact_parts/2`.
* `ReviewRelay.AI.BrandRules.violations/3` → `[%{type, message (de), message_en, blocking}]` für das Quality Gate;
  `BrandRules.context/2` für Prompts.
* `ReviewRelay.AI.Budget.status/1`, `ReviewRelay.AI.Usage.cost_dashboard/1` (Admin-Actor; für den Team-Report von Insights).
* `ReviewRelay.AI.Enrichment.translate_review_to/3`, `backtranslate_draft/3`, `translations_for_review/2`;
  `ReviewRelay.AI.DraftExplanations.for_draft/2`; `ReviewRelay.AI.ResponseMemory.similar_published_responses/4`;
  `ReviewRelay.AI.Classification.classify_and_store/4`, `reset/2`; `ReviewRelay.AI.Labels.list/1`, `enabled/1`, `create/2`,
  `update/2` (Rückgabe `{:ok, label, %ReviewRelay.AI.Feedback{}}` / `{:error, %UserError{} | %Feedback{}}`;
  `ReviewRelay.AI.Feedback.flash/2` liefert den Flash-Wert `%{message, detail}`).
* `ReviewRelay.AI.Settings.save_openai/2` (auch für die Einrichtungsseite/Onboarding).
* `ReviewRelay.AI.Processing.run_tenant/2`: Anreicherung (8), Auto-Klassifizierung (10), Rückübersetzungen (5),
  Erklärungs-Backfill (100) und bei `clocks[:style_learning]` Stil-Lernen (40).

**Entscheidungen / Abweichungen**

1. Module liegen unter `ReviewRelay.AI.*` (nicht `ReviewRelay.Intelligence.*` wie im Inventar), Seite `ReviewRelayWeb.AILive.Settings`.
2. Policies: Einstellungen, Preise, Nutzung, Datenschutz, Stilvorschläge und Klassifizierungsstatus lesen nur Admins
   (`access_type :strict` → `Forbidden` statt leerer Liste); Labels lesen alle Mitglieder; Markenregeln,
   Übersetzungen und Entwurfserklärungen sind nach zugänglicher App gefiltert (`ReviewRelay.AI.Checks.AccessibleReview`
   für Zeilen mit `review_id`). `ai_usage`, Übersetzungen, Erklärungen und Klassifizierungsstatus schreibt nur das System.
3. Budget-Reservierung unter `ReviewRelay.KeyLock.with_lock("ai-budget:<tenant>")` (pg_advisory_xact_lock) statt
   SQLite `IMMEDIATE`; Fehlermeldungen des Budgets sind jetzt zweisprachig (`UserError`), TS hatte nur Deutsch.
4. OpenAI-HTTP-Fehler werden wie `friendlyError(…, "openai")` auf zweisprachige `UserError` abgebildet (Meldung +
   Hinweis in einem Text); Upstream-Texte werden nie angezeigt. Retry: 1× bei Transportfehlern, 408/409/429/5xx.
5. Datenschutz-Regexe laufen im UTF-8-Modus ohne UCP – identisch zu JavaScript ohne `u`-Flag (`\w`, `\d`, `\b` nur ASCII)
   und ohne zerbrochene Multibyte-Zeichen.
6. `Processing.run_tenant/2` überspringt die OpenAI-Schritte, solange OpenAI nicht eingerichtet ist (TS versuchte es
   jede Minute und markierte Auto-Klassifizierungen dauerhaft als Fehler). Erklärungs-Backfill und Stil-Lernen laufen immer.
7. Zusätzliche Audit-Events für Admin-Aktionen ohne Audit in der TS-App: `operations.brand_rule_deleted`,
   `ai.model_price_saved`. Markenregel-Validierungsfehler sind konkrete zweisprachige Meldungen statt
   `INVALID_RULE_KIND`/`RULE_TEXT_REQUIRED`-Codes.
8. KI-Nutzung von Entwürfen speichert die `user_id` des Actors (TS: immer NULL), damit „nach Benutzer“ im Kostenbericht
   etwas zeigt.
9. Kandidaten-Abfragen der Hintergrundschritte (Anti-Joins über Reviews/Entwürfe/Audit/Übersetzungen) sind
   read-only Ecto-Abfragen im Mandantenschema (`ReviewRelay.AI.Candidates`, nur IDs); alle Schreibzugriffe laufen über Ash.

**Annahmen über andere Bereiche (bitte beim Zusammenführen beachten)**

* `ReviewRelay.Intelligence.Context.for_app/2` liefert `known_issues` als Maps mit `title, description, status, severity,
  affected_versions, fixed_version, response_guidance, app_id` und `shared: true` für über `known_issue_app_links`
  verknüpfte Issues (sortiert investigating → in_progress → fixed, dann `updated_at` absteigend), `outage` als
  `%{title, guidance, sla_hours}` und `guardrails` mit den Spalten von `policy_guardrails`. Daraus baut
  `ReviewRelay.AI.VocContext` das Known-Issue-Register (eigene App) und die „Shared known issues“.
* `ReviewRelay.Reviews.Review` behält eine Update-Aktion `:update`, die `spam_state, spam_score, spam_reason,
  detected_language` akzeptiert; `ReviewLabelAssignment :create` akzeptiert `review_id, label_id, source,
  created_by_user_id`. Gelesen werden (System-Actor) `Review`, `App`, `ReviewDraft`, `ReleaseNote`, `KnownIssue(Review)`,
  `AppMetadataExpectation`, `Insights.ReviewInsight`, `Insights.KnowledgeFact`, `Public.ReviewTelemetryCorrelation`,
  `Public.TelemetrySignal`, `Settings.ServiceStatusIntegration/Event` über ihre primäre Read-Aktion.

**Wünsche an das Fundament**

1. `ReviewRelay.UserError` um ein optionales Detail (`detail_de`/`detail_en`) erweitern, wie `UserError(text, detailText)`
   der TS-App; bis dahin nutzt der Bereich `ReviewRelay.AI.Feedback` (Meldung + Detail) und `Feedback.flash/2`.
2. In `config/test.exs` `config :reviewrelay, openai_retry_backoff_ms: 0` setzen (der Bereich liest den Wert mit Default
   500 ms; die Tests setzen ihn derzeit selbst per `Application.put_env`).
3. Optional: Index für Reservierungsabfragen auf `ai_usage` (`CREATE INDEX ai_usage_reservation_idx ON ai_usage
   (created_at) WHERE operation LIKE '\_\_budget\_reservation\_\_:%'`), weil jede KI-Anfrage die Reservierungen summiert.
4. `mix credo --strict` meldet drei vorbestehende Hinweise in Stub-Dateien anderer Bereiche
   (`lib/reviewrelay/notifications/core.ex:9`, `lib/reviewrelay/reviews/quality_gate.ex:9`, `lib/reviewrelay/auth/step_up.ex:12`,
   „More than 3 quotes … sigil“); die Eigentümer ersetzen diese Dateien ohnehin.

**Integration (2026-10-31):** neue Verträge `ReviewRelay.AI.Drafts.translate_review_to/3` und `backtranslate_draft/3`
(gespeicherte Übersetzungen aus `ReviewRelay.AI.Enrichment`, vom Tools-Tab der Reviews genutzt). `ReviewRelay.AI.VocContext`
liest jetzt auch `shared_known_issues` aus `Intelligence.Context.for_app/3` (verknüpfte Issues fehlten vorher im Prompt).
Das Quality Gate nutzt `BrandRules.violations/3`/`context/2` und `VocContext.for_review/2`; die Einrichtungsseite
ruft `Settings.save_openai/2`, die Debug-Seite `OpenAI.test_connection/2` und `transcribe/3`, `/analytics` den
Kostenbericht `Usage.cost_dashboard/1`. Wünsche: 2 und 4 erledigt; 1 (Detail im `UserError`) und 3 (Index, Schemaänderung)
sind Entscheidungen des Fundaments.
<!-- end:AI -->

### Intelligence

<!-- section:Intelligence – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kürzel): **RT** `test/reviewrelay/intelligence/regression_test.exs` (Port der Intelligence-Fälle aus
`review-regression-test.ts`), **PI** `test/reviewrelay/intelligence/product_intelligence_test.exs`, **AT**
`test/reviewrelay/intelligence/automation_test.exs`, **PT** `test/reviewrelay/intelligence/policies_test.exs`, **IL**
`test/reviewrelay_web/intelligence/intelligence_live_test.exs`, **AL** `test/reviewrelay_web/intelligence/automation_live_test.exs`,
**FL** `test/reviewrelay_web/intelligence/feedback_live_test.exs`, **LB** `test/reviewrelay_web/intelligence/audit_labels_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/abuse-detection.ts | ReviewRelay.Intelligence.AbuseDetection | ✅ | RT (dismissed signal), IL |
| table | abuse_signals | ReviewRelay.Intelligence.AbuseSignal | ✅ | RT, IL |
| page | src/app/intelligence/advanced/page.tsx | ReviewRelayWeb.IntelligenceRedirectController.advanced (TAB_TARGETS, Referer) | ✅ | IL (legacy redirects) |
| page | src/app/intelligence/automation/page.tsx | ReviewRelayWeb.IntelligenceLive.Automation | ✅ | AL |
| page | src/app/intelligence/incidents/[id]/page.tsx | ReviewRelayWeb.IntelligenceLive.IncidentShow | ✅ | IL |
| page | src/app/intelligence/page.tsx | ReviewRelayWeb.IntelligenceLive.Index (+ IndexData, IntelligenceTabs) | ✅ | IL |
| page | src/app/operations/page.tsx | IntelligenceRedirectController.operations (308 → /intelligence?tab=status) | ✅ | IL |
| page | src/app/platform/page.tsx | IntelligenceRedirectController.platform (308 → /settings) | ✅ | IL |
| page | src/app/insights/page.tsx | IntelligenceRedirectController.insights (308 → /analytics?tab=reports) – laut Auftrag in routes/intelligence.ex, die Insights-Zeile dazu entfällt | ✅ | IL |
| page | src/app/feedback/page.tsx | ReviewRelayWeb.FeedbackLive.Index | ✅ | FL |
| route | src/app/api/intelligence/advanced/route.ts | ReviewRelayWeb.IntelligenceLive.Actions (endpoint "advanced") | ✅ | IL, AL, FL |
| route | src/app/api/intelligence/automation/route.ts | Actions (endpoint "automation") | ✅ | AL, FL |
| route | src/app/api/intelligence/route.ts | Actions (endpoint "intelligence") | ✅ | IL |
| route | src/app/api/operations/route.ts | Actions (endpoint "operations": abuse_run, abuse_state, gate_ack, gate_run, status_sync); brand_*/backup/telemetry/issue/status_save gehören AI/Settings | ✅ | IL |
| route | src/app/api/platform/route.ts | Actions (endpoint "platform": approval_save/approval_delete über ReviewRelay.Intelligence.ApprovalRules); übrige Aktionen gehören AI/Insights/Settings/Auth/Notifications | ✅ | AL |
| route | src/app/api/feedback/route.ts | Actions (endpoint "feedback", Rollenprüfung wie TS) | ✅ | FL, PT |
| lib | src/lib/analytics.ts | ReviewRelay.Intelligence.Analytics (detect_trends/2, similar_reviews/4, page_data/4) | ✅ | AT |
| lib | src/lib/intel-i18n.ts | ReviewRelayWeb.IntelI18n (text/2, value/2) | ✅ | RT |
| lib | src/lib/product-intelligence.ts | ReviewRelay.Intelligence.ProductIntelligence (+ GitHub, Apps) | ✅ | PI, RT |
| lib | src/lib/severity-triage.ts | ReviewRelay.Intelligence.SeveritySla | ✅ | RT (Idempotenz) |
| lib | src/lib/text-stopwords.ts | ReviewRelay.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/voc-management.ts | ReviewRelay.Intelligence.VocManagement | ✅ | AT, IL, AL |
| lib | src/lib/feedback-automation.ts | obsolet (Barrel) | ✅ | – |
| lib | src/lib/feedback-hub.ts | ReviewRelay.Intelligence.FeedbackHub | ✅ | RT (Fixture-Poll, GitHub-Cursor/Kommentarbudget), PT |
| lib | src/lib/feedback/feature-requests.ts | ReviewRelay.Intelligence.FeatureRequests | ✅ | AT |
| lib | src/lib/feedback/followups.ts | ReviewRelay.Intelligence.Followups | ✅ | AT |
| lib | src/lib/feedback/rating-uplift.ts | ReviewRelay.Intelligence.RatingUplift | ✅ | AT |
| lib | src/lib/feedback/triage.ts | ReviewRelay.Intelligence.Triage | ✅ | RT (kein Downgrade), AT |
| lib | worker.ts (Intelligence-Schritte) | ReviewRelay.Intelligence.Processing.run_tenant/2 | ✅ | AT |
| lib | (Prompt-/Gate-Kontext) | ReviewRelay.Intelligence.Context.for_app/2,3 | ✅ | AT |
| table | known_issues | ReviewRelay.Intelligence.KnownIssue | ✅ | PI, PT |
| table | incidents | ReviewRelay.Intelligence.Incident | ✅ | PI, PT |
| table | incident_reviews | ReviewRelay.Intelligence.IncidentReview | ✅ | PT |
| table | triage_rules | ReviewRelay.Intelligence.TriageRule | ✅ | AT, PT |
| table | triage_rule_applications | ReviewRelay.Intelligence.TriageRuleApplication | ✅ | AT |
| table | review_triage_state | ReviewRelay.Intelligence.ReviewTriageState | ✅ | RT, PT |
| table | feature_requests | ReviewRelay.Intelligence.FeatureRequest | ✅ | AT |
| table | feature_request_reviews | ReviewRelay.Intelligence.FeatureRequestReview | ✅ | AT |
| table | known_issue_reviews | ReviewRelay.Intelligence.KnownIssueReview | ✅ | AT |
| table | followup_campaigns | ReviewRelay.Intelligence.FollowupCampaign | ✅ | AT |
| table | followup_campaign_reviews | ReviewRelay.Intelligence.FollowupCampaignReview | ✅ | AT |
| table | release_watchlists | ReviewRelay.Intelligence.ReleaseWatchlist | ✅ | AL |
| table | outage_modes | ReviewRelay.Intelligence.OutageMode | ✅ | AT, AL |
| table | competitor_apps | ReviewRelay.Intelligence.CompetitorApp | ✅ | PT, IL |
| table | competitor_reviews | ReviewRelay.Intelligence.CompetitorReview | ✅ | PT |
| table | feature_roadmap_links | ReviewRelay.Intelligence.FeatureRoadmapLink | ✅ | AT |
| table | evidence_packs | ReviewRelay.Intelligence.EvidencePack | ✅ | IL |
| table | product_decisions | ReviewRelay.Intelligence.ProductDecision | ✅ | IL, FL |
| table | known_issue_app_links | ReviewRelay.Intelligence.KnownIssueAppLink | ✅ | AL |
| table | feedback_sources | ReviewRelay.Intelligence.FeedbackSource | ✅ | RT, PT, FL |
| table | feedback_items | ReviewRelay.Intelligence.FeedbackItem | ✅ | RT, PT, FL |
| table | feedback_links | ReviewRelay.Intelligence.FeedbackLink | ✅ | PT |
| table | policy_guardrails | ReviewRelay.Intelligence.PolicyGuardrail | ✅ | AT, AL |
| table | app_metadata_expectations | ReviewRelay.Intelligence.AppMetadataExpectation | ✅ | AL |
| component | src/components/intelligence/IncidentsTab.tsx | ReviewRelayWeb.IntelligenceTabs.incidents_tab/1 | ✅ | IL |
| component | src/components/intelligence/ReleasesTab.tsx | IntelligenceTabs.releases_tab/1 (+ ReviewRelay.Intelligence.ReleaseSignals.canary_scores/1) | ✅ | IL |
| component | src/components/intelligence/SignalsTab.tsx | IntelligenceTabs.signals_tab/1 (+ ReleaseSignals.coverage_by_app/1) | ✅ | IL |
| component | src/components/intelligence/StatusTab.tsx | IntelligenceTabs.status_tab/1 (+ ReviewRelay.Intelligence.StatusSources) | ✅ | IL |
| component | src/components/intelligence/shared.tsx | ReviewRelayWeb.IntelligenceComponents (decision_form, evidence_pack_button, pill, delta, meter, heat_strip, section_head, ix_empty, disclosure) | ✅ | IL |
| component | src/components/insights/event-labels.ts | ReviewRelayWeb.AuditLabels (event_label/2, entity_label/2, event_category/1) | ✅ | LB |
| component | src/components/automation/DetectionSections.tsx | ReviewRelayWeb.AutomationComponents.detection/1 | ✅ | AL |
| component | src/components/automation/ApprovalRules.tsx | AutomationComponents.approval_rules/1 | ✅ | AL |
| component | src/components/automation/LegacyHashRedirect.tsx, insights/LegacyHashRedirect.tsx (Karte für /intelligence) | Hook `LegacyHashRedirect` in assets/js/hooks/intelligence.js | ✅ | – (JS) |
| component | src/components/feedback/FeatureRequests.tsx | ReviewRelayWeb.FeedbackComponents.feature_requests/1 | ✅ | FL |
| component | src/components/feedback/FeedbackInbox.tsx | FeedbackComponents.inbox/1 | ✅ | FL |

**Policies (alle Intelligence-Resources):** System-Actor darf alles; lesen nur Mitglieder des Mandanten (Schema-Vergleich)
und nur Zeilen zugänglicher Apps (`ReviewRelay.Intelligence.Checks.AppAccess`, auch über Beziehungen wie
`incident.app_id`, `review.app_id`, `feedback_item.app_id`). App-lose Zeilen: Triage-Regeln sichtbar für alle,
Feedback/Quellen/Evidenzpakete nur für Nutzer mit Zugriff auf alle Apps. Wettbewerber nur mit Zugriff auf alle Apps
(`Checks.AllApps`). Schreiben: Admin; Ausnahmen wie im TS-Code: `review_triage_state` und `feedback_items` auch Bearbeiter
für zugängliche Apps (`Checks.ChangesetApp`), `product_decisions`/`feedback_links` anlegen ab Bearbeiter.

**Entscheidungen/Abweichungen des Bereichs:**

* Aggregationen (Release-Health, Analytics, Trends, Abdeckung, Uplift, GitHub-Feedback-Sync) laufen als schemalose
  Ecto-Queries im Mandantenschema (`ReviewRelay.Intelligence.Util.all/2`), immer mit expliziter App-Liste aus dem Actor;
  Entitätslisten und Schreibvorgänge über Ash mit dem Actor (Policies greifen). Link-Tabellen per `insert_all … on_conflict: :nothing`.
* Formular-Aktionen sind LiveView-Events `phx-submit="intel"` mit verstecktem `endpoint` (frühere Route) und `action`
  (letzter Wert gewinnt) in `ReviewRelayWeb.IntelligenceLive.Actions`; LiveView-bedingte Feldnamen: `_id` statt `id`,
  `endpoint_url` statt `endpoint` (Feedback-Quelle). Nach der Aktion Flash + Neuladen auf derselben Seite statt Redirect.
* Fremde Contracts werden über `ReviewRelay.Intelligence.Util.contract/1` (dynamische Modulreferenz) aufgerufen, damit die
  Typinferenz von Elixir 1.20 die Stub-Rückgabewerte nicht festnagelt (sonst `--warnings-as-errors`-Fehler); Tests
  ersetzen Contracts damit gezielt (`put_contract/2`, z. B. Fake-`ReviewRelay.AI.Drafts` für Follow-ups).
* GitHub: Token zuerst über `ReviewRelay.Settings.Integrations.github_token/3`, Fallback auf den PAT der App
  (`apps.github_token_encrypted`, wie `githubAuthTokenForRepo`). GitHub-Feedback-Quellen (fester Host api.github.com),
  iTunes-RSS und GitHub-Issue-API über `vendor_request/3`; nutzereingegebene JSON-Endpunkte über `request/3`.
  Upstream-Fehler nur als `upstream_error_detail` (kein Rohtext).
* Produktname in UI-Texten und Prompt-Kontext „ReviewRelay“ statt „ReviewRelay“ (GitHub-Titel `[ReviewRelay Incident] …`).
* Gettext: alle Seitentexte `dgettext("intelligence", …)`; `priv/gettext/de/LC_MESSAGES/intelligence.po` wurde aus den
  de/en-Paaren der TS-Quellen erzeugt (517 Einträge). Gespeicherte deutsche Analyse-Texte → `ReviewRelayWeb.IntelI18n`.
* `releaseCanaryScores`/`reviewCoverageByApp`/`incidentTimeline` (nur Anzeige) sind lesend in diesem Bereich
  nachgebaut (`ReleaseSignals`, `IncidentShow`); der Wissensgraph kommt über `ReviewRelay.Insights.Analyst.graph/5`,
  „Analysen aktualisieren“ ruft `ReviewRelay.Insights.Processing.run_tenant(tid, %{advanced: true})` + Severity-SLA.
* `analyticsForReviews` (in der TS-App ungenutzt) wurde nicht portiert; `reviewerJourney` im Evidenzpaket nutzt nur
  den gespeicherten `review_insights.reviewer_key` (ohne Ersatzschlüssel).
* Index-Nachweis in Postgres: `EXPLAIN` mit `enable_seqscan=off` für Kommentar-Backfill-Queue
  (`feedback_items_comment_backfill_idx`) und aktive Incident-Suche (`incidents_active_key_unique`), RT.

**Wünsche an das Fundament:**

1. **Trigger-Fehler (Migration `*_tenant_triggers.exs`):** `rr_incident_github_closed_reopen_reviews` ruft
   `make_interval(hours => CASE … a.sla_low_hours ELSE a.sla_normal_hours END)` mit `bigint` auf; Postgres hat dafür
   keine Funktion → jedes Schließen eines verknüpften GitHub-Issues (Incident-Sync) bricht mit 42883 ab. Fix:
   `make_interval(hours => (CASE … END)::int)`. Die Tests ersetzen die Funktion innerhalb der Testtransaktion (PI).
2. **Settings-Contracts für den Store-Status-Tab:** `ReviewRelay.Settings.ReleaseGates.evaluate(tenant_id)` und
   `ReviewRelay.Settings.ServiceStatus.sync(tenant_id)` (je `{:ok, %{evaluated, warnings, holds}}` bzw.
   `{:ok, %{checked, active, failed}}`), damit „Neu bewerten“/„Jetzt prüfen“ die Zähler wie die TS-App melden.
   Bis dahin ruft der Tab `ReviewRelay.Settings.Processing.run_tenant(tid, %{release_gates: true})` bzw.
   `%{service_status: true}`; „Zur Kenntnis nehmen“ schreibt `release_gates` direkt über die Resource
   (`acknowledgeReleaseGate`-Semantik, `ReviewRelay.Intelligence.StatusSources.acknowledge_gate/3`).
3. **Credo:** `mix credo --strict` meldet in Fundament-Stubs `lib/reviewrelay/notifications/core.ex:9`,
   `lib/reviewrelay/reviews/quality_gate.ex:9`, `lib/reviewrelay/auth/step_up.ex:12` („More than 3 quotes … sigil“); im
   Intelligence-Code gibt es keine Credo-Meldungen. `test/reviewrelay/tenancy_test.exs:5` hat ein ungenutztes `require Ash.Query`.
4. **Routen-Abgleich:** `/insights` steht (laut Auftrag) in `routes/intelligence.ex`; die Insights-Zeile
   `src/app/insights/page.tsx` darf keine zweite Route anlegen.

**Integration (2026-10-31):** `ApprovalRules` schreibt über `ReviewRelay.Notifications.ApprovalPolicies.save/2`/`delete/2`
(Normalisierung und Audit dort, Kopie entfernt). Store-Status-Tab: „Neu bewerten“/„Jetzt prüfen“/„Zur Kenntnis nehmen“
rufen `ReviewRelay.Settings.ReleaseGates.evaluate/1`, `ServiceStatus.sync/1`, `ReleaseGates.acknowledge/3` und melden die
Zähler wie die TS-Route (Test `test/reviewrelay_web/integration/status_tab_test.exs`). `Processing` ist in `run_base/1` und
`run_periodic/2` geteilt, damit der Durchlauf die Reihenfolge von `processTenantWork` hat (Severity-SLA nach der
Advanced Intelligence, Feedback-Polls nach den Insights). `similar_reviews/4` liefert zusätzlich
`published_response_body` (Reviews-Seite „Ähnliche“). Wünsche 1–4 erledigt (Trigger-Fix als Migration
`20261031150000_fix_incident_reopen_trigger`, der Test-Workaround ist entfernt).
<!-- end:Intelligence -->

### Insights

<!-- section:Insights – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kurzform in der Tabelle): `RT` = `test/reviewrelay/insights/regression_test.exs` (1:1-Port der Insights-Fälle aus
`src/scripts/review-regression-test.ts`), `PL` = `test/reviewrelay/insights/pipelines_test.exs`, `AN` = `test/reviewrelay/insights/analyst_test.exs`,
`PO` = `test/reviewrelay/insights/policies_test.exs` (Mandant A gegen B, App-Zugriff, Admin-Schreibrechte),
`CC` = `test/reviewrelay/insights/collaboration_channels_test.exs`, `AL` = `test/reviewrelay_web/insights/analytics_live_test.exs`,
`AY` = `test/reviewrelay_web/insights/analyst_live_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| table | response_audits | ReviewRelay.Insights.ResponseAudit | ✅ | PO, PL |
| page | src/app/analytics/page.tsx | ReviewRelayWeb.InsightsLive.Analytics (`/analytics`, Tabs overview/reports/team, Event `insights_run`) | ✅ | AL |
| page | src/app/insights/page.tsx | ReviewRelayWeb.IntelligenceRedirectController.insights (308 → `/analytics?…&tab=reports`, `tab=team`/`overview` und Query bleiben; Route in `routes/intelligence.ex`) | ✅ | test/reviewrelay_web/intelligence/intelligence_live_test.exs (legacy redirects) |
| page | src/app/intelligence/analyst/page.tsx | ReviewRelayWeb.InsightsLive.Analyst (`/intelligence/analyst`) | ✅ | AY |
| route | src/app/api/intelligence/analyst/route.ts | InsightsLive.Analyst-Events refresh, fact_save, fact_reject, policy_sim, sla_sim, share (share_create/share_revoke) über ReviewRelay.Insights.AnalystActions; collab_save/collab_link/collab_delete/collab_test über ReviewRelay.Insights.CollaborationChannels (Formulare auf `/settings/api`, `ReviewRelayWeb.SettingsLive.Api` → `ReviewRelay.Auth.Integrations`) | ✅ | AY, AN, CC, test/reviewrelay_web/auth/live_test.exs |
| route | src/app/api/platform/route.ts (nur `insights_run`) | InsightsLive.Analytics "insights_run" (Admin, Flash, Patch auf `?tab=reports`) | ✅ | AL |
| lib | src/lib/advanced-intelligence.ts | ReviewRelay.Insights.Advanced | ✅ | RT, PL |
| lib | src/lib/insight-engine.ts | ReviewRelay.Insights.InsightEngine (inkl. Port von `releaseHealth` für Retrospektiven) | ✅ | RT, PL |
| lib | src/lib/knowledge-graph.ts | ReviewRelay.Insights.KnowledgeGraph | ✅ | RT, PL, PO |
| lib | src/lib/predictive-intelligence.ts | ReviewRelay.Insights.Predictive | ✅ | RT, PL |
| lib | src/lib/product-analyst.ts | ReviewRelay.Insights.ProductAnalyst | ✅ | AN, AY |
| lib | src/lib/v7-governance.ts | ReviewRelay.Insights.Governance (ohne processCollaborationNotifications → Notifications) | ✅ | RT, PL |
| contract | ReviewRelay.Insights.Processing.run_tenant/2 | advanced (10 min) / hourly: InsightEngine.run + Governance.run, Fehler pro Schritt geloggt | ✅ | PL |
| contract | ReviewRelay.Insights.Analyst | ask/3, search_reviews/4, graph/5 (+ Access.filter_graph_for_actor/2), score_draft_quality/3, draft_quality/3, allowed_app_ids/2 | ✅ | AN, RT |
| lib | src/lib/analytics.ts (nur `analyticsPageData`) + `aiCostDashboard` (ai-usage.ts) | `ReviewRelay.Intelligence.Analytics.page_data/4`, `detect_trends/1` und `ReviewRelay.AI.Usage.cost_dashboard/1`; ReviewRelay.Insights.AnalyticsData nur noch für seitenspezifische Aggregate (Wochenschnitte, offene Incidents, behobene Known Issues) | ✅ | AL |
| lib | src/lib/intel-i18n.ts (Anzeige in Insights-Seiten) | ReviewRelayWeb.IntelI18n (Intelligence; Kopie `IntelText` entfernt) | ✅ | RT, AN |
| lib | src/lib/text-stopwords.ts (Tokenizer der Jobs) | ReviewRelay.Insights.Text (Tokenizer der Jobs) mit der Stoppwortliste aus ReviewRelay.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/evidence-sharing.ts (create/revoke) | ReviewRelay.Insights.EvidenceShares → ReviewRelay.Public.EvidenceSharing.create_share/2, revoke_shares/2, share_url/2 | ✅ | AY, test/reviewrelay_web/public/evidence_share_test.exs |
| table | insight_reports | ReviewRelay.Insights.InsightReport | ✅ | PO, RT, PL |
| table | review_insights | ReviewRelay.Insights.ReviewInsight | ✅ | PO, PL |
| table | incident_intelligence | ReviewRelay.Insights.IncidentIntelligence | ✅ | PL, RT |
| table | phrase_trends | ReviewRelay.Insights.PhraseTrend | ✅ | RT |
| table | release_evidence | ReviewRelay.Insights.ReleaseEvidence | ✅ | PL |
| table | draft_quality_scores | ReviewRelay.Insights.DraftQualityScore | ✅ | AN |
| table | cross_app_signals | ReviewRelay.Insights.CrossAppSignal | ✅ | PL |
| table | knowledge_nodes | ReviewRelay.Insights.KnowledgeNode | ✅ | PO, RT |
| table | knowledge_edges | ReviewRelay.Insights.KnowledgeEdge | ✅ | PO, RT |
| table | knowledge_facts | ReviewRelay.Insights.KnowledgeFact (Aktion `:reject`) | ✅ | PO, RT, AN |
| table | review_v7_insights | ReviewRelay.Insights.ReviewV7Insight | ✅ | PL |
| table | investigation_briefs | ReviewRelay.Insights.InvestigationBrief | ✅ | PL |
| table | release_risk_scores | ReviewRelay.Insights.ReleaseRiskScore (eine Zeile auch bei NULL-Plattform) | ✅ | RT, PL |
| table | draft_intelligence | ReviewRelay.Insights.DraftIntelligence | ✅ | PL |
| table | simulation_runs | ReviewRelay.Insights.SimulationRun (Aktion `:record`, Lesen nur Admins) | ✅ | AN, PO |
| table | executive_briefs | ReviewRelay.Insights.ExecutiveBrief | ✅ | PL |
| table | board_packs | ReviewRelay.Insights.BoardPack | ✅ | PL |
| table | feature_adoption_snapshots | ReviewRelay.Insights.FeatureAdoptionSnapshot | ✅ | PL |
| table | app_health_scores | ReviewRelay.Insights.AppHealthScore | ✅ | PO, PL |
| component | src/components/insights/AnalyticsOverview.tsx | ReviewRelayWeb.InsightsComponents.overview/1 | ✅ | AL |
| component | src/components/insights/AnalyticsReports.tsx | ReviewRelayWeb.InsightsComponents.reports/1 + team/1 | ✅ | AL |
| component | src/components/insights/Charts.tsx | ReviewRelayWeb.InsightsComponents (pill, delta, kpi_tile, kpi_row, sparkline, stacked_columns, meter, heat_strip, section_head, ix_empty, disclosure, tone_class, severity_tone) | ✅ | AL, AY |
| component | src/components/insights/LegacyHashRedirect.tsx | Hook `InsightsLegacyHashRedirect` (assets/js/hooks/insights.js, Map per `data-map`) | ✅ | AL |
| test | review-regression-test.ts: phrase-trend rerun, NFC-Tokens, NULL-platform risk, team report, rejected facts, adaptive vs. manual incident status, intel text, incremental graph, advancedInsightCandidates, MCP knowledge-graph leak | RT | ✅ | RT |

**Hinweise (Insights)**

* **SQL statt Ash für Aggregate.** Die Jobs und Dashboards sind 1:1 als parametrisierte SQL-Literale portiert
  (`ReviewRelay.Insights.SQL.run/2`: eine Transaktion mit `search_path = tenant_<id>, public`; Tabellennamen bleiben unqualifiziert,
  jede Anweisung ist ein String-Literal an der Aufrufstelle, dynamische Filter über nullable Parameter und `= ANY($n)`).
  So bleibt `mix sobelow --exit` ohne Ausnahmen grün und die Mandantentrennung ist durch das Schema gegeben.
  Autorisierung: alle 20 Resources haben echte Policies (Lesen: Mandantenmitglied **und** zugängliche App – direkt, über
  `review`, `draft.review`, `incident`, Kanten über beide Knoten; App-lose Berichte/Fakten/Knoten sind für alle Mitglieder
  sichtbar; `simulation_runs` nur Admins; Schreiben: Admins, System-Actor alles). Seiten-Aggregate werden – wie in der TS-App –
  mit der App-Liste des Actors (`Analyst.allowed_app_ids/2`) gefiltert; Schreibaktionen der Seiten laufen über Ash-Aktionen mit
  dem Actor (`KnowledgeFact :reject`, `SimulationRun :record`, `EvidenceShareLink`, `CollaborationChannel`/`UserLink`) bzw.
  `Ash.can?` (manuelle Fakten, wegen der `CASE`-Upsert-Logik für verworfene Fakten).
* **LiveView-Module** heißen `ReviewRelayWeb.InsightsLive.*` (Datei-Eigentum `live/insights/`), nicht `IntelligenceLive.*`, damit es keine
  Kollision mit dem Intelligence-Bereich gibt. Chart-Primitives liegen in `ReviewRelayWeb.InsightsComponents` (Intelligence-Seiten können
  sie importieren). Der Hook heißt `InsightsLegacyHashRedirect` (auch für `/intelligence` nutzbar).
* **`score_draft_quality/3`** liefert wie dokumentiert eine Zahl 0–100 (Brand-Voice-Score); Diversity und Warnungen gibt
  `Analyst.draft_quality/3`. Ist `body` ein Draft (`%{id:, body:}`), wird der Score wie in der TS-App in `draft_quality_scores` gespeichert.
* **`Analyst.graph/5`**: Wurzel einer nicht zugänglichen App → `{:error, :forbidden}`, unbekannt → `{:error, :not_found}`; Knoten fremder
  Apps werden weder geliefert noch durchlaufen, danach `ReviewRelay.Auth.Access.filter_graph_for_actor/2`. Das Entfernen von Review-Knoten
  ohne `reviews:read`-Scope und die Tool-Scopes macht der MCP-Endpunkt (Public).
* **KI**: `ReviewRelay.AI.OpenAI.respond/4` mit Operation `review_query_plan` (400 Tokens) bzw. `product_analyst` (1400 Tokens, Payload ≤100k Zeichen).
  Datenschutz-Redaktion (Frage, Review-Texte) wird von `respond/4` erwartet („budget and privacy“); ohne KI greift der Regex-Plan bzw. die
  deterministische, lokalisierte Fallback-Antwort. Tests tauschen den Client per `Application.put_env(:reviewrelay, :insights_ai, Fake)`.
* **Integration (2026-10-31):** die Kopien fremder Logik sind entfernt – `ReviewRelayWeb.IntelI18n` statt `IntelText`, Stoppwörter aus
  `ReviewRelay.Intelligence.Stopwords`, Seitendaten aus `ReviewRelay.Intelligence.Analytics.page_data/4`, KI-Kosten aus
  `ReviewRelay.AI.Usage.cost_dashboard/1`, Release-Retrospektiven über `ReviewRelay.Intelligence.ProductIntelligence.release_health/2`.
  `CollaborationChannels` schreibt über `ReviewRelay.Notifications.Collaboration` (benannte Aktionen, Validierung/Verschlüsselung dort) und
  auditiert nur `collaboration.channel_saved`; `send_test/2` (= `collab_test`) nutzt `Collaboration.send_review/2`. Share-Links entstehen
  über `ReviewRelay.Public.EvidenceSharing` (eine Argon2id-Implementierung, öffentliche Basis-URL, Rate-Limit-Reset beim Widerruf).
* **Abstimmung mit anderen Bereichen**:
  Public – Share-Links werden über `ReviewRelay.Public.EvidenceSharing` erzeugt (Argon2id in `password_hash`, `password_salt` = nil);
  der Analyst-Test prüft, dass der öffentliche Resolver den Link mit Passwort annimmt.
  Auth (`/settings/api`) – die collab_*-Events rufen `ReviewRelay.Insights.CollaborationChannels.save/2`, `delete/2`, `link_user/4`
  (Validierung, Verschlüsselung, Audit `collaboration.channel_saved` wie TS). Notifications – `processCollaborationNotifications` und der
  Sender für collab_test gehören dorthin. Intelligence – `applySeveritySla` läuft in deren Processing; `detect_trends/1` wird für den
  Überblick genutzt. Integration – `ReviewRelay.Workers.Scheduler` ruft `ReviewRelay.Insights.Processing.run_tenant(tenant_id, %{advanced: …, hourly: …})`.
* Der Evidence-Share-Link wird statt auf einer eigenen Reveal-Seite einmalig inline auf der Analyst-Seite angezeigt
  („Dieser Wert wird nur jetzt angezeigt.“).

**Wünsche an das Fundament (Insights)**

1. `mix credo --strict` meldet schon auf dem Fundament-Stand drei Fundstellen außerhalb von Insights („More than 3 quotes found inside
   string literal“): `lib/reviewrelay/notifications/core.ex:9`, `lib/reviewrelay/reviews/quality_gate.ex:9`, `lib/reviewrelay/auth/step_up.ex:12`
   (die `@doc`-Strings mit `~S"""`/`~s` schreiben). Insights selbst ist credo-sauber.
2. Härtung (optional, Code umgeht es bereits NULL-sicher): Unique-Indizes mit nullable Spalten als `NULLS NOT DISTINCT` anlegen –
   `release_risk_unique (app_id, version, platform)`, `insight_reports_unique (type, report_key, app_id)`,
   `board_packs_unique (app_id, period_start, period_end)`, `knowledge_facts_source_unique (app_id, fact_key, source_type, source_id)`.
   Grund: Postgres behandelt NULL dort (wie SQLite) als verschieden, `ON CONFLICT` greift für NULL-Werte nie.
3. Integration: Takt für `ReviewRelay.Insights.Processing.run_tenant/2` mit `clocks[:advanced]` (alle 10 min) und `clocks[:hourly]` (stündlich).

**Integration – Wünsche:** 1 und 3 erledigt; 2 (`NULLS NOT DISTINCT`) ist eine Schemaänderung und bleibt eine Entscheidung
des Fundaments (der Code ist NULL-sicher).
<!-- end:Insights -->

### Settings

<!-- section:Settings – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Tests: **T1** `test/reviewrelay/settings/backups_test.exs` · **T2** `test/reviewrelay/settings/onboarding_test.exs` ·
**T3** `test/reviewrelay/settings/integrations_test.exs` · **T4** `test/reviewrelay/settings/policies_runtime_test.exs` ·
**W1** `test/reviewrelay_web/settings/server_pages_test.exs` · **W2** `test/reviewrelay_web/settings/settings_pages_test.exs` ·
**W3** `test/reviewrelay_web/settings/components_test.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| route | src/app/api/debug/telegram/route.ts | ReviewRelayWeb.SettingsLive.Debug "telegram_test" → `ReviewRelay.Settings.Contracts` `:telegram_test` | ✅ | W2 |
| page | src/app/onboarding/page.tsx | ReviewRelayWeb.OnboardingLive (`/onboarding`) | ✅ | W2, T2 |
| route | src/app/api/debug/openai/route.ts | SettingsLive.Debug "openai_test" → Contracts `:openai_test` | ✅ | W2 |
| route | src/app/api/onboarding/route.ts | OnboardingLive events skip/resume/dismiss/restore; `welcome_dismiss` → `ReviewRelay.Onboarding.dismiss_welcome/2` (dashboard) | ✅ | W2, T2 |
| lib | src/lib/http-feedback.ts | ReviewRelayWeb.Feedback (`friendly_error/3`, `put_error/4`, `put_success/3`) | ✅ | T4 |
| lib | src/lib/onboarding.ts | ReviewRelay.Onboarding (facts, evaluate, summary, flags, claim_redirect, safe_return_to, `nav_summary/1`) | ✅ | T2 |
| table | onboarding_flags | ReviewRelay.Settings.OnboardingFlag (Policies: lesen Mitglied, persönliche Flags selbst, Mandanten-Flags Admin) | ✅ | T2 |
| page | src/app/debug/page.tsx | ReviewRelayWeb.SettingsLive.Debug (`/debug`, DB-Status via ReviewRelay.Settings.DbStatus) | ✅ | W2, T4 |
| page | src/app/github/page.tsx | ReviewRelayWeb.SettingsLive.Github (`/github`) | ✅ | W2 |
| page | src/app/runtime/page.tsx | ReviewRelayWeb.ServerLive.Runtime (`/runtime`) | ✅ | W1, T4 |
| page | src/app/server/tenants/page.tsx | ReviewRelayWeb.ServerLive.Tenants (`/server/tenants`, Hand-off 24 h, Willkommen, 2FA-Hinweis) | ✅ | W1 |
| page | src/app/settings/backups/page.tsx | ReviewRelayWeb.SettingsLive.Backups (+ `backup_save`/`backup_run`/`backup_test`/`restore_drill`) | ✅ | W2, T1 |
| page | src/app/settings/page.tsx | ReviewRelayWeb.SettingsLive.Index (`/settings`) | ✅ | W2 |
| page | src/app/settings/support/page.tsx | ReviewRelayWeb.SettingsLive.Support (+ `support_save/delete`, `issue_save/sync`, `telemetry_save/sync`, `status_save`) | ✅ | W2, T3 |
| page | src/app/setup/page.tsx | ReviewRelayWeb.SetupLive (`/setup`) | ✅ | W1 |
| route | src/app/api/backup/database/route.ts | ReviewRelayWeb.BackupController :download (`GET/POST /api/backup/database`, RVBK1) | ✅ | W2 |
| route | src/app/api/debug/appstore/route.ts | SettingsLive.Debug "appstore_test" → Contracts `:appstore_test` | ✅ | W2 |
| route | src/app/api/debug/poll/route.ts | SettingsLive.Debug "poll_now" → `ReviewRelay.Reviews.Poller.poll_tenant/2` | ✅ | W2 |
| route | src/app/api/debug/transcription/route.ts | SettingsLive.Debug upload "transcribe" (25 MB) → Contracts `:transcribe` | ✅ | W2 |
| route | src/app/api/github-app/manifest/callback/route.ts | ReviewRelayWeb.GithubAppController :callback | ✅ | W2 |
| route | src/app/api/github-app/register/route.ts | ReviewRelayWeb.GithubAppController :register (eigene Nonce-CSP) | ✅ | W2 |
| route | src/app/api/github-app/remove/route.ts | SettingsLive.Github "remove" | ✅ | W2 |
| route | src/app/api/github-app/test/route.ts | SettingsLive.Github "test_repo" | ✅ | W2 |
| route | src/app/api/runtime/route.ts | ServerLive.Runtime "save" | ✅ | W1 |
| route | src/app/api/server/recovery/export/route.ts | ReviewRelayWeb.ServerRecoveryController :export (RVSRK1) | ✅ | W1, T1 |
| route | src/app/api/server/tenants/create/route.ts | ServerLive.Tenants "create" (`ReviewRelay.Tenants.create/2`) | ✅ | W1 |
| route | src/app/api/server/tenants/toggle/route.ts | ServerLive.Tenants "toggle" (`ReviewRelay.Tenants.set_enabled/3`) | ✅ | W1 |
| route | src/app/api/setup/route.ts | ReviewRelayWeb.SetupController (`POST /setup`, ReviewRelay.Settings.Setup) | ✅ | W1 |
| lib | src/lib/backup-format.ts | ReviewRelay.Settings.BackupFormat (RVBK1/RVSRK1, neues Format; RRBK3/RRSRK3 nicht übernommen) | ✅ | T1 |
| lib | src/lib/config-status.ts | ReviewRelay.Settings.ConfigStatus | ✅ | T4 |
| lib | src/lib/control-db.ts | ReviewRelay.Control (Fundament: ReviewRelay.Tenants, LoginDirectory, ControlAudit); Snapshot der Control-Tabellen in ReviewRelay.Settings.ServerRecovery | ✅ | W1, T1, T4 |
| lib | src/lib/extension-automation.ts | ReviewRelay.Settings.Processing.run_tenant/2 (`clocks`) | ✅ | T3 |
| lib | src/lib/external-backup.ts | ReviewRelay.Settings.ExternalBackup (WebDAV, S3 SigV4) | ✅ | T1 |
| lib | src/lib/github-app.ts | ReviewRelay.Settings.GithubApp + ReviewRelay.Settings.TokenCache; Vertrag ReviewRelay.Settings.Integrations.github_token/3 | ✅ | T3, W2 |
| lib | src/lib/issue-sync.ts | ReviewRelay.Settings.IssueSync; Vertrag Integrations.create_issue/4 | ✅ | T3 |
| lib | src/lib/release-gates.ts | ReviewRelay.Settings.ReleaseGates | ✅ | T3 |
| lib | src/lib/restore-drill.ts | ReviewRelay.Settings.RestoreDrills (+ TenantExport, TenantRestore, `mix reviewrelay.tenant_restore`) | ✅ | T1 |
| lib | src/lib/runtime-config.ts | ReviewRelay.RuntimeConfig (Fundament) + ReviewRelay.Settings.RuntimeStatus | ✅ | T4 |
| lib | src/lib/server-recovery.ts | ReviewRelay.Settings.ServerRecovery | ✅ | T1, W1 |
| lib | src/lib/service-status.ts | ReviewRelay.Settings.ServiceStatus | ✅ | T3 |
| lib | src/lib/support-tickets.ts | ReviewRelay.Settings.SupportTickets; Vertrag Integrations.create_support_ticket/4 | ✅ | T3 |
| table | schema_version | obsolete | ✅ |  |
| table | support_integrations | ReviewRelay.Settings.SupportIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | restore_drills | ReviewRelay.Settings.RestoreDrill (nur Admin) | ✅ | T1, T4 |
| table | external_backup_settings | ReviewRelay.Settings.ExternalBackupSetting (nur Admin) | ✅ | T1, T4 |
| table | issue_integrations | ReviewRelay.Settings.IssueIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | issue_links | ReviewRelay.Settings.IssueLink (lesen: Mitglied, anlegen: Editor, ändern: Admin) | ✅ | T3 |
| table | release_gates | ReviewRelay.Settings.ReleaseGate (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_integrations | ReviewRelay.Settings.ServiceStatusIntegration (lesen: Mitglied, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_events | ReviewRelay.Settings.ServiceStatusEvent (lesen: Mitglied, schreiben: Admin) | ✅ | T3 |
| table | tenants | ReviewRelay.Control.Tenant (Server-Admin + System) | ✅ | T4, W1 |
| table (lazy) | github_app_config (github-app.ts) | ReviewRelay.Settings.GithubAppConfig (nur Admin) | ✅ | T3, T4, W2 |
| component | src/components/BackupButton.tsx | SettingsComponents.backup_button/1 + Hook `BackupButton` | ✅ | W2 |
| component | src/components/TranscriptionDebugForm.tsx | SettingsLive.Debug (LiveView-Upload) | ✅ | W2 |
| component | src/components/onboarding/CopyButton.tsx | SettingsComponents.copy_button/1 + Hook `CopyButton` | ✅ | W3, W1 |
| component | src/components/onboarding/HashFocus.tsx | Hook `HashFocus` (+ `onb:focus`-Event) | ✅ | W1, W2 |
| component | src/components/onboarding/FocusTargetLink.tsx | SettingsComponents.focus_link/1 + Hook `FocusTargetLink` | ✅ | W1 |
| component | src/components/onboarding/SetupCard.tsx | SettingsComponents.setup_card/1, setup_strip/1, setup_return_bar/1 | ✅ | W3 |
| component | src/components/onboarding/WelcomeCard.tsx | SettingsComponents.welcome_card/1 (Event `welcome_dismiss`) | ✅ | W3 |
| component | src/components/onboarding/copy.ts | ReviewRelayWeb.OnboardingCopy | ✅ | W3 |
| component | src/app/settings/_components/LegacyPlatformHash.tsx | Hook `LegacyPlatformHash` | ✅ | W2 |
| component | src/app/settings/_components/labels.ts | ReviewRelayWeb.SettingsLabels | ✅ | W3 |

**Portierte TS-Testfälle:** `runtime-test.ts` (Laufzeitkonfiguration persistent/idempotent, Secret-Quellen) → T4;
`tenancy-test.ts` (Backup-Bundles → RVBK1: Roundtrip, starke KDF, begrenzte Parameter, falsche Passphrase, zu große
Backups, Restore baut Login-Verzeichnis neu auf, Abbruch bei mandantenübergreifender E-Mail ohne Änderung) → T1;
`security-test.ts` (Recovery-Kit: enthält Master-Key und Control-Tabellen, nie das Session-Secret, falsche Passphrase und
überhöhte KDF-Parameter abgelehnt) → T1, W1; `web-security-test.ts` (Setup-Route: CSRF/Origin, Größenlimit, Rückmeldung per
Flash statt URL) → W1; `review-regression-test.ts` (Release-Gate-Bestätigung, zweisprachige Support-Ticket-Fehler,
Support-Integration bearbeiten/leeren/Löschsperre, Onboarding komplett inkl. returnTo-Whitelist) → T2, T3.

**Entscheidungen / Abweichungen des Bereichs**

1. **Backup-Format RVBK1/RVSRK1** (`ReviewRelay.Settings.BackupFormat`): JSON-Hülle `{format, kdf: "pbkdf2-sha256",
   kdfParams: {iterations: 600000}, salt(16), iv(12), tag(16), ciphertext}` (Base64), AES-256-GCM mit dem Formatnamen als
   AAD über gzip(Payload). Beim Lesen 100 000–5 000 000 Iterationen, Hülle und entpackte Nutzlast je ≤ 256 MiB.
   Mandanten-Payload `reviewrelay-tenant-backup-v1` = JSON Lines (Header mit tenantId, createdAt, Key-Fingerprint, Migrationen,
   Zeilenzahlen; danach pro Tabelle Kopfzeile + eine JSON-Array-Zeile je Datensatz; alle Tabellen des Schemas außer
   `schema_migrations`, gelesen per Ecto mit `prefix:` in einer REPEATABLE-READ-Transaktion). Recovery-Payload
   `reviewrelay-server-recovery-v1` = Header (Master-Key hex + Fingerprint) + Blöcke der Control-Tabellen.
2. **Datenbank-Download** ist jetzt verschlüsselt: das BackupButton-Formular hat ein Pflichtfeld „Backup-Passphrase“
   (≥ 16 Zeichen); Dateiname `reviewrelay-backup-<Zeit>.rvbk`. Restore mit `bin/restore-tenant <datei> --confirm-restore` (Release) bzw. `mix reviewrelay.tenant_restore --file … --confirm-restore`
   (Passphrase aus `REVIEWRELAY_BACKUP_PASSPHRASE`).
3. **Restore-Drill** prüft statt SQLite `quick_check`: Export → RVBK1-Roundtrip → Import in ein temporäres Schema →
   Zeilenzahlen je Tabelle vergleichen → Schema löschen. `quick_check` = `ok · <Tabellen> tables · <Zeilen> rows`,
   `schema_version` = Anzahl der Mandanten-Migrationen. Der wöchentliche externe Restore-Test macht dasselbe mit dem
   heruntergeladenen Backup. Externe Objektnamen enden auf `.rvbk`.
4. **Setup** postet an `POST /setup` (Browser-Pipeline mit CSRF-Token) statt `/api/setup`; Fehler kommen als Flash zurück.
5. **Laufzeit-Seite**: Speicherort „runtime_settings (PostgreSQL)“ statt `reviewrelay-runtime.json`; der Debug-Abschnitt
   „Datenbank“ zeigt Migrationen/Tabellen/Trigger/PostgreSQL-Version statt SQLite-Pragmas.
6. **Querverweise auf andere Bereiche ohne Vertrags-Stub** (Debug-Tests App Store/OpenAI/Transkription/Telegram/Testmail,
   Inline-Formulare der Einrichtung, Telemetrie-Quelle speichern) laufen über `ReviewRelay.Settings.Contracts.call/2`: sie
   rufen die unten erbetenen Funktionen auf, sobald es sie gibt, und zeigen bis dahin „Diese Funktion ist in dieser
   Installation noch nicht verfügbar.“ Dokumentierte Verträge (Poller, Insights.Processing, Public.Handoffs.sync_telemetry,
   Auth.StepUp) werden über `apply/3` aufgerufen, damit der Compiler nicht auf die Stub-Rückgabewerte spezialisiert.
7. Texte „ReviewRelay“ → „ReviewRelay“, Coolify-spezifische Hinweise in `ReviewRelayWeb.Feedback` neutral formuliert.
   `Processing.run_tenant/2`: `clocks` = Map Schritt → letzte Ausführung (Unix-ms), Rückgabe `{:ok, %{…, clocks: neu}}`;
   enthält zusätzlich den täglichen Restore-Drill (`runScheduledRestoreDrill`).

**Wünsche an das Fundament**

1. `router.ex`: in den Pipelines `:browser` und `:session_api` fehlt `plug :fetch_session` direkt nach
   `ReviewRelayWeb.Plugs.Session` – anonyme Requests (Setup, Login, öffentliche Seiten, `/api/backup/database` ohne Session)
   scheitern sonst mit „session not fetched“ (die Tests umgehen das mit `init_test_session/2`).
2. `ReviewRelay.Tenants.create/2`: `rescue` fängt keine `exit`s (z. B. Timeout von `AshPostgres.MigrationCompileCache` beim
   ersten Kompilieren der Mandanten-Migration unter Last) – dann bleibt eine Mandantenzeile ohne Schema/Admin zurück.
   Bitte zusätzlich `catch :exit, reason -> rollback(tenant); exit(reason)`. Ebenso `test/test_helper.exs`: die
   Mandanten-Migrationen vor `TestTenants.ensure!/0` ohne 5-s-Timeout vorkompilieren
   (`ReviewRelay.SettingsFixtures.warm_tenant_migrations!/0` zeigt wie).
3. `Layouts.settings/1`: die „Zurück zur Einrichtung“-Leiste (`ReviewRelayWeb.SettingsComponents.setup_return_bar/1` mit
   `ReviewRelay.Onboarding.nav_summary/1`) gehört wie in `SettingsLayout` vor den Seitenkopf; derzeit rendern die
   Settings-Seiten sie selbst unter dem Kopf.
4. `application.ex`: `ReviewRelay.Settings.TokenCache` (ETS-Besitzer für GitHub-Installation-Tokens) unter die Supervision
   stellen; derzeit startet er sich bei der ersten Nutzung selbst als unverlinkter Prozess.
5. Vertrags-Stubs für Funktionen anderer Bereiche, die Debug- und Einrichtungsseite brauchen (Signaturen wie in
   `ReviewRelay.Settings.Contracts` dokumentiert): `ReviewRelay.Reviews.AppStore.test_connection/2`,
   `ReviewRelay.Reviews.Connections.create/3` und `sync_apps/3`, `ReviewRelay.Reviews.GooglePlay.save_connection/3`,
   `ReviewRelay.Reviews.Apps.create_android/3`, `ReviewRelay.AI.OpenAI.test_connection/1` und `transcribe/2`,
   `ReviewRelay.AI.Settings.save/3`, `ReviewRelay.Notifications.Telegram.send_debug_test/2`,
   `ReviewRelay.Notifications.Email.send_test/3`, `ReviewRelay.Public.Telemetry.save_integration/3`.
6. Credo `--strict` meldet im Fundament „More than 3 quotes“ in den Stub-Moduldocs `lib/reviewrelay/auth/step_up.ex`,
   `lib/reviewrelay/notifications/core.ex`, `lib/reviewrelay/reviews/quality_gate.ex` (`~s(...)` verwenden); außerdem
   `unused require Ash.Query` in `test/reviewrelay/tenancy_test.exs`.
7. Dashboard (Reviews): `SettingsComponents.setup_card/1` bzw. `setup_strip/1` und `welcome_card/1` einbinden; das Event
   `welcome_dismiss` mit `ReviewRelay.Onboarding.dismiss_welcome(tenant_id, user_id)` behandeln und die einmalige Weiterleitung
   mit `ReviewRelay.Onboarding.claim_redirect/3`.

**Integration (2026-10-31):** `ReviewRelay.Settings.Contracts` ruft für alle Schlüssel die echten Funktionen der Bereiche auf
(App-Store-Test, OpenAI-Test/Transkription, Telegram-Test, SMTP-Testmail, Verbindungen anlegen/synchronisieren,
Google Play, Android-App, OpenAI-Einstellungen, Telemetrie) und passt nur die Rückgabeform an; `:not_implemented` und
„Diese Funktion ist … noch nicht verfügbar“ sind entfernt (Entscheidung 6 ist damit überholt). Die Testmail der
Debug-Seite zeigt dieselben Meldungen wie die Zustellungsseite; die Onboarding-Formulare zeigen die Erfolgsmeldung des
Eigentümers. Telemetrie speichern schreibt das Audit nur noch einmal (in `ReviewRelay.Public.Telemetry`). Wünsche 1–7 erledigt
(3: Leiste im Layout, 4: `TokenCache` unter Supervision, 5: siehe oben, 7: Dashboard).
<!-- end:Settings -->

### Public

<!-- section:Public – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/help/[tenant]/[token]/page.tsx | ReviewRelayWeb.PublicLive.Handoff (`/help/:tenant/:token`) | ✅ | test/reviewrelay_web/public/handoff_test.exs |
| route | src/app/api/live/route.ts | ReviewRelayWeb.LiveRevisionController (+ `ReviewRelay.Public.LiveRevision`) | ✅ | test/reviewrelay_web/public/web_security_test.exs |
| route | src/app/api/mcp/route.ts | ReviewRelayWeb.MCPController + `ReviewRelay.Public.MCP` | ✅ | test/reviewrelay_web/public/mcp_test.exs, test/reviewrelay_web/public/web_security_test.exs |
| route | src/app/api/public/handoff/[tenant]/[token]/route.ts | ReviewRelayWeb.Public.HandoffController :submit + `ReviewRelay.Public.HandoffAttachments` | ✅ | test/reviewrelay_web/public/handoff_test.exs |
| route | src/app/api/telemetry/ingest/[tenant]/[integrationId]/route.ts | ReviewRelayWeb.TelemetryIngestController | ✅ | test/reviewrelay_web/public/telemetry_ingest_test.exs |
| route | src/app/api/v1/analytics/route.ts | ReviewRelayWeb.API.V1.AnalyticsController | ✅ | test/reviewrelay_web/public/v1_api_test.exs |
| route | src/app/api/v1/incidents/route.ts | ReviewRelayWeb.API.V1.IncidentsController | ✅ | test/reviewrelay_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/notes/route.ts | ReviewRelayWeb.API.V1.NotesController | ✅ | test/reviewrelay_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/responses/route.ts | ReviewRelayWeb.API.V1.ResponsesController | ✅ | test/reviewrelay_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/route.ts | ReviewRelayWeb.API.V1.ReviewsController + `ReviewRelay.Public.API` | ✅ | test/reviewrelay_web/public/v1_api_test.exs |
| route | src/app/share/evidence/[tenant]/[token]/route.ts (+ [tenant]/route.ts → 404) | ReviewRelayWeb.Public.EvidenceShareController + EvidenceShareHTML | ✅ | test/reviewrelay_web/public/evidence_share_test.exs |
| lib | src/lib/evidence-sharing.ts | ReviewRelay.Public.EvidenceSharing (neue Links Argon2id; importierte scrypt-Links werden verifiziert) | ✅ | test/reviewrelay_web/public/evidence_share_test.exs, test/reviewrelay/auth/scrypt_test.exs |
| lib | src/lib/public-rate-limit.ts | ReviewRelay.Public.RateLimit (+ PublicRateLimit resource) | ✅ | test/reviewrelay/public/rate_limit_test.exs |
| lib | src/lib/public-url.ts | ReviewRelayWeb.PublicURL | ✅ | test/reviewrelay_web/public/public_url_test.exs |
| lib | src/lib/support-handoff.ts | ReviewRelay.Public.SupportHandoffs + Vertrag `ReviewRelay.Public.Handoffs.create_link/4` | ✅ | test/reviewrelay_web/public/handoff_test.exs |
| lib | src/lib/telemetry.ts | ReviewRelay.Public.Telemetry + Vertrag `ReviewRelay.Public.Handoffs.sync_telemetry/1` | ✅ | test/reviewrelay/public/telemetry_test.exs, test/reviewrelay_web/public/telemetry_ingest_test.exs |
| table | evidence_share_links | ReviewRelay.Public.EvidenceShareLink (Policy: nur Admins, öffentlich nur über System-Actor) | ✅ | test/reviewrelay_web/public/evidence_share_test.exs |
| table | support_handoffs | ReviewRelay.Public.SupportHandoff (lesen: App-Zugriff über Review; anlegen: Editor + App-Zugriff) | ✅ | test/reviewrelay_web/public/handoff_test.exs |
| table | support_handoff_submissions | ReviewRelay.Public.SupportHandoffSubmission (lesen: App-Zugriff; schreiben: System) | ✅ | test/reviewrelay_web/public/handoff_test.exs |
| table | telemetry_integrations | ReviewRelay.Public.TelemetryIntegration (nur Admins) | ✅ | test/reviewrelay/public/telemetry_test.exs |
| table | telemetry_signals | ReviewRelay.Public.TelemetrySignal (lesen: App-Zugriff; schreiben: System) | ✅ | test/reviewrelay/public/telemetry_test.exs |
| table | review_telemetry_correlations | ReviewRelay.Public.ReviewTelemetryCorrelation (lesen: App-Zugriff über Review; schreiben: System) | ✅ | test/reviewrelay/public/telemetry_test.exs |
| component | public/sw.js | priv/static/sw.js (Cache `reviewrelay-static-v5`, nur eigene Caches löschen, Same-Origin) | ✅ | test/reviewrelay_web/public/web_security_test.exs |
| component | public/offline.js + offline.html | priv/static | ✅ | test/reviewrelay_web/public/web_security_test.exs |
| component | LiveActions.tsx | PubSub `ReviewRelay.Public.LiveRevision` (`live:<tenant>`) + Hook `LiveRevision` (assets/js/hooks/public.js) | ✅ | test/reviewrelay_web/public/web_security_test.exs |

Portierte TS-Prüfungen: `review-regression-test.ts` – v1-Cursor + App-Filter, Viewer-Notiz 403, MCP initialize /
tools/list-Filter / Scope-Verweigerung / Knowledge-Graph-Leck an der Token-Grenze, Evidence-Share-Sperre pro Client;
`web-security-test.ts` – CSRF-Ausnahme der Maschinen-Endpunkte (`/api/v1`, `/api/mcp`, `/api/telemetry/ingest/`,
`/api/health`, nicht `/api/v1x`). Neu (TS hatte keine): Telemetry-Ingest, Hand-off-POST, Kreuz-Mandanten-Tests.

Hinweise zur Umsetzung:

* Authentifizierung nur über den Auth-Vertrag `ReviewRelay.Auth.ApiTokens.authenticate/2`. Fremde Verträge (Auth,
  Insights.Analyst, Reviews.QualityGate/Publishing, Notifications.ApprovalPolicies) werden über
  `ReviewRelay.Public.Contracts` aufgelöst, damit Tests sie ersetzen können (`ReviewRelay.PublicFixtures.put_contracts/1`).
  `ReviewRelay.PublicFixtures.TestApiAuth` zeigt die erwartete Rückgabe des Auth-Vertrags:
  `%ReviewRelay.Actor{kind: :api_token, tenant_id, tenant_slug, user_id, user, role, app_ids, scopes, token_id}`.
* Lesen über `/api/v1` und MCP läuft mit dem Token-Actor (Policies der Fremd-Resources gelten) und filtert zusätzlich
  nach `actor.app_ids` im Query (volle Seiten für eingeschränkte Nutzer; Incidents ebenfalls im Query statt nach
  `LIMIT 500`). Notizen, API-Entwürfe und das Quality-Gate-Override werden nach denselben expliziten Prüfungen wie in
  der TS-App als System-Actor geschrieben, weil `review_notes`/`review_drafts`/`quality_gate_results` dem
  Reviews-Bereich gehören (Grund-Policy dort: nur Admins schreiben).
* `create_link/4` schreibt das Audit-Ereignis `review.support_handoff_created` selbst; der Aufrufer zeigt die URL einmal
  in einer no-store-Antwort. `Telemetry.save_integration/2` schreibt `operations.telemetry_saved`.
* Die Evidence-Share-Seite trägt zusätzlich Phoenix' CSRF-Token im Passwortformular (Route liegt in `:browser`).
* Ohne Fundament-Wunsch 2 antwortet der Endpoint auf syntaktisch kaputtes JSON (MCP/v1/Ingest) mit Plugs generischem
  400 statt -32700/`invalid_json`/"Bad request"; die Controller selbst sind getestet.

#### Wünsche an das Fundament

1. **`fetch_session` fehlt** in den Pipelines `:browser` und `:session_api` (`router.ex`): `ReviewRelayWeb.Plugs.Session`
   ruft nur `Plug.Session.call/2` auf, danach scheitern `fetch_live_flash`/`fetch_flash` mit „session not fetched“ –
   jede Seite und jeder Session-API-Request ohne vorher gesetzte Session bricht ab. Vorschlag:
   `def call(conn, :runtime), do: conn |> Plug.Session.call(Plug.Session.init(ReviewRelayWeb.SessionConfig.options())) |> Plug.Conn.fetch_session()`.
   Die Public-Tests arbeiten bis dahin mit `init_test_session/2`.
2. **Endpoint-Parser**: in `Plug.Parsers` `:json` durch `ReviewRelayWeb.Public.LenientJSON` ersetzen
   (`parsers: [:urlencoded, :multipart, ReviewRelayWeb.Public.LenientJSON]`). Für `/api/mcp`, `/api/v1/`,
   `/api/telemetry/ingest/` lässt der Parser kaputtes JSON mit leeren Params durch, damit die Controller -32700 /
   `{"error":"invalid_json"}` / "Bad request" antworten; alle anderen Pfade verhalten sich unverändert.
3. **`/sw.js` Cache-Control**: `Plug.Static` überschreibt das `no-cache` von `ReviewRelayWeb.Plugs.StaticHeaders` mit
   `public`. Vorschlag: in `StaticHeaders` für `/sw.js` per `register_before_send` `cache-control: no-cache` setzen.
4. **Body-Limits vor dem Parsen**: `Plug.Parsers` liest bis 27 MB, bevor ein Controller die Grenzen prüft (MCP 128 000,
   Ingest 2 MB, v1 20 000/32 000 Bytes, Hand-off 9 MB). Ein pfadabhängiger Content-Length-Check im Endpoint vor
   `Plug.Parsers` (z. B. `ReviewRelayWeb.Plugs.BodyLimit` mit Pfadtabelle) würde unauthentifizierte Großanfragen früher abweisen.
5. `mix credo --strict` meldet in den Vertrags-Stubs `lib/reviewrelay/notifications/core.ex:9`,
   `lib/reviewrelay/reviews/quality_gate.ex:9` und `lib/reviewrelay/auth/step_up.ex:12` „More than 3 quotes in string literal“
   (Stand Fundament-Commit 0b563da; nicht im Public-Bereich behebbar).

**Integration (2026-10-31):** Der echte `Reviews.QualityGate` warnt ohne OpenAI (`semantic_check_unavailable`, wie
`runQualityGate`) – die v1-Tests für 201/502 setzen deshalb ein bestehendes Gate-Fake, ein neuer Test prüft das 409 des
echten Gates. Notizen und Antworten suchen den Review ohne App-Filter der Leserechte (`Public.API.find_review/2`,
`find_app/2`) und antworten wie die TS-Routen mit 403 statt 404 für Reviews fremder Apps. Evidence-Share-Links von der
Analyst-Seite entstehen über `EvidenceSharing.create_share/2`. Wünsche 1–4 hat das Fundament umgesetzt
(`fetch_session` im Session-Plug, `LenientJSON`, `/sw.js` no-cache, `EarlyBodyLimit`), 5 erledigt.
<!-- end:Public -->

### Sales, Revenue Intelligence und ASO-Light (neue Funktion, kein Port)

<!-- section:Sales – neue Bereiche `sales` und `aso`; Vertrag und Zuständigkeiten: docs/inventory/sales.md -->

Neu gegenüber der TS-App (keine Parität nötig): Apple-Verkaufsdaten (Sales and Trends, Subscription, Finance, Analytics Reports), Kennzahlen,
Insights, Berichte, Benachrichtigungen, ASO-Light. Benutzerdokumentation: `docs/SALES.md`. Architekturvertrag, Datenmodell, Schnittstellen,
Produktregeln: `docs/inventory/sales.md`.

| Teil | Module / Dateien | Tests |
|---|---|---|
| Datenmodell (18 Ressourcen, eine Tenant-Migration `*_sales_aso`) | `ReviewRelay.Sales.Sales*`, `ReviewRelay.ASO.Aso*`, `Sales.Access`, `Sales.Checks.*`, `Actor.financial?/1` | `test/reviewrelay/sales/{policy_*,resources_*,access}_test.exs`, `test/reviewrelay/aso/policies_test.exs` |
| Apple-Import | `Sales.Apple.*`, `Sales.Importer`, `Sales.Aggregates`, `Sales.Sources`, `Sales.Sync`, `Workers.SalesSync` (Queue `sales`, Takt 30 min im Scheduler) | `test/reviewrelay/sales/{apple/**,importer,sources,sync}_test.exs`, `test/reviewrelay/workers/sales_sync_test.exs` |
| Kennzahlen, Insights, Berichte, Export, KI-Zusammenfassung, Demo | `Sales.{Metrics,Combined,ReleaseImpact,Insights,Reports,Export,AISummary,DemoData,Stats,Money,Filters,Kpis}` | `test/reviewrelay/sales/{metrics,combined,release_impact,insights,reports,export,ai_summary,demo_data,stats,money,filters}_test.exs` |
| Benachrichtigungen, Berichtszustellung | `Sales.Alerts`, `Sales.ReportDelivery`, Ereignistyp `sales_alert`, Webhook `sales.insight.created` | `test/reviewrelay/sales/{alerts,report_delivery}_test.exs`, `test/reviewrelay_web/notifications/sales_alert_ui_test.exs` |
| ASO-Light | `ASO.{Rules,MetadataSync,Listings,Analyses,KeywordIdeas,Suggestions,Localization,Conversion,DemoData,DemoAI}` | `test/reviewrelay/aso/**` |
| Oberfläche | `ReviewRelayWeb.SalesLive.*`, `AsoLive.*`, `SettingsLive.Sales(Alerts)`, `SalesExportController`, `SalesComponents`, `AsoComponents` | `test/reviewrelay_web/{sales,aso}/**`, `test/reviewrelay_web/parity/sales_access_checks_test.exs` |

Entscheidungen: (1) eigene Tabellen statt Änderungen an `app_store_connections` (`sales_sources` verweist per FK mit `nilify` auf die Verbindung;
Zugangsdaten werden wiederverwendet). (2) Keine Rohberichte, nur Importreferenzen mit Prüfsumme und Revision. (3) Keine Währungsumrechnung, alle
Summen je Währung. (4) Finanzdaten über `Actor.financial?/1` (Admins + Freigabe in `sales_financial_access`), Feld-Policies auf Geldspalten und
Prüfung in jeder Roh-SQL-Aggregation. (5) Wiederverwendung von `Insights.SQL`, `AI.OpenAI.respond/4` (Operationen `sales_insight`, `aso_suggest`,
`aso_localize`, `aso_keywords`), `Notifications.Core`, `Workers.TenantJob`. (6) Google Play: nur Store-Listings für ASO (Edit wird nie committet);
Umsatzdaten später über die Quelle `store`. (7) Neue Ausnahme von „keine Schemaänderungen“ in `AGENTS.md` dokumentiert.

Sicherheits- und QA-Prüfung (Agent 7, Tests unter `test/reviewrelay/{sales,aso}/security/`, `test/reviewrelay_web/sales/security/`): Mandantentrennung,
App-Scope, Finanzschutz (inkl. API-Tokens, entzogene Freigabe bei offener Seite, Benachrichtigungen/E-Mail/Webhook/KI-Prompts/Audit/Logs), Secrets, SSRF,
keine Schreibzugriffe auf Apple/Google, Importintegrität (Idempotenz, Korrektur, Rollback, NUL/Extremzahlen), Pacific-Zeit inkl. Sommerzeitwechsel, KPI-Nachrechnung,
Backup-Roundtrip der 18 neuen Tabellen, Demo-Modus ohne ausgehende Requests, XSS/CSV-Injection, Übersetzungsvollständigkeit. Befunde und Behebung:
(hoch) LiveView-Patches prüften den Actor nicht erneut → `UserAuth.reverify_params/3` (Fundament, `:handle_params`-Hook); (hoch) KI-Zusammenfassung von Berichten enthielt den
Finanzteil und wurde für alle gespeichert → Prompt ohne Finanzteil; (mittel) Entzug der Finanzfreigabe löscht alte `sales_alert`-Benachrichtigungen;
(mittel) NUL-Bytes/Extremzahlen/Gratis-Zeilen mit Erlöswährung im Parser; (niedrig) gefälschte Filter-/Event-Payloads, unvollständige gespeicherte Berichte.
Restrisiken: bereits versendete E-Mail/Push/Telegram-Texte mit Beträgen lassen sich nicht zurückrufen; LiveView-Absturzprotokolle drucken den Socket
(gilt für alle LiveViews, bestand vorher); die entpackte Berichtsgröße ist auf 512 MiB begrenzt und liegt im Speicher.

#### Wünsche an das Fundament

Keine offenen. Umgesetzt durch das Fundament: Queue `sales`, Scheduler-Takt, Navigation/Settings-Eintrag, Icons (`revenue`, `trend`, `tag`), Chart-Farbtokens
`--chart-1..8`, Gettext-Domänen `sales`/`aso`, Demo-Hook (`Sales.DemoData.seed/1`), `@counted`-Tabellen, tägliche ASO-Metadatensynchronisation im `SalesSync`-Job.

<!-- end:Sales -->

### Integration

<!-- section:Integration – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Tests: **SCH** `test/reviewrelay/workers/scheduler_test.exs` · **ND** `test/reviewrelay/notifications/delivery_test.exs` ·
**TP** `test/reviewrelay/telegram/poller_test.exs` · **AP** `test/reviewrelay/ai/processing_test.exs` ·
**IA** `test/reviewrelay/intelligence/automation_test.exs` · **IPL** `test/reviewrelay/insights/pipelines_test.exs` ·
**SI** `test/reviewrelay/settings/integrations_test.exs` · **ST** `test/reviewrelay/reviews/stores_test.exs` ·
**INT** `test/reviewrelay_web/integration/*.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| worker | reconcileTenants | ReviewRelay.Workers.Scheduler (liest die aktiven Mandanten bei jedem Tick) | ✅ | SCH |
| worker | tenantStillEnabled guard | ReviewRelay.Workers.TenantJob.with_enabled_tenant/2 in jedem perform/1 (`{:cancel, :tenant_disabled}`) | ✅ | SCH |
| worker | runDelivery | ReviewRelay.Workers.Delivery → ReviewRelay.Notifications.Delivery.run_tenant/1 (15 s, Queue `delivery`) | ✅ | SCH, ND |
| worker | delivery: new review / SLA / draft-ready notifications | Delivery-Schritte `new_reviews`, `sla`, `drafts` | ✅ | ND |
| worker | delivery: processWebhookEventBridge | Delivery-Schritt `bridge` (Webhooks.process_bridge/1) | ✅ | ND, test/reviewrelay/notifications/webhooks_test.exs |
| worker | delivery: emails, push, telegram notifications | Delivery-Schritte `email`, `push`, `telegram` | ✅ | ND |
| worker | delivery: processDailyDigests | Delivery-Schritt `digests` | ✅ | ND |
| worker | delivery: processWebhookDeliveries(25) | Delivery-Schritt `webhooks` (zuletzt) | ✅ | ND |
| worker | runProcessing | ReviewRelay.Workers.Processing.run/2 (60 s, Queue `processing`; Reihenfolge pro Bereich gebündelt, Entscheidung 12; gemeinsame Unique-Spur mit StorePoll: nie zwei Läufe je Mandant) | ✅ | SCH |
| worker | pollAllReviews + pollAllGooglePlayReviews + mapReviewVersions | ReviewRelay.Workers.StorePoll → ReviewRelay.Reviews.Poller.poll_tenant/2 (unique auf `tenant_id`+`lane` über beide Worker, wie `processingRunning`) | ✅ | SCH, ST |
| worker | syncAllReleaseNotes | StorePoll mit Takt `release_notes` (6 h) → Poller.sync_release_notes/1 | ✅ | ST |
| worker | processReviewEnrichment(8), processAutomaticReviewClassifications | ReviewRelay.AI.Processing.run_tenant/2 | ✅ | AP |
| worker | applyTriageRules, detectProductIncidents, detectFeatureRequests, processTrendAlerts | Intelligence.Processing.run_base/1 + Notifications.Delivery.run_trend_alerts/1 | ✅ | IA, test/reviewrelay/notifications/workflow_test.exs |
| worker | syncGithubIssueStates, syncFeatureRequestGithubStates | Intelligence.Processing.run_base/1 | ✅ | IA, test/reviewrelay/intelligence/product_intelligence_test.exs |
| worker | processFollowupCampaigns(5), processDraftBacktranslations(5) | Intelligence.Processing.run_base/1, AI.Processing.run_tenant/2 | ✅ | IA, AP |
| worker | syncSupportTickets(20) → runExtensionAutomation | ReviewRelay.Settings.Processing.run_tenant/2 | ✅ | SI |
| worker | processStyleLearning(40) | AI.Processing.run_tenant/2 mit Takt `style_learning` (10 min) | ✅ | AP |
| worker | runAdvancedIntelligence + applySeveritySla | Insights.Processing (Takt `advanced`) → Intelligence.Processing.run_periodic/2 | ✅ | IPL, IA |
| worker | runScheduledInsights + runV7Governance | Insights.Processing (Takt `hourly`) | ✅ | IPL |
| worker | pollAllCompetitors + pollAllFeedbackSources | Intelligence.Processing.run_periodic/2 (Takt `hourly`) | ✅ | IA |
| worker | processCollaborationNotifications(20) | Notifications.Delivery.run_collaboration/1 (Takt `collaboration`, 5 min) | ✅ | test/reviewrelay/notifications/collaboration_test.exs |
| worker | runScheduledRestoreDrill | Settings.Processing (Takt `restore_check` stündlich für den Drill, `restore_test` alle 6 h für den externen Restore-Test) | ✅ | SI, test/reviewrelay/settings/backups_test.exs |
| worker | ensureTelegramLoops | ReviewRelay.Telegram.Bots.reconcile/1 (alle 10 s, nur auf dem Oban-Leader, DynamicSupervisor `ReviewRelay.Telegram.BotSupervisor`; ein Lesefehler stoppt laufende Poller nicht) | ✅ | TP |
| worker | runTelegramLoop | ReviewRelay.Telegram.Poller | ✅ | TP |
| integration | Bereichsübergreifende Verträge | siehe „Integration“-Notizen in jedem Abschnitt | ✅ | INT, alle Bereichstests |

**Integration (2026-10-31) – Zusammenfassung**

* Schreibzugriffe auf Notifications-Ressourcen nur über deren benannte Aktionen (`:save`/`:edit`/`:remove`/`:link`);
  die generischen `create`/`update` bleiben dem System-Actor vorbehalten.
* Keine Stub-Aufrufe mehr: alle dynamisch aufgerufenen Verträge (`Reviews.Deps`, `Public.Contracts`,
  `Notifications.Ext`, `Intelligence.Util.contract/1`, `Settings.Contracts`) zeigen auf existierende Funktionen; die
  Dispatch-Module bleiben als Test-Nahtstellen. `grep -rn not_implemented lib` ist leer.
* Kopien fremder Logik entfernt: `Reviews.Similarity`, `Insights.IntelText`, Stoppwortliste in `Insights.Text`,
  `Insights.AnalyticsData.page_data/ai_cost`, `InsightEngine.release_health`, `Intelligence.StatusSources.acknowledge_gate`,
  Validierungs-/Verschlüsselungskopien in `Auth.Integrations`, `Insights.CollaborationChannels`,
  `Intelligence.ApprovalRules`, `Reviews.Labels`, Share-Link-Erzeugung in `Insights.EvidenceShares`.
* Offene Entscheidungen des Fundaments: Auth 5 (Audit-Actor `web:<email>`), AI 1 (`UserError`-Detail) und 3 (Index),
  Insights 2 (`NULLS NOT DISTINCT`), Notifications 4 (Zeitzonendatenbank, optional); Phase 3 (Umbenennung, README) und
  Phase 4 stehen noch aus.

**Phase 4 – Paritäts-Review (`docs/reviews/parity-review.md`), Fixes**

| Befund | Umsetzung | Tests |
|---|---|---|
| P1-1 Publish-Ergebnis | `Publishing.publish_draft/5` liefert `state` (Review-Status), `store_state`, `approval` (TS-Form via `Publishing.approval_json/1`, `reason` → `policyName`); Store-Publish schreibt Draft/Review-Update und genau ein Audit-Ereignis je Quelle (TS-Detailform); REST, Telegram, Slack/Teams wiederholen nichts mehr; Test-Stubs mit echter Ergebnisform | `test/reviewrelay_web/public/v1_api_test.exs`, `test/reviewrelay/telegram/handler_test.exs`, `test/reviewrelay/notifications/collaboration_test.exs` (echter Publishing-Pfad, gemocktes App Store Connect) |
| P1-2 Überlappung | StorePoll und Processing in einer Unique-Spur (`TenantJob.lane_args/2`); Scheduler rückt Takte/`poll_at` nur bei echtem Insert vor | `test/reviewrelay/workers/scheduler_test.exs` |
| P1-3 Restore im Betrieb | `ReviewRelay.Release.restore_server/2`, `restore_tenant/2`, `check/0`, `cli/1`; `rel/overlays/bin/restore-server`, `restore-tenant`, `db-check`; `Settings.ServerRecovery.restore/3`, `Settings.DbCheck`; Entscheidung 15 | `test/reviewrelay/settings/release_restore_test.exs` |
| P1-4 Settings-Takte | `from_scheduler/2` war schon behoben; Restore-Test eigener 6-h-Takt `restore_test` | `test/reviewrelay/settings/integrations_test.exs` |
| P1-5 Offline-Composer | QueueNotice-Port im Hook `OfflineComposer`: lokale Kopie, „Ins Eingabefeld übernehmen“, „Lokale Kopie verwerfen“ | JS; im Browser geprüft (Demo-Modus, Konflikt-Operation in IndexedDB: Anzeige, Übernehmen, Verwerfen) |
| P2 Inbox Zero | Viewer → „Keine Berechtigung.“ (auch claim) | `test/reviewrelay/reviews/work_queue_test.exs` |
| P2 Freigaben | `Publishing.publish/5` mit angezeigter `edit_version`; Gate-Warnung/-Sperre → Quality-Gate-Seite; Feedback auf `/reviews/:id` | `test/reviewrelay_web/notifications/admin_pages_test.exs` |
| P2 Quality-Gate-Seite | nach Fehlern zurück auf `/reviews/:id` (kein veralteter editVersion) | `test/reviewrelay_web/reviews/reviews_live_test.exs` |
| P2 „Alle N Treffer“ | Hook `BulkBar` setzt `data-page-full` | JS; im Browser geprüft (50 von 91 gewählt → Option sichtbar) |
| P2 Scheduler-Takte | siehe P1-2 | `scheduler_test.exs` |
| P2 Telegram | Lesefehler stoppt laufende Poller nicht; Audit `telegram:<id>` + verknüpfter Benutzer, Entwurf mit `created_by_user_id` | `test/reviewrelay/telegram/poller_test.exs`, `handler_test.exs` |
| P2 offene LiveViews / P2 chunked Bodies | Sicherheits-Agent | – |
| P3 | Mandanten-Umschalter (Slug im Audit, kein Crash, leeres Formular); Formulare nach Erfolg leer (Eskalation, Vorlage/Label, Feedback/Quelle); Erwähnungs-Muster; Approval-Audit-Form; Gate-Meldungen über `IntelI18n`; Composer `required` + KI-Hinweis-Reset; Sprachnamen (E. 10); Tagesgrenzen UTC (E. 11); Label-Beschreibung `NULL`; Aktivitätslink ohne Titel; Status-Filter-Reihenfolge; Klassifizierung nur aktive Labels (E. 13); Telegram-Ziel-Meldungen + kein Crash; leeres Laufzeit-Intervall; `ReturnTo` löst Punkt-Segmente auf; `:machine_api` ohne 406; Offline-`expectedVersion` als Zahl-String; v1-Zeitstempel/Cursor (E. 16); Schrittfolge (E. 12); Leader-Knoten (E. 14); Demo-Seed-Test ohne Debug-Ausgabe (geprüft); `/insights`-Zeile korrigiert. OIDC-Domain-Cache beim Umschalten: Sicherheits-Agent | `test/reviewrelay_web/parity/p3_parity_test.exs`, `test/reviewrelay/runtime_secrets_test.exs` |
| TS-Prüfungen ohne ExUnit | `db-test` → `test/reviewrelay/parity/db_schema_test.exs`; `runtime-test` → `runtime_secrets_test.exs` (`ReviewRelay.RuntimeSecrets` aus `runtime.exs` extrahiert); `security-test` :46/:52-58/:136-141 → `test/reviewrelay/parity/security_checks_test.exs`, :199-218 → `release_restore_test.exs`; `tenancy-test` :122-135 → `release_restore_test.exs`; `web-security-test` :33-44/:102 → `test/reviewrelay_web/parity/web_security_checks_test.exs`; `review-regression-test` :169-180/:317-327 → `test/reviewrelay_web/parity/tenant_access_checks_test.exs`, :438-443/:600-610 → `test/reviewrelay/parity/regression_checks_test.exs`; Worker-Takte/Überlappung → `scheduler_test.exs`. Chunked Bodies: Sicherheits-Agent | siehe Spalte links |
<!-- end:Integration -->

### Import

<!-- section:Import – Datenübernahme aus der Node-Version (Entscheidung 1) -->

Tests: **IMP** `test/reviewrelay/sqlite_import_test.exs` (SQLite-Fixtures mit exqlite, Hashes/Secrets aus den
Node-Algorithmen) · **SCR** `test/reviewrelay/auth/scrypt_test.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| script | Datenverzeichnis der Node-Version (`npm run demo:seed`, Produktion) | `mix reviewrelay.import_sqlite --data-dir <pfad> [--source-key <hex>]` → `ReviewRelay.SQLiteImport` (Kontroll-DB + `tenants/<id>.db`, Typabbildung pro Postgres-Spalte, FK-Reihenfolge, Selbstreferenzen, Trigger aus, idempotent, Zeilenzählung mit Fehlschlag bei Abweichung) | ✅ | IMP (Import, Zählungen, zweiter Lauf idempotent, Secrets mit neuem Key lesbar, Trigger unverändert, Mandantenisolation, Abweichung → Fehler, Schlüsselquellen); Ende-zu-Ende mit echten `demo:seed`-Daten (e54ca92) geprüft |
| script | – (Produktion läuft als Release) | `ReviewRelay.Release.import_sqlite/2` + `rel/overlays/bin/import-sqlite` (`REVIEWRELAY_IMPORT_SOURCE_KEY`) | ✅ | IMP (Release-Befehl) |
| lib | src/lib/crypto.ts (Schlüsselwechsel) | `ReviewRelay.Crypto.decrypt_with_master_key/3` (Secrets der Quelle), Neuverschlüsselung im Import | ✅ | IMP |
| lib | src/lib/passwords.ts, src/lib/scrypt-params.ts | scrypt-NIF `native/rr_scrypt` (Crate `scrypt` 0.11, `rustler` =0.36.2) + `ReviewRelay.Auth.Scrypt` + Rehash beim Login (`Auth.Login`) | ✅ | SCR (Node-Vektoren, RFC-7914-Vektor, Parametergrenzen auch in der NIF, FIFO max. 2, abgebrochene Aufrufer), IMP (Login mit scrypt2/Legacy, Server-Admin, Rehash auf Argon2id) |
<!-- end:Import -->

## Demo

`ReviewRelay.DemoSeed` (`mix reviewrelay.demo_seed [--force]`, Port von `src/scripts/demo-seed.ts`) legt den
Mandanten „Demo Workspace“ (Slug `demo`) mit drei Apps (Pulse Fitness iOS, Haushaltsbuch Plus Android, Kochbuch Pro
iOS + Android), rund 200 Reviews (de/en/es/fr, letzte 90 Tage, alle Arbeitsstatus, Entwürfe in jedem Status,
Freigaben mit Quality-Gate, Notizen mit @Erwähnungen, Eskalationen, Revisionen, Übersetzungen) und der gesamten
Arbeitsbereich-Konfiguration an. Abgeleitete Daten (Triage, Incidents, Feature-Requests, Release-Risiko/-Gates,
Insights, Wissensgraph, Executive Briefs, Board Packs, App-Health) berechnet der echte Verarbeitungslauf
(`Workers.Processing.run/2`, zweimal); Produktentscheidungen (Incident → Known Issue, Outage-Modus, Roadmap,
Follow-up-Kampagne, Evidence Pack, Support-Hand-off, Benachrichtigungen) laufen über die Domänenfunktionen der
Bereiche. Alle Zeiten sind relativ zu „jetzt“. OpenAI ist nicht konfiguriert; KI-Ergebnisse (Übersetzungen,
KI-Nutzung, Stilvorschläge, Quality-Gate) sind gespeicherte plausible Ergebnisse. Store-Verbindungen sind
deaktivierte Platzhalter.

| Konto | Rolle |
|---|---|
| `server-admin@demo.test` | Server-Administration (`/server/login`) |
| `admin@demo.test` | Admin |
| `editor@demo.test` | Editor |
| `viewer@demo.test` | Viewer (nur Pulse Fitness und Kochbuch Pro) |

Passwort aller Konten: `DEMO_PASSWORD` oder der lokale Standard aus `ReviewRelay.DemoSeed`; es wird nie geloggt.

**Demo-Modus** (`REVIEWRELAY_DEMO_MODE=1`, Standard aus, `ReviewRelay.DemoMode`) für die öffentliche Demo:

* Keine ausgehenden Verbindungen: `ExternalHTTP.request/3` und `vendor_request/3` sowie der SMTP-Mailer liefern einen
  freundlichen `UserError`; der Scheduler plant keine Store-Polls und startet keine Telegram-Poller; der
  Zustelllauf erzeugt nur In-App-Benachrichtigungen; Wettbewerber- und Feedback-Quellen werden nicht abgefragt.
* `DemoMode.guard/1` verweigert mit Hinweis: Passwortänderung, 2FA, „überall abmelden“, Passkeys, Benutzer ändern
  oder deaktivieren, API-Tokens anlegen, Mandanten anlegen/deaktivieren (Server), Datenbank-Backup und
  Recovery-Export.
* Die Login-Seite zeigt „Eigene Demo starten“ und (eingeklappt) die gemeinsamen Demo-Konten mit Passwort und
  Ein-Klick-Anmeldung.
* **Sandbox pro Besucher** (`ReviewRelay.DemoMode.Sandbox`): `/demo` (`ReviewRelayWeb.DemoLive.Start`) und die
  Login-Seite posten an `POST /api/demo/start` (`ReviewRelayWeb.DemoController`, höchstens
  `REVIEWRELAY_DEMO_STARTS_PER_IP_HOUR` = 5 pro IP und Stunde). Jeder Besucher bekommt einen eigenen Mandanten
  (Slug `demo-s-<token>`, `DemoSeed.run(slug:, email_domain:, password:, server_admin: false)`, Konten
  `admin|editor|viewer@<token>.sandbox.demo.test` mit Zufallspasswort) und ist als Admin angemeldet. Das Banner
  (`ReviewRelayWeb.DemoComponents.banner/1`, in `Layouts.app`/`Layouts.settings`) zeigt die Laufzeit, wechselt die
  Rolle (`/api/demo/switch`, nur in der eigenen Sandbox) und setzt zurück (`/api/demo/reset`, gleicher Besuch, neue
  Sandbox). `ReviewRelay.Workers.DemoSandboxes` (Cron jede Minute, beim Start und nach jeder Vergabe) löscht
  Sandboxen nach `REVIEWRELAY_DEMO_SANDBOX_HOURS` (24) bzw. `REVIEWRELAY_DEMO_IDLE_HOURS` (3) ohne Aktivität und hält
  `REVIEWRELAY_DEMO_POOL_SIZE` (3) fertige Sandboxen bereit; höchstens `REVIEWRELAY_DEMO_MAX_SANDBOXES` (100) aktiv.
* **Demo-KI** (`ReviewRelay.AI.DemoResponder`): Im Demo-Modus beantwortet `AI.OpenAI.respond/4` jede Operation
  (Entwurf, Überarbeitung, Übersetzungen, Klassifizierung, Anreicherung, Quality-Gate, Analyst, Verbindungstest)
  deterministisch und im erwarteten Format, bevor ein Zugang aufgelöst wird: kein Key, keine Budget-Reservierung,
  keine Kosten, kein Request. Zweite Sperre in `AI.Transport` (vor dem Bau des Requests), dritte in `ExternalHTTP`.
  `DemoMode.guard(:ai_provider)` verweigert eigene Anbieter (`AI.Settings.save_openai/2`) und Server-Keys
  (`AI.ServerAccess.save/2`); Transkription wird verweigert.
* **Simuliertes Veröffentlichen** (`DemoMode.simulated_store_response/1`): `Reviews.Publishing.send_to_store/5`
  ruft im Demo-Modus weder Apple noch Google auf, sondern liefert eine Store-Antwort mit Status `PUBLISHED` und einer
  ID `demo-…` (kein Publish-Attempt-Marker). Der restliche Ablauf (Quality-Gate, Freigaben, Audit) läuft unverändert;
  die Erfolgsmeldung nennt die Simulation, die Review-Detailseite zeigt statt „Öffentliche Antwort“ eine Vorschau im
  Store-Stil (`ReviewRelayWeb.DemoComponents.store_preview/1`).
* **Statistik** (`ReviewRelay.DemoMode.Stats`, Tabellen `demo_visits`/`demo_events`, Resources
  `ReviewRelay.Control.DemoVisit`/`DemoEvent`, Migration `20261101155233_demo_statistics`): `ReviewRelayWeb.LiveHooks`
  zählt in einer Sandbox Seitenaufrufe (Pfad mit `:id`), LiveView-Events (ohne Formular-Rauschen; `compose:ai`) und
  den Heartbeat des Banners (Hook `DemoHeartbeat`, alle 30 s bei sichtbarem Tab, höchstens 90 s pro Schlag). Beim
  Start: Referrer-Host (Hook `DemoStart`), `utm_*`, Geräteklasse, Sprache; keine IP, kein User-Agent, kein
  Tracking-Cookie. `/server/demo-stats` (`ReviewRelayWeb.DemoLive.Stats`, nur echte Server-Admins, nicht
  `server-admin@demo.test`): Besucher, Verweildauer, Absprungrate, Trichter, Seiten, Aktionen, Herkunft, Geräte,
  Sprachen für 7/30/90 Tage. Events älter als 90 Tage werden gelöscht.
* Nächtlicher Reset: Oban-Cron `30 3 * * *` (UTC) → `ReviewRelay.Workers.DemoReset` (`DemoSeed.run(force: true)`),
  nur im Demo-Modus in `config/runtime.exs` eingetragen. Beim Start legt `ReviewRelay.DemoMode.Bootstrap` die Demo an,
  wenn der Mandant `demo` fehlt.

Tests: `test/reviewrelay/demo/demo_seed_test.exs` (Seed Ende-zu-Ende, Zählungen, alle Hauptseiten als Demo-Admin,
Editor, Viewer und Server-Admin), `test/reviewrelay/demo/demo_mode_test.exs` (Sperren, ausgehende Verbindungen,
Login-Seite, Reset-Job, Bootstrap), `test/reviewrelay/demo/demo_ai_test.exs` (alle KI-Funktionen ohne HTTP und ohne
Nutzungszeilen, Sperren für Keys), `test/reviewrelay/demo/demo_publish_test.exs` (Veröffentlichen in App Store und
Google Play ohne Verbindung und ohne HTTP, Store-Vorschau), `test/reviewrelay/demo/demo_sandbox_test.exs` (eigene Sandboxen, Pool, Grenze,
Ablauf, Zurücksetzen, Zählungen, Metadaten, Aufräumen), `test/reviewrelay_web/demo/demo_web_test.exs` (Startseite,
Start/Rolle/Zurücksetzen, Banner mit Heartbeat, IP-Grenze, Statistikseite nur für echte Server-Admins).
