# MetriOwl – Port nach Elixir / Phoenix / Ash: Paritätsmatrix und Fortschritt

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
| 3 | Integration: Worker-Takte (Scheduler + Oban-Worker), Demo-Seed + Demo-Modus (Abschnitt Demo), Docker/Compose (`/api/health` 200 verifiziert), Umbenennung → MetriOwl, README mit Benchmark | ✅ |
| 4 | Unabhängige Sicherheits- und Paritäts-Reviews (`docs/reviews/`), alle Findings behoben (Paritäts-Fixes: Abschnitt Integration → „Phase 4“), Abschlussprüfung: alle Gates grün, Browser-E2E (Login → Review → KI-Entwurf → Veröffentlichen) mit Dev-Mocks, Docker Compose, Benchmark (README) | ✅ |

## Entscheidungen und Abweichungen

1. **Datenübernahme aus der Node-Version per Import** (ursprünglich „keine Migration“, revidiert durch das Projekt-Briefing).
   *Am 2026-11-26 entfernt:* Mit dem Neustart als MetriOwl auf frischer Datenbank gibt es keinen SQLite-Import, keine
   scrypt-Prüfung importierter Passwörter und keine Rust-Toolchain im Docker-Build mehr. Ursprünglicher Stand:
   `mix metriowl.import_sqlite --data-dir <pfad>` bzw. im Release `bin/import-sqlite`
   (`MetriOwl.Release.import_sqlite/1`, Kern `MetriOwl.SQLiteImport`) übernimmt Kontroll-DB und alle
   Mandanten-DBs vollständig (Abschnitt „Import“ der Matrix). Folgen:
   * Tabellen/Spalten 1:1 (gleicher Generator), Typen pro Postgres-Spalte (0/1 → boolean, ISO-Text → timestamp UTC);
     Mandanten-IDs und alle Primärschlüssel bleiben (API-Tokens, Links gelten weiter). Mandantenzeile erst deaktiviert,
     nach dem Datenimport wie in der Quelle aktiviert; Mandantenschema über `Tenancy.create_schema!/1` ohne Seeds.
   * Je Mandant eine Transaktion mit deaktivierten User-Triggern (`mo_set_tenant_user_triggers/2`, Migration
     `20261031160000_import_helper_functions.exs`), FK-Reihenfolge per topologischer Sortierung, Selbstreferenzen
     erst NULL, dann gesetzt; `ON CONFLICT (<PK>) DO NOTHING` macht den Import idempotent. Am Ende Zeilenzählung je
     Tabelle (Kontrolltabellen: vorhandene Quellzeilen per PK, weil dort schon andere Mandanten liegen können).
   * Secrets (`v2t.`/`v2c.`, auch eingebettet in JSON wie `recovery_codes_json`) werden mit dem Quellschlüssel
     entschlüsselt und mit dem aktuellen `APP_ENCRYPTION_KEY` neu verschlüsselt; `login_directory.email_digest`
     wird neu berechnet.
   * Passwörter: neue Hashes nur Argon2id; importierte scrypt-Hashes (`scrypt2$…`, Legacy `scrypt$…`) prüft eine
     Rust-NIF (`native/mo_scrypt`, Dirty-CPU-Scheduler, max. 2 parallel FIFO, Parametergrenzen wie
     `validScryptParams`), nach erfolgreichem Passwort-Login (Mandant und Server-Admin) Rehash auf Argon2id. Kein
     Rehash bei Step-up/Passwortprüfungen in laufenden Sitzungen: der neue Hash würde die Session-Version und damit
     die laufende Sitzung beenden (die TS-App rehasht ebenfalls nur beim Login). Der Docker-Build-Stage installiert
     dafür eine Rust-Toolchain (rustup, gepinnt 1.88.0); das Laufzeit-Image enthält nur die `.so`.
   * Passwortgeschützte Evidence-Share-Links der Node-Version (scrypt mit Salt-String) werden weiter geprüft.
   * Keine Wiederherstellung von RRBK3/RRSRK3; Backups nur im neuen, eigenen Format. Sessions werden neu ausgestellt
     (Session-Secret der Quelle wird nicht übernommen).
2. **Name MetriOwl** (bis 2026-11-26 „ReviewRelay“ unter app.reviewrelay.org, dann umbenannt und Neustart mit frischer
   Datenbank; öffentliche Adresse `https://app.metriowl.com`):
   OTP-App `:metriowl`, Module `MetriOwl`/`MetriOwlWeb`, Mix-Tasks `metriowl.*`, Cookies `metriowl_*`,
   Header `X-MetriOwl-*`. Umgebungsvariablen nur mit Präfix `METRIOWL_` (kein Fallback auf `REVADRA_`), dazu
   die unpräfixierten `APP_ENCRYPTION_KEY`, `SESSION_SECRET`, `DATABASE_URL`, `ALLOW_*`, `EXTERNAL_HTTP_TIMEOUT_MS`,
   `PORT`. Schlüsselableitung `HMAC-SHA256(APP_ENCRYPTION_KEY, "metriowl:tenant:<id>")` bzw.
   `"metriowl:control"`, Format `v2t.`/`v2c.`. (Während Phase 1–2 hieß der Code kurzzeitig „Revadra“; die
   Umbenennung zurück erfolgte mechanisch nach dem Merge.)
3. **Schema pro Mandant**: `tenant_<uuid mit _ statt ->` (Bindestriche sind in Schemanamen unhandlich). Health liefert
   `tenantIsolation: "schema"` statt `"physical"`.
4. **Datentypen**: `*_at`/`*_until` → `utc_datetime_usec`, 0/1-Spalten → `boolean`, JSON-Spalten (`*_json`) bleiben
   Text (Jason im Code), Strings ohne Trimmen/Leer-zu-nil (`allow_empty?: true, trim?: false`), `COLLATE NOCASE` → `citext`.
   Tabellen, Spalten, Indizes (inkl. partieller und Ausdrucks-Indizes) und CHECK-Constraints wurden per Generator aus dem
   SQLite-Schema übernommen (Ergebnis in `lib/metriowl/<domain>/`). Die vier
   SQLite-Trigger sind als PL/pgSQL-Migration portiert (`priv/repo/tenant_migrations/*_tenant_triggers.exs`).
5. **Gepinnte HTTP-Requests über Mint**: `MetriOwl.ExternalHTTP.request/3` verbindet sich per Mint direkt mit der
   geprüften IP (TLS-SNI und Zertifikatsprüfung mit dem Hostnamen), weil Finch-Pools Verbindungen pro Host
   wiederverwenden und nicht pro Request auf eine IP festgelegt werden können. Feste Vendor-APIs laufen über Req/Finch
   (`vendor_request/3`). Kein anderer Code ruft Req, Finch oder Mint direkt auf.
6. **Web Push**: `web_push_encryption` zieht `httpoison` und kollidiert mit Swoosh; verwendet wird `web_push_elixir`
   nur für die Verschlüsselung/VAPID, der Versand läuft über `MetriOwl.ExternalHTTP` (Notifications-Bereich).
7. **Session-Cookie**: Name hängt von der Konfiguration ab (`__Host-metriowl_session`, wenn `METRIOWL_BASE_URL` mit
   `https://` beginnt oder `secure_cookies: true`, sonst `metriowl_session`) statt pro Request, weil der LiveView-Socket
   die Cookie-Optionen beim Start braucht. Das Cookie ist signiert und verschlüsselt.
8. **Credo**: Komplexitätsschwellen für portierte Fachlogik angehoben (CyclomaticComplexity 25, Nesting 4,
   FunctionArity 10, AliasUsage erst ab Verschachtelung > 2 und > 2 Aufrufen, MaxLineLength 130 statt 120 wegen der längeren Modulnamen nach der Umbenennung); alle anderen `--strict`-Checks aktiv.
9. **Sobelow** läuft ohne Ausnahmen: Schemas werden über die geprüfte SQL-Funktion `mo_drop_tenant_schema()` gelöscht,
   Icons kommen aus `priv/static/icons.svg` statt aus Raw-HTML.
10. **Sicherheits-Review (Phase 4)**, bewusste Abweichungen von der TS-App (Details und Tests:
    `docs/reviews/security-review.md`): offene LiveViews prüfen die Sitzung bei jedem Event; Step-up zusätzlich für
    ausgehende Ziele/Zugangsdaten und Server-Aktionen; X-Forwarded-* nur von vertrauenswürdigen Proxys
    (`METRIOWL_TRUSTED_PROXIES`); Rate-Limits für die Maschinen-API; OIDC verknüpft keine bestehenden Admins/2FA-Konten
    und braucht erlaubte Domains; generische Meldung bei vergebener E-Mail; Webhooks zusätzlich mit
    `X-MetriOwl-Timestamp` + `X-MetriOwl-Timestamp-Signature`; optional `METRIOWL_SETUP_TOKEN` für `/setup`.
11. **Sprachnamen** (Review-Detail, „erkannte Sprache“): statt `Intl.DisplayNames` (alle CLDR-Sprachen) eine feste
    Tabelle mit den ~45 Sprachen von App Store/Google Play (CLDR-Namen de/en); andere Codes erscheinen als Code. Keine
    CLDR-Abhängigkeit (Phase-4-Review P3).
12. **Tagesgrenzen in UTC** („heute erledigt“ in Inbox Zero, Tages-Buckets der Auswertungen): die TS-App rechnete mit der
    Zeitzone des Node-Prozesses, und das Docker-Image läuft ohne `TZ`, also in UTC – das Verhalten ist im Betrieb gleich.
    Kein `tz`-Paket; nutzerbezogene Zeitzonen (Ruhezeiten, Digest-Stunde) rechnet weiterhin
    `MetriOwl.Notifications.LocalTime` mit der IANA-Datenbank von PostgreSQL (Phase-4-Review P3).
13. **Reihenfolge im Verarbeitungslauf**: die Schritte laufen pro Bereich gebündelt (`AI.Processing` → `Intelligence.run_base`
    → Trend-Alerts → Settings-Automation → Insights → periodische Intelligence-Schritte → Collaboration) statt exakt in der
    Reihenfolge von `processTenantWork`. Alle Abhängigkeiten bleiben erhalten (Klassifizierung vor Triage, Triage/Incidents/
    Feature-Requests vor Trend-Alerts, Advanced Intelligence vor Severity-SLA, geplante Insights vor Wettbewerber-/Feedback-
    Polls); die übrigen Schritte sind voneinander unabhängig (Phase-4-Review P3).
14. **KI-Kategorisierung auf der Tools-Seite** übernimmt nur aktivierte Labels (wie `classifyAndStoreReview`); die TS-Route
    `/api/reviews/labels/classify` nahm auch ein deaktiviertes Label, falls die KI dessen Slug trotzdem lieferte.
15. **Mehrere Knoten**: nur der Oban-Leader (Peer-Wahl über PostgreSQL) plant Jobs und betreibt die Telegram-Poller
    (`MetriOwl.Workers.Scheduler`); andere Knoten stoppen übrig gebliebene Poller. Ein Knoten ist immer Leader.
16. **Wiederherstellung im Betrieb** über Release-Befehle statt npm-Skripte: `bin/restore-server`, `bin/restore-tenant`,
    `bin/db-check` (`MetriOwl.Release`). Die Sicherheitskopie vor dem Überschreiben ist ein verschlüsselter Export im neuen
    Format (`<Datenverzeichnis>/restore-safety/*.pre-restore-<Zeit>.mosrk|.mobk`, gleiche Passphrase) statt einer
    SQLite-Dateikopie; die Mandanten-Wiederherstellung ist eine einzige Transaktion (Daten + Login-Verzeichnis), ein Fehler
    im Login-Verzeichnis rollt alles zurück.
17. **Zeitstempel der REST-API/MCP** mit Millisekunden wie die gespeicherten TS-Strings; der `nextBefore`-Cursor behält die
    volle Mikrosekunden-Genauigkeit (sonst würden beim Blättern Zeilen übersprungen). Ein nicht parsebarer `before`-Wert
    wird wie in TS als Text verglichen.
18. **KI-Zugang des Servers und eigene Anbieter** (neue Funktion, nicht in der TS-App): Der Server-Admin hinterlegt unter
    `/server/ai` einen Zugang für alle Mandanten ohne eigenen Anbieter (`MetriOwl.AI.ServerAccess`, Tabellen
    `ai_server_settings` und `tenant_ai_policies`): Anbieter, Schlüssel, Modell, Modell für Hintergrundaufgaben, Preise,
    Standard-Kostenlimit und pro Mandant Freigabe und Limit (Standard, eigenes, keins). Mandanten wählen unter `/openai`
    Server-Zugang oder eigenen OpenAI-kompatiblen Anbieter (OpenAI, Anthropic, OpenRouter, eigene HTTPS-URL;
    `MetriOwl.AI.Providers`, Responses API oder Chat Completions, `MetriOwl.AI.Transport`). Neue Spalten in
    `openai_settings`: `access_mode`, `provider`, `base_url`, `api_style`, `fast_model`. Regeln: kein automatischer Wechsel
    vom eigenen auf den Server-Schlüssel; der Server-Schlüssel geht nie an eine URL des Mandanten; ein Wechsel von Anbieter
    oder URL verlangt den Schlüssel neu (und damit die Bestätigung); beim Server-Zugang gelten immer die Server-Modelle
    und das Limit des Server-Admins, das der Mandant nicht ändern kann. Audio-Transkription nur mit OpenAI.

## Bereiche und Zuständigkeiten (Phase 2)

| Bereich | Ash-Domain(s) / Ordner | Routen-Datei | Inventar |
|---|---|---|---|
| Auth | `MetriOwl.Accounts`, Auth-Tabellen in `MetriOwl.Control`, `lib/metriowl/auth/` | `routes/auth.ex` | `docs/inventory/auth.md` |
| Reviews | `MetriOwl.Reviews` | `routes/reviews.ex` | `docs/inventory/reviews.md` |
| Notifications | `MetriOwl.Notifications`, `lib/metriowl/telegram/` | `routes/notifications.ex` | `docs/inventory/notifications.md` |
| AI | `MetriOwl.AI` | `routes/ai.ex` | `docs/inventory/intelligence.md` (AI-Zeilen) |
| Intelligence | `MetriOwl.Intelligence` | `routes/intelligence.ex` | `docs/inventory/intelligence.md` |
| Insights | `MetriOwl.Insights` | `routes/insights.ex` | `docs/inventory/intelligence.md` |
| Settings | `MetriOwl.Settings`, Tenant/Runtime in `MetriOwl.Control` | `routes/settings.ex` | `docs/inventory/server.md` |
| Public | `MetriOwl.Public` | `routes/public.ex` | `docs/inventory/public.md` |

## Paritätsmatrix

### Fundament

<!-- section:Fundament – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/client-ip.ts | MetriOwl.Auth.ClientIP | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/request-limits.ts | MetriOwlWeb.Plugs.BodyLimit | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/request-origin.ts | MetriOwlWeb.Plugs.RequestOrigin | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/return-to.ts | MetriOwlWeb.ReturnTo | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/scrypt-params.ts | MetriOwl.Auth.Scrypt (Rust-NIF `native/mo_scrypt`, Dirty-CPU, `Scrypt.Limiter`: max. 2 parallel, FIFO; Grenzen wie `validScryptParams`) | ✅ | test/metriowl/auth/scrypt_test.exs |
| lib | src/lib/user-error.ts | MetriOwl.UserError | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/ui-labels.ts | MetriOwlWeb.UILabels | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/action-response.ts | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/async-lock.ts | MetriOwl.KeyLock (pg_advisory_xact_lock) | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/crypto.ts | MetriOwl.Crypto | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/data-dir.ts | MetriOwl.Env / DataDir | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db.ts | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/busy-retry.ts | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/connection.ts | obsolete → MetriOwl.Tenancy | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/integrity.ts | MetriOwl.Settings.DbStatus (Diagnose-Seite) + MetriOwl.Settings.DbCheck (`bin/db-check`, Phase 4) | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/performance-indexes.ts | obsolete → tenant migration indexes | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/schema-v1.ts | obsolete → Ash resources + tenant migrations | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/seed.ts | MetriOwl.Tenancy.Seeds | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/db/triggers.ts | tenant migration triggers | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/external-http.ts | MetriOwl.ExternalHTTP | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/flash.ts | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/format.ts | MetriOwlWeb.Format | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/i18n.ts | Gettext + MetriOwlWeb.Plugs.Locale | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/runtime-secrets.ts | MetriOwl.RuntimeSecrets (von `config/runtime.exs` aufgerufen, Phase 4) | ✅ | test/metriowl/runtime_secrets_test.exs |
| lib | src/lib/schema.ts | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/settings-nav.ts | MetriOwlWeb.SettingsNav | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/tenant-context.ts | obsolete → Ash tenant + on_mount | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| lib | src/lib/tenant-extensions.ts | obsolete → tenant migrations | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| table | control_schema_version | obsolete | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | src/components/ServerNav.tsx | Layouts server nav | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | src/app/settings/_components/ui.tsx | MetriOwlWeb.SettingsComponents | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | src/app/settings/_components/SettingsSubnav.tsx | SettingsComponents.subnav | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| route | src/app/api/health/route.ts | MetriOwlWeb.HealthController | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | public/manifest.webmanifest + icons | priv/static | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | PwaRegister.tsx | assets/js/app.js | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |
| component | NetworkStatus.tsx | component + hook | ✅ | test/metriowl/crypto_test.exs, test/metriowl/external_http_test.exs, test/metriowl/tenancy_test.exs, test/metriowl_web/foundation_web_test.exs |

**Integration (2026-10-31):** `MetriOwlWeb.LiveHooks` abonniert für angemeldete Mandanten-Benutzer
`MetriOwl.Notifications.Inbox.subscribe/2` und hält das Assign `nav_counts` (`MetriOwlWeb.NavData.counts/1`) aktuell;
`Layouts.app/1` und `Layouts.settings/1` reichen es als `nav_counts` an `Nav.tenant_nav` weiter (Badge ohne
Seitenwechsel). Views, die die Nachricht selbst brauchen, rufen `LiveHooks.forward_notifications_changed/1`.
`Layouts.settings/1` zeigt die „Zurück zur Einrichtung“-Leiste vor dem Seitenkopf. `NavData` ruft die
Bereichsfunktionen direkt auf. `MetriOwl.Settings.TokenCache` läuft unter der Supervision.
<!-- end:Fundament -->

### Auth

<!-- section:Auth – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/activity/page.tsx | MetriOwlWeb.ActivityLive.Index | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl/auth/access_audit_test.exs |
| page | src/app/login/page.tsx | MetriOwlWeb.AuthLive.Login | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| page | src/app/login/verify/page.tsx | MetriOwlWeb.AuthLive.LoginVerify | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| page | src/app/security/page.tsx | MetriOwlWeb.SecurityLive.Index | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/security_controller_test.exs |
| page | src/app/server/login/page.tsx | MetriOwlWeb.ServerAuthLive.Login | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| page | src/app/server/login/verify/page.tsx | MetriOwlWeb.ServerAuthLive.LoginVerify | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| page | src/app/server/security/page.tsx | MetriOwlWeb.ServerLive.Security (Recovery-Kit-Formular postet an `/api/server/recovery/export` des Settings-Bereichs) | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/security_controller_test.exs |
| page | src/app/settings/api/page.tsx | MetriOwlWeb.SettingsLive.Api (+ MetriOwl.Auth.Integrations für Webhooks/Kanäle) | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl/auth/api_tokens_test.exs |
| page | src/app/settings/sso/page.tsx | MetriOwlWeb.SettingsLive.Sso | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl/auth/oidc_test.exs |
| page | src/app/users/page.tsx | MetriOwlWeb.UsersLive.Index | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl/auth/users_test.exs |
| route | src/app/api/auth/login/route.ts | MetriOwlWeb.SessionController.create + MetriOwl.Auth.Login | ✅ | test/metriowl_web/auth/session_controller_test.exs, test/metriowl_web/auth/web_security_test.exs |
| route | src/app/api/auth/login/verify/route.ts | SessionController.verify_mfa | ✅ | test/metriowl_web/auth/session_controller_test.exs, test/metriowl_web/auth/web_security_test.exs |
| route | src/app/api/auth/logout/route.ts | SessionController.delete | ✅ | test/metriowl_web/auth/session_controller_test.exs, test/metriowl_web/auth/web_security_test.exs |
| route | src/app/api/auth/oidc/callback/route.ts | MetriOwlWeb.OidcController.callback | ✅ | test/metriowl_web/auth/web_security_test.exs, test/metriowl/auth/oidc_test.exs |
| route | src/app/api/auth/oidc/start/route.ts | OidcController.start | ✅ | test/metriowl_web/auth/web_security_test.exs, test/metriowl/auth/oidc_test.exs |
| route | src/app/api/auth/passkey/options/route.ts | MetriOwlWeb.PasskeyController.login_options | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/passkey/verify/route.ts | PasskeyController.login_verify | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/options/route.ts | MetriOwlWeb.ServerPasskeyController.login_options | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/verify/route.ts | ServerPasskeyController.login_verify | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server/login/route.ts | SessionController.create_server | ✅ | test/metriowl_web/auth/session_controller_test.exs |
| route | src/app/api/auth/server/login/verify/route.ts | SessionController.verify_server_mfa | ✅ | test/metriowl_web/auth/session_controller_test.exs |
| route | src/app/api/security/passkeys/delete/route.ts | SecurityLive.Index "delete_passkey" | ✅ | test/metriowl_web/auth/live_test.exs |
| route | src/app/api/security/passkeys/register/options/route.ts | PasskeyController.register_options | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/passkeys/register/verify/route.ts | PasskeyController.register_verify | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/password/route.ts | MetriOwlWeb.SecurityController.password (Controller: stellt das Session-Cookie neu aus) | ✅ | test/metriowl_web/auth/security_controller_test.exs, test/metriowl/auth/regression_test.exs |
| route | src/app/api/security/sessions/route.ts | SecurityController.sessions (others/all, Epoch + PubSub) | ✅ | test/metriowl_web/auth/security_controller_test.exs, test/metriowl/auth/regression_test.exs |
| route | src/app/api/security/totp/route.ts | SecurityController.totp (start/confirm/disable) | ✅ | test/metriowl_web/auth/security_controller_test.exs, test/metriowl/auth/totp_test.exs |
| route | src/app/api/server/security/passkeys/delete/route.ts | ServerLive.Security "delete_passkey" | ✅ | test/metriowl/auth/passkeys_test.exs, test/metriowl_web/auth/live_test.exs |
| route | src/app/api/server/security/passkeys/register/options/route.ts | ServerPasskeyController.register_options | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/server/security/passkeys/register/verify/route.ts | ServerPasskeyController.register_verify | ✅ | test/metriowl_web/auth/passkey_controller_test.exs |
| route | src/app/api/users/create/route.ts | UsersLive.Index "create" → MetriOwl.Auth.Users.create/3 | ✅ | test/metriowl/auth/users_test.exs, test/metriowl_web/auth/live_test.exs |
| route | src/app/api/users/telegram-link/route.ts | UsersLive.Index "telegram_link" → Users.telegram_link/2 | ✅ | test/metriowl/auth/users_test.exs, test/metriowl_web/auth/live_test.exs |
| route | src/app/api/users/update/route.ts | UsersLive.Index "update" → Users.update/3 | ✅ | test/metriowl/auth/users_test.exs, test/metriowl_web/auth/live_test.exs |
| lib | src/lib/access.ts | MetriOwl.Auth.Access + Policy-Checks | ✅ | test/metriowl/auth/access_audit_test.exs, test/metriowl/auth/policies_test.exs |
| lib | src/lib/api-tokens.ts | MetriOwl.Auth.ApiTokens (`authenticate/2`, Header `X-MetriOwl-Tenant`); der Plug für /api/v1 + MCP gehört Public | ✅ | test/metriowl/auth/api_tokens_test.exs |
| lib | src/lib/audit.ts | MetriOwl.Audit (Fundament) + MetriOwl.Auth.EventLabels | ✅ | test/metriowl/auth/access_audit_test.exs |
| lib | src/lib/auth.ts | MetriOwl.Auth.Session + MetriOwl.Auth.Tokens + MetriOwlWeb.UserAuth + MetriOwlWeb.AuthCookies | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl_web/auth/session_controller_test.exs, test/metriowl_web/auth/web_security_test.exs |
| lib | src/lib/ip-throttle-http.ts | MetriOwlWeb.ThrottleResponses | ✅ | test/metriowl_web/auth/session_controller_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| lib | src/lib/login-throttle.ts | MetriOwl.Auth.LoginThrottle + MetriOwl.Auth.IpThrottle | ✅ | test/metriowl/auth/security_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| lib | src/lib/oidc.ts | MetriOwl.Auth.OIDC | ✅ | test/metriowl/auth/oidc_test.exs, test/metriowl_web/auth/web_security_test.exs |
| lib | src/lib/passkeys.ts | MetriOwl.Auth.Passkeys + MetriOwl.Auth.WebAuthn (wax_) | ✅ | test/metriowl/auth/passkeys_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| lib | src/lib/password-change.ts | MetriOwl.Auth.PasswordChange | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl_web/auth/security_controller_test.exs |
| lib | src/lib/passwords.ts | MetriOwl.Auth.Passwords (neue Hashes Argon2id; verifiziert importierte `scrypt2$`/`scrypt$`-Hashes, Rehash auf Argon2id beim Login in `Auth.Login`) | ✅ | test/metriowl/auth/scrypt_test.exs, test/metriowl/sqlite_import_test.exs, test/metriowl/auth/regression_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| lib | src/lib/security-step-up.ts | MetriOwl.Auth.StepUp (+ SecurityComponents.step_up_fields/1) | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl/auth/users_test.exs, test/metriowl_web/auth/live_test.exs |
| lib | src/lib/server-passkeys.ts | MetriOwl.Auth.ServerPasskeys | ✅ | test/metriowl/auth/passkeys_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| lib | src/lib/session-revocation.ts | MetriOwl.Auth.Session (revoke/bump_epoch/revoked?) | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl_web/auth/security_controller_test.exs |
| lib | src/lib/totp.ts | MetriOwl.Auth.TOTP (NimbleTOTP) | ✅ | test/metriowl/auth/totp_test.exs, test/metriowl/auth/regression_test.exs |
| table | users | MetriOwl.Accounts.User (Aktionen update_account/set_telegram/update_security/record_login) | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/users_test.exs |
| table | user_app_access | MetriOwl.Accounts.UserAppAccess | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/access_audit_test.exs |
| table | audit_logs | MetriOwl.Accounts.AuditLog (append-only) | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/access_audit_test.exs |
| table | oidc_settings | MetriOwl.Accounts.OidcSetting | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/oidc_test.exs |
| table | oidc_states | MetriOwl.Accounts.OidcState | ✅ | test/metriowl/auth/oidc_test.exs |
| table | api_tokens | MetriOwl.Accounts.ApiToken (revoke/touch) | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/api_tokens_test.exs |
| table | webauthn_credentials | MetriOwl.Accounts.WebauthnCredential | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/tenancy_auth_test.exs, test/metriowl/auth/passkeys_test.exs |
| table | webauthn_challenges | MetriOwl.Accounts.WebauthnChallenge | ✅ | test/metriowl/auth/passkeys_test.exs |
| table | oidc_identities | MetriOwl.Accounts.OidcIdentity | ✅ | test/metriowl/auth/oidc_test.exs |
| table | server_admins | MetriOwl.Control.ServerAdmin (update_security/record_login) | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl_web/auth/session_controller_test.exs |
| table | login_directory | MetriOwl.Control.LoginDirectory (Fundament) | ✅ | test/metriowl/auth/tenancy_auth_test.exs, test/metriowl/auth/security_test.exs |
| table | control_audit_log | MetriOwl.Control.ControlAuditLog (Fundament) | ✅ | test/metriowl_web/auth/session_controller_test.exs |
| table | login_throttles | MetriOwl.Control.LoginThrottle | ✅ | test/metriowl/auth/security_test.exs, test/metriowl/auth/policies_test.exs |
| table | server_webauthn_credentials | MetriOwl.Control.ServerWebauthnCredential | ✅ | test/metriowl/auth/policies_test.exs, test/metriowl/auth/passkeys_test.exs |
| table | server_webauthn_challenges | MetriOwl.Control.ServerWebauthnChallenge | ✅ | test/metriowl/auth/passkeys_test.exs, test/metriowl/auth/policies_test.exs |
| table | mfa_totp_replay_guard | MetriOwl.Control.MfaTotpReplayGuard | ✅ | test/metriowl/auth/totp_test.exs, test/metriowl/auth/policies_test.exs |
| table (lazy) | revoked_sessions | MetriOwl.Control.RevokedSession | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl/auth/policies_test.exs |
| table (lazy) | account_session_epoch | MetriOwl.Control.AccountSessionEpoch | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl/auth/policies_test.exs |
| table (lazy) | ip_throttles | MetriOwl.Control.IpThrottle | ✅ | test/metriowl/auth/security_test.exs, test/metriowl/auth/policies_test.exs |
| table (lazy) | security_step_up_windows | MetriOwl.Control.SecurityStepUpWindow | ✅ | test/metriowl/auth/regression_test.exs, test/metriowl/auth/policies_test.exs |
| component | src/components/PasskeyLogin.tsx | hook PasskeyLogin (`assets/js/hooks/auth.js`) + SecurityComponents.passkey_login/1 | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| component | src/components/ServerPasskeyLogin.tsx | same hook, `data-endpoint=/api/auth/server-passkey` | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| component | src/components/PasskeyRegister.tsx | hook PasskeyRegister + SecurityComponents.passkey_register/1 | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl_web/auth/passkey_controller_test.exs |
| component | src/components/StepUpFields.tsx | SecurityComponents.step_up_fields/1 | ✅ | test/metriowl_web/auth/live_test.exs, test/metriowl/auth/users_test.exs |

Testfälle aus den TS-Skripten (der Testname nennt den Fall): `security-test` (Throttle 9/10/clear, Client-IP,
Per-IP-Limits, Step-up-IP-Bucket, Kontrolltabellen, zweisprachiger UserError) → `security_test.exs`;
`web-security-test` (Login-CSRF, Seiten-CSP vs. API, `__Host-`-Cookies, Pending-Login bei Sessionstart verworfen,
OIDC-State-Cookie-Pfad, Flash statt URL, OIDC-Fehler nicht gespiegelt, SSO-Start ununterscheidbar) →
`web_security_test.exs`; `tenancy-test` (Login-Directory eindeutig, doppelte E-Mail abgelehnt, keine Klartext-E-Mails,
Passkeys isoliert, nur v2t/v2c, WebAuthn-Tabellen pro Mandant) → `tenancy_auth_test.exs` (der Restore-Fall gehört dem
Settings-Bereich); `review-regression-test` (MFA-Begin/Confirm vs. Session-Version, paralleler Step-up-Throttle,
Passwortwechsel, jti-/Epoch-Revocation, Sudo-Fenster) → `regression_test.exs`.

Entscheidungen des Auth-Bereichs:

* **Pending-MFA-Login** liegt signiert (`MetriOwl.Auth.Tokens`, 10 min, an die Versionsprüfsumme gebunden) im
  verschlüsselten Session-Cookie (`__Host-metriowl_session` über HTTPS) statt in einem eigenen Cookie; der Sessionstart
  verwirft ihn. Grund: die Verify-LiveViews sehen nur die Session. Das **OIDC-State-Cookie** bleibt ein eigenes Cookie
  (`__Host-metriowl_oidc_state`, Path=/ über HTTPS; `metriowl_oidc_state`, Path=/api/auth/oidc über HTTP).
* Passwort-, Sitzungs- und TOTP-Formulare posten wie in der TS-App an `/api/security/{password,sessions,totp}`
  (`MetriOwlWeb.SecurityController`), weil sie das Session-Cookie neu ausstellen oder beenden; offene LiveViews des Kontos
  bekommen `:sessions_revoked`. Passkey-Entfernen und alle Benutzer-, API- und SSO-Formulare sind LiveView-Events.
* Neue API-Tokens und Webhook-Secrets werden einmalig auf der Seite angezeigt (statt auf einer eigenen HTML-Seite).
* WebAuthn mit `wax_`: Optionen und Antworten im WebAuthn-JSON-Format (base64url), eigener Hook statt
  `@simplewebauthn/browser`; Public Keys als JSON-COSE-Map gespeichert; ein Zähler-Rückschritt wird abgelehnt.
  Umgebungsvariablen `METRIOWL_WEBAUTHN_ORIGIN` / `METRIOWL_WEBAUTHN_RP_ID`.
* Step-up: das 10-Minuten-Fenster gilt nur für Mandanten-Sessions (`security_step_up_windows`: gehashte jti + Konto);
  Server-Admins werden pro Aktion geprüft (`StepUp.verify/3` akzeptiert `stepUpPassword`/`stepUpCode` oder
  `password`/`code`).
* Der API-Token-Header heißt `X-MetriOwl-Tenant`. Der Passwort-Rehash beim Login entfällt (nur Argon2id).
* `MetriOwlWeb.Plugs.Session` (in `session_config.ex`, gehört Auth) holt die Session jetzt sofort (`fetch_session`):
  vorher scheiterte jede Anfrage über `:browser`/`:session_api` ohne vorhandene Test-Session an „session not fetched“
  (`fetch_live_flash`/`fetch_flash`).
* Nicht im Browser-Fenster geprüft (nur ExUnit/LiveViewTest): Darstellung/CSS der Seiten und der echte WebAuthn-Dialog
  (der Ablauf ist mit einem Software-Authenticator Ende zu Ende getestet).

#### Wünsche an das Fundament

1. **Body-Limits vor dem Parsen**: `Plug.Parsers` im Endpoint liest bis 27 MB, bevor die Routen-Limits greifen. Die
   Auth-Endpunkte prüfen Content-Length (16 KB Login/MFA/Passwort, 4 KB Sitzungen, 16/64 KB Passkeys); chunked Bodies
   sind aber nur durch das globale Limit begrenzt. Bitte pfadabhängige Längen im `body_reader` (z. B. 64 KB für
   `/api/auth/`, `/api/security/`, `/api/server/security/`) oder einen eigenen Parser-Plug pro Pipeline.
2. **Revocation-Redirect für Server-Admins**: `MetriOwlWeb.LiveHooks` leitet bei `:sessions_revoked` immer nach `/login`;
   für `kind: :server_admin` bitte nach `/server/login`.
3. **Client-IP in LiveViews**: `connect_info` liefert nur `x-*`-Header und `peer_data`; ein über
   `METRIOWL_CLIENT_IP_HEADER` konfigurierter Header (z. B. `cf-connecting-ip`) fehlt dort. Bitte die beim HTTP-Request
   ermittelte Client-IP in die Session legen (z. B. `"client_ip"` per Plug in `:browser`) oder den Header in
   `connect_info` aufnehmen; der Step-up in LiveViews nutzt bis dahin X-Forwarded-For/peer.
4. **Notifications-Vertrag** für den Knopf „Test-Review senden“ (TS `sendReviewToCollaboration`):
   `MetriOwl.Notifications.Collaboration.send_review(tenant_id, review_id) :: {:ok, %{sent: n, failed: n}}` als
   dokumentierte Stub-Funktion; `SettingsLive.Api` ruft sie, sobald es sie gibt (bis dahin Fehlermeldung).
5. `MetriOwl.Actor.audit_label/1` schreibt `web:<email>`, die TS-Admin-Routen schrieben `web:<username>`; bitte
   entscheiden, ob das angeglichen werden soll (die Aktivitätsseite löst `user_id` ohnehin auf).
6. `mix credo --strict` meldet schon im Fundament-Stand zwei Fremddateien (`lib/metriowl/notifications/core.ex:9`,
   `lib/metriowl/reviews/quality_gate.ex:9`, „More than 3 quotes“).


**Integration (2026-10-31):** `MetriOwl.Auth.Integrations` delegiert an `MetriOwl.Notifications.Webhooks.save_endpoint/2`,
`delete_endpoint/2` (benannte Aktionen, Audit `webhook.*` dort) und an `MetriOwl.Insights.CollaborationChannels`
(Kanäle, Zuordnung, `collab_test` über `MetriOwl.Notifications.Collaboration.send_review/2`). Eigene Validierung,
Verschlüsselung und Audit-Duplikate entfernt. Wünsche: 1 (`MetriOwlWeb.Plugs.EarlyBodyLimit` vor `Plug.Parsers` +
Routengrenzen), 2 (`/server/login` bei Revocation), 3 (`MetriOwlWeb.Plugs.ClientIPSession` legt die Client-IP in die
Session), 4 und 6 erledigt; 5 (`web:<email>` statt `web:<username>`) ist eine Entscheidung des Fundaments (offen gelassen).
<!-- end:Auth -->

### Reviews

<!-- section:Reviews – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/apps/page.tsx | MetriOwlWeb.AppsLive.Index | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| page | src/app/connections/page.tsx | MetriOwlWeb.ConnectionsLive.Index | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| page | src/app/page.tsx | MetriOwlWeb.DashboardLive (+ Onboarding-Weiterleitung, SetupCard/SetupStrip, WelcomeCard, Konfigurationshinweise, Backup-Button) | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/work_queue_test.exs |
| page | src/app/reviews/[id]/handoff/page.tsx | MetriOwlWeb.ReviewsLive.Handoff | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/journey/page.tsx | MetriOwlWeb.ReviewsLive.Journey | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/page.tsx | MetriOwlWeb.ReviewsLive.Show | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/quality-gate/page.tsx | MetriOwlWeb.ReviewsLive.QualityGate | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/similar/page.tsx | MetriOwlWeb.ReviewsLive.Similar | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/tools/page.tsx | MetriOwlWeb.ReviewsLive.Tools | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/inbox-zero/page.tsx | MetriOwlWeb.ReviewsLive.InboxZero | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/work_queue_test.exs |
| page | src/app/reviews/page.tsx | MetriOwlWeb.ReviewsLive.Index | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/work_queue_test.exs |
| page | src/app/reviews/views/page.tsx | MetriOwlWeb.ReviewsLive.SavedViews | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| page | src/app/templates/page.tsx | MetriOwlWeb.TemplatesLive.Index | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/apps/create-android/route.ts | AppsLive.Index "create_android" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/stores_test.exs |
| route | src/app/api/apps/update/route.ts | AppsLive.Index "save_app" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/connections/create/route.ts | ConnectionsLive.Index "create" → MetriOwl.Reviews.Connections (.p8 ≤64KB, read in the browser) | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/connections/delete/route.ts | ConnectionsLive.Index "delete" → MetriOwl.Reviews.Connections | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/connections/sync/route.ts | ConnectionsLive.Index "sync" → MetriOwl.Reviews.Connections/AppStore.sync_apps | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/connections/update/route.ts | ConnectionsLive.Index "update" → MetriOwl.Reviews.Connections | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/assign/route.ts | ReviewsLive.Show/Index "assign"/"claim" → MetriOwl.Reviews.Actions | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/bulk/route.ts | ReviewsLive.Index "bulk" → MetriOwl.Reviews.Bulk | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/escalate/route.ts | ReviewsLive.Tools "escalate" → MetriOwl.Reviews.Tools | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/export/route.ts | MetriOwlWeb.ReviewExportController | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/work_queue_test.exs, test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/handoff/attachment/[submissionId]/route.ts | MetriOwlWeb.HandoffAttachmentController | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/handoff/route.ts | ReviewsLive.Handoff "create_link" (link shown once in the page, never in the URL) | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/inbox-zero/route.ts | ReviewsLive.InboxZero "decide" → MetriOwl.Reviews.InboxZero | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/integrations/route.ts | ReviewsLive.Tools "integration" (translate_review/backtranslate_draft/support_ticket/spam_set) | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/notes/route.ts | ReviewsLive.Show "add_note" → MetriOwl.Reviews.Workspace | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/poll/route.ts | DashboardLive "poll_now" → MetriOwl.Reviews.Poller.poll_tenant/2 | ✅ | test/metriowl/reviews/stores_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/templates/use/route.ts | ReviewsLive.Show "compose" (intent template) → Workspace.apply_template | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/views/create/route.ts | ReviewsLive.SavedViews "save" | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/views/delete/route.ts | ReviewsLive.SavedViews "delete" | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/ai/route.ts | ReviewsLive.Show "compose" (intent ai, start_async) → Workspace.create_ai_draft | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/draft/delete/route.ts | ReviewsLive.Show "delete_draft" → Workspace.delete_ai_draft | ✅ | test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/manual/route.ts | ReviewsLive.Show "compose" (intent save) → Workspace.save_manual_draft | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/publish/route.ts | ReviewsLive.Show/QualityGate "publish" → MetriOwl.Reviews.Publishing | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/create/route.ts | TemplatesLive.Index "create_template" → MetriOwl.Reviews.Templates | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/update/route.ts | TemplatesLive.Index "update_template" → MetriOwl.Reviews.Templates | ✅ | test/metriowl/reviews/workspace_test.exs |
| lib | src/lib/android-apps.ts | MetriOwl.Reviews.AndroidApps | ✅ | test/metriowl/reviews/stores_test.exs |
| lib | src/lib/appstore.ts | MetriOwl.Reviews.AppStore + Publishing.send_to_store/reconcile_attempts | ✅ | test/metriowl/reviews/stores_test.exs |
| lib | src/lib/detail-requests.ts | MetriOwl.Reviews.DetailRequests | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| lib | src/lib/google-play.ts | MetriOwl.Reviews.GooglePlay + token cache (:persistent_term per tenant+connection+fingerprint) | ✅ | test/metriowl/reviews/stores_test.exs, test/metriowl/reviews/workspace_test.exs |
| lib | src/lib/inbox-zero.ts | MetriOwl.Reviews.InboxZero | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| lib | src/lib/quality-gate.ts | MetriOwl.Reviews.QualityGate | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| lib | src/lib/release-notes.ts | MetriOwl.Reviews.ReleaseNotes | ✅ | test/metriowl/reviews/stores_test.exs |
| lib | src/lib/review-actions.ts | MetriOwl.Reviews.Actions | ✅ | test/metriowl/reviews/work_queue_test.exs |
| lib | src/lib/review-bulk.ts | MetriOwl.Reviews.Bulk | ✅ | test/metriowl/reviews/work_queue_test.exs |
| lib | src/lib/review-display.ts | MetriOwl.Reviews.Display + MetriOwlWeb.ReviewComponents | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-service.ts | MetriOwl.Reviews.Poller (poll, snoozes, pending refresh); Telegram bot part → Notifications | ✅ | test/metriowl/reviews/stores_test.exs |
| lib | src/lib/review-work-queue.ts | MetriOwl.Reviews.WorkQueue | ✅ | test/metriowl/reviews/work_queue_test.exs |
| lib | src/lib/saved-views.ts | MetriOwl.Reviews.SavedViews (+ SavedReviewView owner policy) | ✅ | test/metriowl/reviews/workspace_test.exs |
| lib | src/lib/store-links.ts | MetriOwl.Reviews.StoreLinks | ✅ | test/metriowl/reviews/stores_test.exs |
| lib | src/lib/templates.ts | MetriOwl.Reviews.Templates | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | app_store_connections | MetriOwl.Reviews.AppStoreConnection (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl/reviews/stores_test.exs |
| table | google_play_connections | MetriOwl.Reviews.GooglePlayConnection (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl/reviews/stores_test.exs |
| table | apps | MetriOwl.Reviews.App (+ real policies) | ✅ | test/metriowl/reviews/stores_test.exs, test/metriowl/reviews/workspace_test.exs |
| table | reviews | MetriOwl.Reviews.Review (+ real policies) | ✅ | test/metriowl/reviews/work_queue_test.exs, test/metriowl/reviews/stores_test.exs |
| table | review_notes | MetriOwl.Reviews.ReviewNote (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | review_label_assignments | MetriOwl.Reviews.ReviewLabelAssignment (+ real policies) | ✅ | test/metriowl/reviews/work_queue_test.exs |
| table | response_templates | MetriOwl.Reviews.ResponseTemplate (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | review_deliveries | MetriOwl.Reviews.ReviewDelivery (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | review_drafts | MetriOwl.Reviews.ReviewDraft (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs, test/metriowl/reviews/stores_test.exs |
| table | saved_review_views | MetriOwl.Reviews.SavedReviewView (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | review_revisions | MetriOwl.Reviews.ReviewRevision (+ real policies) | ✅ | test/metriowl/reviews/stores_test.exs |
| table | quality_gate_results | MetriOwl.Reviews.QualityGateResult (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | release_notes | MetriOwl.Reviews.ReleaseNote (+ real policies) | ✅ | test/metriowl/reviews/stores_test.exs |
| table | review_external_tickets | MetriOwl.Reviews.ReviewExternalTicket (+ real policies) | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| table | inbox_actions | MetriOwl.Reviews.InboxAction (+ real policies) | ✅ | test/metriowl/reviews/work_queue_test.exs |
| table | review_detail_requests | MetriOwl.Reviews.ReviewDetailRequest (+ real policies) | ✅ | test/metriowl/reviews/workspace_test.exs |
| table | review_publish_attempts | MetriOwl.Reviews.ReviewPublishAttempt (+ real policies) | ✅ | test/metriowl/reviews/stores_test.exs, test/metriowl/reviews/workspace_test.exs |
| component | src/components/reviews/ReviewComposer.tsx | ReviewsLive.Show composer | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/reviews/ComposerLoadButton.tsx | JS.dispatch "composer:load" + ComposerText hook | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewAiDrafts.tsx | ReviewsLive.Show (start_async + PubSub reload of open sessions) | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBulkSelection.tsx | BulkPageToggle/BulkBar hooks + phx-submit "bulk" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewClickableRow.tsx | RowLink hook | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/InboxZeroKeys.tsx | InboxZeroKeys hook | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/MentionTextarea.tsx | MentionTextarea hook | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewWorkspaceHeader.tsx | ReviewComponents.workspace_header/1 | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBits.tsx | ReviewComponents helpers | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| component | src/components/ConfirmSubmitButton.tsx | data-confirm | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-collaboration.ts | MetriOwl.Reviews.Collaboration | ✅ | test/metriowl/reviews/stores_test.exs, test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/reviews/escalations/resolve/route.ts | ReviewsLive.Tools "resolve_escalation" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/operations/page.tsx | MetriOwlWeb.ReviewsLive.Operations | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/classify/route.ts | ReviewsLive.Tools "classify" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/set/route.ts | ReviewsLive.Tools "set_label" | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/operations/route.ts | ReviewsLive.Operations "operation" → MetriOwl.Reviews.Tools | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| lib | src/lib/dashboard.ts | MetriOwl.Reviews.Dashboard | ✅ | test/metriowl_web/reviews/reviews_live_test.exs |
| page | src/app/settings/google-play/page.tsx | MetriOwlWeb.SettingsLive.GooglePlay | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| route | src/app/api/offline/sync/route.ts | MetriOwlWeb.OfflineSyncController | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| lib | src/lib/offline-queue-client.ts | assets/js/hooks/reviews.js (OfflineComposer, IndexedDB "metriowl-offline") | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |
| component | OfflineReviewComposer.tsx + offline queue | hook OfflineComposer | ✅ | test/metriowl_web/reviews/reviews_live_test.exs, test/metriowl/reviews/workspace_test.exs |

**Integration (2026-10-31):** Übersicht komplett wie `page.tsx` (einmalige Weiterleitung nach `/onboarding` über
`MetriOwl.Onboarding.claim_redirect/3`, `SettingsComponents.setup_card/1`/`setup_strip/1`/`welcome_card/1` + Event
`welcome_dismiss`, Konfigurationshinweise aus `MetriOwl.Settings.ConfigStatus.warnings/2`, `backup_button/1` mit
Step-up); Labels über `MetriOwl.AI.Labels`; Rückübersetzung/Review-Übersetzung über `MetriOwl.AI.Drafts.backtranslate_draft/3`
bzw. `translate_review_to/3` (gespeichert wie `translateReviewTo`); Eskalation immer über `Escalations.create/6`;
Quality Gate: Brand-Regeln über `MetriOwl.AI.BrandRules.violations/3`/`context/2`, Kontexttexte aus
`MetriOwl.Intelligence.Context.for_app/3` und `MetriOwl.AI.VocContext.for_review/2`, Review-Text und Kandidat mit
`MetriOwl.AI.Privacy.redact_text/2` geschwärzt (wie `redactForAi`); ähnliche Reviews/Antwortbeispiele/Reviewer-Verlauf
über `MetriOwl.Intelligence.Analytics.similar_reviews/4`, `MetriOwl.AI.ResponseMemory.similar_published_responses/4` und
`MetriOwl.Insights.Advanced.reviewer_journey/2` (`MetriOwl.Reviews.Similarity` entfernt). `ReviewsLive.NotFound` heißt
`NotFoundError`. Alle Wünsche dieses Abschnitts sind erledigt (1: `test_helper.exs` wärmt die Migrationen vor).

**Umsetzung / Abweichungen (Reviews):**

* Lesen immer mit dem Actor (`MetriOwl.Tenancy.opts/1`): die Policies filtern nach App-Zugriff vor LIMIT/COUNT
  (Review/App/ReleaseNote: `AccessibleApp`, alle Review-Kindtabellen: `MetriOwl.Reviews.Checks.AccessibleReview`,
  Verbindungen: nur Admins, Vorlagen: lesen Mitglieder/schreiben Admins, gespeicherte Ansichten: nur eigene Zeilen).
  Schreibende Fachfunktionen prüfen Rolle/Zuweisung wie die TS-Routen und schreiben danach als System
  (optimistisches Locking über `MetriOwl.Reviews.Records.claim_version/4` = atomarer `bulk_update` mit Filter auf
  `edit_version`).
* Verträge anderer Bereiche werden über `MetriOwl.Reviews.Deps` (Laufzeit-Auflösung) aufgerufen, damit Tests sie
  ersetzen können und der Code gegen die dokumentierten Rückgabewerte geschrieben ist.
* Texte: `MetriOwlWeb.ReviewComponents.tx/2,3` (Makro → `dgettext("reviews", en)`, Deutsch steht daneben) und `txc/4`
  (mit Kontext); `reviews.po` wird aus diesen Aufrufen erzeugt.
* Offline-Queue: online laufen Entwurf/Notiz über LiveView-Events (gleiche Prüfungen/Audit wie die TS-Routen); nur
  offline werden sie in IndexedDB `metriowl-offline` vorgemerkt und beim Wiederverbinden über `POST /api/offline/sync`
  synchronisiert.
* .p8-Upload: die Datei wird im Browser gelesen (≤ 64 KB, `.p8`, Hook `P8File`) und als Schlüsseltext gesendet; der
  Server prüft PEM-Marker und Größe wie bisher (keine LiveView-Uploads, keine Dateien auf dem Server).
* Support-Link: wird einmalig in der Seite angezeigt statt als eigene no-store-HTML-Antwort (nie in der URL).
* Ähnliche Reviews, Antwortbeispiele und Reviewer-Verlauf kommen von den Eigentümern (Intelligence, AI, Insights);
  Brand-Regeln über `MetriOwl.AI.BrandRules` (siehe Integration oben).
* Google-Play-Token-Cache: `:persistent_term` je Mandant+Verbindung mit Fingerprint des verschlüsselten Credentials
  (nur ~1 Schreibzugriff pro Stunde und Verbindung; 401 verwirft den Eintrag).
* Google-Play-Reviews werden wie in der TS-App nicht an Telegram gemeldet (`notify_new_review` nur für neue
  App-Store-Reviews und abgelaufene Snoozes); die In-App-Benachrichtigungen erzeugt der Delivery-Pass.

**Wünsche an das Fundament (Reviews):**

1. `test/test_helper.exs` / `MetriOwl.TestTenants.ensure!/0`: vor dem Anlegen der Testmandanten den
   `AshPostgres.MigrationCompileCache` mit langem Timeout vorwärmen (der 5-s-Agent-Call läuft auf ausgelasteten
   Maschinen ab) und einen halb angelegten Mandanten (Exit statt Exception in `MetriOwl.Tenants.create/2`) wieder
   entfernen. Ich habe meine Testdatenbank mit einem Skript vorbereitet, das genau das tut.
2. `MetriOwl.AI.Drafts.backtranslate_draft(tenant_id, draft, target_language)` als Vertrag (Tools-Tab „Rückübersetzen“
   ruft ihn auf, solange er fehlt, erscheint „Die Rückübersetzung ist derzeit nicht verfügbar.“).
3. `MetriOwl.Notifications.Escalations.create/6` mit Optionen `send_support_email:`/`create_github_issue:` (Formular der
   Übergabe); Rückgabe-Map mit `support_email_sent_at`, `github_issue_number`, `delivery_errors`. Bis dahin wird
   `create/5` ohne diese Optionen aufgerufen.
4. Brand-Regeln als Vertrag des AI-Bereichs (`MetriOwl.AI.Brand.violations/3`, `context/2`) und ähnliche Reviews /
   Antwort-Gedächtnis / Reviewer-Verlauf als Verträge von Intelligence/Insights, damit Reviews diese Daten nicht selbst
   liest bzw. nachbaut.
5. Onboarding-/Dashboard-Verträge von Settings bzw. Auth für die Übersicht: `MetriOwl.Onboarding.dashboard(actor)`
   (Weiterleitung, SetupCard/SetupStrip, WelcomeCard), Konfigurationshinweise (`configurationWarnings`) und eine
   Backup-Download-Komponente.
6. `MetriOwl.Intelligence.Context.for_app/2`: Form von `guardrails` festlegen (erwartet wird eine Map/Struct mit
   `refund_promises`, `guarantee_promises`, `liability_admissions`, `medical_claims`, `custom_rules`).
7. `credo --strict` meldet im Fundament-Stand `lib/metriowl/auth/step_up.ex:12` und `lib/metriowl/notifications/core.ex:9`
   („More than 3 quotes … use a sigil“); bitte dort beheben, sonst ist `credo --strict` in keinem Bereich grün.
<!-- end:Reviews -->

### Notifications

<!-- section:Notifications – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/telegram-access.ts | MetriOwl.Telegram.Access (+ MetriOwl.Telegram.Authorization für die Telegram-Teile von review-collaboration.ts) | ✅ | test/metriowl/telegram/access_test.exs |
| page | src/app/approvals/page.tsx | MetriOwlWeb.ApprovalsLive.Index | ✅ | test/metriowl_web/notifications/admin_pages_test.exs |
| page | src/app/notification-settings/page.tsx | MetriOwlWeb.NotificationsLive.Settings | ✅ | test/metriowl_web/notifications/settings_live_test.exs, test/metriowl/notifications/personal_settings_test.exs |
| page | src/app/notifications/page.tsx | MetriOwlWeb.NotificationsLive.Index | ✅ | test/metriowl_web/notifications/inbox_live_test.exs, test/metriowl/notifications/core_test.exs |
| page | src/app/settings/delivery/page.tsx | MetriOwlWeb.SettingsLive.Delivery | ✅ | test/metriowl_web/notifications/admin_pages_test.exs, test/metriowl/notifications/smtp_settings_test.exs, test/metriowl/notifications/delivery_test.exs |
| page | src/app/telegram/page.tsx | MetriOwlWeb.SettingsLive.Telegram (`/telegram` Liste, `/telegram/bots/:id`, `/telegram/targets/:id` Unterseiten; + MetriOwl.Telegram.Admin) | ✅ | test/metriowl_web/notifications/admin_pages_test.exs, test/metriowl/notifications/telegram_admin_test.exs |
| route | src/app/api/collaboration/action/route.ts | MetriOwlWeb.CollaborationController :confirm (GET) / :perform (POST) | ✅ | test/metriowl_web/notifications/collaboration_controller_test.exs, test/metriowl/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/[channelId]/route.ts | MetriOwlWeb.CollaborationController :slack | ✅ | test/metriowl_web/notifications/collaboration_controller_test.exs, test/metriowl/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/route.ts | CollaborationController :slack_missing_channel | ✅ | test/metriowl_web/notifications/collaboration_controller_test.exs |
| route | src/app/api/notifications/preferences/route.ts | NotificationsLive.Settings "save" → MetriOwl.Notifications.PersonalSettings.save/3 | ✅ | test/metriowl/notifications/personal_settings_test.exs, test/metriowl_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/read/route.ts | NotificationsLive.Index "mark_read" → MetriOwl.Notifications.Inbox.mark_read/2 | ✅ | test/metriowl_web/notifications/inbox_live_test.exs, test/metriowl/notifications/core_test.exs, test/metriowl/notifications/policies_test.exs |
| route | src/app/api/notifications/retry-delivery/route.ts | NotificationsLive.Index "retry" (push/telegram) → Inbox.retry/3 | ✅ | test/metriowl_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/retry-email/route.ts | NotificationsLive.Index "retry" (email) → Inbox.retry/3 | ✅ | test/metriowl_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/smtp/route.ts | SettingsLive.Delivery "save_smtp" → MetriOwl.Notifications.SmtpSettings.save/2 | ✅ | test/metriowl/notifications/smtp_settings_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-email/route.ts | SettingsLive.Delivery "test_email" → SmtpSettings.test_email/2 (DebugLive des Server-Bereichs kann dieselbe Funktion nutzen) | ✅ | test/metriowl/notifications/smtp_settings_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-push/route.ts | NotificationsLive.Settings "test_push" → PersonalSettings.test_push/1 | ✅ | test/metriowl/notifications/personal_settings_test.exs, test/metriowl_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/web-push/route.ts | SettingsLive.Delivery "generate_vapid"/"toggle_push" → MetriOwl.Notifications.WebPush.generate/2, set_enabled/2 | ✅ | test/metriowl/notifications/delivery_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/push/subscribe/route.ts | MetriOwlWeb.PushController :subscribe | ✅ | test/metriowl_web/notifications/push_controller_test.exs, test/metriowl/notifications/security_test.exs |
| route | src/app/api/push/unsubscribe/route.ts | PushController :unsubscribe | ✅ | test/metriowl_web/notifications/push_controller_test.exs |
| route | src/app/api/telegram/bots/create/route.ts | SettingsLive.Telegram "create_bot" → MetriOwl.Telegram.Admin | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/delete/route.ts | SettingsLive.Telegram "delete_bot" | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/update/route.ts | SettingsLive.Telegram "update_bot" | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/create/route.ts | SettingsLive.Telegram "create_target" | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/delete/route.ts | SettingsLive.Telegram "delete_target" | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/update/route.ts | SettingsLive.Telegram "update_target" | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl_web/notifications/admin_pages_test.exs |
| lib | src/lib/approval-policies.ts | MetriOwl.Notifications.ApprovalPolicies (`decide/4`, `save/2`, `delete/2`; Ash-Aktionen ApprovalPolicy :save/:edit/:remove) | ✅ | test/metriowl/notifications/workflow_test.exs |
| lib | src/lib/collaboration.ts | MetriOwl.Notifications.Collaboration (Ash-Aktionen CollaborationChannel :save/:edit/:remove, CollaborationUserLink :link/:remove) | ✅ | test/metriowl/notifications/collaboration_test.exs, test/metriowl_web/notifications/collaboration_controller_test.exs |
| lib | src/lib/draft-notifications.ts | MetriOwl.Notifications.DraftReady | ✅ | test/metriowl/notifications/workflow_test.exs |
| lib | src/lib/email.ts | MetriOwl.Notifications.Mailer | ✅ | test/metriowl/notifications/security_test.exs, test/metriowl/notifications/delivery_test.exs |
| lib | src/lib/escalations.ts | MetriOwl.Notifications.Escalations | ✅ | test/metriowl/notifications/workflow_test.exs |
| lib | src/lib/notifications.ts | MetriOwl.Notifications.Core, Preferences, Inbox, ReviewAlerts (neue Reviews, SLA), EmailDelivery (E-Mail, Digest), LocalTime | ✅ | test/metriowl/notifications/core_test.exs, test/metriowl/notifications/delivery_test.exs, test/metriowl/notifications/workflow_test.exs |
| lib | src/lib/telegram-approval.ts | MetriOwl.Telegram.Approval | ✅ | test/metriowl/telegram/handler_test.exs |
| lib | src/lib/telegram-notifications.ts | MetriOwl.Notifications.TelegramDelivery | ✅ | test/metriowl/notifications/delivery_test.exs |
| lib | src/lib/telegram.ts | MetriOwl.Telegram.API | ✅ | test/metriowl/telegram/review_messages_test.exs, test/metriowl/telegram/handler_test.exs |
| lib | src/lib/trend-notifications.ts | MetriOwl.Notifications.TrendAlerts | ✅ | test/metriowl/notifications/workflow_test.exs |
| lib | src/lib/web-push.ts | MetriOwl.Notifications.WebPush (RFC 8291 aes128gcm + RFC 8292 VAPID) | ✅ | test/metriowl/notifications/security_test.exs, test/metriowl/notifications/delivery_test.exs |
| lib | src/lib/webhooks.ts | MetriOwl.Notifications.Webhooks (Ash-Aktionen WebhookEndpoint :save/:edit/:remove) | ✅ | test/metriowl/notifications/webhooks_test.exs, test/metriowl/notifications/security_test.exs |
| lib | src/lib/review-service.ts (Telegram: processTelegramUpdate, Menüs, Entwürfe, notifyReview) | MetriOwl.Telegram.Handler, HandlerMenus, HandlerDrafts, ReviewMessages, Debug | ✅ | test/metriowl/telegram/handler_test.exs, test/metriowl/telegram/review_messages_test.exs |
| lib | src/lib/v7-governance.ts (processCollaborationNotifications) | Collaboration.process_notifications/2 über `Delivery.run_collaboration/1` | ✅ | test/metriowl/notifications/collaboration_test.exs |
| worker | src/worker.ts runDelivery / runTelegramLoop / ensureTelegramLoops | `MetriOwl.Notifications.Delivery.run_tenant/1`, `MetriOwl.Telegram.Poller` (GenServer je Bot), `MetriOwl.Telegram.Bots.reconcile/1` | ✅ | test/metriowl/notifications/delivery_test.exs, test/metriowl/telegram/poller_test.exs |
| table | telegram_bots | MetriOwl.Notifications.TelegramBot (:register/:edit/:remove, Admin) | ✅ | test/metriowl/notifications/telegram_admin_test.exs, test/metriowl/notifications/policies_test.exs |
| table | telegram_targets | MetriOwl.Notifications.TelegramTarget (:register/:edit/:remove, Admin) | ✅ | test/metriowl/notifications/telegram_admin_test.exs |
| table | notification_preferences | MetriOwl.Notifications.NotificationPreference (:save_own, nur eigene Zeile) | ✅ | test/metriowl/notifications/policies_test.exs, test/metriowl/notifications/personal_settings_test.exs |
| table | notification_channel_preferences | MetriOwl.Notifications.NotificationChannelPreference (:set, nur eigene Zeile) | ✅ | test/metriowl/notifications/schema_test.exs, test/metriowl/notifications/core_test.exs |
| table | smtp_settings | MetriOwl.Notifications.SmtpSetting (:save/:edit, Admin) | ✅ | test/metriowl/notifications/smtp_settings_test.exs, test/metriowl/notifications/policies_test.exs |
| table | web_push_settings | MetriOwl.Notifications.WebPushSetting (:save/:edit, Admin) | ✅ | test/metriowl/notifications/delivery_test.exs |
| table | push_subscriptions | MetriOwl.Notifications.PushSubscription (:subscribe/:unsubscribe, nur eigene Zeile) | ✅ | test/metriowl/notifications/policies_test.exs, test/metriowl_web/notifications/push_controller_test.exs |
| table | notifications | MetriOwl.Notifications.Notification (:mark_read/:requeue, nur eigene Zeile; Erzeugen nur System) | ✅ | test/metriowl/notifications/policies_test.exs, test/metriowl/notifications/core_test.exs |
| table | review_escalations | MetriOwl.Notifications.ReviewEscalation (:open/:resolve, Editor+) | ✅ | test/metriowl/notifications/workflow_test.exs |
| table | trend_alert_state | MetriOwl.Notifications.TrendAlertState (lesen Admin, schreiben System) | ✅ | test/metriowl/notifications/workflow_test.exs |
| table | webhook_endpoints | MetriOwl.Notifications.WebhookEndpoint (:save/:edit/:remove, Admin, auditiert) | ✅ | test/metriowl/notifications/webhooks_test.exs |
| table | webhook_deliveries | MetriOwl.Notifications.WebhookDelivery (lesen Admin, schreiben System) | ✅ | test/metriowl/notifications/webhooks_test.exs, test/metriowl/notifications/policies_test.exs |
| table | approval_policies | MetriOwl.Notifications.ApprovalPolicy (:save/:edit/:remove, Admin, auditiert) | ✅ | test/metriowl/notifications/workflow_test.exs |
| table | collaboration_channels | MetriOwl.Notifications.CollaborationChannel (:save/:edit/:remove, Admin) | ✅ | test/metriowl/notifications/collaboration_test.exs, test/metriowl/notifications/schema_test.exs |
| table | collaboration_actions | MetriOwl.Notifications.CollaborationAction (lesen Admin, schreiben System) | ✅ | test/metriowl/notifications/collaboration_test.exs |
| table | collaboration_user_links | MetriOwl.Notifications.CollaborationUserLink (:link/:remove, Admin) | ✅ | test/metriowl/notifications/collaboration_test.exs, test/metriowl/notifications/schema_test.exs |
| component | src/components/PushControls.tsx | JS-Hook PushControls (assets/js/hooks/notifications.js) + PushController | ✅ | test/metriowl_web/notifications/push_controller_test.exs, test/metriowl_web/notifications/settings_live_test.exs |
| component | src/components/NotificationMatrix.tsx | `<.notification_matrix>` + JS-Hook NotificationMatrix | ✅ | test/metriowl_web/notifications/settings_live_test.exs |
| component | public/sw.js (push, notificationclick) | priv/static/sw.js (Fundament-Kopie; Payload `{title, body, url, tag: "metriowl-<id>"}` passt) | ✅ | test/metriowl/notifications/security_test.exs |
| component | src/app/notification-settings/AccountEmailField.tsx | NotificationsLive.Settings (phx-change) | ✅ | test/metriowl_web/notifications/settings_live_test.exs |
| component | src/components/Nav.tsx unread badge | `MetriOwl.Notifications.Inbox.unread_count/1` (+ PubSub-Topic `Inbox.topic/2`) | ✅ | test/metriowl/notifications/core_test.exs |
| route | src/app/api/push/public-key/route.ts | MetriOwlWeb.PushController :public_key | ✅ | test/metriowl_web/notifications/push_controller_test.exs |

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
(URL-Guard, Verschlüsselung, Audit) und liefern Fehler als `MetriOwl.Notifications.InvalidInput` (zweisprachig,
`InvalidInput.user_error/1`).

**Entscheidungen und Abweichungen**

1. Zeitzonen (Ruhezeiten, Digest-Stunde) rechnet PostgreSQL (`AT TIME ZONE`, gültige Namen aus `pg_timezone_names`),
   weil das Projekt keine Elixir-Zeitzonendatenbank hat (`MetriOwl.Notifications.LocalTime`). Unbekannte Zone →
   Europe/Vienna wie in der TS-App.
2. Web Push: Verschlüsselung (RFC 8291, `aes128gcm`) und VAPID-JWT (ES256 über JOSE) sind selbst implementiert.
   `web_push_elixir` kann nur das veraltete `aesgcm` und liest die VAPID-Schlüssel aus globaler Konfiguration (pro
   Mandant unbrauchbar); es wird nicht verwendet. Versand über `ExternalHTTP.request(..., mode: :public)`.
3. SMTP: gen_smtp begrenzt nur den Verbindungsaufbau (10 s); Greeting/Socket (10 s/20 s in Node) werden durch eine
   Gesamtfrist von 40 s pro SMTP-Vorgang ersetzt. STARTTLS ist ohne implizites TLS Pflicht (`tls: :always`), TLS prüft
   Zertifikat und Hostname (SNI) gegen den Hostnamen, verbunden wird mit der geprüften IP.
4. Texte mit „MetriOwl“ heißen „MetriOwl“ (E-Mail-Betreff `[MetriOwl] …`, Telegram-Befehle, Push-Tag `metriowl-<id>`,
   Webhook-Header `X-MetriOwl-Event|Signature|Delivery`, `User-Agent: MetriOwl-Webhooks/1`).
5. Generische `create`/`update`-Aktionen der Notification-Ressourcen sind nur für den System-Actor; Benutzer und
   Admins schreiben nur über die benannten Aktionen mit Policies (eigene Zeile bzw. Admin).
6. Ein fehlschlagender Schritt des Zustelldurchlaufs wird geloggt, die folgenden Schritte laufen weiter (TS brach den
   ganzen Durchlauf ab).
7. Aufrufe von Schnittstellen anderer Bereiche laufen über `MetriOwl.Notifications.Ext.call/3` (verhindert
   Typprüfer-Warnungen gegen die Stubs; Tests ersetzen Module mit `Ext.put_override/2`).
8. `localizeIntelText` (Übersetzung gespeicherter deutscher Intelligence-Texte beim Anzeigen) gehört Intelligence und
   ist noch nicht portiert; der Posteingang zeigt Titel/Text so, wie sie gespeichert sind.
9. Freigabe auf `/approvals` ruft `MetriOwl.Reviews.Publishing.publish_draft/5` direkt und zeigt das Ergebnis als Flash
   (TS lief über die Web-Publish-Route).
10. Der Telegram-Poller ist ein GenServer pro `{tenant, bot}` (Registry-Key `{:telegram_poller, tenant_id, bot_id}`),
    `getUpdates` mit Timeout 30 s (HTTP-Frist 45 s), Offset vor der Verarbeitung gespeichert, Retry 5 s; er beendet
    sich selbst, sobald Mandant oder Bot deaktiviert ist. `debug:ai` nutzt einen eigenen kurzen Prompt über
    `MetriOwl.AI.OpenAI.respond/4` (der Standard-Systemprompt liegt im AI-Bereich).

**Wünsche an das Fundament**

1. Navigation: das Unread-Badge aktualisiert sich erst bei der nächsten Navigation. Bitte in `MetriOwlWeb.LiveHooks`
   (oder Nav) für Tenant-Benutzer `MetriOwl.Notifications.Inbox.subscribe(tenant_id, user_id)` abonnieren und bei der
   Nachricht `:notifications_changed` die Nav-Zähler neu berechnen (z. B. Assign `nav_counts`, das `Nav.tenant_nav`
   liest). Der Bereich sendet die Nachricht bei jeder neuen Benachrichtigung und beim Als-gelesen-Markieren.
2. `mix credo --strict` meldet zwei Fundament-Stubs (in jeder Arbeitskopie): `lib/metriowl/auth/step_up.ex:12` und
   `lib/metriowl/reviews/quality_gate.ex:9` („More than 3 quotes found inside string literal“). Bitte die `@doc`-Strings
   als `~S|…|` schreiben (oder die Eigentümer Auth/Reviews beim Ersetzen der Stubs).
3. Integration (Phase 3): `MetriOwl.Workers.Scheduler` muss `Delivery.run_tenant/1` alle 15 s, `Delivery.run_collaboration/1`
   alle 5 min und `Delivery.run_trend_alerts/1` im 60-s-Verarbeitungsdurchlauf aufrufen sowie
   `MetriOwl.Telegram.Bots.reconcile(enabled_tenant_ids)` alle 10 s (Discovery wie `TELEGRAM_DISCOVERY_MS`).
4. Optional: eine Elixir-Zeitzonendatenbank (`{:tz, "~> 0.28"}` + `config :elixir, :time_zone_database, Tz.TimeZoneDatabase`)
   würde die DB-Abfrage in `LocalTime` ersetzen; nicht nötig.

**Integration (2026-10-31):** Auth, Insights und Intelligence schreiben Webhooks, Kanäle, Benutzer-Zuordnungen und
Freigaberegeln nur noch über `Webhooks`, `Collaboration` und `ApprovalPolicies` (benannte Aktionen). Neu:
`MetriOwl.Telegram.Debug.send_test/2` (Telegram-Test der Debug-Seite). Wünsche 1 (Live-Badge über `MetriOwlWeb.LiveHooks`),
2 und 3 (`MetriOwl.Workers.Scheduler`/`Processing`/`Delivery`) erledigt; 4 (Zeitzonendatenbank) bleibt optional.
`NotificationsLive.Index` abonniert nicht mehr selbst, sondern lässt sich die Nachricht vom Hook weiterreichen.
<!-- end:Notifications -->

### AI

<!-- section:AI – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/openai/page.tsx | MetriOwlWeb.AILive.Settings (`/openai`, live session `:tenant_admin`) | ✅ | test/metriowl_web/ai/settings_live_test.exs |
| route | src/app/api/labels/create/route.ts | `MetriOwl.AI.Labels.create/2` → Action `ReviewLabel :create` (TemplatesLive.Index "label_create" ruft sie auf) | ✅ | test/metriowl/ai/labels_test.exs, test/metriowl/ai/policies_test.exs |
| route | src/app/api/labels/update/route.ts | `MetriOwl.AI.Labels.update/2` → Action `ReviewLabel :update` (TemplatesLive.Index "label_update") | ✅ | test/metriowl/ai/labels_test.exs |
| route | src/app/api/openai/save/route.ts | AILive.Settings "save_openai" → `MetriOwl.AI.Settings.save_openai/2` (auch für OnboardingLive) | ✅ | test/metriowl/ai/processing_test.exs, test/metriowl_web/ai/settings_live_test.exs |
| route | src/app/api/platform/route.ts (privacy_save, ai_price_save, style_decide) | AILive.Settings "privacy_save" / "ai_price_save" / "style_decide" | ✅ | test/metriowl_web/ai/settings_live_test.exs, test/metriowl/ai/privacy_test.exs, test/metriowl/ai/style_learning_test.exs |
| route | src/app/api/operations/route.ts (brand_save, brand_delete) | AILive.Settings "brand_save" / "brand_delete" → `MetriOwl.AI.BrandRules` | ✅ | test/metriowl/ai/brand_rules_test.exs, test/metriowl_web/ai/settings_live_test.exs |
| route | src/app/api/debug/openai/route.ts | `MetriOwl.AI.OpenAI.test_connection/2`, `test_connection_feedback/2`, `transcribe/3` (SettingsLive.Debug ruft sie auf) | ✅ | test/metriowl/ai/openai_test.exs |
| lib | src/lib/ai-budget.ts | MetriOwl.AI.Budget | ✅ | test/metriowl/ai/budget_test.exs |
| lib | src/lib/ai-privacy.ts | MetriOwl.AI.Privacy | ✅ | test/metriowl/ai/privacy_test.exs |
| lib | src/lib/ai-usage.ts | MetriOwl.AI.Usage | ✅ | test/metriowl/ai/budget_test.exs, test/metriowl/ai/policies_test.exs |
| lib | src/lib/brand-rules.ts | MetriOwl.AI.BrandRules | ✅ | test/metriowl/ai/brand_rules_test.exs |
| lib | src/lib/draft-explanations.ts | MetriOwl.AI.DraftExplanations | ✅ | test/metriowl/ai/brand_rules_test.exs, test/metriowl/ai/drafts_test.exs |
| lib | src/lib/openai-models.ts | MetriOwl.AI.Models | ✅ | test/metriowl/ai/budget_test.exs, test/metriowl_web/ai/settings_live_test.exs |
| lib | src/lib/openai.ts | MetriOwl.AI.OpenAI + MetriOwl.AI.Drafts | ✅ | test/metriowl/ai/openai_test.exs, test/metriowl/ai/drafts_test.exs |
| lib | src/lib/response-memory.ts | MetriOwl.AI.ResponseMemory | ✅ | test/metriowl/ai/drafts_test.exs |
| lib | src/lib/review-enrichment.ts | MetriOwl.AI.Enrichment | ✅ | test/metriowl/ai/enrichment_test.exs |
| lib | src/lib/review-labels.ts | MetriOwl.AI.Classification (+ MetriOwl.AI.Labels) | ✅ | test/metriowl/ai/classification_test.exs |
| lib | src/lib/style-learning.ts | MetriOwl.AI.StyleLearning | ✅ | test/metriowl/ai/style_learning_test.exs |
| lib | src/lib/voc-context.ts | MetriOwl.AI.VocContext | ✅ | test/metriowl/ai/drafts_test.exs |
| lib | src/worker.ts (AI-Schritte), extension-automation.ts (Draft-Erklärungen) | MetriOwl.AI.Processing.run_tenant/2 | ✅ | test/metriowl/ai/processing_test.exs |
| table | openai_settings | MetriOwl.AI.OpenaiSetting | ✅ | test/metriowl/ai/policies_test.exs |
| table | review_labels | MetriOwl.AI.ReviewLabel | ✅ | test/metriowl/ai/labels_test.exs, test/metriowl/ai/policies_test.exs |
| table | response_style_suggestions | MetriOwl.AI.ResponseStyleSuggestion | ✅ | test/metriowl/ai/style_learning_test.exs, test/metriowl/ai/policies_test.exs |
| table | ai_privacy_settings | MetriOwl.AI.AIPrivacySetting | ✅ | test/metriowl/ai/privacy_test.exs, test/metriowl/ai/policies_test.exs |
| table | ai_usage | MetriOwl.AI.AIUsage | ✅ | test/metriowl/ai/budget_test.exs, test/metriowl/ai/policies_test.exs |
| table | ai_model_prices | MetriOwl.AI.AIModelPrice | ✅ | test/metriowl/ai/budget_test.exs, test/metriowl/ai/policies_test.exs |
| table | review_translations | MetriOwl.AI.ReviewTranslation | ✅ | test/metriowl/ai/enrichment_test.exs, test/metriowl/ai/policies_test.exs |
| table | brand_rules | MetriOwl.AI.BrandRule | ✅ | test/metriowl/ai/brand_rules_test.exs, test/metriowl/ai/policies_test.exs |
| table | ai_draft_explanations | MetriOwl.AI.AIDraftExplanation | ✅ | test/metriowl/ai/brand_rules_test.exs, test/metriowl/ai/policies_test.exs |
| table | review_classification_state | MetriOwl.AI.ReviewClassificationState | ✅ | test/metriowl/ai/classification_test.exs, test/metriowl/ai/policies_test.exs |

Portierte TS-Testfälle: review-regression-test.ts „backtranslation queue not starved by de/en drafts“ →
`test/metriowl/ai/enrichment_test.exs` („review-regression-test: backtranslation queue …“). Budget und Datenschutzfilter
hatten in der TS-App keine Tests; die Fälle in `budget_test.exs`/`privacy_test.exs` sind aus der TS-Logik abgeleitet.

**Öffentliche Schnittstellen des Bereichs (für andere Bereiche)**

* `MetriOwl.AI.Drafts`: `generate/3` (`{:ok, %{body, model}}`, Optionen `:instruction`, `:previous_draft`, `:actor`),
  `translate_review/3` (Operation `translation`, nicht gespeichert), `classify/2`, `store_draft_explanation/2`.
* `MetriOwl.AI.OpenAI`: `respond/4` (`{:ok, %{text, model, usage}}`, `text` getrimmt, evtl. leer – Aufrufer prüfen),
  `configured?/1`, `settings/1`, `default_model/1`, `default_system_prompt/0`, `test_connection/2`,
  `test_connection_feedback/2` (Flash der Debug-Seite), `transcribe/3`. Aufrufer schwärzen Nutzertext vorher mit
  `MetriOwl.AI.Privacy.redact_text/2` bzw. `redact_parts/2`.
* `MetriOwl.AI.BrandRules.violations/3` → `[%{type, message (de), message_en, blocking}]` für das Quality Gate;
  `BrandRules.context/2` für Prompts.
* `MetriOwl.AI.Budget.status/1`, `MetriOwl.AI.Usage.cost_dashboard/1` (Admin-Actor; für den Team-Report von Insights).
* `MetriOwl.AI.Enrichment.translate_review_to/3`, `backtranslate_draft/3`, `translations_for_review/2`;
  `MetriOwl.AI.DraftExplanations.for_draft/2`; `MetriOwl.AI.ResponseMemory.similar_published_responses/4`;
  `MetriOwl.AI.Classification.classify_and_store/4`, `reset/2`; `MetriOwl.AI.Labels.list/1`, `enabled/1`, `create/2`,
  `update/2` (Rückgabe `{:ok, label, %MetriOwl.AI.Feedback{}}` / `{:error, %UserError{} | %Feedback{}}`;
  `MetriOwl.AI.Feedback.flash/2` liefert den Flash-Wert `%{message, detail}`).
* `MetriOwl.AI.Settings.save_openai/2` (auch für die Einrichtungsseite/Onboarding).
* `MetriOwl.AI.Processing.run_tenant/2`: Anreicherung (8), Auto-Klassifizierung (10), Rückübersetzungen (5),
  Erklärungs-Backfill (100) und bei `clocks[:style_learning]` Stil-Lernen (40).

**Entscheidungen / Abweichungen**

1. Module liegen unter `MetriOwl.AI.*` (nicht `MetriOwl.Intelligence.*` wie im Inventar), Seite `MetriOwlWeb.AILive.Settings`.
2. Policies: Einstellungen, Preise, Nutzung, Datenschutz, Stilvorschläge und Klassifizierungsstatus lesen nur Admins
   (`access_type :strict` → `Forbidden` statt leerer Liste); Labels lesen alle Mitglieder; Markenregeln,
   Übersetzungen und Entwurfserklärungen sind nach zugänglicher App gefiltert (`MetriOwl.AI.Checks.AccessibleReview`
   für Zeilen mit `review_id`). `ai_usage`, Übersetzungen, Erklärungen und Klassifizierungsstatus schreibt nur das System.
3. Budget-Reservierung unter `MetriOwl.KeyLock.with_lock("ai-budget:<tenant>")` (pg_advisory_xact_lock) statt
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
   read-only Ecto-Abfragen im Mandantenschema (`MetriOwl.AI.Candidates`, nur IDs); alle Schreibzugriffe laufen über Ash.

**Annahmen über andere Bereiche (bitte beim Zusammenführen beachten)**

* `MetriOwl.Intelligence.Context.for_app/2` liefert `known_issues` als Maps mit `title, description, status, severity,
  affected_versions, fixed_version, response_guidance, app_id` und `shared: true` für über `known_issue_app_links`
  verknüpfte Issues (sortiert investigating → in_progress → fixed, dann `updated_at` absteigend), `outage` als
  `%{title, guidance, sla_hours}` und `guardrails` mit den Spalten von `policy_guardrails`. Daraus baut
  `MetriOwl.AI.VocContext` das Known-Issue-Register (eigene App) und die „Shared known issues“.
* `MetriOwl.Reviews.Review` behält eine Update-Aktion `:update`, die `spam_state, spam_score, spam_reason,
  detected_language` akzeptiert; `ReviewLabelAssignment :create` akzeptiert `review_id, label_id, source,
  created_by_user_id`. Gelesen werden (System-Actor) `Review`, `App`, `ReviewDraft`, `ReleaseNote`, `KnownIssue(Review)`,
  `AppMetadataExpectation`, `Insights.ReviewInsight`, `Insights.KnowledgeFact`, `Public.ReviewTelemetryCorrelation`,
  `Public.TelemetrySignal`, `Settings.ServiceStatusIntegration/Event` über ihre primäre Read-Aktion.

**Wünsche an das Fundament**

1. `MetriOwl.UserError` um ein optionales Detail (`detail_de`/`detail_en`) erweitern, wie `UserError(text, detailText)`
   der TS-App; bis dahin nutzt der Bereich `MetriOwl.AI.Feedback` (Meldung + Detail) und `Feedback.flash/2`.
2. In `config/test.exs` `config :metriowl, openai_retry_backoff_ms: 0` setzen (der Bereich liest den Wert mit Default
   500 ms; die Tests setzen ihn derzeit selbst per `Application.put_env`).
3. Optional: Index für Reservierungsabfragen auf `ai_usage` (`CREATE INDEX ai_usage_reservation_idx ON ai_usage
   (created_at) WHERE operation LIKE '\_\_budget\_reservation\_\_:%'`), weil jede KI-Anfrage die Reservierungen summiert.
4. `mix credo --strict` meldet drei vorbestehende Hinweise in Stub-Dateien anderer Bereiche
   (`lib/metriowl/notifications/core.ex:9`, `lib/metriowl/reviews/quality_gate.ex:9`, `lib/metriowl/auth/step_up.ex:12`,
   „More than 3 quotes … sigil“); die Eigentümer ersetzen diese Dateien ohnehin.

**Integration (2026-10-31):** neue Verträge `MetriOwl.AI.Drafts.translate_review_to/3` und `backtranslate_draft/3`
(gespeicherte Übersetzungen aus `MetriOwl.AI.Enrichment`, vom Tools-Tab der Reviews genutzt). `MetriOwl.AI.VocContext`
liest jetzt auch `shared_known_issues` aus `Intelligence.Context.for_app/3` (verknüpfte Issues fehlten vorher im Prompt).
Das Quality Gate nutzt `BrandRules.violations/3`/`context/2` und `VocContext.for_review/2`; die Einrichtungsseite
ruft `Settings.save_openai/2`, die Debug-Seite `OpenAI.test_connection/2` und `transcribe/3`, `/analytics` den
Kostenbericht `Usage.cost_dashboard/1`. Wünsche: 2 und 4 erledigt; 1 (Detail im `UserError`) und 3 (Index, Schemaänderung)
sind Entscheidungen des Fundaments.
<!-- end:AI -->

### Intelligence

<!-- section:Intelligence – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kürzel): **RT** `test/metriowl/intelligence/regression_test.exs` (Port der Intelligence-Fälle aus
`review-regression-test.ts`), **PI** `test/metriowl/intelligence/product_intelligence_test.exs`, **AT**
`test/metriowl/intelligence/automation_test.exs`, **PT** `test/metriowl/intelligence/policies_test.exs`, **IL**
`test/metriowl_web/intelligence/intelligence_live_test.exs`, **AL** `test/metriowl_web/intelligence/automation_live_test.exs`,
**FL** `test/metriowl_web/intelligence/feedback_live_test.exs`, **LB** `test/metriowl_web/intelligence/audit_labels_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/abuse-detection.ts | MetriOwl.Intelligence.AbuseDetection | ✅ | RT (dismissed signal), IL |
| table | abuse_signals | MetriOwl.Intelligence.AbuseSignal | ✅ | RT, IL |
| page | src/app/intelligence/advanced/page.tsx | MetriOwlWeb.IntelligenceRedirectController.advanced (TAB_TARGETS, Referer) | ✅ | IL (legacy redirects) |
| page | src/app/intelligence/automation/page.tsx | MetriOwlWeb.IntelligenceLive.Automation | ✅ | AL |
| page | src/app/intelligence/incidents/[id]/page.tsx | MetriOwlWeb.IntelligenceLive.IncidentShow | ✅ | IL |
| page | src/app/intelligence/page.tsx | MetriOwlWeb.IntelligenceLive.Index (+ IndexData, IntelligenceTabs) | ✅ | IL |
| page | src/app/operations/page.tsx | IntelligenceRedirectController.operations (308 → /intelligence?tab=status) | ✅ | IL |
| page | src/app/platform/page.tsx | IntelligenceRedirectController.platform (308 → /settings) | ✅ | IL |
| page | src/app/insights/page.tsx | IntelligenceRedirectController.insights (308 → /analytics?tab=reports) – laut Auftrag in routes/intelligence.ex, die Insights-Zeile dazu entfällt | ✅ | IL |
| page | src/app/feedback/page.tsx | MetriOwlWeb.FeedbackLive.Index | ✅ | FL |
| route | src/app/api/intelligence/advanced/route.ts | MetriOwlWeb.IntelligenceLive.Actions (endpoint "advanced") | ✅ | IL, AL, FL |
| route | src/app/api/intelligence/automation/route.ts | Actions (endpoint "automation") | ✅ | AL, FL |
| route | src/app/api/intelligence/route.ts | Actions (endpoint "intelligence") | ✅ | IL |
| route | src/app/api/operations/route.ts | Actions (endpoint "operations": abuse_run, abuse_state, gate_ack, gate_run, status_sync); brand_*/backup/telemetry/issue/status_save gehören AI/Settings | ✅ | IL |
| route | src/app/api/platform/route.ts | Actions (endpoint "platform": approval_save/approval_delete über MetriOwl.Intelligence.ApprovalRules); übrige Aktionen gehören AI/Insights/Settings/Auth/Notifications | ✅ | AL |
| route | src/app/api/feedback/route.ts | Actions (endpoint "feedback", Rollenprüfung wie TS) | ✅ | FL, PT |
| lib | src/lib/analytics.ts | MetriOwl.Intelligence.Analytics (detect_trends/2, similar_reviews/4, page_data/4) | ✅ | AT |
| lib | src/lib/intel-i18n.ts | MetriOwlWeb.IntelI18n (text/2, value/2) | ✅ | RT |
| lib | src/lib/product-intelligence.ts | MetriOwl.Intelligence.ProductIntelligence (+ GitHub, Apps) | ✅ | PI, RT |
| lib | src/lib/severity-triage.ts | MetriOwl.Intelligence.SeveritySla | ✅ | RT (Idempotenz) |
| lib | src/lib/text-stopwords.ts | MetriOwl.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/voc-management.ts | MetriOwl.Intelligence.VocManagement | ✅ | AT, IL, AL |
| lib | src/lib/feedback-automation.ts | obsolet (Barrel) | ✅ | – |
| lib | src/lib/feedback-hub.ts | MetriOwl.Intelligence.FeedbackHub | ✅ | RT (Fixture-Poll, GitHub-Cursor/Kommentarbudget), PT |
| lib | src/lib/feedback/feature-requests.ts | MetriOwl.Intelligence.FeatureRequests | ✅ | AT |
| lib | src/lib/feedback/followups.ts | MetriOwl.Intelligence.Followups | ✅ | AT |
| lib | src/lib/feedback/rating-uplift.ts | MetriOwl.Intelligence.RatingUplift | ✅ | AT |
| lib | src/lib/feedback/triage.ts | MetriOwl.Intelligence.Triage | ✅ | RT (kein Downgrade), AT |
| lib | worker.ts (Intelligence-Schritte) | MetriOwl.Intelligence.Processing.run_tenant/2 | ✅ | AT |
| lib | (Prompt-/Gate-Kontext) | MetriOwl.Intelligence.Context.for_app/2,3 | ✅ | AT |
| table | known_issues | MetriOwl.Intelligence.KnownIssue | ✅ | PI, PT |
| table | incidents | MetriOwl.Intelligence.Incident | ✅ | PI, PT |
| table | incident_reviews | MetriOwl.Intelligence.IncidentReview | ✅ | PT |
| table | triage_rules | MetriOwl.Intelligence.TriageRule | ✅ | AT, PT |
| table | triage_rule_applications | MetriOwl.Intelligence.TriageRuleApplication | ✅ | AT |
| table | review_triage_state | MetriOwl.Intelligence.ReviewTriageState | ✅ | RT, PT |
| table | feature_requests | MetriOwl.Intelligence.FeatureRequest | ✅ | AT |
| table | feature_request_reviews | MetriOwl.Intelligence.FeatureRequestReview | ✅ | AT |
| table | known_issue_reviews | MetriOwl.Intelligence.KnownIssueReview | ✅ | AT |
| table | followup_campaigns | MetriOwl.Intelligence.FollowupCampaign | ✅ | AT |
| table | followup_campaign_reviews | MetriOwl.Intelligence.FollowupCampaignReview | ✅ | AT |
| table | release_watchlists | MetriOwl.Intelligence.ReleaseWatchlist | ✅ | AL |
| table | outage_modes | MetriOwl.Intelligence.OutageMode | ✅ | AT, AL |
| table | competitor_apps | MetriOwl.Intelligence.CompetitorApp | ✅ | PT, IL |
| table | competitor_reviews | MetriOwl.Intelligence.CompetitorReview | ✅ | PT |
| table | feature_roadmap_links | MetriOwl.Intelligence.FeatureRoadmapLink | ✅ | AT |
| table | evidence_packs | MetriOwl.Intelligence.EvidencePack | ✅ | IL |
| table | product_decisions | MetriOwl.Intelligence.ProductDecision | ✅ | IL, FL |
| table | known_issue_app_links | MetriOwl.Intelligence.KnownIssueAppLink | ✅ | AL |
| table | feedback_sources | MetriOwl.Intelligence.FeedbackSource | ✅ | RT, PT, FL |
| table | feedback_items | MetriOwl.Intelligence.FeedbackItem | ✅ | RT, PT, FL |
| table | feedback_links | MetriOwl.Intelligence.FeedbackLink | ✅ | PT |
| table | policy_guardrails | MetriOwl.Intelligence.PolicyGuardrail | ✅ | AT, AL |
| table | app_metadata_expectations | MetriOwl.Intelligence.AppMetadataExpectation | ✅ | AL |
| component | src/components/intelligence/IncidentsTab.tsx | MetriOwlWeb.IntelligenceTabs.incidents_tab/1 | ✅ | IL |
| component | src/components/intelligence/ReleasesTab.tsx | IntelligenceTabs.releases_tab/1 (+ MetriOwl.Intelligence.ReleaseSignals.canary_scores/1) | ✅ | IL |
| component | src/components/intelligence/SignalsTab.tsx | IntelligenceTabs.signals_tab/1 (+ ReleaseSignals.coverage_by_app/1) | ✅ | IL |
| component | src/components/intelligence/StatusTab.tsx | IntelligenceTabs.status_tab/1 (+ MetriOwl.Intelligence.StatusSources) | ✅ | IL |
| component | src/components/intelligence/shared.tsx | MetriOwlWeb.IntelligenceComponents (decision_form, evidence_pack_button, pill, delta, meter, heat_strip, section_head, ix_empty, disclosure) | ✅ | IL |
| component | src/components/insights/event-labels.ts | MetriOwlWeb.AuditLabels (event_label/2, entity_label/2, event_category/1) | ✅ | LB |
| component | src/components/automation/DetectionSections.tsx | MetriOwlWeb.AutomationComponents.detection/1 | ✅ | AL |
| component | src/components/automation/ApprovalRules.tsx | AutomationComponents.approval_rules/1 | ✅ | AL |
| component | src/components/automation/LegacyHashRedirect.tsx, insights/LegacyHashRedirect.tsx (Karte für /intelligence) | Hook `LegacyHashRedirect` in assets/js/hooks/intelligence.js | ✅ | – (JS) |
| component | src/components/feedback/FeatureRequests.tsx | MetriOwlWeb.FeedbackComponents.feature_requests/1 | ✅ | FL |
| component | src/components/feedback/FeedbackInbox.tsx | FeedbackComponents.inbox/1 | ✅ | FL |

**Policies (alle Intelligence-Resources):** System-Actor darf alles; lesen nur Mitglieder des Mandanten (Schema-Vergleich)
und nur Zeilen zugänglicher Apps (`MetriOwl.Intelligence.Checks.AppAccess`, auch über Beziehungen wie
`incident.app_id`, `review.app_id`, `feedback_item.app_id`). App-lose Zeilen: Triage-Regeln sichtbar für alle,
Feedback/Quellen/Evidenzpakete nur für Nutzer mit Zugriff auf alle Apps. Wettbewerber nur mit Zugriff auf alle Apps
(`Checks.AllApps`). Schreiben: Admin; Ausnahmen wie im TS-Code: `review_triage_state` und `feedback_items` auch Bearbeiter
für zugängliche Apps (`Checks.ChangesetApp`), `product_decisions`/`feedback_links` anlegen ab Bearbeiter.

**Entscheidungen/Abweichungen des Bereichs:**

* Aggregationen (Release-Health, Analytics, Trends, Abdeckung, Uplift, GitHub-Feedback-Sync) laufen als schemalose
  Ecto-Queries im Mandantenschema (`MetriOwl.Intelligence.Util.all/2`), immer mit expliziter App-Liste aus dem Actor;
  Entitätslisten und Schreibvorgänge über Ash mit dem Actor (Policies greifen). Link-Tabellen per `insert_all … on_conflict: :nothing`.
* Formular-Aktionen sind LiveView-Events `phx-submit="intel"` mit verstecktem `endpoint` (frühere Route) und `action`
  (letzter Wert gewinnt) in `MetriOwlWeb.IntelligenceLive.Actions`; LiveView-bedingte Feldnamen: `_id` statt `id`,
  `endpoint_url` statt `endpoint` (Feedback-Quelle). Nach der Aktion Flash + Neuladen auf derselben Seite statt Redirect.
* Fremde Contracts werden über `MetriOwl.Intelligence.Util.contract/1` (dynamische Modulreferenz) aufgerufen, damit die
  Typinferenz von Elixir 1.20 die Stub-Rückgabewerte nicht festnagelt (sonst `--warnings-as-errors`-Fehler); Tests
  ersetzen Contracts damit gezielt (`put_contract/2`, z. B. Fake-`MetriOwl.AI.Drafts` für Follow-ups).
* GitHub: Token zuerst über `MetriOwl.Settings.Integrations.github_token/3`, Fallback auf den PAT der App
  (`apps.github_token_encrypted`, wie `githubAuthTokenForRepo`). GitHub-Feedback-Quellen (fester Host api.github.com),
  iTunes-RSS und GitHub-Issue-API über `vendor_request/3`; nutzereingegebene JSON-Endpunkte über `request/3`.
  Upstream-Fehler nur als `upstream_error_detail` (kein Rohtext).
* Produktname in UI-Texten und Prompt-Kontext „MetriOwl“ statt „MetriOwl“ (GitHub-Titel `[MetriOwl Incident] …`).
* Gettext: alle Seitentexte `dgettext("intelligence", …)`; `priv/gettext/de/LC_MESSAGES/intelligence.po` wurde aus den
  de/en-Paaren der TS-Quellen erzeugt (517 Einträge). Gespeicherte deutsche Analyse-Texte → `MetriOwlWeb.IntelI18n`.
* `releaseCanaryScores`/`reviewCoverageByApp`/`incidentTimeline` (nur Anzeige) sind lesend in diesem Bereich
  nachgebaut (`ReleaseSignals`, `IncidentShow`); der Wissensgraph kommt über `MetriOwl.Insights.Analyst.graph/5`,
  „Analysen aktualisieren“ ruft `MetriOwl.Insights.Processing.run_tenant(tid, %{advanced: true})` + Severity-SLA.
* `analyticsForReviews` (in der TS-App ungenutzt) wurde nicht portiert; `reviewerJourney` im Evidenzpaket nutzt nur
  den gespeicherten `review_insights.reviewer_key` (ohne Ersatzschlüssel).
* Index-Nachweis in Postgres: `EXPLAIN` mit `enable_seqscan=off` für Kommentar-Backfill-Queue
  (`feedback_items_comment_backfill_idx`) und aktive Incident-Suche (`incidents_active_key_unique`), RT.

**Wünsche an das Fundament:**

1. **Trigger-Fehler (Migration `*_tenant_triggers.exs`):** `mo_incident_github_closed_reopen_reviews` ruft
   `make_interval(hours => CASE … a.sla_low_hours ELSE a.sla_normal_hours END)` mit `bigint` auf; Postgres hat dafür
   keine Funktion → jedes Schließen eines verknüpften GitHub-Issues (Incident-Sync) bricht mit 42883 ab. Fix:
   `make_interval(hours => (CASE … END)::int)`. Die Tests ersetzen die Funktion innerhalb der Testtransaktion (PI).
2. **Settings-Contracts für den Store-Status-Tab:** `MetriOwl.Settings.ReleaseGates.evaluate(tenant_id)` und
   `MetriOwl.Settings.ServiceStatus.sync(tenant_id)` (je `{:ok, %{evaluated, warnings, holds}}` bzw.
   `{:ok, %{checked, active, failed}}`), damit „Neu bewerten“/„Jetzt prüfen“ die Zähler wie die TS-App melden.
   Bis dahin ruft der Tab `MetriOwl.Settings.Processing.run_tenant(tid, %{release_gates: true})` bzw.
   `%{service_status: true}`; „Zur Kenntnis nehmen“ schreibt `release_gates` direkt über die Resource
   (`acknowledgeReleaseGate`-Semantik, `MetriOwl.Intelligence.StatusSources.acknowledge_gate/3`).
3. **Credo:** `mix credo --strict` meldet in Fundament-Stubs `lib/metriowl/notifications/core.ex:9`,
   `lib/metriowl/reviews/quality_gate.ex:9`, `lib/metriowl/auth/step_up.ex:12` („More than 3 quotes … sigil“); im
   Intelligence-Code gibt es keine Credo-Meldungen. `test/metriowl/tenancy_test.exs:5` hat ein ungenutztes `require Ash.Query`.
4. **Routen-Abgleich:** `/insights` steht (laut Auftrag) in `routes/intelligence.ex`; die Insights-Zeile
   `src/app/insights/page.tsx` darf keine zweite Route anlegen.

**Integration (2026-10-31):** `ApprovalRules` schreibt über `MetriOwl.Notifications.ApprovalPolicies.save/2`/`delete/2`
(Normalisierung und Audit dort, Kopie entfernt). Store-Status-Tab: „Neu bewerten“/„Jetzt prüfen“/„Zur Kenntnis nehmen“
rufen `MetriOwl.Settings.ReleaseGates.evaluate/1`, `ServiceStatus.sync/1`, `ReleaseGates.acknowledge/3` und melden die
Zähler wie die TS-Route (Test `test/metriowl_web/integration/status_tab_test.exs`). `Processing` ist in `run_base/1` und
`run_periodic/2` geteilt, damit der Durchlauf die Reihenfolge von `processTenantWork` hat (Severity-SLA nach der
Advanced Intelligence, Feedback-Polls nach den Insights). `similar_reviews/4` liefert zusätzlich
`published_response_body` (Reviews-Seite „Ähnliche“). Wünsche 1–4 erledigt (Trigger-Fix als Migration
`20261031150000_fix_incident_reopen_trigger`, der Test-Workaround ist entfernt).
<!-- end:Intelligence -->

### Insights

<!-- section:Insights – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kurzform in der Tabelle): `RT` = `test/metriowl/insights/regression_test.exs` (1:1-Port der Insights-Fälle aus
`src/scripts/review-regression-test.ts`), `PL` = `test/metriowl/insights/pipelines_test.exs`, `AN` = `test/metriowl/insights/analyst_test.exs`,
`PO` = `test/metriowl/insights/policies_test.exs` (Mandant A gegen B, App-Zugriff, Admin-Schreibrechte),
`CC` = `test/metriowl/insights/collaboration_channels_test.exs`, `AL` = `test/metriowl_web/insights/analytics_live_test.exs`,
`AY` = `test/metriowl_web/insights/analyst_live_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| table | response_audits | MetriOwl.Insights.ResponseAudit | ✅ | PO, PL |
| page | src/app/analytics/page.tsx | MetriOwlWeb.InsightsLive.Analytics (`/analytics`, Tabs overview/reports/team, Event `insights_run`) | ✅ | AL |
| page | src/app/insights/page.tsx | MetriOwlWeb.IntelligenceRedirectController.insights (308 → `/analytics?…&tab=reports`, `tab=team`/`overview` und Query bleiben; Route in `routes/intelligence.ex`) | ✅ | test/metriowl_web/intelligence/intelligence_live_test.exs (legacy redirects) |
| page | src/app/intelligence/analyst/page.tsx | MetriOwlWeb.InsightsLive.Analyst (`/intelligence/analyst`) | ✅ | AY |
| route | src/app/api/intelligence/analyst/route.ts | InsightsLive.Analyst-Events refresh, fact_save, fact_reject, policy_sim, sla_sim, share (share_create/share_revoke) über MetriOwl.Insights.AnalystActions; collab_save/collab_link/collab_delete/collab_test über MetriOwl.Insights.CollaborationChannels (Formulare auf `/settings/api`, `MetriOwlWeb.SettingsLive.Api` → `MetriOwl.Auth.Integrations`) | ✅ | AY, AN, CC, test/metriowl_web/auth/live_test.exs |
| route | src/app/api/platform/route.ts (nur `insights_run`) | InsightsLive.Analytics "insights_run" (Admin, Flash, Patch auf `?tab=reports`) | ✅ | AL |
| lib | src/lib/advanced-intelligence.ts | MetriOwl.Insights.Advanced | ✅ | RT, PL |
| lib | src/lib/insight-engine.ts | MetriOwl.Insights.InsightEngine (inkl. Port von `releaseHealth` für Retrospektiven) | ✅ | RT, PL |
| lib | src/lib/knowledge-graph.ts | MetriOwl.Insights.KnowledgeGraph | ✅ | RT, PL, PO |
| lib | src/lib/predictive-intelligence.ts | MetriOwl.Insights.Predictive | ✅ | RT, PL |
| lib | src/lib/product-analyst.ts | MetriOwl.Insights.ProductAnalyst | ✅ | AN, AY |
| lib | src/lib/v7-governance.ts | MetriOwl.Insights.Governance (ohne processCollaborationNotifications → Notifications) | ✅ | RT, PL |
| contract | MetriOwl.Insights.Processing.run_tenant/2 | advanced (10 min) / hourly: InsightEngine.run + Governance.run, Fehler pro Schritt geloggt | ✅ | PL |
| contract | MetriOwl.Insights.Analyst | ask/3, search_reviews/4, graph/5 (+ Access.filter_graph_for_actor/2), score_draft_quality/3, draft_quality/3, allowed_app_ids/2 | ✅ | AN, RT |
| lib | src/lib/analytics.ts (nur `analyticsPageData`) + `aiCostDashboard` (ai-usage.ts) | `MetriOwl.Intelligence.Analytics.page_data/4`, `detect_trends/1` und `MetriOwl.AI.Usage.cost_dashboard/1`; MetriOwl.Insights.AnalyticsData nur noch für seitenspezifische Aggregate (Wochenschnitte, offene Incidents, behobene Known Issues) | ✅ | AL |
| lib | src/lib/intel-i18n.ts (Anzeige in Insights-Seiten) | MetriOwlWeb.IntelI18n (Intelligence; Kopie `IntelText` entfernt) | ✅ | RT, AN |
| lib | src/lib/text-stopwords.ts (Tokenizer der Jobs) | MetriOwl.Insights.Text (Tokenizer der Jobs) mit der Stoppwortliste aus MetriOwl.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/evidence-sharing.ts (create/revoke) | MetriOwl.Insights.EvidenceShares → MetriOwl.Public.EvidenceSharing.create_share/2, revoke_shares/2, share_url/2 | ✅ | AY, test/metriowl_web/public/evidence_share_test.exs |
| table | insight_reports | MetriOwl.Insights.InsightReport | ✅ | PO, RT, PL |
| table | review_insights | MetriOwl.Insights.ReviewInsight | ✅ | PO, PL |
| table | incident_intelligence | MetriOwl.Insights.IncidentIntelligence | ✅ | PL, RT |
| table | phrase_trends | MetriOwl.Insights.PhraseTrend | ✅ | RT |
| table | release_evidence | MetriOwl.Insights.ReleaseEvidence | ✅ | PL |
| table | draft_quality_scores | MetriOwl.Insights.DraftQualityScore | ✅ | AN |
| table | cross_app_signals | MetriOwl.Insights.CrossAppSignal | ✅ | PL |
| table | knowledge_nodes | MetriOwl.Insights.KnowledgeNode | ✅ | PO, RT |
| table | knowledge_edges | MetriOwl.Insights.KnowledgeEdge | ✅ | PO, RT |
| table | knowledge_facts | MetriOwl.Insights.KnowledgeFact (Aktion `:reject`) | ✅ | PO, RT, AN |
| table | review_v7_insights | MetriOwl.Insights.ReviewV7Insight | ✅ | PL |
| table | investigation_briefs | MetriOwl.Insights.InvestigationBrief | ✅ | PL |
| table | release_risk_scores | MetriOwl.Insights.ReleaseRiskScore (eine Zeile auch bei NULL-Plattform) | ✅ | RT, PL |
| table | draft_intelligence | MetriOwl.Insights.DraftIntelligence | ✅ | PL |
| table | simulation_runs | MetriOwl.Insights.SimulationRun (Aktion `:record`, Lesen nur Admins) | ✅ | AN, PO |
| table | executive_briefs | MetriOwl.Insights.ExecutiveBrief | ✅ | PL |
| table | board_packs | MetriOwl.Insights.BoardPack | ✅ | PL |
| table | feature_adoption_snapshots | MetriOwl.Insights.FeatureAdoptionSnapshot | ✅ | PL |
| table | app_health_scores | MetriOwl.Insights.AppHealthScore | ✅ | PO, PL |
| component | src/components/insights/AnalyticsOverview.tsx | MetriOwlWeb.InsightsComponents.overview/1 | ✅ | AL |
| component | src/components/insights/AnalyticsReports.tsx | MetriOwlWeb.InsightsComponents.reports/1 + team/1 | ✅ | AL |
| component | src/components/insights/Charts.tsx | MetriOwlWeb.InsightsComponents (pill, delta, kpi_tile, kpi_row, sparkline, stacked_columns, meter, heat_strip, section_head, ix_empty, disclosure, tone_class, severity_tone) | ✅ | AL, AY |
| component | src/components/insights/LegacyHashRedirect.tsx | Hook `InsightsLegacyHashRedirect` (assets/js/hooks/insights.js, Map per `data-map`) | ✅ | AL |
| test | review-regression-test.ts: phrase-trend rerun, NFC-Tokens, NULL-platform risk, team report, rejected facts, adaptive vs. manual incident status, intel text, incremental graph, advancedInsightCandidates, MCP knowledge-graph leak | RT | ✅ | RT |

**Hinweise (Insights)**

* **SQL statt Ash für Aggregate.** Die Jobs und Dashboards sind 1:1 als parametrisierte SQL-Literale portiert
  (`MetriOwl.Insights.SQL.run/2`: eine Transaktion mit `search_path = tenant_<id>, public`; Tabellennamen bleiben unqualifiziert,
  jede Anweisung ist ein String-Literal an der Aufrufstelle, dynamische Filter über nullable Parameter und `= ANY($n)`).
  So bleibt `mix sobelow --exit` ohne Ausnahmen grün und die Mandantentrennung ist durch das Schema gegeben.
  Autorisierung: alle 20 Resources haben echte Policies (Lesen: Mandantenmitglied **und** zugängliche App – direkt, über
  `review`, `draft.review`, `incident`, Kanten über beide Knoten; App-lose Berichte/Fakten/Knoten sind für alle Mitglieder
  sichtbar; `simulation_runs` nur Admins; Schreiben: Admins, System-Actor alles). Seiten-Aggregate werden – wie in der TS-App –
  mit der App-Liste des Actors (`Analyst.allowed_app_ids/2`) gefiltert; Schreibaktionen der Seiten laufen über Ash-Aktionen mit
  dem Actor (`KnowledgeFact :reject`, `SimulationRun :record`, `EvidenceShareLink`, `CollaborationChannel`/`UserLink`) bzw.
  `Ash.can?` (manuelle Fakten, wegen der `CASE`-Upsert-Logik für verworfene Fakten).
* **LiveView-Module** heißen `MetriOwlWeb.InsightsLive.*` (Datei-Eigentum `live/insights/`), nicht `IntelligenceLive.*`, damit es keine
  Kollision mit dem Intelligence-Bereich gibt. Chart-Primitives liegen in `MetriOwlWeb.InsightsComponents` (Intelligence-Seiten können
  sie importieren). Der Hook heißt `InsightsLegacyHashRedirect` (auch für `/intelligence` nutzbar).
* **`score_draft_quality/3`** liefert wie dokumentiert eine Zahl 0–100 (Brand-Voice-Score); Diversity und Warnungen gibt
  `Analyst.draft_quality/3`. Ist `body` ein Draft (`%{id:, body:}`), wird der Score wie in der TS-App in `draft_quality_scores` gespeichert.
* **`Analyst.graph/5`**: Wurzel einer nicht zugänglichen App → `{:error, :forbidden}`, unbekannt → `{:error, :not_found}`; Knoten fremder
  Apps werden weder geliefert noch durchlaufen, danach `MetriOwl.Auth.Access.filter_graph_for_actor/2`. Das Entfernen von Review-Knoten
  ohne `reviews:read`-Scope und die Tool-Scopes macht der MCP-Endpunkt (Public).
* **KI**: `MetriOwl.AI.OpenAI.respond/4` mit Operation `review_query_plan` (400 Tokens) bzw. `product_analyst` (1400 Tokens, Payload ≤100k Zeichen).
  Datenschutz-Redaktion (Frage, Review-Texte) wird von `respond/4` erwartet („budget and privacy“); ohne KI greift der Regex-Plan bzw. die
  deterministische, lokalisierte Fallback-Antwort. Tests tauschen den Client per `Application.put_env(:metriowl, :insights_ai, Fake)`.
* **Integration (2026-10-31):** die Kopien fremder Logik sind entfernt – `MetriOwlWeb.IntelI18n` statt `IntelText`, Stoppwörter aus
  `MetriOwl.Intelligence.Stopwords`, Seitendaten aus `MetriOwl.Intelligence.Analytics.page_data/4`, KI-Kosten aus
  `MetriOwl.AI.Usage.cost_dashboard/1`, Release-Retrospektiven über `MetriOwl.Intelligence.ProductIntelligence.release_health/2`.
  `CollaborationChannels` schreibt über `MetriOwl.Notifications.Collaboration` (benannte Aktionen, Validierung/Verschlüsselung dort) und
  auditiert nur `collaboration.channel_saved`; `send_test/2` (= `collab_test`) nutzt `Collaboration.send_review/2`. Share-Links entstehen
  über `MetriOwl.Public.EvidenceSharing` (eine Argon2id-Implementierung, öffentliche Basis-URL, Rate-Limit-Reset beim Widerruf).
* **Abstimmung mit anderen Bereichen**:
  Public – Share-Links werden über `MetriOwl.Public.EvidenceSharing` erzeugt (Argon2id in `password_hash`, `password_salt` = nil);
  der Analyst-Test prüft, dass der öffentliche Resolver den Link mit Passwort annimmt.
  Auth (`/settings/api`) – die collab_*-Events rufen `MetriOwl.Insights.CollaborationChannels.save/2`, `delete/2`, `link_user/4`
  (Validierung, Verschlüsselung, Audit `collaboration.channel_saved` wie TS). Notifications – `processCollaborationNotifications` und der
  Sender für collab_test gehören dorthin. Intelligence – `applySeveritySla` läuft in deren Processing; `detect_trends/1` wird für den
  Überblick genutzt. Integration – `MetriOwl.Workers.Scheduler` ruft `MetriOwl.Insights.Processing.run_tenant(tenant_id, %{advanced: …, hourly: …})`.
* Der Evidence-Share-Link wird statt auf einer eigenen Reveal-Seite einmalig inline auf der Analyst-Seite angezeigt
  („Dieser Wert wird nur jetzt angezeigt.“).

**Wünsche an das Fundament (Insights)**

1. `mix credo --strict` meldet schon auf dem Fundament-Stand drei Fundstellen außerhalb von Insights („More than 3 quotes found inside
   string literal“): `lib/metriowl/notifications/core.ex:9`, `lib/metriowl/reviews/quality_gate.ex:9`, `lib/metriowl/auth/step_up.ex:12`
   (die `@doc`-Strings mit `~S"""`/`~s` schreiben). Insights selbst ist credo-sauber.
2. Härtung (optional, Code umgeht es bereits NULL-sicher): Unique-Indizes mit nullable Spalten als `NULLS NOT DISTINCT` anlegen –
   `release_risk_unique (app_id, version, platform)`, `insight_reports_unique (type, report_key, app_id)`,
   `board_packs_unique (app_id, period_start, period_end)`, `knowledge_facts_source_unique (app_id, fact_key, source_type, source_id)`.
   Grund: Postgres behandelt NULL dort (wie SQLite) als verschieden, `ON CONFLICT` greift für NULL-Werte nie.
3. Integration: Takt für `MetriOwl.Insights.Processing.run_tenant/2` mit `clocks[:advanced]` (alle 10 min) und `clocks[:hourly]` (stündlich).

**Integration – Wünsche:** 1 und 3 erledigt; 2 (`NULLS NOT DISTINCT`) ist eine Schemaänderung und bleibt eine Entscheidung
des Fundaments (der Code ist NULL-sicher).
<!-- end:Insights -->

### Settings

<!-- section:Settings – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Tests: **T1** `test/metriowl/settings/backups_test.exs` · **T2** `test/metriowl/settings/onboarding_test.exs` ·
**T3** `test/metriowl/settings/integrations_test.exs` · **T4** `test/metriowl/settings/policies_runtime_test.exs` ·
**W1** `test/metriowl_web/settings/server_pages_test.exs` · **W2** `test/metriowl_web/settings/settings_pages_test.exs` ·
**W3** `test/metriowl_web/settings/components_test.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| route | src/app/api/debug/telegram/route.ts | MetriOwlWeb.SettingsLive.Debug "telegram_test" → `MetriOwl.Settings.Contracts` `:telegram_test` | ✅ | W2 |
| page | src/app/onboarding/page.tsx | MetriOwlWeb.OnboardingLive (`/onboarding`) | ✅ | W2, T2 |
| route | src/app/api/debug/openai/route.ts | SettingsLive.Debug "openai_test" → Contracts `:openai_test` | ✅ | W2 |
| route | src/app/api/onboarding/route.ts | OnboardingLive events skip/resume/dismiss/restore; `welcome_dismiss` → `MetriOwl.Onboarding.dismiss_welcome/2` (dashboard) | ✅ | W2, T2 |
| lib | src/lib/http-feedback.ts | MetriOwlWeb.Feedback (`friendly_error/3`, `put_error/4`, `put_success/3`) | ✅ | T4 |
| lib | src/lib/onboarding.ts | MetriOwl.Onboarding (facts, evaluate, summary, flags, claim_redirect, safe_return_to, `nav_summary/1`) | ✅ | T2 |
| table | onboarding_flags | MetriOwl.Settings.OnboardingFlag (Policies: lesen Mitglied, persönliche Flags selbst, Mandanten-Flags Admin) | ✅ | T2 |
| page | src/app/debug/page.tsx | MetriOwlWeb.SettingsLive.Debug (`/debug`, DB-Status via MetriOwl.Settings.DbStatus) | ✅ | W2, T4 |
| page | src/app/github/page.tsx | MetriOwlWeb.SettingsLive.Github (`/github`) | ✅ | W2 |
| page | src/app/runtime/page.tsx | MetriOwlWeb.ServerLive.Runtime (`/runtime`) | ✅ | W1, T4 |
| page | src/app/server/tenants/page.tsx | MetriOwlWeb.ServerLive.Tenants (`/server/tenants`, Hand-off 24 h, Willkommen, 2FA-Hinweis) | ✅ | W1 |
| page | src/app/settings/backups/page.tsx | MetriOwlWeb.SettingsLive.Backups (+ `backup_save`/`backup_run`/`backup_test`/`restore_drill`) | ✅ | W2, T1 |
| page | src/app/settings/page.tsx | MetriOwlWeb.SettingsLive.Index (`/settings`) | ✅ | W2 |
| page | src/app/settings/support/page.tsx | MetriOwlWeb.SettingsLive.Support (+ `support_save/delete`, `issue_save/sync`, `telemetry_save/sync`, `status_save`) | ✅ | W2, T3 |
| page | src/app/setup/page.tsx | MetriOwlWeb.SetupLive (`/setup`) | ✅ | W1 |
| route | src/app/api/backup/database/route.ts | MetriOwlWeb.BackupController :download (`GET/POST /api/backup/database`, MOBK1) | ✅ | W2 |
| route | src/app/api/debug/appstore/route.ts | SettingsLive.Debug "appstore_test" → Contracts `:appstore_test` | ✅ | W2 |
| route | src/app/api/debug/poll/route.ts | SettingsLive.Debug "poll_now" → `MetriOwl.Reviews.Poller.poll_tenant/2` | ✅ | W2 |
| route | src/app/api/debug/transcription/route.ts | SettingsLive.Debug upload "transcribe" (25 MB) → Contracts `:transcribe` | ✅ | W2 |
| route | src/app/api/github-app/manifest/callback/route.ts | MetriOwlWeb.GithubAppController :callback | ✅ | W2 |
| route | src/app/api/github-app/register/route.ts | MetriOwlWeb.GithubAppController :register (eigene Nonce-CSP) | ✅ | W2 |
| route | src/app/api/github-app/remove/route.ts | SettingsLive.Github "remove" | ✅ | W2 |
| route | src/app/api/github-app/test/route.ts | SettingsLive.Github "test_repo" | ✅ | W2 |
| route | src/app/api/runtime/route.ts | ServerLive.Runtime "save" | ✅ | W1 |
| route | src/app/api/server/recovery/export/route.ts | MetriOwlWeb.ServerRecoveryController :export (MOSRK1) | ✅ | W1, T1 |
| route | src/app/api/server/tenants/create/route.ts | ServerLive.Tenants "create" (`MetriOwl.Tenants.create/2`) | ✅ | W1 |
| route | src/app/api/server/tenants/toggle/route.ts | ServerLive.Tenants "toggle" (`MetriOwl.Tenants.set_enabled/3`) | ✅ | W1 |
| route | src/app/api/setup/route.ts | MetriOwlWeb.SetupController (`POST /setup`, MetriOwl.Settings.Setup) | ✅ | W1 |
| lib | src/lib/backup-format.ts | MetriOwl.Settings.BackupFormat (MOBK1/MOSRK1, neues Format; RRBK3/RRSRK3 nicht übernommen) | ✅ | T1 |
| lib | src/lib/config-status.ts | MetriOwl.Settings.ConfigStatus | ✅ | T4 |
| lib | src/lib/control-db.ts | MetriOwl.Control (Fundament: MetriOwl.Tenants, LoginDirectory, ControlAudit); Snapshot der Control-Tabellen in MetriOwl.Settings.ServerRecovery | ✅ | W1, T1, T4 |
| lib | src/lib/extension-automation.ts | MetriOwl.Settings.Processing.run_tenant/2 (`clocks`) | ✅ | T3 |
| lib | src/lib/external-backup.ts | MetriOwl.Settings.ExternalBackup (WebDAV, S3 SigV4) | ✅ | T1 |
| lib | src/lib/github-app.ts | MetriOwl.Settings.GithubApp + MetriOwl.Settings.TokenCache; Vertrag MetriOwl.Settings.Integrations.github_token/3 | ✅ | T3, W2 |
| lib | src/lib/issue-sync.ts | MetriOwl.Settings.IssueSync; Vertrag Integrations.create_issue/4 | ✅ | T3 |
| lib | src/lib/release-gates.ts | MetriOwl.Settings.ReleaseGates | ✅ | T3 |
| lib | src/lib/restore-drill.ts | MetriOwl.Settings.RestoreDrills (+ TenantExport, TenantRestore, `mix metriowl.tenant_restore`) | ✅ | T1 |
| lib | src/lib/runtime-config.ts | MetriOwl.RuntimeConfig (Fundament) + MetriOwl.Settings.RuntimeStatus | ✅ | T4 |
| lib | src/lib/server-recovery.ts | MetriOwl.Settings.ServerRecovery | ✅ | T1, W1 |
| lib | src/lib/service-status.ts | MetriOwl.Settings.ServiceStatus | ✅ | T3 |
| lib | src/lib/support-tickets.ts | MetriOwl.Settings.SupportTickets; Vertrag Integrations.create_support_ticket/4 | ✅ | T3 |
| table | schema_version | obsolete | ✅ |  |
| table | support_integrations | MetriOwl.Settings.SupportIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | restore_drills | MetriOwl.Settings.RestoreDrill (nur Admin) | ✅ | T1, T4 |
| table | external_backup_settings | MetriOwl.Settings.ExternalBackupSetting (nur Admin) | ✅ | T1, T4 |
| table | issue_integrations | MetriOwl.Settings.IssueIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | issue_links | MetriOwl.Settings.IssueLink (lesen: Mitglied, anlegen: Editor, ändern: Admin) | ✅ | T3 |
| table | release_gates | MetriOwl.Settings.ReleaseGate (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_integrations | MetriOwl.Settings.ServiceStatusIntegration (lesen: Mitglied, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_events | MetriOwl.Settings.ServiceStatusEvent (lesen: Mitglied, schreiben: Admin) | ✅ | T3 |
| table | tenants | MetriOwl.Control.Tenant (Server-Admin + System) | ✅ | T4, W1 |
| table (lazy) | github_app_config (github-app.ts) | MetriOwl.Settings.GithubAppConfig (nur Admin) | ✅ | T3, T4, W2 |
| component | src/components/BackupButton.tsx | SettingsComponents.backup_button/1 + Hook `BackupButton` | ✅ | W2 |
| component | src/components/TranscriptionDebugForm.tsx | SettingsLive.Debug (LiveView-Upload) | ✅ | W2 |
| component | src/components/onboarding/CopyButton.tsx | SettingsComponents.copy_button/1 + Hook `CopyButton` | ✅ | W3, W1 |
| component | src/components/onboarding/HashFocus.tsx | Hook `HashFocus` (+ `onb:focus`-Event) | ✅ | W1, W2 |
| component | src/components/onboarding/FocusTargetLink.tsx | SettingsComponents.focus_link/1 + Hook `FocusTargetLink` | ✅ | W1 |
| component | src/components/onboarding/SetupCard.tsx | SettingsComponents.setup_card/1, setup_strip/1, setup_return_bar/1 | ✅ | W3 |
| component | src/components/onboarding/WelcomeCard.tsx | SettingsComponents.welcome_card/1 (Event `welcome_dismiss`) | ✅ | W3 |
| component | src/components/onboarding/copy.ts | MetriOwlWeb.OnboardingCopy | ✅ | W3 |
| component | src/app/settings/_components/LegacyPlatformHash.tsx | Hook `LegacyPlatformHash` | ✅ | W2 |
| component | src/app/settings/_components/labels.ts | MetriOwlWeb.SettingsLabels | ✅ | W3 |

**Portierte TS-Testfälle:** `runtime-test.ts` (Laufzeitkonfiguration persistent/idempotent, Secret-Quellen) → T4;
`tenancy-test.ts` (Backup-Bundles → MOBK1: Roundtrip, starke KDF, begrenzte Parameter, falsche Passphrase, zu große
Backups, Restore baut Login-Verzeichnis neu auf, Abbruch bei mandantenübergreifender E-Mail ohne Änderung) → T1;
`security-test.ts` (Recovery-Kit: enthält Master-Key und Control-Tabellen, nie das Session-Secret, falsche Passphrase und
überhöhte KDF-Parameter abgelehnt) → T1, W1; `web-security-test.ts` (Setup-Route: CSRF/Origin, Größenlimit, Rückmeldung per
Flash statt URL) → W1; `review-regression-test.ts` (Release-Gate-Bestätigung, zweisprachige Support-Ticket-Fehler,
Support-Integration bearbeiten/leeren/Löschsperre, Onboarding komplett inkl. returnTo-Whitelist) → T2, T3.

**Entscheidungen / Abweichungen des Bereichs**

1. **Backup-Format MOBK1/MOSRK1** (`MetriOwl.Settings.BackupFormat`): JSON-Hülle `{format, kdf: "pbkdf2-sha256",
   kdfParams: {iterations: 600000}, salt(16), iv(12), tag(16), ciphertext}` (Base64), AES-256-GCM mit dem Formatnamen als
   AAD über gzip(Payload). Beim Lesen 100 000–5 000 000 Iterationen, Hülle und entpackte Nutzlast je ≤ 256 MiB.
   Mandanten-Payload `metriowl-tenant-backup-v1` = JSON Lines (Header mit tenantId, createdAt, Key-Fingerprint, Migrationen,
   Zeilenzahlen; danach pro Tabelle Kopfzeile + eine JSON-Array-Zeile je Datensatz; alle Tabellen des Schemas außer
   `schema_migrations`, gelesen per Ecto mit `prefix:` in einer REPEATABLE-READ-Transaktion). Recovery-Payload
   `metriowl-server-recovery-v1` = Header (Master-Key hex + Fingerprint) + Blöcke der Control-Tabellen.
2. **Datenbank-Download** ist jetzt verschlüsselt: das BackupButton-Formular hat ein Pflichtfeld „Backup-Passphrase“
   (≥ 16 Zeichen); Dateiname `metriowl-backup-<Zeit>.mobk`. Restore mit `bin/restore-tenant <datei> --confirm-restore` (Release) bzw. `mix metriowl.tenant_restore --file … --confirm-restore`
   (Passphrase aus `METRIOWL_BACKUP_PASSPHRASE`).
3. **Restore-Drill** prüft statt SQLite `quick_check`: Export → MOBK1-Roundtrip → Import in ein temporäres Schema →
   Zeilenzahlen je Tabelle vergleichen → Schema löschen. `quick_check` = `ok · <Tabellen> tables · <Zeilen> rows`,
   `schema_version` = Anzahl der Mandanten-Migrationen. Der wöchentliche externe Restore-Test macht dasselbe mit dem
   heruntergeladenen Backup. Externe Objektnamen enden auf `.mobk`.
4. **Setup** postet an `POST /setup` (Browser-Pipeline mit CSRF-Token) statt `/api/setup`; Fehler kommen als Flash zurück.
5. **Laufzeit-Seite**: Speicherort „runtime_settings (PostgreSQL)“ statt `metriowl-runtime.json`; der Debug-Abschnitt
   „Datenbank“ zeigt Migrationen/Tabellen/Trigger/PostgreSQL-Version statt SQLite-Pragmas.
6. **Querverweise auf andere Bereiche ohne Vertrags-Stub** (Debug-Tests App Store/OpenAI/Transkription/Telegram/Testmail,
   Inline-Formulare der Einrichtung, Telemetrie-Quelle speichern) laufen über `MetriOwl.Settings.Contracts.call/2`: sie
   rufen die unten erbetenen Funktionen auf, sobald es sie gibt, und zeigen bis dahin „Diese Funktion ist in dieser
   Installation noch nicht verfügbar.“ Dokumentierte Verträge (Poller, Insights.Processing, Public.Handoffs.sync_telemetry,
   Auth.StepUp) werden über `apply/3` aufgerufen, damit der Compiler nicht auf die Stub-Rückgabewerte spezialisiert.
7. Texte „MetriOwl“ → „MetriOwl“, Coolify-spezifische Hinweise in `MetriOwlWeb.Feedback` neutral formuliert.
   `Processing.run_tenant/2`: `clocks` = Map Schritt → letzte Ausführung (Unix-ms), Rückgabe `{:ok, %{…, clocks: neu}}`;
   enthält zusätzlich den täglichen Restore-Drill (`runScheduledRestoreDrill`).

**Wünsche an das Fundament**

1. `router.ex`: in den Pipelines `:browser` und `:session_api` fehlt `plug :fetch_session` direkt nach
   `MetriOwlWeb.Plugs.Session` – anonyme Requests (Setup, Login, öffentliche Seiten, `/api/backup/database` ohne Session)
   scheitern sonst mit „session not fetched“ (die Tests umgehen das mit `init_test_session/2`).
2. `MetriOwl.Tenants.create/2`: `rescue` fängt keine `exit`s (z. B. Timeout von `AshPostgres.MigrationCompileCache` beim
   ersten Kompilieren der Mandanten-Migration unter Last) – dann bleibt eine Mandantenzeile ohne Schema/Admin zurück.
   Bitte zusätzlich `catch :exit, reason -> rollback(tenant); exit(reason)`. Ebenso `test/test_helper.exs`: die
   Mandanten-Migrationen vor `TestTenants.ensure!/0` ohne 5-s-Timeout vorkompilieren
   (`MetriOwl.SettingsFixtures.warm_tenant_migrations!/0` zeigt wie).
3. `Layouts.settings/1`: die „Zurück zur Einrichtung“-Leiste (`MetriOwlWeb.SettingsComponents.setup_return_bar/1` mit
   `MetriOwl.Onboarding.nav_summary/1`) gehört wie in `SettingsLayout` vor den Seitenkopf; derzeit rendern die
   Settings-Seiten sie selbst unter dem Kopf.
4. `application.ex`: `MetriOwl.Settings.TokenCache` (ETS-Besitzer für GitHub-Installation-Tokens) unter die Supervision
   stellen; derzeit startet er sich bei der ersten Nutzung selbst als unverlinkter Prozess.
5. Vertrags-Stubs für Funktionen anderer Bereiche, die Debug- und Einrichtungsseite brauchen (Signaturen wie in
   `MetriOwl.Settings.Contracts` dokumentiert): `MetriOwl.Reviews.AppStore.test_connection/2`,
   `MetriOwl.Reviews.Connections.create/3` und `sync_apps/3`, `MetriOwl.Reviews.GooglePlay.save_connection/3`,
   `MetriOwl.Reviews.Apps.create_android/3`, `MetriOwl.AI.OpenAI.test_connection/1` und `transcribe/2`,
   `MetriOwl.AI.Settings.save/3`, `MetriOwl.Notifications.Telegram.send_debug_test/2`,
   `MetriOwl.Notifications.Email.send_test/3`, `MetriOwl.Public.Telemetry.save_integration/3`.
6. Credo `--strict` meldet im Fundament „More than 3 quotes“ in den Stub-Moduldocs `lib/metriowl/auth/step_up.ex`,
   `lib/metriowl/notifications/core.ex`, `lib/metriowl/reviews/quality_gate.ex` (`~s(...)` verwenden); außerdem
   `unused require Ash.Query` in `test/metriowl/tenancy_test.exs`.
7. Dashboard (Reviews): `SettingsComponents.setup_card/1` bzw. `setup_strip/1` und `welcome_card/1` einbinden; das Event
   `welcome_dismiss` mit `MetriOwl.Onboarding.dismiss_welcome(tenant_id, user_id)` behandeln und die einmalige Weiterleitung
   mit `MetriOwl.Onboarding.claim_redirect/3`.

**Integration (2026-10-31):** `MetriOwl.Settings.Contracts` ruft für alle Schlüssel die echten Funktionen der Bereiche auf
(App-Store-Test, OpenAI-Test/Transkription, Telegram-Test, SMTP-Testmail, Verbindungen anlegen/synchronisieren,
Google Play, Android-App, OpenAI-Einstellungen, Telemetrie) und passt nur die Rückgabeform an; `:not_implemented` und
„Diese Funktion ist … noch nicht verfügbar“ sind entfernt (Entscheidung 6 ist damit überholt). Die Testmail der
Debug-Seite zeigt dieselben Meldungen wie die Zustellungsseite; die Onboarding-Formulare zeigen die Erfolgsmeldung des
Eigentümers. Telemetrie speichern schreibt das Audit nur noch einmal (in `MetriOwl.Public.Telemetry`). Wünsche 1–7 erledigt
(3: Leiste im Layout, 4: `TokenCache` unter Supervision, 5: siehe oben, 7: Dashboard).
<!-- end:Settings -->

### Public

<!-- section:Public – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/help/[tenant]/[token]/page.tsx | MetriOwlWeb.PublicLive.Handoff (`/help/:tenant/:token`) | ✅ | test/metriowl_web/public/handoff_test.exs |
| route | src/app/api/live/route.ts | MetriOwlWeb.LiveRevisionController (+ `MetriOwl.Public.LiveRevision`) | ✅ | test/metriowl_web/public/web_security_test.exs |
| route | src/app/api/mcp/route.ts | MetriOwlWeb.MCPController + `MetriOwl.Public.MCP` | ✅ | test/metriowl_web/public/mcp_test.exs, test/metriowl_web/public/web_security_test.exs |
| route | src/app/api/public/handoff/[tenant]/[token]/route.ts | MetriOwlWeb.Public.HandoffController :submit + `MetriOwl.Public.HandoffAttachments` | ✅ | test/metriowl_web/public/handoff_test.exs |
| route | src/app/api/telemetry/ingest/[tenant]/[integrationId]/route.ts | MetriOwlWeb.TelemetryIngestController | ✅ | test/metriowl_web/public/telemetry_ingest_test.exs |
| route | src/app/api/v1/analytics/route.ts | MetriOwlWeb.API.V1.AnalyticsController | ✅ | test/metriowl_web/public/v1_api_test.exs |
| route | src/app/api/v1/incidents/route.ts | MetriOwlWeb.API.V1.IncidentsController | ✅ | test/metriowl_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/notes/route.ts | MetriOwlWeb.API.V1.NotesController | ✅ | test/metriowl_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/responses/route.ts | MetriOwlWeb.API.V1.ResponsesController | ✅ | test/metriowl_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/route.ts | MetriOwlWeb.API.V1.ReviewsController + `MetriOwl.Public.API` | ✅ | test/metriowl_web/public/v1_api_test.exs |
| route | src/app/share/evidence/[tenant]/[token]/route.ts (+ [tenant]/route.ts → 404) | MetriOwlWeb.Public.EvidenceShareController + EvidenceShareHTML | ✅ | test/metriowl_web/public/evidence_share_test.exs |
| lib | src/lib/evidence-sharing.ts | MetriOwl.Public.EvidenceSharing (neue Links Argon2id; importierte scrypt-Links werden verifiziert) | ✅ | test/metriowl_web/public/evidence_share_test.exs, test/metriowl/auth/scrypt_test.exs |
| lib | src/lib/public-rate-limit.ts | MetriOwl.Public.RateLimit (+ PublicRateLimit resource) | ✅ | test/metriowl/public/rate_limit_test.exs |
| lib | src/lib/public-url.ts | MetriOwlWeb.PublicURL | ✅ | test/metriowl_web/public/public_url_test.exs |
| lib | src/lib/support-handoff.ts | MetriOwl.Public.SupportHandoffs + Vertrag `MetriOwl.Public.Handoffs.create_link/4` | ✅ | test/metriowl_web/public/handoff_test.exs |
| lib | src/lib/telemetry.ts | MetriOwl.Public.Telemetry + Vertrag `MetriOwl.Public.Handoffs.sync_telemetry/1` | ✅ | test/metriowl/public/telemetry_test.exs, test/metriowl_web/public/telemetry_ingest_test.exs |
| table | evidence_share_links | MetriOwl.Public.EvidenceShareLink (Policy: nur Admins, öffentlich nur über System-Actor) | ✅ | test/metriowl_web/public/evidence_share_test.exs |
| table | support_handoffs | MetriOwl.Public.SupportHandoff (lesen: App-Zugriff über Review; anlegen: Editor + App-Zugriff) | ✅ | test/metriowl_web/public/handoff_test.exs |
| table | support_handoff_submissions | MetriOwl.Public.SupportHandoffSubmission (lesen: App-Zugriff; schreiben: System) | ✅ | test/metriowl_web/public/handoff_test.exs |
| table | telemetry_integrations | MetriOwl.Public.TelemetryIntegration (nur Admins) | ✅ | test/metriowl/public/telemetry_test.exs |
| table | telemetry_signals | MetriOwl.Public.TelemetrySignal (lesen: App-Zugriff; schreiben: System) | ✅ | test/metriowl/public/telemetry_test.exs |
| table | review_telemetry_correlations | MetriOwl.Public.ReviewTelemetryCorrelation (lesen: App-Zugriff über Review; schreiben: System) | ✅ | test/metriowl/public/telemetry_test.exs |
| component | public/sw.js | priv/static/sw.js (Cache `metriowl-static-v5`, nur eigene Caches löschen, Same-Origin) | ✅ | test/metriowl_web/public/web_security_test.exs |
| component | public/offline.js + offline.html | priv/static | ✅ | test/metriowl_web/public/web_security_test.exs |
| component | LiveActions.tsx | PubSub `MetriOwl.Public.LiveRevision` (`live:<tenant>`) + Hook `LiveRevision` (assets/js/hooks/public.js) | ✅ | test/metriowl_web/public/web_security_test.exs |

Portierte TS-Prüfungen: `review-regression-test.ts` – v1-Cursor + App-Filter, Viewer-Notiz 403, MCP initialize /
tools/list-Filter / Scope-Verweigerung / Knowledge-Graph-Leck an der Token-Grenze, Evidence-Share-Sperre pro Client;
`web-security-test.ts` – CSRF-Ausnahme der Maschinen-Endpunkte (`/api/v1`, `/api/mcp`, `/api/telemetry/ingest/`,
`/api/health`, nicht `/api/v1x`). Neu (TS hatte keine): Telemetry-Ingest, Hand-off-POST, Kreuz-Mandanten-Tests.

Hinweise zur Umsetzung:

* Authentifizierung nur über den Auth-Vertrag `MetriOwl.Auth.ApiTokens.authenticate/2`. Fremde Verträge (Auth,
  Insights.Analyst, Reviews.QualityGate/Publishing, Notifications.ApprovalPolicies) werden über
  `MetriOwl.Public.Contracts` aufgelöst, damit Tests sie ersetzen können (`MetriOwl.PublicFixtures.put_contracts/1`).
  `MetriOwl.PublicFixtures.TestApiAuth` zeigt die erwartete Rückgabe des Auth-Vertrags:
  `%MetriOwl.Actor{kind: :api_token, tenant_id, tenant_slug, user_id, user, role, app_ids, scopes, token_id}`.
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

1. **`fetch_session` fehlt** in den Pipelines `:browser` und `:session_api` (`router.ex`): `MetriOwlWeb.Plugs.Session`
   ruft nur `Plug.Session.call/2` auf, danach scheitern `fetch_live_flash`/`fetch_flash` mit „session not fetched“ –
   jede Seite und jeder Session-API-Request ohne vorher gesetzte Session bricht ab. Vorschlag:
   `def call(conn, :runtime), do: conn |> Plug.Session.call(Plug.Session.init(MetriOwlWeb.SessionConfig.options())) |> Plug.Conn.fetch_session()`.
   Die Public-Tests arbeiten bis dahin mit `init_test_session/2`.
2. **Endpoint-Parser**: in `Plug.Parsers` `:json` durch `MetriOwlWeb.Public.LenientJSON` ersetzen
   (`parsers: [:urlencoded, :multipart, MetriOwlWeb.Public.LenientJSON]`). Für `/api/mcp`, `/api/v1/`,
   `/api/telemetry/ingest/` lässt der Parser kaputtes JSON mit leeren Params durch, damit die Controller -32700 /
   `{"error":"invalid_json"}` / "Bad request" antworten; alle anderen Pfade verhalten sich unverändert.
3. **`/sw.js` Cache-Control**: `Plug.Static` überschreibt das `no-cache` von `MetriOwlWeb.Plugs.StaticHeaders` mit
   `public`. Vorschlag: in `StaticHeaders` für `/sw.js` per `register_before_send` `cache-control: no-cache` setzen.
4. **Body-Limits vor dem Parsen**: `Plug.Parsers` liest bis 27 MB, bevor ein Controller die Grenzen prüft (MCP 128 000,
   Ingest 2 MB, v1 20 000/32 000 Bytes, Hand-off 9 MB). Ein pfadabhängiger Content-Length-Check im Endpoint vor
   `Plug.Parsers` (z. B. `MetriOwlWeb.Plugs.BodyLimit` mit Pfadtabelle) würde unauthentifizierte Großanfragen früher abweisen.
5. `mix credo --strict` meldet in den Vertrags-Stubs `lib/metriowl/notifications/core.ex:9`,
   `lib/metriowl/reviews/quality_gate.ex:9` und `lib/metriowl/auth/step_up.ex:12` „More than 3 quotes in string literal“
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
| Datenmodell (18 Ressourcen, eine Tenant-Migration `*_sales_aso`) | `MetriOwl.Sales.Sales*`, `MetriOwl.ASO.Aso*`, `Sales.Access`, `Sales.Checks.*`, `Actor.financial?/1` | `test/metriowl/sales/{policy_*,resources_*,access}_test.exs`, `test/metriowl/aso/policies_test.exs` |
| Apple-Import | `Sales.Apple.*`, `Sales.Importer`, `Sales.Aggregates`, `Sales.Sources`, `Sales.Sync`, `Workers.SalesSync` (Queue `sales`, Takt 30 min im Scheduler) | `test/metriowl/sales/{apple/**,importer,sources,sync}_test.exs`, `test/metriowl/workers/sales_sync_test.exs` |
| Kennzahlen, Insights, Berichte, Export, KI-Zusammenfassung, Demo | `Sales.{Metrics,Combined,ReleaseImpact,Insights,Reports,Export,AISummary,DemoData,Stats,Money,Filters,Kpis}` | `test/metriowl/sales/{metrics,combined,release_impact,insights,reports,export,ai_summary,demo_data,stats,money,filters}_test.exs` |
| Benachrichtigungen, Berichtszustellung | `Sales.Alerts`, `Sales.ReportDelivery`, Ereignistyp `sales_alert`, Webhook `sales.insight.created` | `test/metriowl/sales/{alerts,report_delivery}_test.exs`, `test/metriowl_web/notifications/sales_alert_ui_test.exs` |
| ASO-Light | `ASO.{Rules,MetadataSync,Listings,Analyses,KeywordIdeas,Suggestions,Localization,Conversion,DemoData,DemoAI}` | `test/metriowl/aso/**` |
| Oberfläche | `MetriOwlWeb.SalesLive.*`, `AsoLive.*`, `SettingsLive.Sales(Alerts)`, `SalesExportController`, `SalesComponents`, `AsoComponents` | `test/metriowl_web/{sales,aso}/**`, `test/metriowl_web/parity/sales_access_checks_test.exs` |

Entscheidungen: (1) eigene Tabellen statt Änderungen an `app_store_connections` (`sales_sources` verweist per FK mit `nilify` auf die Verbindung;
Zugangsdaten werden wiederverwendet). (2) Keine Rohberichte, nur Importreferenzen mit Prüfsumme und Revision. (3) Keine Währungsumrechnung, alle
Summen je Währung. (4) Finanzdaten über `Actor.financial?/1` (Admins + Freigabe in `sales_financial_access`), Feld-Policies auf Geldspalten und
Prüfung in jeder Roh-SQL-Aggregation. (5) Wiederverwendung von `Insights.SQL`, `AI.OpenAI.respond/4` (Operationen `sales_insight`, `aso_suggest`,
`aso_localize`, `aso_keywords`), `Notifications.Core`, `Workers.TenantJob`. (6) Google Play: nur Store-Listings für ASO (Edit wird nie committet);
Umsatzdaten später über die Quelle `store`. (7) Neue Ausnahme von „keine Schemaänderungen“ in `AGENTS.md` dokumentiert.

Sicherheits- und QA-Prüfung (Agent 7, Tests unter `test/metriowl/{sales,aso}/security/`, `test/metriowl_web/sales/security/`): Mandantentrennung,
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

Tests: **SCH** `test/metriowl/workers/scheduler_test.exs` · **ND** `test/metriowl/notifications/delivery_test.exs` ·
**TP** `test/metriowl/telegram/poller_test.exs` · **AP** `test/metriowl/ai/processing_test.exs` ·
**IA** `test/metriowl/intelligence/automation_test.exs` · **IPL** `test/metriowl/insights/pipelines_test.exs` ·
**SI** `test/metriowl/settings/integrations_test.exs` · **ST** `test/metriowl/reviews/stores_test.exs` ·
**INT** `test/metriowl_web/integration/*.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| worker | reconcileTenants | MetriOwl.Workers.Scheduler (liest die aktiven Mandanten bei jedem Tick) | ✅ | SCH |
| worker | tenantStillEnabled guard | MetriOwl.Workers.TenantJob.with_enabled_tenant/2 in jedem perform/1 (`{:cancel, :tenant_disabled}`) | ✅ | SCH |
| worker | runDelivery | MetriOwl.Workers.Delivery → MetriOwl.Notifications.Delivery.run_tenant/1 (15 s, Queue `delivery`) | ✅ | SCH, ND |
| worker | delivery: new review / SLA / draft-ready notifications | Delivery-Schritte `new_reviews`, `sla`, `drafts` | ✅ | ND |
| worker | delivery: processWebhookEventBridge | Delivery-Schritt `bridge` (Webhooks.process_bridge/1) | ✅ | ND, test/metriowl/notifications/webhooks_test.exs |
| worker | delivery: emails, push, telegram notifications | Delivery-Schritte `email`, `push`, `telegram` | ✅ | ND |
| worker | delivery: processDailyDigests | Delivery-Schritt `digests` | ✅ | ND |
| worker | delivery: processWebhookDeliveries(25) | Delivery-Schritt `webhooks` (zuletzt) | ✅ | ND |
| worker | runProcessing | MetriOwl.Workers.Processing.run/2 (60 s, Queue `processing`; Reihenfolge pro Bereich gebündelt, Entscheidung 12; gemeinsame Unique-Spur mit StorePoll: nie zwei Läufe je Mandant) | ✅ | SCH |
| worker | pollAllReviews + pollAllGooglePlayReviews + mapReviewVersions | MetriOwl.Workers.StorePoll → MetriOwl.Reviews.Poller.poll_tenant/2 (unique auf `tenant_id`+`lane` über beide Worker, wie `processingRunning`) | ✅ | SCH, ST |
| worker | syncAllReleaseNotes | StorePoll mit Takt `release_notes` (6 h) → Poller.sync_release_notes/1 | ✅ | ST |
| worker | processReviewEnrichment(8), processAutomaticReviewClassifications | MetriOwl.AI.Processing.run_tenant/2 | ✅ | AP |
| worker | applyTriageRules, detectProductIncidents, detectFeatureRequests, processTrendAlerts | Intelligence.Processing.run_base/1 + Notifications.Delivery.run_trend_alerts/1 | ✅ | IA, test/metriowl/notifications/workflow_test.exs |
| worker | syncGithubIssueStates, syncFeatureRequestGithubStates | Intelligence.Processing.run_base/1 | ✅ | IA, test/metriowl/intelligence/product_intelligence_test.exs |
| worker | processFollowupCampaigns(5), processDraftBacktranslations(5) | Intelligence.Processing.run_base/1, AI.Processing.run_tenant/2 | ✅ | IA, AP |
| worker | syncSupportTickets(20) → runExtensionAutomation | MetriOwl.Settings.Processing.run_tenant/2 | ✅ | SI |
| worker | processStyleLearning(40) | AI.Processing.run_tenant/2 mit Takt `style_learning` (10 min) | ✅ | AP |
| worker | runAdvancedIntelligence + applySeveritySla | Insights.Processing (Takt `advanced`) → Intelligence.Processing.run_periodic/2 | ✅ | IPL, IA |
| worker | runScheduledInsights + runV7Governance | Insights.Processing (Takt `hourly`) | ✅ | IPL |
| worker | pollAllCompetitors + pollAllFeedbackSources | Intelligence.Processing.run_periodic/2 (Takt `hourly`) | ✅ | IA |
| worker | processCollaborationNotifications(20) | Notifications.Delivery.run_collaboration/1 (Takt `collaboration`, 5 min) | ✅ | test/metriowl/notifications/collaboration_test.exs |
| worker | runScheduledRestoreDrill | Settings.Processing (Takt `restore_check` stündlich für den Drill, `restore_test` alle 6 h für den externen Restore-Test) | ✅ | SI, test/metriowl/settings/backups_test.exs |
| worker | ensureTelegramLoops | MetriOwl.Telegram.Bots.reconcile/1 (alle 10 s, nur auf dem Oban-Leader, DynamicSupervisor `MetriOwl.Telegram.BotSupervisor`; ein Lesefehler stoppt laufende Poller nicht) | ✅ | TP |
| worker | runTelegramLoop | MetriOwl.Telegram.Poller | ✅ | TP |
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
| P1-1 Publish-Ergebnis | `Publishing.publish_draft/5` liefert `state` (Review-Status), `store_state`, `approval` (TS-Form via `Publishing.approval_json/1`, `reason` → `policyName`); Store-Publish schreibt Draft/Review-Update und genau ein Audit-Ereignis je Quelle (TS-Detailform); REST, Telegram, Slack/Teams wiederholen nichts mehr; Test-Stubs mit echter Ergebnisform | `test/metriowl_web/public/v1_api_test.exs`, `test/metriowl/telegram/handler_test.exs`, `test/metriowl/notifications/collaboration_test.exs` (echter Publishing-Pfad, gemocktes App Store Connect) |
| P1-2 Überlappung | StorePoll und Processing in einer Unique-Spur (`TenantJob.lane_args/2`); Scheduler rückt Takte/`poll_at` nur bei echtem Insert vor | `test/metriowl/workers/scheduler_test.exs` |
| P1-3 Restore im Betrieb | `MetriOwl.Release.restore_server/2`, `restore_tenant/2`, `check/0`, `cli/1`; `rel/overlays/bin/restore-server`, `restore-tenant`, `db-check`; `Settings.ServerRecovery.restore/3`, `Settings.DbCheck`; Entscheidung 15 | `test/metriowl/settings/release_restore_test.exs` |
| P1-4 Settings-Takte | `from_scheduler/2` war schon behoben; Restore-Test eigener 6-h-Takt `restore_test` | `test/metriowl/settings/integrations_test.exs` |
| P1-5 Offline-Composer | QueueNotice-Port im Hook `OfflineComposer`: lokale Kopie, „Ins Eingabefeld übernehmen“, „Lokale Kopie verwerfen“ | JS; im Browser geprüft (Demo-Modus, Konflikt-Operation in IndexedDB: Anzeige, Übernehmen, Verwerfen) |
| P2 Inbox Zero | Viewer → „Keine Berechtigung.“ (auch claim) | `test/metriowl/reviews/work_queue_test.exs` |
| P2 Freigaben | `Publishing.publish/5` mit angezeigter `edit_version`; Gate-Warnung/-Sperre → Quality-Gate-Seite; Feedback auf `/reviews/:id` | `test/metriowl_web/notifications/admin_pages_test.exs` |
| P2 Quality-Gate-Seite | nach Fehlern zurück auf `/reviews/:id` (kein veralteter editVersion) | `test/metriowl_web/reviews/reviews_live_test.exs` |
| P2 „Alle N Treffer“ | Hook `BulkBar` setzt `data-page-full` | JS; im Browser geprüft (50 von 91 gewählt → Option sichtbar) |
| P2 Scheduler-Takte | siehe P1-2 | `scheduler_test.exs` |
| P2 Telegram | Lesefehler stoppt laufende Poller nicht; Audit `telegram:<id>` + verknüpfter Benutzer, Entwurf mit `created_by_user_id` | `test/metriowl/telegram/poller_test.exs`, `handler_test.exs` |
| P2 offene LiveViews / P2 chunked Bodies | Sicherheits-Agent | – |
| P3 | Mandanten-Umschalter (Slug im Audit, kein Crash, leeres Formular); Formulare nach Erfolg leer (Eskalation, Vorlage/Label, Feedback/Quelle); Erwähnungs-Muster; Approval-Audit-Form; Gate-Meldungen über `IntelI18n`; Composer `required` + KI-Hinweis-Reset; Sprachnamen (E. 10); Tagesgrenzen UTC (E. 11); Label-Beschreibung `NULL`; Aktivitätslink ohne Titel; Status-Filter-Reihenfolge; Klassifizierung nur aktive Labels (E. 13); Telegram-Ziel-Meldungen + kein Crash; leeres Laufzeit-Intervall; `ReturnTo` löst Punkt-Segmente auf; `:machine_api` ohne 406; Offline-`expectedVersion` als Zahl-String; v1-Zeitstempel/Cursor (E. 16); Schrittfolge (E. 12); Leader-Knoten (E. 14); Demo-Seed-Test ohne Debug-Ausgabe (geprüft); `/insights`-Zeile korrigiert. OIDC-Domain-Cache beim Umschalten: Sicherheits-Agent | `test/metriowl_web/parity/p3_parity_test.exs`, `test/metriowl/runtime_secrets_test.exs` |
| TS-Prüfungen ohne ExUnit | `db-test` → `test/metriowl/parity/db_schema_test.exs`; `runtime-test` → `runtime_secrets_test.exs` (`MetriOwl.RuntimeSecrets` aus `runtime.exs` extrahiert); `security-test` :46/:52-58/:136-141 → `test/metriowl/parity/security_checks_test.exs`, :199-218 → `release_restore_test.exs`; `tenancy-test` :122-135 → `release_restore_test.exs`; `web-security-test` :33-44/:102 → `test/metriowl_web/parity/web_security_checks_test.exs`; `review-regression-test` :169-180/:317-327 → `test/metriowl_web/parity/tenant_access_checks_test.exs`, :438-443/:600-610 → `test/metriowl/parity/regression_checks_test.exs`; Worker-Takte/Überlappung → `scheduler_test.exs`. Chunked Bodies: Sicherheits-Agent | siehe Spalte links |
<!-- end:Integration -->

### Import

<!-- section:Import – Datenübernahme aus der Node-Version (Entscheidung 1) -->

Tests: **IMP** `test/metriowl/sqlite_import_test.exs` (SQLite-Fixtures mit exqlite, Hashes/Secrets aus den
Node-Algorithmen) · **SCR** `test/metriowl/auth/scrypt_test.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| script | Datenverzeichnis der Node-Version (`npm run demo:seed`, Produktion) | `mix metriowl.import_sqlite --data-dir <pfad> [--source-key <hex>]` → `MetriOwl.SQLiteImport` (Kontroll-DB + `tenants/<id>.db`, Typabbildung pro Postgres-Spalte, FK-Reihenfolge, Selbstreferenzen, Trigger aus, idempotent, Zeilenzählung mit Fehlschlag bei Abweichung) | ✅ | IMP (Import, Zählungen, zweiter Lauf idempotent, Secrets mit neuem Key lesbar, Trigger unverändert, Mandantenisolation, Abweichung → Fehler, Schlüsselquellen); Ende-zu-Ende mit echten `demo:seed`-Daten (e54ca92) geprüft |
| script | – (Produktion läuft als Release) | `MetriOwl.Release.import_sqlite/2` + `rel/overlays/bin/import-sqlite` (`METRIOWL_IMPORT_SOURCE_KEY`) | ✅ | IMP (Release-Befehl) |
| lib | src/lib/crypto.ts (Schlüsselwechsel) | `MetriOwl.Crypto.decrypt_with_master_key/3` (Secrets der Quelle), Neuverschlüsselung im Import | ✅ | IMP |
| lib | src/lib/passwords.ts, src/lib/scrypt-params.ts | scrypt-NIF `native/mo_scrypt` (Crate `scrypt` 0.11, `rustler` =0.36.2) + `MetriOwl.Auth.Scrypt` + Rehash beim Login (`Auth.Login`) | ✅ | SCR (Node-Vektoren, RFC-7914-Vektor, Parametergrenzen auch in der NIF, FIFO max. 2, abgebrochene Aufrufer), IMP (Login mit scrypt2/Legacy, Server-Admin, Rehash auf Argon2id) |
<!-- end:Import -->

## Demo

`MetriOwl.DemoSeed` (`mix metriowl.demo_seed [--force]`, Port von `src/scripts/demo-seed.ts`) legt den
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

Passwort aller Konten: `DEMO_PASSWORD` oder der lokale Standard aus `MetriOwl.DemoSeed`; es wird nie geloggt.

**Demo-Modus** (`METRIOWL_DEMO_MODE=1`, Standard aus, `MetriOwl.DemoMode`) für die öffentliche Demo:

* Keine ausgehenden Verbindungen: `ExternalHTTP.request/3` und `vendor_request/3` sowie der SMTP-Mailer liefern einen
  freundlichen `UserError`; der Scheduler plant keine Store-Polls und startet keine Telegram-Poller; der
  Zustelllauf erzeugt nur In-App-Benachrichtigungen; Wettbewerber- und Feedback-Quellen werden nicht abgefragt.
* `DemoMode.guard/1` verweigert mit Hinweis: Passwortänderung, 2FA, „überall abmelden“, Passkeys, Benutzer ändern
  oder deaktivieren, API-Tokens anlegen, Mandanten anlegen/deaktivieren (Server), Datenbank-Backup und
  Recovery-Export.
* Die Login-Seite zeigt „Eigene Demo starten“ und (eingeklappt) die gemeinsamen Demo-Konten mit Passwort und
  Ein-Klick-Anmeldung.
* **Sandbox pro Besucher** (`MetriOwl.DemoMode.Sandbox`): `/demo` (`MetriOwlWeb.DemoLive.Start`) und die
  Login-Seite posten an `POST /api/demo/start` (`MetriOwlWeb.DemoController`, höchstens
  `METRIOWL_DEMO_STARTS_PER_IP_HOUR` = 5 pro IP und Stunde). Jeder Besucher bekommt einen eigenen Mandanten
  (Slug `demo-s-<token>`, `DemoSeed.run(slug:, email_domain:, password:, server_admin: false)`, Konten
  `admin|editor|viewer@<token>.sandbox.demo.test` mit Zufallspasswort) und ist als Admin angemeldet. Das Banner
  (`MetriOwlWeb.DemoComponents.banner/1`, in `Layouts.app`/`Layouts.settings`) zeigt die Laufzeit, wechselt die
  Rolle (`/api/demo/switch`, nur in der eigenen Sandbox) und setzt zurück (`/api/demo/reset`, gleicher Besuch, neue
  Sandbox). `MetriOwl.Workers.DemoSandboxes` (Cron jede Minute, beim Start und nach jeder Vergabe) löscht
  Sandboxen nach `METRIOWL_DEMO_SANDBOX_HOURS` (24) bzw. `METRIOWL_DEMO_IDLE_HOURS` (3) ohne Aktivität und hält
  `METRIOWL_DEMO_POOL_SIZE` (3) fertige Sandboxen bereit; höchstens `METRIOWL_DEMO_MAX_SANDBOXES` (100) aktiv.
* **Demo-KI** (`MetriOwl.AI.DemoResponder`): Im Demo-Modus beantwortet `AI.OpenAI.respond/4` jede Operation
  (Entwurf, Überarbeitung, Übersetzungen, Klassifizierung, Anreicherung, Quality-Gate, Analyst, Verbindungstest)
  deterministisch und im erwarteten Format, bevor ein Zugang aufgelöst wird: kein Key, keine Budget-Reservierung,
  keine Kosten, kein Request. Zweite Sperre in `AI.Transport` (vor dem Bau des Requests), dritte in `ExternalHTTP`.
  `DemoMode.guard(:ai_provider)` verweigert eigene Anbieter (`AI.Settings.save_openai/2`) und Server-Keys
  (`AI.ServerAccess.save/2`); Transkription wird verweigert.
* **Simuliertes Veröffentlichen** (`DemoMode.simulated_store_response/1`): `Reviews.Publishing.send_to_store/5`
  ruft im Demo-Modus weder Apple noch Google auf, sondern liefert eine Store-Antwort mit Status `PUBLISHED` und einer
  ID `demo-…` (kein Publish-Attempt-Marker). Der restliche Ablauf (Quality-Gate, Freigaben, Audit) läuft unverändert;
  die Erfolgsmeldung nennt die Simulation, die Review-Detailseite zeigt statt „Öffentliche Antwort“ eine Vorschau im
  Store-Stil (`MetriOwlWeb.DemoComponents.store_preview/1`).
* **Statistik** (`MetriOwl.DemoMode.Stats`, Tabellen `demo_visits`/`demo_events`, Resources
  `MetriOwl.Control.DemoVisit`/`DemoEvent`, Migration `20261101155233_demo_statistics`): `MetriOwlWeb.LiveHooks`
  zählt in einer Sandbox Seitenaufrufe (Pfad mit `:id`), LiveView-Events (ohne Formular-Rauschen; `compose:ai`) und
  den Heartbeat des Banners (Hook `DemoHeartbeat`, alle 30 s bei sichtbarem Tab, höchstens 90 s pro Schlag). Beim
  Start: Referrer-Host (Hook `DemoStart`), `utm_*`, Geräteklasse, Sprache; keine IP, kein User-Agent, kein
  Tracking-Cookie. `/server/demo-stats` (`MetriOwlWeb.DemoLive.Stats`, nur echte Server-Admins, nicht
  `server-admin@demo.test`): Besucher, Verweildauer, Absprungrate, Trichter, Seiten, Aktionen, Herkunft, Geräte,
  Sprachen für 7/30/90 Tage. Events älter als 90 Tage werden gelöscht.
* Nächtlicher Reset: Oban-Cron `30 3 * * *` (UTC) → `MetriOwl.Workers.DemoReset` (`DemoSeed.run(force: true)`),
  nur im Demo-Modus in `config/runtime.exs` eingetragen. Beim Start legt `MetriOwl.DemoMode.Bootstrap` die Demo an,
  wenn der Mandant `demo` fehlt.

Tests: `test/metriowl/demo/demo_seed_test.exs` (Seed Ende-zu-Ende, Zählungen, alle Hauptseiten als Demo-Admin,
Editor, Viewer und Server-Admin), `test/metriowl/demo/demo_mode_test.exs` (Sperren, ausgehende Verbindungen,
Login-Seite, Reset-Job, Bootstrap), `test/metriowl/demo/demo_ai_test.exs` (alle KI-Funktionen ohne HTTP und ohne
Nutzungszeilen, Sperren für Keys), `test/metriowl/demo/demo_publish_test.exs` (Veröffentlichen in App Store und
Google Play ohne Verbindung und ohne HTTP, Store-Vorschau), `test/metriowl/demo/demo_sandbox_test.exs` (eigene Sandboxen, Pool, Grenze,
Ablauf, Zurücksetzen, Zählungen, Metadaten, Aufräumen), `test/metriowl_web/demo/demo_web_test.exs` (Startseite,
Start/Rolle/Zurücksetzen, Banner mit Heartbeat, IP-Grenze, Statistikseite nur für echte Server-Admins).
