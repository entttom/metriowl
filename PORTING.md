# Revadra – Port nach Elixir / Phoenix / Ash: Paritätsmatrix und Fortschritt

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
| 3 | Integration: Worker-Takte (Scheduler + Oban-Worker ✅), Demo-Seed ✅, Docker/Compose ✅ (`/api/health` 200 verifiziert), Umbenennung → ReviewRelay, README | 🟡 |
| 4 | Unabhängige Sicherheits- und Paritäts-Reviews, Fixes, Abschlussprüfung | ⬜ |

## Entscheidungen und Abweichungen

1. **Keine Kompatibilität zur Node-Version, keine Migration** (Vorgabe des Nutzers am 2026-10-31: „Es gibt noch keine
   Installationen. Keine Migrationen notwendig“). Folgen:
   * Passwörter nur Argon2id, keine scrypt-NIF (spart die Rust-Toolchain im Docker-Build).
   * Kein `mix revadra.import_sqlite`. Demo- und Testdaten kommen aus `mix revadra.demo_seed` (Phase 3).
   * Keine Wiederherstellung von RRBK3/RRSRK3; Backups nur im neuen, eigenen Format.
   * Sessions, API-Tokens usw. werden neu ausgestellt.
2. **Name ReviewRelay** (Vorgabe des Nutzers am 2026-10-31, öffentliche Adresse `https://app.reviewrelay.org`).
   Zwischenzeitlich hieß der Code „Revadra“. Die Umbenennung zurück erfolgt mechanisch direkt nach dem Merge von
   Phase 2 (sonst Konflikte mit den parallelen Branches): `Revadra`/`RevadraWeb`/`:revadra` → `ReviewRelay`/
   `ReviewRelayWeb`/`:reviewrelay`, Mix-Tasks `reviewrelay.*`, Cookies `reviewrelay_*`, Webhook-Header
   `X-ReviewRelay-*`. Umgebungsvariablen nur mit Präfix `REVIEWRELAY_` (kein Fallback), dazu die unpräfixierten
   `APP_ENCRYPTION_KEY`, `SESSION_SECRET`, `DATABASE_URL`, `ALLOW_*`, `EXTERNAL_HTTP_TIMEOUT_MS`, `PORT`.
   Schlüsselableitung `HMAC-SHA256(APP_ENCRYPTION_KEY, "reviewrelay:tenant:<id>")` bzw. `"reviewrelay:control"`,
   Format `v2t.`/`v2c.`.
3. **Schema pro Mandant**: `tenant_<uuid mit _ statt ->` (Bindestriche sind in Schemanamen unhandlich). Health liefert
   `tenantIsolation: "schema"` statt `"physical"`.
4. **Datentypen**: `*_at`/`*_until` → `utc_datetime_usec`, 0/1-Spalten → `boolean`, JSON-Spalten (`*_json`) bleiben
   Text (Jason im Code), Strings ohne Trimmen/Leer-zu-nil (`allow_empty?: true, trim?: false`), `COLLATE NOCASE` → `citext`.
   Tabellen, Spalten, Indizes (inkl. partieller und Ausdrucks-Indizes) und CHECK-Constraints wurden per Generator aus dem
   SQLite-Schema übernommen (Ergebnis in `lib/revadra/<domain>/`). Die vier
   SQLite-Trigger sind als PL/pgSQL-Migration portiert (`priv/repo/tenant_migrations/*_tenant_triggers.exs`).
5. **Gepinnte HTTP-Requests über Mint**: `Revadra.ExternalHTTP.request/3` verbindet sich per Mint direkt mit der
   geprüften IP (TLS-SNI und Zertifikatsprüfung mit dem Hostnamen), weil Finch-Pools Verbindungen pro Host
   wiederverwenden und nicht pro Request auf eine IP festgelegt werden können. Feste Vendor-APIs laufen über Req/Finch
   (`vendor_request/3`). Kein anderer Code ruft Req, Finch oder Mint direkt auf.
6. **Web Push**: `web_push_encryption` zieht `httpoison` und kollidiert mit Swoosh; verwendet wird `web_push_elixir`
   nur für die Verschlüsselung/VAPID, der Versand läuft über `Revadra.ExternalHTTP` (Notifications-Bereich).
7. **Session-Cookie**: Name hängt von der Konfiguration ab (`__Host-revadra_session`, wenn `REVADRA_BASE_URL` mit
   `https://` beginnt oder `secure_cookies: true`, sonst `revadra_session`) statt pro Request, weil der LiveView-Socket
   die Cookie-Optionen beim Start braucht. Das Cookie ist signiert und verschlüsselt.
8. **Credo**: Komplexitätsschwellen für portierte Fachlogik angehoben (CyclomaticComplexity 25, Nesting 4,
   FunctionArity 10, AliasUsage erst ab Verschachtelung > 2 und > 2 Aufrufen); alle anderen `--strict`-Checks aktiv.
9. **Sobelow** läuft ohne Ausnahmen: Schemas werden über die geprüfte SQL-Funktion `rr_drop_tenant_schema()` gelöscht,
   Icons kommen aus `priv/static/icons.svg` statt aus Raw-HTML.

## Bereiche und Zuständigkeiten (Phase 2)

| Bereich | Ash-Domain(s) / Ordner | Routen-Datei | Inventar |
|---|---|---|---|
| Auth | `Revadra.Accounts`, Auth-Tabellen in `Revadra.Control`, `lib/revadra/auth/` | `routes/auth.ex` | `docs/inventory/auth.md` |
| Reviews | `Revadra.Reviews` | `routes/reviews.ex` | `docs/inventory/reviews.md` |
| Notifications | `Revadra.Notifications`, `lib/revadra/telegram/` | `routes/notifications.ex` | `docs/inventory/notifications.md` |
| AI | `Revadra.AI` | `routes/ai.ex` | `docs/inventory/intelligence.md` (AI-Zeilen) |
| Intelligence | `Revadra.Intelligence` | `routes/intelligence.ex` | `docs/inventory/intelligence.md` |
| Insights | `Revadra.Insights` | `routes/insights.ex` | `docs/inventory/intelligence.md` |
| Settings | `Revadra.Settings`, Tenant/Runtime in `Revadra.Control` | `routes/settings.ex` | `docs/inventory/server.md` |
| Public | `Revadra.Public` | `routes/public.ex` | `docs/inventory/public.md` |

## Paritätsmatrix

### Fundament

<!-- section:Fundament – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/client-ip.ts | Revadra.Auth.ClientIP | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/request-limits.ts | RevadraWeb.Plugs.BodyLimit | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/request-origin.ts | RevadraWeb.Plugs.RequestOrigin | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/return-to.ts | RevadraWeb.ReturnTo | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/scrypt-params.ts | Revadra.Auth.Scrypt | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/user-error.ts | Revadra.UserError | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/ui-labels.ts | RevadraWeb.UILabels | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/action-response.ts | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/async-lock.ts | Revadra.KeyLock (pg_advisory_xact_lock) | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/crypto.ts | Revadra.Crypto | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/data-dir.ts | Revadra.Env / DataDir | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db.ts | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/busy-retry.ts | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/connection.ts | obsolete → Revadra.Tenancy | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/integrity.ts | Revadra.DBCheck | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/performance-indexes.ts | obsolete → tenant migration indexes | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/schema-v1.ts | obsolete → Ash resources + tenant migrations | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/seed.ts | Revadra.Tenancy.Seeds | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/db/triggers.ts | tenant migration triggers | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/external-http.ts | Revadra.ExternalHTTP | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/flash.ts | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/format.ts | RevadraWeb.Format | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/i18n.ts | Gettext + RevadraWeb.Plugs.Locale | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/runtime-secrets.ts | Revadra.RuntimeSecrets | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/schema.ts | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/settings-nav.ts | RevadraWeb.SettingsNav | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/tenant-context.ts | obsolete → Ash tenant + on_mount | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| lib | src/lib/tenant-extensions.ts | obsolete → tenant migrations | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| table | control_schema_version | obsolete | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | src/components/ServerNav.tsx | Layouts server nav | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | src/app/settings/_components/ui.tsx | RevadraWeb.SettingsComponents | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | src/app/settings/_components/SettingsSubnav.tsx | SettingsComponents.subnav | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| route | src/app/api/health/route.ts | RevadraWeb.HealthController | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | public/manifest.webmanifest + icons | priv/static | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | PwaRegister.tsx | assets/js/app.js | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |
| component | NetworkStatus.tsx | component + hook | ✅ | test/revadra/crypto_test.exs, test/revadra/external_http_test.exs, test/revadra/tenancy_test.exs, test/revadra_web/foundation_web_test.exs |

**Integration (2026-10-31):** `RevadraWeb.LiveHooks` abonniert für angemeldete Mandanten-Benutzer
`Revadra.Notifications.Inbox.subscribe/2` und hält das Assign `nav_counts` (`RevadraWeb.NavData.counts/1`) aktuell;
`Layouts.app/1` und `Layouts.settings/1` reichen es als `nav_counts` an `Nav.tenant_nav` weiter (Badge ohne
Seitenwechsel). Views, die die Nachricht selbst brauchen, rufen `LiveHooks.forward_notifications_changed/1`.
`Layouts.settings/1` zeigt die „Zurück zur Einrichtung“-Leiste vor dem Seitenkopf. `NavData` ruft die
Bereichsfunktionen direkt auf. `Revadra.Settings.TokenCache` läuft unter der Supervision.
<!-- end:Fundament -->

### Auth

<!-- section:Auth – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/activity/page.tsx | RevadraWeb.ActivityLive.Index | ✅ | test/revadra_web/auth/live_test.exs, test/revadra/auth/access_audit_test.exs |
| page | src/app/login/page.tsx | RevadraWeb.AuthLive.Login | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/session_controller_test.exs |
| page | src/app/login/verify/page.tsx | RevadraWeb.AuthLive.LoginVerify | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/session_controller_test.exs |
| page | src/app/security/page.tsx | RevadraWeb.SecurityLive.Index | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/security_controller_test.exs |
| page | src/app/server/login/page.tsx | RevadraWeb.ServerAuthLive.Login | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/session_controller_test.exs |
| page | src/app/server/login/verify/page.tsx | RevadraWeb.ServerAuthLive.LoginVerify | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/session_controller_test.exs |
| page | src/app/server/security/page.tsx | RevadraWeb.ServerLive.Security (Recovery-Kit-Formular postet an `/api/server/recovery/export` des Settings-Bereichs) | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/security_controller_test.exs |
| page | src/app/settings/api/page.tsx | RevadraWeb.SettingsLive.Api (+ Revadra.Auth.Integrations für Webhooks/Kanäle) | ✅ | test/revadra_web/auth/live_test.exs, test/revadra/auth/api_tokens_test.exs |
| page | src/app/settings/sso/page.tsx | RevadraWeb.SettingsLive.Sso | ✅ | test/revadra_web/auth/live_test.exs, test/revadra/auth/oidc_test.exs |
| page | src/app/users/page.tsx | RevadraWeb.UsersLive.Index | ✅ | test/revadra_web/auth/live_test.exs, test/revadra/auth/users_test.exs |
| route | src/app/api/auth/login/route.ts | RevadraWeb.SessionController.create + Revadra.Auth.Login | ✅ | test/revadra_web/auth/session_controller_test.exs, test/revadra_web/auth/web_security_test.exs |
| route | src/app/api/auth/login/verify/route.ts | SessionController.verify_mfa | ✅ | test/revadra_web/auth/session_controller_test.exs, test/revadra_web/auth/web_security_test.exs |
| route | src/app/api/auth/logout/route.ts | SessionController.delete | ✅ | test/revadra_web/auth/session_controller_test.exs, test/revadra_web/auth/web_security_test.exs |
| route | src/app/api/auth/oidc/callback/route.ts | RevadraWeb.OidcController.callback | ✅ | test/revadra_web/auth/web_security_test.exs, test/revadra/auth/oidc_test.exs |
| route | src/app/api/auth/oidc/start/route.ts | OidcController.start | ✅ | test/revadra_web/auth/web_security_test.exs, test/revadra/auth/oidc_test.exs |
| route | src/app/api/auth/passkey/options/route.ts | RevadraWeb.PasskeyController.login_options | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/passkey/verify/route.ts | PasskeyController.login_verify | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/options/route.ts | RevadraWeb.ServerPasskeyController.login_options | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server-passkey/verify/route.ts | ServerPasskeyController.login_verify | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/auth/server/login/route.ts | SessionController.create_server | ✅ | test/revadra_web/auth/session_controller_test.exs |
| route | src/app/api/auth/server/login/verify/route.ts | SessionController.verify_server_mfa | ✅ | test/revadra_web/auth/session_controller_test.exs |
| route | src/app/api/security/passkeys/delete/route.ts | SecurityLive.Index "delete_passkey" | ✅ | test/revadra_web/auth/live_test.exs |
| route | src/app/api/security/passkeys/register/options/route.ts | PasskeyController.register_options | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/passkeys/register/verify/route.ts | PasskeyController.register_verify | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/security/password/route.ts | RevadraWeb.SecurityController.password (Controller: stellt das Session-Cookie neu aus) | ✅ | test/revadra_web/auth/security_controller_test.exs, test/revadra/auth/regression_test.exs |
| route | src/app/api/security/sessions/route.ts | SecurityController.sessions (others/all, Epoch + PubSub) | ✅ | test/revadra_web/auth/security_controller_test.exs, test/revadra/auth/regression_test.exs |
| route | src/app/api/security/totp/route.ts | SecurityController.totp (start/confirm/disable) | ✅ | test/revadra_web/auth/security_controller_test.exs, test/revadra/auth/totp_test.exs |
| route | src/app/api/server/security/passkeys/delete/route.ts | ServerLive.Security "delete_passkey" | ✅ | test/revadra/auth/passkeys_test.exs, test/revadra_web/auth/live_test.exs |
| route | src/app/api/server/security/passkeys/register/options/route.ts | ServerPasskeyController.register_options | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/server/security/passkeys/register/verify/route.ts | ServerPasskeyController.register_verify | ✅ | test/revadra_web/auth/passkey_controller_test.exs |
| route | src/app/api/users/create/route.ts | UsersLive.Index "create" → Revadra.Auth.Users.create/3 | ✅ | test/revadra/auth/users_test.exs, test/revadra_web/auth/live_test.exs |
| route | src/app/api/users/telegram-link/route.ts | UsersLive.Index "telegram_link" → Users.telegram_link/2 | ✅ | test/revadra/auth/users_test.exs, test/revadra_web/auth/live_test.exs |
| route | src/app/api/users/update/route.ts | UsersLive.Index "update" → Users.update/3 | ✅ | test/revadra/auth/users_test.exs, test/revadra_web/auth/live_test.exs |
| lib | src/lib/access.ts | Revadra.Auth.Access + Policy-Checks | ✅ | test/revadra/auth/access_audit_test.exs, test/revadra/auth/policies_test.exs |
| lib | src/lib/api-tokens.ts | Revadra.Auth.ApiTokens (`authenticate/2`, Header `X-Revadra-Tenant`); der Plug für /api/v1 + MCP gehört Public | ✅ | test/revadra/auth/api_tokens_test.exs |
| lib | src/lib/audit.ts | Revadra.Audit (Fundament) + Revadra.Auth.EventLabels | ✅ | test/revadra/auth/access_audit_test.exs |
| lib | src/lib/auth.ts | Revadra.Auth.Session + Revadra.Auth.Tokens + RevadraWeb.UserAuth + RevadraWeb.AuthCookies | ✅ | test/revadra/auth/regression_test.exs, test/revadra_web/auth/session_controller_test.exs, test/revadra_web/auth/web_security_test.exs |
| lib | src/lib/ip-throttle-http.ts | RevadraWeb.ThrottleResponses | ✅ | test/revadra_web/auth/session_controller_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| lib | src/lib/login-throttle.ts | Revadra.Auth.LoginThrottle + Revadra.Auth.IpThrottle | ✅ | test/revadra/auth/security_test.exs, test/revadra_web/auth/session_controller_test.exs |
| lib | src/lib/oidc.ts | Revadra.Auth.OIDC | ✅ | test/revadra/auth/oidc_test.exs, test/revadra_web/auth/web_security_test.exs |
| lib | src/lib/passkeys.ts | Revadra.Auth.Passkeys + Revadra.Auth.WebAuthn (wax_) | ✅ | test/revadra/auth/passkeys_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| lib | src/lib/password-change.ts | Revadra.Auth.PasswordChange | ✅ | test/revadra/auth/regression_test.exs, test/revadra_web/auth/security_controller_test.exs |
| lib | src/lib/passwords.ts | Revadra.Auth.Passwords (Argon2id, kein scrypt/Rehash) | ✅ | test/revadra/auth/regression_test.exs, test/revadra_web/auth/session_controller_test.exs |
| lib | src/lib/security-step-up.ts | Revadra.Auth.StepUp (+ SecurityComponents.step_up_fields/1) | ✅ | test/revadra/auth/regression_test.exs, test/revadra/auth/users_test.exs, test/revadra_web/auth/live_test.exs |
| lib | src/lib/server-passkeys.ts | Revadra.Auth.ServerPasskeys | ✅ | test/revadra/auth/passkeys_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| lib | src/lib/session-revocation.ts | Revadra.Auth.Session (revoke/bump_epoch/revoked?) | ✅ | test/revadra/auth/regression_test.exs, test/revadra_web/auth/security_controller_test.exs |
| lib | src/lib/totp.ts | Revadra.Auth.TOTP (NimbleTOTP) | ✅ | test/revadra/auth/totp_test.exs, test/revadra/auth/regression_test.exs |
| table | users | Revadra.Accounts.User (Aktionen update_account/set_telegram/update_security/record_login) | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/users_test.exs |
| table | user_app_access | Revadra.Accounts.UserAppAccess | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/access_audit_test.exs |
| table | audit_logs | Revadra.Accounts.AuditLog (append-only) | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/access_audit_test.exs |
| table | oidc_settings | Revadra.Accounts.OidcSetting | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/oidc_test.exs |
| table | oidc_states | Revadra.Accounts.OidcState | ✅ | test/revadra/auth/oidc_test.exs |
| table | api_tokens | Revadra.Accounts.ApiToken (revoke/touch) | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/api_tokens_test.exs |
| table | webauthn_credentials | Revadra.Accounts.WebauthnCredential | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/tenancy_auth_test.exs, test/revadra/auth/passkeys_test.exs |
| table | webauthn_challenges | Revadra.Accounts.WebauthnChallenge | ✅ | test/revadra/auth/passkeys_test.exs |
| table | oidc_identities | Revadra.Accounts.OidcIdentity | ✅ | test/revadra/auth/oidc_test.exs |
| table | server_admins | Revadra.Control.ServerAdmin (update_security/record_login) | ✅ | test/revadra/auth/policies_test.exs, test/revadra_web/auth/session_controller_test.exs |
| table | login_directory | Revadra.Control.LoginDirectory (Fundament) | ✅ | test/revadra/auth/tenancy_auth_test.exs, test/revadra/auth/security_test.exs |
| table | control_audit_log | Revadra.Control.ControlAuditLog (Fundament) | ✅ | test/revadra_web/auth/session_controller_test.exs |
| table | login_throttles | Revadra.Control.LoginThrottle | ✅ | test/revadra/auth/security_test.exs, test/revadra/auth/policies_test.exs |
| table | server_webauthn_credentials | Revadra.Control.ServerWebauthnCredential | ✅ | test/revadra/auth/policies_test.exs, test/revadra/auth/passkeys_test.exs |
| table | server_webauthn_challenges | Revadra.Control.ServerWebauthnChallenge | ✅ | test/revadra/auth/passkeys_test.exs, test/revadra/auth/policies_test.exs |
| table | mfa_totp_replay_guard | Revadra.Control.MfaTotpReplayGuard | ✅ | test/revadra/auth/totp_test.exs, test/revadra/auth/policies_test.exs |
| table (lazy) | revoked_sessions | Revadra.Control.RevokedSession | ✅ | test/revadra/auth/regression_test.exs, test/revadra/auth/policies_test.exs |
| table (lazy) | account_session_epoch | Revadra.Control.AccountSessionEpoch | ✅ | test/revadra/auth/regression_test.exs, test/revadra/auth/policies_test.exs |
| table (lazy) | ip_throttles | Revadra.Control.IpThrottle | ✅ | test/revadra/auth/security_test.exs, test/revadra/auth/policies_test.exs |
| table (lazy) | security_step_up_windows | Revadra.Control.SecurityStepUpWindow | ✅ | test/revadra/auth/regression_test.exs, test/revadra/auth/policies_test.exs |
| component | src/components/PasskeyLogin.tsx | hook PasskeyLogin (`assets/js/hooks/auth.js`) + SecurityComponents.passkey_login/1 | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| component | src/components/ServerPasskeyLogin.tsx | same hook, `data-endpoint=/api/auth/server-passkey` | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| component | src/components/PasskeyRegister.tsx | hook PasskeyRegister + SecurityComponents.passkey_register/1 | ✅ | test/revadra_web/auth/live_test.exs, test/revadra_web/auth/passkey_controller_test.exs |
| component | src/components/StepUpFields.tsx | SecurityComponents.step_up_fields/1 | ✅ | test/revadra_web/auth/live_test.exs, test/revadra/auth/users_test.exs |

Testfälle aus den TS-Skripten (der Testname nennt den Fall): `security-test` (Throttle 9/10/clear, Client-IP,
Per-IP-Limits, Step-up-IP-Bucket, Kontrolltabellen, zweisprachiger UserError) → `security_test.exs`;
`web-security-test` (Login-CSRF, Seiten-CSP vs. API, `__Host-`-Cookies, Pending-Login bei Sessionstart verworfen,
OIDC-State-Cookie-Pfad, Flash statt URL, OIDC-Fehler nicht gespiegelt, SSO-Start ununterscheidbar) →
`web_security_test.exs`; `tenancy-test` (Login-Directory eindeutig, doppelte E-Mail abgelehnt, keine Klartext-E-Mails,
Passkeys isoliert, nur v2t/v2c, WebAuthn-Tabellen pro Mandant) → `tenancy_auth_test.exs` (der Restore-Fall gehört dem
Settings-Bereich); `review-regression-test` (MFA-Begin/Confirm vs. Session-Version, paralleler Step-up-Throttle,
Passwortwechsel, jti-/Epoch-Revocation, Sudo-Fenster) → `regression_test.exs`.

Entscheidungen des Auth-Bereichs:

* **Pending-MFA-Login** liegt signiert (`Revadra.Auth.Tokens`, 10 min, an die Versionsprüfsumme gebunden) im
  verschlüsselten Session-Cookie (`__Host-revadra_session` über HTTPS) statt in einem eigenen Cookie; der Sessionstart
  verwirft ihn. Grund: die Verify-LiveViews sehen nur die Session. Das **OIDC-State-Cookie** bleibt ein eigenes Cookie
  (`__Host-revadra_oidc_state`, Path=/ über HTTPS; `revadra_oidc_state`, Path=/api/auth/oidc über HTTP).
* Passwort-, Sitzungs- und TOTP-Formulare posten wie in der TS-App an `/api/security/{password,sessions,totp}`
  (`RevadraWeb.SecurityController`), weil sie das Session-Cookie neu ausstellen oder beenden; offene LiveViews des Kontos
  bekommen `:sessions_revoked`. Passkey-Entfernen und alle Benutzer-, API- und SSO-Formulare sind LiveView-Events.
* Neue API-Tokens und Webhook-Secrets werden einmalig auf der Seite angezeigt (statt auf einer eigenen HTML-Seite).
* WebAuthn mit `wax_`: Optionen und Antworten im WebAuthn-JSON-Format (base64url), eigener Hook statt
  `@simplewebauthn/browser`; Public Keys als JSON-COSE-Map gespeichert; ein Zähler-Rückschritt wird abgelehnt.
  Umgebungsvariablen `REVADRA_WEBAUTHN_ORIGIN` / `REVADRA_WEBAUTHN_RP_ID`.
* Step-up: das 10-Minuten-Fenster gilt nur für Mandanten-Sessions (`security_step_up_windows`: gehashte jti + Konto);
  Server-Admins werden pro Aktion geprüft (`StepUp.verify/3` akzeptiert `stepUpPassword`/`stepUpCode` oder
  `password`/`code`).
* Der API-Token-Header heißt `X-Revadra-Tenant`. Der Passwort-Rehash beim Login entfällt (nur Argon2id).
* `RevadraWeb.Plugs.Session` (in `session_config.ex`, gehört Auth) holt die Session jetzt sofort (`fetch_session`):
  vorher scheiterte jede Anfrage über `:browser`/`:session_api` ohne vorhandene Test-Session an „session not fetched“
  (`fetch_live_flash`/`fetch_flash`).
* Nicht im Browser-Fenster geprüft (nur ExUnit/LiveViewTest): Darstellung/CSS der Seiten und der echte WebAuthn-Dialog
  (der Ablauf ist mit einem Software-Authenticator Ende zu Ende getestet).

#### Wünsche an das Fundament

1. **Body-Limits vor dem Parsen**: `Plug.Parsers` im Endpoint liest bis 27 MB, bevor die Routen-Limits greifen. Die
   Auth-Endpunkte prüfen Content-Length (16 KB Login/MFA/Passwort, 4 KB Sitzungen, 16/64 KB Passkeys); chunked Bodies
   sind aber nur durch das globale Limit begrenzt. Bitte pfadabhängige Längen im `body_reader` (z. B. 64 KB für
   `/api/auth/`, `/api/security/`, `/api/server/security/`) oder einen eigenen Parser-Plug pro Pipeline.
2. **Revocation-Redirect für Server-Admins**: `RevadraWeb.LiveHooks` leitet bei `:sessions_revoked` immer nach `/login`;
   für `kind: :server_admin` bitte nach `/server/login`.
3. **Client-IP in LiveViews**: `connect_info` liefert nur `x-*`-Header und `peer_data`; ein über
   `REVADRA_CLIENT_IP_HEADER` konfigurierter Header (z. B. `cf-connecting-ip`) fehlt dort. Bitte die beim HTTP-Request
   ermittelte Client-IP in die Session legen (z. B. `"client_ip"` per Plug in `:browser`) oder den Header in
   `connect_info` aufnehmen; der Step-up in LiveViews nutzt bis dahin X-Forwarded-For/peer.
4. **Notifications-Vertrag** für den Knopf „Test-Review senden“ (TS `sendReviewToCollaboration`):
   `Revadra.Notifications.Collaboration.send_review(tenant_id, review_id) :: {:ok, %{sent: n, failed: n}}` als
   dokumentierte Stub-Funktion; `SettingsLive.Api` ruft sie, sobald es sie gibt (bis dahin Fehlermeldung).
5. `Revadra.Actor.audit_label/1` schreibt `web:<email>`, die TS-Admin-Routen schrieben `web:<username>`; bitte
   entscheiden, ob das angeglichen werden soll (die Aktivitätsseite löst `user_id` ohnehin auf).
6. `mix credo --strict` meldet schon im Fundament-Stand zwei Fremddateien (`lib/revadra/notifications/core.ex:9`,
   `lib/revadra/reviews/quality_gate.ex:9`, „More than 3 quotes“).


**Integration (2026-10-31):** `Revadra.Auth.Integrations` delegiert an `Revadra.Notifications.Webhooks.save_endpoint/2`,
`delete_endpoint/2` (benannte Aktionen, Audit `webhook.*` dort) und an `Revadra.Insights.CollaborationChannels`
(Kanäle, Zuordnung, `collab_test` über `Revadra.Notifications.Collaboration.send_review/2`). Eigene Validierung,
Verschlüsselung und Audit-Duplikate entfernt. Wünsche: 1 (`RevadraWeb.Plugs.EarlyBodyLimit` vor `Plug.Parsers` +
Routengrenzen), 2 (`/server/login` bei Revocation), 3 (`RevadraWeb.Plugs.ClientIPSession` legt die Client-IP in die
Session), 4 und 6 erledigt; 5 (`web:<email>` statt `web:<username>`) ist eine Entscheidung des Fundaments (offen gelassen).
<!-- end:Auth -->

### Reviews

<!-- section:Reviews – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/apps/page.tsx | RevadraWeb.AppsLive.Index | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| page | src/app/connections/page.tsx | RevadraWeb.ConnectionsLive.Index | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| page | src/app/page.tsx | RevadraWeb.DashboardLive (+ Onboarding-Weiterleitung, SetupCard/SetupStrip, WelcomeCard, Konfigurationshinweise, Backup-Button) | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/work_queue_test.exs |
| page | src/app/reviews/[id]/handoff/page.tsx | RevadraWeb.ReviewsLive.Handoff | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/journey/page.tsx | RevadraWeb.ReviewsLive.Journey | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/page.tsx | RevadraWeb.ReviewsLive.Show | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/quality-gate/page.tsx | RevadraWeb.ReviewsLive.QualityGate | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| page | src/app/reviews/[id]/similar/page.tsx | RevadraWeb.ReviewsLive.Similar | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/tools/page.tsx | RevadraWeb.ReviewsLive.Tools | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/inbox-zero/page.tsx | RevadraWeb.ReviewsLive.InboxZero | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/work_queue_test.exs |
| page | src/app/reviews/page.tsx | RevadraWeb.ReviewsLive.Index | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/work_queue_test.exs |
| page | src/app/reviews/views/page.tsx | RevadraWeb.ReviewsLive.SavedViews | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| page | src/app/templates/page.tsx | RevadraWeb.TemplatesLive.Index | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| route | src/app/api/apps/create-android/route.ts | AppsLive.Index "create_android" | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/stores_test.exs |
| route | src/app/api/apps/update/route.ts | AppsLive.Index "save_app" | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| route | src/app/api/connections/create/route.ts | ConnectionsLive.Index "create" → Revadra.Reviews.Connections (.p8 ≤64KB, read in the browser) | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/connections/delete/route.ts | ConnectionsLive.Index "delete" → Revadra.Reviews.Connections | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/connections/sync/route.ts | ConnectionsLive.Index "sync" → Revadra.Reviews.Connections/AppStore.sync_apps | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/connections/update/route.ts | ConnectionsLive.Index "update" → Revadra.Reviews.Connections | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/assign/route.ts | ReviewsLive.Show/Index "assign"/"claim" → Revadra.Reviews.Actions | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/bulk/route.ts | ReviewsLive.Index "bulk" → Revadra.Reviews.Bulk | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/escalate/route.ts | ReviewsLive.Tools "escalate" → Revadra.Reviews.Tools | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/export/route.ts | RevadraWeb.ReviewExportController | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/work_queue_test.exs, test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/handoff/attachment/[submissionId]/route.ts | RevadraWeb.HandoffAttachmentController | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/handoff/route.ts | ReviewsLive.Handoff "create_link" (link shown once in the page, never in the URL) | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/inbox-zero/route.ts | ReviewsLive.InboxZero "decide" → Revadra.Reviews.InboxZero | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/integrations/route.ts | ReviewsLive.Tools "integration" (translate_review/backtranslate_draft/support_ticket/spam_set) | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/notes/route.ts | ReviewsLive.Show "add_note" → Revadra.Reviews.Workspace | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/poll/route.ts | DashboardLive "poll_now" → Revadra.Reviews.Poller.poll_tenant/2 | ✅ | test/revadra/reviews/stores_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/templates/use/route.ts | ReviewsLive.Show "compose" (intent template) → Workspace.apply_template | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/views/create/route.ts | ReviewsLive.SavedViews "save" | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/views/delete/route.ts | ReviewsLive.SavedViews "delete" | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/ai/route.ts | ReviewsLive.Show "compose" (intent ai, start_async) → Workspace.create_ai_draft | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/draft/delete/route.ts | ReviewsLive.Show "delete_draft" → Workspace.delete_ai_draft | ✅ | test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/web/manual/route.ts | ReviewsLive.Show "compose" (intent save) → Workspace.save_manual_draft | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/web/publish/route.ts | ReviewsLive.Show/QualityGate "publish" → Revadra.Reviews.Publishing | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/create/route.ts | TemplatesLive.Index "create_template" → Revadra.Reviews.Templates | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/templates/update/route.ts | TemplatesLive.Index "update_template" → Revadra.Reviews.Templates | ✅ | test/revadra/reviews/workspace_test.exs |
| lib | src/lib/android-apps.ts | Revadra.Reviews.AndroidApps | ✅ | test/revadra/reviews/stores_test.exs |
| lib | src/lib/appstore.ts | Revadra.Reviews.AppStore + Publishing.send_to_store/reconcile_attempts | ✅ | test/revadra/reviews/stores_test.exs |
| lib | src/lib/detail-requests.ts | Revadra.Reviews.DetailRequests | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| lib | src/lib/google-play.ts | Revadra.Reviews.GooglePlay + token cache (:persistent_term per tenant+connection+fingerprint) | ✅ | test/revadra/reviews/stores_test.exs, test/revadra/reviews/workspace_test.exs |
| lib | src/lib/inbox-zero.ts | Revadra.Reviews.InboxZero | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| lib | src/lib/quality-gate.ts | Revadra.Reviews.QualityGate | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| lib | src/lib/release-notes.ts | Revadra.Reviews.ReleaseNotes | ✅ | test/revadra/reviews/stores_test.exs |
| lib | src/lib/review-actions.ts | Revadra.Reviews.Actions | ✅ | test/revadra/reviews/work_queue_test.exs |
| lib | src/lib/review-bulk.ts | Revadra.Reviews.Bulk | ✅ | test/revadra/reviews/work_queue_test.exs |
| lib | src/lib/review-display.ts | Revadra.Reviews.Display + RevadraWeb.ReviewComponents | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-service.ts | Revadra.Reviews.Poller (poll, snoozes, pending refresh); Telegram bot part → Notifications | ✅ | test/revadra/reviews/stores_test.exs |
| lib | src/lib/review-work-queue.ts | Revadra.Reviews.WorkQueue | ✅ | test/revadra/reviews/work_queue_test.exs |
| lib | src/lib/saved-views.ts | Revadra.Reviews.SavedViews (+ SavedReviewView owner policy) | ✅ | test/revadra/reviews/workspace_test.exs |
| lib | src/lib/store-links.ts | Revadra.Reviews.StoreLinks | ✅ | test/revadra/reviews/stores_test.exs |
| lib | src/lib/templates.ts | Revadra.Reviews.Templates | ✅ | test/revadra/reviews/workspace_test.exs |
| table | app_store_connections | Revadra.Reviews.AppStoreConnection (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra/reviews/stores_test.exs |
| table | google_play_connections | Revadra.Reviews.GooglePlayConnection (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra/reviews/stores_test.exs |
| table | apps | Revadra.Reviews.App (+ real policies) | ✅ | test/revadra/reviews/stores_test.exs, test/revadra/reviews/workspace_test.exs |
| table | reviews | Revadra.Reviews.Review (+ real policies) | ✅ | test/revadra/reviews/work_queue_test.exs, test/revadra/reviews/stores_test.exs |
| table | review_notes | Revadra.Reviews.ReviewNote (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | review_label_assignments | Revadra.Reviews.ReviewLabelAssignment (+ real policies) | ✅ | test/revadra/reviews/work_queue_test.exs |
| table | response_templates | Revadra.Reviews.ResponseTemplate (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | review_deliveries | Revadra.Reviews.ReviewDelivery (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | review_drafts | Revadra.Reviews.ReviewDraft (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs, test/revadra/reviews/stores_test.exs |
| table | saved_review_views | Revadra.Reviews.SavedReviewView (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | review_revisions | Revadra.Reviews.ReviewRevision (+ real policies) | ✅ | test/revadra/reviews/stores_test.exs |
| table | quality_gate_results | Revadra.Reviews.QualityGateResult (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | release_notes | Revadra.Reviews.ReleaseNote (+ real policies) | ✅ | test/revadra/reviews/stores_test.exs |
| table | review_external_tickets | Revadra.Reviews.ReviewExternalTicket (+ real policies) | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| table | inbox_actions | Revadra.Reviews.InboxAction (+ real policies) | ✅ | test/revadra/reviews/work_queue_test.exs |
| table | review_detail_requests | Revadra.Reviews.ReviewDetailRequest (+ real policies) | ✅ | test/revadra/reviews/workspace_test.exs |
| table | review_publish_attempts | Revadra.Reviews.ReviewPublishAttempt (+ real policies) | ✅ | test/revadra/reviews/stores_test.exs, test/revadra/reviews/workspace_test.exs |
| component | src/components/reviews/ReviewComposer.tsx | ReviewsLive.Show composer | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/reviews/ComposerLoadButton.tsx | JS.dispatch "composer:load" + ComposerText hook | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewAiDrafts.tsx | ReviewsLive.Show (start_async + PubSub reload of open sessions) | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBulkSelection.tsx | BulkPageToggle/BulkBar hooks + phx-submit "bulk" | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewClickableRow.tsx | RowLink hook | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/InboxZeroKeys.tsx | InboxZeroKeys hook | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/MentionTextarea.tsx | MentionTextarea hook | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewWorkspaceHeader.tsx | ReviewComponents.workspace_header/1 | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ReviewBits.tsx | ReviewComponents helpers | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| component | src/components/ConfirmSubmitButton.tsx | data-confirm | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| lib | src/lib/review-collaboration.ts | Revadra.Reviews.Collaboration | ✅ | test/revadra/reviews/stores_test.exs, test/revadra/reviews/workspace_test.exs |
| route | src/app/api/reviews/escalations/resolve/route.ts | ReviewsLive.Tools "resolve_escalation" | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/reviews/[id]/operations/page.tsx | RevadraWeb.ReviewsLive.Operations | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/classify/route.ts | ReviewsLive.Tools "classify" | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/labels/set/route.ts | ReviewsLive.Tools "set_label" | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| route | src/app/api/reviews/operations/route.ts | ReviewsLive.Operations "operation" → Revadra.Reviews.Tools | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| lib | src/lib/dashboard.ts | Revadra.Reviews.Dashboard | ✅ | test/revadra_web/reviews/reviews_live_test.exs |
| page | src/app/settings/google-play/page.tsx | RevadraWeb.SettingsLive.GooglePlay | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| route | src/app/api/offline/sync/route.ts | RevadraWeb.OfflineSyncController | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| lib | src/lib/offline-queue-client.ts | assets/js/hooks/reviews.js (OfflineComposer, IndexedDB "revadra-offline") | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |
| component | OfflineReviewComposer.tsx + offline queue | hook OfflineComposer | ✅ | test/revadra_web/reviews/reviews_live_test.exs, test/revadra/reviews/workspace_test.exs |

**Integration (2026-10-31):** Übersicht komplett wie `page.tsx` (einmalige Weiterleitung nach `/onboarding` über
`Revadra.Onboarding.claim_redirect/3`, `SettingsComponents.setup_card/1`/`setup_strip/1`/`welcome_card/1` + Event
`welcome_dismiss`, Konfigurationshinweise aus `Revadra.Settings.ConfigStatus.warnings/2`, `backup_button/1` mit
Step-up); Labels über `Revadra.AI.Labels`; Rückübersetzung/Review-Übersetzung über `Revadra.AI.Drafts.backtranslate_draft/3`
bzw. `translate_review_to/3` (gespeichert wie `translateReviewTo`); Eskalation immer über `Escalations.create/6`;
Quality Gate: Brand-Regeln über `Revadra.AI.BrandRules.violations/3`/`context/2`, Kontexttexte aus
`Revadra.Intelligence.Context.for_app/3` und `Revadra.AI.VocContext.for_review/2`, Review-Text und Kandidat mit
`Revadra.AI.Privacy.redact_text/2` geschwärzt (wie `redactForAi`); ähnliche Reviews/Antwortbeispiele/Reviewer-Verlauf
über `Revadra.Intelligence.Analytics.similar_reviews/4`, `Revadra.AI.ResponseMemory.similar_published_responses/4` und
`Revadra.Insights.Advanced.reviewer_journey/2` (`Revadra.Reviews.Similarity` entfernt). `ReviewsLive.NotFound` heißt
`NotFoundError`. Alle Wünsche dieses Abschnitts sind erledigt (1: `test_helper.exs` wärmt die Migrationen vor).

**Umsetzung / Abweichungen (Reviews):**

* Lesen immer mit dem Actor (`Revadra.Tenancy.opts/1`): die Policies filtern nach App-Zugriff vor LIMIT/COUNT
  (Review/App/ReleaseNote: `AccessibleApp`, alle Review-Kindtabellen: `Revadra.Reviews.Checks.AccessibleReview`,
  Verbindungen: nur Admins, Vorlagen: lesen Mitglieder/schreiben Admins, gespeicherte Ansichten: nur eigene Zeilen).
  Schreibende Fachfunktionen prüfen Rolle/Zuweisung wie die TS-Routen und schreiben danach als System
  (optimistisches Locking über `Revadra.Reviews.Records.claim_version/4` = atomarer `bulk_update` mit Filter auf
  `edit_version`).
* Verträge anderer Bereiche werden über `Revadra.Reviews.Deps` (Laufzeit-Auflösung) aufgerufen, damit Tests sie
  ersetzen können und der Code gegen die dokumentierten Rückgabewerte geschrieben ist.
* Texte: `RevadraWeb.ReviewComponents.tx/2,3` (Makro → `dgettext("reviews", en)`, Deutsch steht daneben) und `txc/4`
  (mit Kontext); `reviews.po` wird aus diesen Aufrufen erzeugt.
* Offline-Queue: online laufen Entwurf/Notiz über LiveView-Events (gleiche Prüfungen/Audit wie die TS-Routen); nur
  offline werden sie in IndexedDB `revadra-offline` vorgemerkt und beim Wiederverbinden über `POST /api/offline/sync`
  synchronisiert.
* .p8-Upload: die Datei wird im Browser gelesen (≤ 64 KB, `.p8`, Hook `P8File`) und als Schlüsseltext gesendet; der
  Server prüft PEM-Marker und Größe wie bisher (keine LiveView-Uploads, keine Dateien auf dem Server).
* Support-Link: wird einmalig in der Seite angezeigt statt als eigene no-store-HTML-Antwort (nie in der URL).
* Ähnliche Reviews, Antwortbeispiele und Reviewer-Verlauf kommen von den Eigentümern (Intelligence, AI, Insights);
  Brand-Regeln über `Revadra.AI.BrandRules` (siehe Integration oben).
* Google-Play-Token-Cache: `:persistent_term` je Mandant+Verbindung mit Fingerprint des verschlüsselten Credentials
  (nur ~1 Schreibzugriff pro Stunde und Verbindung; 401 verwirft den Eintrag).
* Google-Play-Reviews werden wie in der TS-App nicht an Telegram gemeldet (`notify_new_review` nur für neue
  App-Store-Reviews und abgelaufene Snoozes); die In-App-Benachrichtigungen erzeugt der Delivery-Pass.

**Wünsche an das Fundament (Reviews):**

1. `test/test_helper.exs` / `Revadra.TestTenants.ensure!/0`: vor dem Anlegen der Testmandanten den
   `AshPostgres.MigrationCompileCache` mit langem Timeout vorwärmen (der 5-s-Agent-Call läuft auf ausgelasteten
   Maschinen ab) und einen halb angelegten Mandanten (Exit statt Exception in `Revadra.Tenants.create/2`) wieder
   entfernen. Ich habe meine Testdatenbank mit einem Skript vorbereitet, das genau das tut.
2. `Revadra.AI.Drafts.backtranslate_draft(tenant_id, draft, target_language)` als Vertrag (Tools-Tab „Rückübersetzen“
   ruft ihn auf, solange er fehlt, erscheint „Die Rückübersetzung ist derzeit nicht verfügbar.“).
3. `Revadra.Notifications.Escalations.create/6` mit Optionen `send_support_email:`/`create_github_issue:` (Formular der
   Übergabe); Rückgabe-Map mit `support_email_sent_at`, `github_issue_number`, `delivery_errors`. Bis dahin wird
   `create/5` ohne diese Optionen aufgerufen.
4. Brand-Regeln als Vertrag des AI-Bereichs (`Revadra.AI.Brand.violations/3`, `context/2`) und ähnliche Reviews /
   Antwort-Gedächtnis / Reviewer-Verlauf als Verträge von Intelligence/Insights, damit Reviews diese Daten nicht selbst
   liest bzw. nachbaut.
5. Onboarding-/Dashboard-Verträge von Settings bzw. Auth für die Übersicht: `Revadra.Onboarding.dashboard(actor)`
   (Weiterleitung, SetupCard/SetupStrip, WelcomeCard), Konfigurationshinweise (`configurationWarnings`) und eine
   Backup-Download-Komponente.
6. `Revadra.Intelligence.Context.for_app/2`: Form von `guardrails` festlegen (erwartet wird eine Map/Struct mit
   `refund_promises`, `guarantee_promises`, `liability_admissions`, `medical_claims`, `custom_rules`).
7. `credo --strict` meldet im Fundament-Stand `lib/revadra/auth/step_up.ex:12` und `lib/revadra/notifications/core.ex:9`
   („More than 3 quotes … use a sigil“); bitte dort beheben, sonst ist `credo --strict` in keinem Bereich grün.
<!-- end:Reviews -->

### Notifications

<!-- section:Notifications – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/telegram-access.ts | Revadra.Telegram.Access (+ Revadra.Telegram.Authorization für die Telegram-Teile von review-collaboration.ts) | ✅ | test/revadra/telegram/access_test.exs |
| page | src/app/approvals/page.tsx | RevadraWeb.ApprovalsLive.Index | ✅ | test/revadra_web/notifications/admin_pages_test.exs |
| page | src/app/notification-settings/page.tsx | RevadraWeb.NotificationsLive.Settings | ✅ | test/revadra_web/notifications/settings_live_test.exs, test/revadra/notifications/personal_settings_test.exs |
| page | src/app/notifications/page.tsx | RevadraWeb.NotificationsLive.Index | ✅ | test/revadra_web/notifications/inbox_live_test.exs, test/revadra/notifications/core_test.exs |
| page | src/app/settings/delivery/page.tsx | RevadraWeb.SettingsLive.Delivery | ✅ | test/revadra_web/notifications/admin_pages_test.exs, test/revadra/notifications/smtp_settings_test.exs, test/revadra/notifications/delivery_test.exs |
| page | src/app/telegram/page.tsx | RevadraWeb.SettingsLive.Telegram (+ Revadra.Telegram.Admin) | ✅ | test/revadra_web/notifications/admin_pages_test.exs, test/revadra/notifications/telegram_admin_test.exs |
| route | src/app/api/collaboration/action/route.ts | RevadraWeb.CollaborationController :confirm (GET) / :perform (POST) | ✅ | test/revadra_web/notifications/collaboration_controller_test.exs, test/revadra/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/[channelId]/route.ts | RevadraWeb.CollaborationController :slack | ✅ | test/revadra_web/notifications/collaboration_controller_test.exs, test/revadra/notifications/collaboration_test.exs |
| route | src/app/api/collaboration/slack/[tenant]/route.ts | CollaborationController :slack_missing_channel | ✅ | test/revadra_web/notifications/collaboration_controller_test.exs |
| route | src/app/api/notifications/preferences/route.ts | NotificationsLive.Settings "save" → Revadra.Notifications.PersonalSettings.save/3 | ✅ | test/revadra/notifications/personal_settings_test.exs, test/revadra_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/read/route.ts | NotificationsLive.Index "mark_read" → Revadra.Notifications.Inbox.mark_read/2 | ✅ | test/revadra_web/notifications/inbox_live_test.exs, test/revadra/notifications/core_test.exs, test/revadra/notifications/policies_test.exs |
| route | src/app/api/notifications/retry-delivery/route.ts | NotificationsLive.Index "retry" (push/telegram) → Inbox.retry/3 | ✅ | test/revadra_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/retry-email/route.ts | NotificationsLive.Index "retry" (email) → Inbox.retry/3 | ✅ | test/revadra_web/notifications/inbox_live_test.exs |
| route | src/app/api/notifications/smtp/route.ts | SettingsLive.Delivery "save_smtp" → Revadra.Notifications.SmtpSettings.save/2 | ✅ | test/revadra/notifications/smtp_settings_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-email/route.ts | SettingsLive.Delivery "test_email" → SmtpSettings.test_email/2 (DebugLive des Server-Bereichs kann dieselbe Funktion nutzen) | ✅ | test/revadra/notifications/smtp_settings_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/notifications/test-push/route.ts | NotificationsLive.Settings "test_push" → PersonalSettings.test_push/1 | ✅ | test/revadra/notifications/personal_settings_test.exs, test/revadra_web/notifications/settings_live_test.exs |
| route | src/app/api/notifications/web-push/route.ts | SettingsLive.Delivery "generate_vapid"/"toggle_push" → Revadra.Notifications.WebPush.generate/2, set_enabled/2 | ✅ | test/revadra/notifications/delivery_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/push/subscribe/route.ts | RevadraWeb.PushController :subscribe | ✅ | test/revadra_web/notifications/push_controller_test.exs, test/revadra/notifications/security_test.exs |
| route | src/app/api/push/unsubscribe/route.ts | PushController :unsubscribe | ✅ | test/revadra_web/notifications/push_controller_test.exs |
| route | src/app/api/telegram/bots/create/route.ts | SettingsLive.Telegram "create_bot" → Revadra.Telegram.Admin | ✅ | test/revadra/notifications/telegram_admin_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/delete/route.ts | SettingsLive.Telegram "delete_bot" | ✅ | test/revadra/notifications/telegram_admin_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/bots/update/route.ts | SettingsLive.Telegram "update_bot" | ✅ | test/revadra/notifications/telegram_admin_test.exs |
| route | src/app/api/telegram/targets/create/route.ts | SettingsLive.Telegram "create_target" | ✅ | test/revadra/notifications/telegram_admin_test.exs, test/revadra_web/notifications/admin_pages_test.exs |
| route | src/app/api/telegram/targets/delete/route.ts | SettingsLive.Telegram "delete_target" | ✅ | test/revadra/notifications/telegram_admin_test.exs |
| route | src/app/api/telegram/targets/update/route.ts | SettingsLive.Telegram "update_target" | ✅ | test/revadra/notifications/telegram_admin_test.exs |
| lib | src/lib/approval-policies.ts | Revadra.Notifications.ApprovalPolicies (`decide/4`, `save/2`, `delete/2`; Ash-Aktionen ApprovalPolicy :save/:edit/:remove) | ✅ | test/revadra/notifications/workflow_test.exs |
| lib | src/lib/collaboration.ts | Revadra.Notifications.Collaboration (Ash-Aktionen CollaborationChannel :save/:edit/:remove, CollaborationUserLink :link/:remove) | ✅ | test/revadra/notifications/collaboration_test.exs, test/revadra_web/notifications/collaboration_controller_test.exs |
| lib | src/lib/draft-notifications.ts | Revadra.Notifications.DraftReady | ✅ | test/revadra/notifications/workflow_test.exs |
| lib | src/lib/email.ts | Revadra.Notifications.Mailer | ✅ | test/revadra/notifications/security_test.exs, test/revadra/notifications/delivery_test.exs |
| lib | src/lib/escalations.ts | Revadra.Notifications.Escalations | ✅ | test/revadra/notifications/workflow_test.exs |
| lib | src/lib/notifications.ts | Revadra.Notifications.Core, Preferences, Inbox, ReviewAlerts (neue Reviews, SLA), EmailDelivery (E-Mail, Digest), LocalTime | ✅ | test/revadra/notifications/core_test.exs, test/revadra/notifications/delivery_test.exs, test/revadra/notifications/workflow_test.exs |
| lib | src/lib/telegram-approval.ts | Revadra.Telegram.Approval | ✅ | test/revadra/telegram/handler_test.exs |
| lib | src/lib/telegram-notifications.ts | Revadra.Notifications.TelegramDelivery | ✅ | test/revadra/notifications/delivery_test.exs |
| lib | src/lib/telegram.ts | Revadra.Telegram.API | ✅ | test/revadra/telegram/review_messages_test.exs, test/revadra/telegram/handler_test.exs |
| lib | src/lib/trend-notifications.ts | Revadra.Notifications.TrendAlerts | ✅ | test/revadra/notifications/workflow_test.exs |
| lib | src/lib/web-push.ts | Revadra.Notifications.WebPush (RFC 8291 aes128gcm + RFC 8292 VAPID) | ✅ | test/revadra/notifications/security_test.exs, test/revadra/notifications/delivery_test.exs |
| lib | src/lib/webhooks.ts | Revadra.Notifications.Webhooks (Ash-Aktionen WebhookEndpoint :save/:edit/:remove) | ✅ | test/revadra/notifications/webhooks_test.exs, test/revadra/notifications/security_test.exs |
| lib | src/lib/review-service.ts (Telegram: processTelegramUpdate, Menüs, Entwürfe, notifyReview) | Revadra.Telegram.Handler, HandlerMenus, HandlerDrafts, ReviewMessages, Debug | ✅ | test/revadra/telegram/handler_test.exs, test/revadra/telegram/review_messages_test.exs |
| lib | src/lib/v7-governance.ts (processCollaborationNotifications) | Collaboration.process_notifications/2 über `Delivery.run_collaboration/1` | ✅ | test/revadra/notifications/collaboration_test.exs |
| worker | src/worker.ts runDelivery / runTelegramLoop / ensureTelegramLoops | `Revadra.Notifications.Delivery.run_tenant/1`, `Revadra.Telegram.Poller` (GenServer je Bot), `Revadra.Telegram.Bots.reconcile/1` | ✅ | test/revadra/notifications/delivery_test.exs, test/revadra/telegram/poller_test.exs |
| table | telegram_bots | Revadra.Notifications.TelegramBot (:register/:edit/:remove, Admin) | ✅ | test/revadra/notifications/telegram_admin_test.exs, test/revadra/notifications/policies_test.exs |
| table | telegram_targets | Revadra.Notifications.TelegramTarget (:register/:edit/:remove, Admin) | ✅ | test/revadra/notifications/telegram_admin_test.exs |
| table | notification_preferences | Revadra.Notifications.NotificationPreference (:save_own, nur eigene Zeile) | ✅ | test/revadra/notifications/policies_test.exs, test/revadra/notifications/personal_settings_test.exs |
| table | notification_channel_preferences | Revadra.Notifications.NotificationChannelPreference (:set, nur eigene Zeile) | ✅ | test/revadra/notifications/schema_test.exs, test/revadra/notifications/core_test.exs |
| table | smtp_settings | Revadra.Notifications.SmtpSetting (:save/:edit, Admin) | ✅ | test/revadra/notifications/smtp_settings_test.exs, test/revadra/notifications/policies_test.exs |
| table | web_push_settings | Revadra.Notifications.WebPushSetting (:save/:edit, Admin) | ✅ | test/revadra/notifications/delivery_test.exs |
| table | push_subscriptions | Revadra.Notifications.PushSubscription (:subscribe/:unsubscribe, nur eigene Zeile) | ✅ | test/revadra/notifications/policies_test.exs, test/revadra_web/notifications/push_controller_test.exs |
| table | notifications | Revadra.Notifications.Notification (:mark_read/:requeue, nur eigene Zeile; Erzeugen nur System) | ✅ | test/revadra/notifications/policies_test.exs, test/revadra/notifications/core_test.exs |
| table | review_escalations | Revadra.Notifications.ReviewEscalation (:open/:resolve, Editor+) | ✅ | test/revadra/notifications/workflow_test.exs |
| table | trend_alert_state | Revadra.Notifications.TrendAlertState (lesen Admin, schreiben System) | ✅ | test/revadra/notifications/workflow_test.exs |
| table | webhook_endpoints | Revadra.Notifications.WebhookEndpoint (:save/:edit/:remove, Admin, auditiert) | ✅ | test/revadra/notifications/webhooks_test.exs |
| table | webhook_deliveries | Revadra.Notifications.WebhookDelivery (lesen Admin, schreiben System) | ✅ | test/revadra/notifications/webhooks_test.exs, test/revadra/notifications/policies_test.exs |
| table | approval_policies | Revadra.Notifications.ApprovalPolicy (:save/:edit/:remove, Admin, auditiert) | ✅ | test/revadra/notifications/workflow_test.exs |
| table | collaboration_channels | Revadra.Notifications.CollaborationChannel (:save/:edit/:remove, Admin) | ✅ | test/revadra/notifications/collaboration_test.exs, test/revadra/notifications/schema_test.exs |
| table | collaboration_actions | Revadra.Notifications.CollaborationAction (lesen Admin, schreiben System) | ✅ | test/revadra/notifications/collaboration_test.exs |
| table | collaboration_user_links | Revadra.Notifications.CollaborationUserLink (:link/:remove, Admin) | ✅ | test/revadra/notifications/collaboration_test.exs, test/revadra/notifications/schema_test.exs |
| component | src/components/PushControls.tsx | JS-Hook PushControls (assets/js/hooks/notifications.js) + PushController | ✅ | test/revadra_web/notifications/push_controller_test.exs, test/revadra_web/notifications/settings_live_test.exs |
| component | src/components/NotificationMatrix.tsx | `<.notification_matrix>` + JS-Hook NotificationMatrix | ✅ | test/revadra_web/notifications/settings_live_test.exs |
| component | public/sw.js (push, notificationclick) | priv/static/sw.js (Fundament-Kopie; Payload `{title, body, url, tag: "revadra-<id>"}` passt) | ✅ | test/revadra/notifications/security_test.exs |
| component | src/app/notification-settings/AccountEmailField.tsx | NotificationsLive.Settings (phx-change) | ✅ | test/revadra_web/notifications/settings_live_test.exs |
| component | src/components/Nav.tsx unread badge | `Revadra.Notifications.Inbox.unread_count/1` (+ PubSub-Topic `Inbox.topic/2`) | ✅ | test/revadra/notifications/core_test.exs |
| route | src/app/api/push/public-key/route.ts | RevadraWeb.PushController :public_key | ✅ | test/revadra_web/notifications/push_controller_test.exs |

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
(URL-Guard, Verschlüsselung, Audit) und liefern Fehler als `Revadra.Notifications.InvalidInput` (zweisprachig,
`InvalidInput.user_error/1`).

**Entscheidungen und Abweichungen**

1. Zeitzonen (Ruhezeiten, Digest-Stunde) rechnet PostgreSQL (`AT TIME ZONE`, gültige Namen aus `pg_timezone_names`),
   weil das Projekt keine Elixir-Zeitzonendatenbank hat (`Revadra.Notifications.LocalTime`). Unbekannte Zone →
   Europe/Vienna wie in der TS-App.
2. Web Push: Verschlüsselung (RFC 8291, `aes128gcm`) und VAPID-JWT (ES256 über JOSE) sind selbst implementiert.
   `web_push_elixir` kann nur das veraltete `aesgcm` und liest die VAPID-Schlüssel aus globaler Konfiguration (pro
   Mandant unbrauchbar); es wird nicht verwendet. Versand über `ExternalHTTP.request(..., mode: :public)`.
3. SMTP: gen_smtp begrenzt nur den Verbindungsaufbau (10 s); Greeting/Socket (10 s/20 s in Node) werden durch eine
   Gesamtfrist von 40 s pro SMTP-Vorgang ersetzt. STARTTLS ist ohne implizites TLS Pflicht (`tls: :always`), TLS prüft
   Zertifikat und Hostname (SNI) gegen den Hostnamen, verbunden wird mit der geprüften IP.
4. Texte mit „ReviewRelay“ heißen „Revadra“ (E-Mail-Betreff `[Revadra] …`, Telegram-Befehle, Push-Tag `revadra-<id>`,
   Webhook-Header `X-Revadra-Event|Signature|Delivery`, `User-Agent: Revadra-Webhooks/1`).
5. Generische `create`/`update`-Aktionen der Notification-Ressourcen sind nur für den System-Actor; Benutzer und
   Admins schreiben nur über die benannten Aktionen mit Policies (eigene Zeile bzw. Admin).
6. Ein fehlschlagender Schritt des Zustelldurchlaufs wird geloggt, die folgenden Schritte laufen weiter (TS brach den
   ganzen Durchlauf ab).
7. Aufrufe von Schnittstellen anderer Bereiche laufen über `Revadra.Notifications.Ext.call/3` (verhindert
   Typprüfer-Warnungen gegen die Stubs; Tests ersetzen Module mit `Ext.put_override/2`).
8. `localizeIntelText` (Übersetzung gespeicherter deutscher Intelligence-Texte beim Anzeigen) gehört Intelligence und
   ist noch nicht portiert; der Posteingang zeigt Titel/Text so, wie sie gespeichert sind.
9. Freigabe auf `/approvals` ruft `Revadra.Reviews.Publishing.publish_draft/5` direkt und zeigt das Ergebnis als Flash
   (TS lief über die Web-Publish-Route).
10. Der Telegram-Poller ist ein GenServer pro `{tenant, bot}` (Registry-Key `{:telegram_poller, tenant_id, bot_id}`),
    `getUpdates` mit Timeout 30 s (HTTP-Frist 45 s), Offset vor der Verarbeitung gespeichert, Retry 5 s; er beendet
    sich selbst, sobald Mandant oder Bot deaktiviert ist. `debug:ai` nutzt einen eigenen kurzen Prompt über
    `Revadra.AI.OpenAI.respond/4` (der Standard-Systemprompt liegt im AI-Bereich).

**Wünsche an das Fundament**

1. Navigation: das Unread-Badge aktualisiert sich erst bei der nächsten Navigation. Bitte in `RevadraWeb.LiveHooks`
   (oder Nav) für Tenant-Benutzer `Revadra.Notifications.Inbox.subscribe(tenant_id, user_id)` abonnieren und bei der
   Nachricht `:notifications_changed` die Nav-Zähler neu berechnen (z. B. Assign `nav_counts`, das `Nav.tenant_nav`
   liest). Der Bereich sendet die Nachricht bei jeder neuen Benachrichtigung und beim Als-gelesen-Markieren.
2. `mix credo --strict` meldet zwei Fundament-Stubs (in jeder Arbeitskopie): `lib/revadra/auth/step_up.ex:12` und
   `lib/revadra/reviews/quality_gate.ex:9` („More than 3 quotes found inside string literal“). Bitte die `@doc`-Strings
   als `~S|…|` schreiben (oder die Eigentümer Auth/Reviews beim Ersetzen der Stubs).
3. Integration (Phase 3): `Revadra.Workers.Scheduler` muss `Delivery.run_tenant/1` alle 15 s, `Delivery.run_collaboration/1`
   alle 5 min und `Delivery.run_trend_alerts/1` im 60-s-Verarbeitungsdurchlauf aufrufen sowie
   `Revadra.Telegram.Bots.reconcile(enabled_tenant_ids)` alle 10 s (Discovery wie `TELEGRAM_DISCOVERY_MS`).
4. Optional: eine Elixir-Zeitzonendatenbank (`{:tz, "~> 0.28"}` + `config :elixir, :time_zone_database, Tz.TimeZoneDatabase`)
   würde die DB-Abfrage in `LocalTime` ersetzen; nicht nötig.

**Integration (2026-10-31):** Auth, Insights und Intelligence schreiben Webhooks, Kanäle, Benutzer-Zuordnungen und
Freigaberegeln nur noch über `Webhooks`, `Collaboration` und `ApprovalPolicies` (benannte Aktionen). Neu:
`Revadra.Telegram.Debug.send_test/2` (Telegram-Test der Debug-Seite). Wünsche 1 (Live-Badge über `RevadraWeb.LiveHooks`),
2 und 3 (`Revadra.Workers.Scheduler`/`Processing`/`Delivery`) erledigt; 4 (Zeitzonendatenbank) bleibt optional.
`NotificationsLive.Index` abonniert nicht mehr selbst, sondern lässt sich die Nachricht vom Hook weiterreichen.
<!-- end:Notifications -->

### AI

<!-- section:AI – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/openai/page.tsx | RevadraWeb.AILive.Settings (`/openai`, live session `:tenant_admin`) | ✅ | test/revadra_web/ai/settings_live_test.exs |
| route | src/app/api/labels/create/route.ts | `Revadra.AI.Labels.create/2` → Action `ReviewLabel :create` (TemplatesLive.Index "label_create" ruft sie auf) | ✅ | test/revadra/ai/labels_test.exs, test/revadra/ai/policies_test.exs |
| route | src/app/api/labels/update/route.ts | `Revadra.AI.Labels.update/2` → Action `ReviewLabel :update` (TemplatesLive.Index "label_update") | ✅ | test/revadra/ai/labels_test.exs |
| route | src/app/api/openai/save/route.ts | AILive.Settings "save_openai" → `Revadra.AI.Settings.save_openai/2` (auch für OnboardingLive) | ✅ | test/revadra/ai/processing_test.exs, test/revadra_web/ai/settings_live_test.exs |
| route | src/app/api/platform/route.ts (privacy_save, ai_price_save, style_decide) | AILive.Settings "privacy_save" / "ai_price_save" / "style_decide" | ✅ | test/revadra_web/ai/settings_live_test.exs, test/revadra/ai/privacy_test.exs, test/revadra/ai/style_learning_test.exs |
| route | src/app/api/operations/route.ts (brand_save, brand_delete) | AILive.Settings "brand_save" / "brand_delete" → `Revadra.AI.BrandRules` | ✅ | test/revadra/ai/brand_rules_test.exs, test/revadra_web/ai/settings_live_test.exs |
| route | src/app/api/debug/openai/route.ts | `Revadra.AI.OpenAI.test_connection/2`, `test_connection_feedback/2`, `transcribe/3` (SettingsLive.Debug ruft sie auf) | ✅ | test/revadra/ai/openai_test.exs |
| lib | src/lib/ai-budget.ts | Revadra.AI.Budget | ✅ | test/revadra/ai/budget_test.exs |
| lib | src/lib/ai-privacy.ts | Revadra.AI.Privacy | ✅ | test/revadra/ai/privacy_test.exs |
| lib | src/lib/ai-usage.ts | Revadra.AI.Usage | ✅ | test/revadra/ai/budget_test.exs, test/revadra/ai/policies_test.exs |
| lib | src/lib/brand-rules.ts | Revadra.AI.BrandRules | ✅ | test/revadra/ai/brand_rules_test.exs |
| lib | src/lib/draft-explanations.ts | Revadra.AI.DraftExplanations | ✅ | test/revadra/ai/brand_rules_test.exs, test/revadra/ai/drafts_test.exs |
| lib | src/lib/openai-models.ts | Revadra.AI.Models | ✅ | test/revadra/ai/budget_test.exs, test/revadra_web/ai/settings_live_test.exs |
| lib | src/lib/openai.ts | Revadra.AI.OpenAI + Revadra.AI.Drafts | ✅ | test/revadra/ai/openai_test.exs, test/revadra/ai/drafts_test.exs |
| lib | src/lib/response-memory.ts | Revadra.AI.ResponseMemory | ✅ | test/revadra/ai/drafts_test.exs |
| lib | src/lib/review-enrichment.ts | Revadra.AI.Enrichment | ✅ | test/revadra/ai/enrichment_test.exs |
| lib | src/lib/review-labels.ts | Revadra.AI.Classification (+ Revadra.AI.Labels) | ✅ | test/revadra/ai/classification_test.exs |
| lib | src/lib/style-learning.ts | Revadra.AI.StyleLearning | ✅ | test/revadra/ai/style_learning_test.exs |
| lib | src/lib/voc-context.ts | Revadra.AI.VocContext | ✅ | test/revadra/ai/drafts_test.exs |
| lib | src/worker.ts (AI-Schritte), extension-automation.ts (Draft-Erklärungen) | Revadra.AI.Processing.run_tenant/2 | ✅ | test/revadra/ai/processing_test.exs |
| table | openai_settings | Revadra.AI.OpenaiSetting | ✅ | test/revadra/ai/policies_test.exs |
| table | review_labels | Revadra.AI.ReviewLabel | ✅ | test/revadra/ai/labels_test.exs, test/revadra/ai/policies_test.exs |
| table | response_style_suggestions | Revadra.AI.ResponseStyleSuggestion | ✅ | test/revadra/ai/style_learning_test.exs, test/revadra/ai/policies_test.exs |
| table | ai_privacy_settings | Revadra.AI.AIPrivacySetting | ✅ | test/revadra/ai/privacy_test.exs, test/revadra/ai/policies_test.exs |
| table | ai_usage | Revadra.AI.AIUsage | ✅ | test/revadra/ai/budget_test.exs, test/revadra/ai/policies_test.exs |
| table | ai_model_prices | Revadra.AI.AIModelPrice | ✅ | test/revadra/ai/budget_test.exs, test/revadra/ai/policies_test.exs |
| table | review_translations | Revadra.AI.ReviewTranslation | ✅ | test/revadra/ai/enrichment_test.exs, test/revadra/ai/policies_test.exs |
| table | brand_rules | Revadra.AI.BrandRule | ✅ | test/revadra/ai/brand_rules_test.exs, test/revadra/ai/policies_test.exs |
| table | ai_draft_explanations | Revadra.AI.AIDraftExplanation | ✅ | test/revadra/ai/brand_rules_test.exs, test/revadra/ai/policies_test.exs |
| table | review_classification_state | Revadra.AI.ReviewClassificationState | ✅ | test/revadra/ai/classification_test.exs, test/revadra/ai/policies_test.exs |

Portierte TS-Testfälle: review-regression-test.ts „backtranslation queue not starved by de/en drafts“ →
`test/revadra/ai/enrichment_test.exs` („review-regression-test: backtranslation queue …“). Budget und Datenschutzfilter
hatten in der TS-App keine Tests; die Fälle in `budget_test.exs`/`privacy_test.exs` sind aus der TS-Logik abgeleitet.

**Öffentliche Schnittstellen des Bereichs (für andere Bereiche)**

* `Revadra.AI.Drafts`: `generate/3` (`{:ok, %{body, model}}`, Optionen `:instruction`, `:previous_draft`, `:actor`),
  `translate_review/3` (Operation `translation`, nicht gespeichert), `classify/2`, `store_draft_explanation/2`.
* `Revadra.AI.OpenAI`: `respond/4` (`{:ok, %{text, model, usage}}`, `text` getrimmt, evtl. leer – Aufrufer prüfen),
  `configured?/1`, `settings/1`, `default_model/1`, `default_system_prompt/0`, `test_connection/2`,
  `test_connection_feedback/2` (Flash der Debug-Seite), `transcribe/3`. Aufrufer schwärzen Nutzertext vorher mit
  `Revadra.AI.Privacy.redact_text/2` bzw. `redact_parts/2`.
* `Revadra.AI.BrandRules.violations/3` → `[%{type, message (de), message_en, blocking}]` für das Quality Gate;
  `BrandRules.context/2` für Prompts.
* `Revadra.AI.Budget.status/1`, `Revadra.AI.Usage.cost_dashboard/1` (Admin-Actor; für den Team-Report von Insights).
* `Revadra.AI.Enrichment.translate_review_to/3`, `backtranslate_draft/3`, `translations_for_review/2`;
  `Revadra.AI.DraftExplanations.for_draft/2`; `Revadra.AI.ResponseMemory.similar_published_responses/4`;
  `Revadra.AI.Classification.classify_and_store/4`, `reset/2`; `Revadra.AI.Labels.list/1`, `enabled/1`, `create/2`,
  `update/2` (Rückgabe `{:ok, label, %Revadra.AI.Feedback{}}` / `{:error, %UserError{} | %Feedback{}}`;
  `Revadra.AI.Feedback.flash/2` liefert den Flash-Wert `%{message, detail}`).
* `Revadra.AI.Settings.save_openai/2` (auch für die Einrichtungsseite/Onboarding).
* `Revadra.AI.Processing.run_tenant/2`: Anreicherung (8), Auto-Klassifizierung (10), Rückübersetzungen (5),
  Erklärungs-Backfill (100) und bei `clocks[:style_learning]` Stil-Lernen (40).

**Entscheidungen / Abweichungen**

1. Module liegen unter `Revadra.AI.*` (nicht `Revadra.Intelligence.*` wie im Inventar), Seite `RevadraWeb.AILive.Settings`.
2. Policies: Einstellungen, Preise, Nutzung, Datenschutz, Stilvorschläge und Klassifizierungsstatus lesen nur Admins
   (`access_type :strict` → `Forbidden` statt leerer Liste); Labels lesen alle Mitglieder; Markenregeln,
   Übersetzungen und Entwurfserklärungen sind nach zugänglicher App gefiltert (`Revadra.AI.Checks.AccessibleReview`
   für Zeilen mit `review_id`). `ai_usage`, Übersetzungen, Erklärungen und Klassifizierungsstatus schreibt nur das System.
3. Budget-Reservierung unter `Revadra.KeyLock.with_lock("ai-budget:<tenant>")` (pg_advisory_xact_lock) statt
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
   read-only Ecto-Abfragen im Mandantenschema (`Revadra.AI.Candidates`, nur IDs); alle Schreibzugriffe laufen über Ash.

**Annahmen über andere Bereiche (bitte beim Zusammenführen beachten)**

* `Revadra.Intelligence.Context.for_app/2` liefert `known_issues` als Maps mit `title, description, status, severity,
  affected_versions, fixed_version, response_guidance, app_id` und `shared: true` für über `known_issue_app_links`
  verknüpfte Issues (sortiert investigating → in_progress → fixed, dann `updated_at` absteigend), `outage` als
  `%{title, guidance, sla_hours}` und `guardrails` mit den Spalten von `policy_guardrails`. Daraus baut
  `Revadra.AI.VocContext` das Known-Issue-Register (eigene App) und die „Shared known issues“.
* `Revadra.Reviews.Review` behält eine Update-Aktion `:update`, die `spam_state, spam_score, spam_reason,
  detected_language` akzeptiert; `ReviewLabelAssignment :create` akzeptiert `review_id, label_id, source,
  created_by_user_id`. Gelesen werden (System-Actor) `Review`, `App`, `ReviewDraft`, `ReleaseNote`, `KnownIssue(Review)`,
  `AppMetadataExpectation`, `Insights.ReviewInsight`, `Insights.KnowledgeFact`, `Public.ReviewTelemetryCorrelation`,
  `Public.TelemetrySignal`, `Settings.ServiceStatusIntegration/Event` über ihre primäre Read-Aktion.

**Wünsche an das Fundament**

1. `Revadra.UserError` um ein optionales Detail (`detail_de`/`detail_en`) erweitern, wie `UserError(text, detailText)`
   der TS-App; bis dahin nutzt der Bereich `Revadra.AI.Feedback` (Meldung + Detail) und `Feedback.flash/2`.
2. In `config/test.exs` `config :revadra, openai_retry_backoff_ms: 0` setzen (der Bereich liest den Wert mit Default
   500 ms; die Tests setzen ihn derzeit selbst per `Application.put_env`).
3. Optional: Index für Reservierungsabfragen auf `ai_usage` (`CREATE INDEX ai_usage_reservation_idx ON ai_usage
   (created_at) WHERE operation LIKE '\_\_budget\_reservation\_\_:%'`), weil jede KI-Anfrage die Reservierungen summiert.
4. `mix credo --strict` meldet drei vorbestehende Hinweise in Stub-Dateien anderer Bereiche
   (`lib/revadra/notifications/core.ex:9`, `lib/revadra/reviews/quality_gate.ex:9`, `lib/revadra/auth/step_up.ex:12`,
   „More than 3 quotes … sigil“); die Eigentümer ersetzen diese Dateien ohnehin.

**Integration (2026-10-31):** neue Verträge `Revadra.AI.Drafts.translate_review_to/3` und `backtranslate_draft/3`
(gespeicherte Übersetzungen aus `Revadra.AI.Enrichment`, vom Tools-Tab der Reviews genutzt). `Revadra.AI.VocContext`
liest jetzt auch `shared_known_issues` aus `Intelligence.Context.for_app/3` (verknüpfte Issues fehlten vorher im Prompt).
Das Quality Gate nutzt `BrandRules.violations/3`/`context/2` und `VocContext.for_review/2`; die Einrichtungsseite
ruft `Settings.save_openai/2`, die Debug-Seite `OpenAI.test_connection/2` und `transcribe/3`, `/analytics` den
Kostenbericht `Usage.cost_dashboard/1`. Wünsche: 2 und 4 erledigt; 1 (Detail im `UserError`) und 3 (Index, Schemaänderung)
sind Entscheidungen des Fundaments.
<!-- end:AI -->

### Intelligence

<!-- section:Intelligence – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kürzel): **RT** `test/revadra/intelligence/regression_test.exs` (Port der Intelligence-Fälle aus
`review-regression-test.ts`), **PI** `test/revadra/intelligence/product_intelligence_test.exs`, **AT**
`test/revadra/intelligence/automation_test.exs`, **PT** `test/revadra/intelligence/policies_test.exs`, **IL**
`test/revadra_web/intelligence/intelligence_live_test.exs`, **AL** `test/revadra_web/intelligence/automation_live_test.exs`,
**FL** `test/revadra_web/intelligence/feedback_live_test.exs`, **LB** `test/revadra_web/intelligence/audit_labels_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/abuse-detection.ts | Revadra.Intelligence.AbuseDetection | ✅ | RT (dismissed signal), IL |
| table | abuse_signals | Revadra.Intelligence.AbuseSignal | ✅ | RT, IL |
| page | src/app/intelligence/advanced/page.tsx | RevadraWeb.IntelligenceRedirectController.advanced (TAB_TARGETS, Referer) | ✅ | IL (legacy redirects) |
| page | src/app/intelligence/automation/page.tsx | RevadraWeb.IntelligenceLive.Automation | ✅ | AL |
| page | src/app/intelligence/incidents/[id]/page.tsx | RevadraWeb.IntelligenceLive.IncidentShow | ✅ | IL |
| page | src/app/intelligence/page.tsx | RevadraWeb.IntelligenceLive.Index (+ IndexData, IntelligenceTabs) | ✅ | IL |
| page | src/app/operations/page.tsx | IntelligenceRedirectController.operations (308 → /intelligence?tab=status) | ✅ | IL |
| page | src/app/platform/page.tsx | IntelligenceRedirectController.platform (308 → /settings) | ✅ | IL |
| page | src/app/insights/page.tsx | IntelligenceRedirectController.insights (308 → /analytics?tab=reports) – laut Auftrag in routes/intelligence.ex, die Insights-Zeile dazu entfällt | ✅ | IL |
| page | src/app/feedback/page.tsx | RevadraWeb.FeedbackLive.Index | ✅ | FL |
| route | src/app/api/intelligence/advanced/route.ts | RevadraWeb.IntelligenceLive.Actions (endpoint "advanced") | ✅ | IL, AL, FL |
| route | src/app/api/intelligence/automation/route.ts | Actions (endpoint "automation") | ✅ | AL, FL |
| route | src/app/api/intelligence/route.ts | Actions (endpoint "intelligence") | ✅ | IL |
| route | src/app/api/operations/route.ts | Actions (endpoint "operations": abuse_run, abuse_state, gate_ack, gate_run, status_sync); brand_*/backup/telemetry/issue/status_save gehören AI/Settings | ✅ | IL |
| route | src/app/api/platform/route.ts | Actions (endpoint "platform": approval_save/approval_delete über Revadra.Intelligence.ApprovalRules); übrige Aktionen gehören AI/Insights/Settings/Auth/Notifications | ✅ | AL |
| route | src/app/api/feedback/route.ts | Actions (endpoint "feedback", Rollenprüfung wie TS) | ✅ | FL, PT |
| lib | src/lib/analytics.ts | Revadra.Intelligence.Analytics (detect_trends/2, similar_reviews/4, page_data/4) | ✅ | AT |
| lib | src/lib/intel-i18n.ts | RevadraWeb.IntelI18n (text/2, value/2) | ✅ | RT |
| lib | src/lib/product-intelligence.ts | Revadra.Intelligence.ProductIntelligence (+ GitHub, Apps) | ✅ | PI, RT |
| lib | src/lib/severity-triage.ts | Revadra.Intelligence.SeveritySla | ✅ | RT (Idempotenz) |
| lib | src/lib/text-stopwords.ts | Revadra.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/voc-management.ts | Revadra.Intelligence.VocManagement | ✅ | AT, IL, AL |
| lib | src/lib/feedback-automation.ts | obsolet (Barrel) | ✅ | – |
| lib | src/lib/feedback-hub.ts | Revadra.Intelligence.FeedbackHub | ✅ | RT (Fixture-Poll, GitHub-Cursor/Kommentarbudget), PT |
| lib | src/lib/feedback/feature-requests.ts | Revadra.Intelligence.FeatureRequests | ✅ | AT |
| lib | src/lib/feedback/followups.ts | Revadra.Intelligence.Followups | ✅ | AT |
| lib | src/lib/feedback/rating-uplift.ts | Revadra.Intelligence.RatingUplift | ✅ | AT |
| lib | src/lib/feedback/triage.ts | Revadra.Intelligence.Triage | ✅ | RT (kein Downgrade), AT |
| lib | worker.ts (Intelligence-Schritte) | Revadra.Intelligence.Processing.run_tenant/2 | ✅ | AT |
| lib | (Prompt-/Gate-Kontext) | Revadra.Intelligence.Context.for_app/2,3 | ✅ | AT |
| table | known_issues | Revadra.Intelligence.KnownIssue | ✅ | PI, PT |
| table | incidents | Revadra.Intelligence.Incident | ✅ | PI, PT |
| table | incident_reviews | Revadra.Intelligence.IncidentReview | ✅ | PT |
| table | triage_rules | Revadra.Intelligence.TriageRule | ✅ | AT, PT |
| table | triage_rule_applications | Revadra.Intelligence.TriageRuleApplication | ✅ | AT |
| table | review_triage_state | Revadra.Intelligence.ReviewTriageState | ✅ | RT, PT |
| table | feature_requests | Revadra.Intelligence.FeatureRequest | ✅ | AT |
| table | feature_request_reviews | Revadra.Intelligence.FeatureRequestReview | ✅ | AT |
| table | known_issue_reviews | Revadra.Intelligence.KnownIssueReview | ✅ | AT |
| table | followup_campaigns | Revadra.Intelligence.FollowupCampaign | ✅ | AT |
| table | followup_campaign_reviews | Revadra.Intelligence.FollowupCampaignReview | ✅ | AT |
| table | release_watchlists | Revadra.Intelligence.ReleaseWatchlist | ✅ | AL |
| table | outage_modes | Revadra.Intelligence.OutageMode | ✅ | AT, AL |
| table | competitor_apps | Revadra.Intelligence.CompetitorApp | ✅ | PT, IL |
| table | competitor_reviews | Revadra.Intelligence.CompetitorReview | ✅ | PT |
| table | feature_roadmap_links | Revadra.Intelligence.FeatureRoadmapLink | ✅ | AT |
| table | evidence_packs | Revadra.Intelligence.EvidencePack | ✅ | IL |
| table | product_decisions | Revadra.Intelligence.ProductDecision | ✅ | IL, FL |
| table | known_issue_app_links | Revadra.Intelligence.KnownIssueAppLink | ✅ | AL |
| table | feedback_sources | Revadra.Intelligence.FeedbackSource | ✅ | RT, PT, FL |
| table | feedback_items | Revadra.Intelligence.FeedbackItem | ✅ | RT, PT, FL |
| table | feedback_links | Revadra.Intelligence.FeedbackLink | ✅ | PT |
| table | policy_guardrails | Revadra.Intelligence.PolicyGuardrail | ✅ | AT, AL |
| table | app_metadata_expectations | Revadra.Intelligence.AppMetadataExpectation | ✅ | AL |
| component | src/components/intelligence/IncidentsTab.tsx | RevadraWeb.IntelligenceTabs.incidents_tab/1 | ✅ | IL |
| component | src/components/intelligence/ReleasesTab.tsx | IntelligenceTabs.releases_tab/1 (+ Revadra.Intelligence.ReleaseSignals.canary_scores/1) | ✅ | IL |
| component | src/components/intelligence/SignalsTab.tsx | IntelligenceTabs.signals_tab/1 (+ ReleaseSignals.coverage_by_app/1) | ✅ | IL |
| component | src/components/intelligence/StatusTab.tsx | IntelligenceTabs.status_tab/1 (+ Revadra.Intelligence.StatusSources) | ✅ | IL |
| component | src/components/intelligence/shared.tsx | RevadraWeb.IntelligenceComponents (decision_form, evidence_pack_button, pill, delta, meter, heat_strip, section_head, ix_empty, disclosure) | ✅ | IL |
| component | src/components/insights/event-labels.ts | RevadraWeb.AuditLabels (event_label/2, entity_label/2, event_category/1) | ✅ | LB |
| component | src/components/automation/DetectionSections.tsx | RevadraWeb.AutomationComponents.detection/1 | ✅ | AL |
| component | src/components/automation/ApprovalRules.tsx | AutomationComponents.approval_rules/1 | ✅ | AL |
| component | src/components/automation/LegacyHashRedirect.tsx, insights/LegacyHashRedirect.tsx (Karte für /intelligence) | Hook `LegacyHashRedirect` in assets/js/hooks/intelligence.js | ✅ | – (JS) |
| component | src/components/feedback/FeatureRequests.tsx | RevadraWeb.FeedbackComponents.feature_requests/1 | ✅ | FL |
| component | src/components/feedback/FeedbackInbox.tsx | FeedbackComponents.inbox/1 | ✅ | FL |

**Policies (alle Intelligence-Resources):** System-Actor darf alles; lesen nur Mitglieder des Mandanten (Schema-Vergleich)
und nur Zeilen zugänglicher Apps (`Revadra.Intelligence.Checks.AppAccess`, auch über Beziehungen wie
`incident.app_id`, `review.app_id`, `feedback_item.app_id`). App-lose Zeilen: Triage-Regeln sichtbar für alle,
Feedback/Quellen/Evidenzpakete nur für Nutzer mit Zugriff auf alle Apps. Wettbewerber nur mit Zugriff auf alle Apps
(`Checks.AllApps`). Schreiben: Admin; Ausnahmen wie im TS-Code: `review_triage_state` und `feedback_items` auch Bearbeiter
für zugängliche Apps (`Checks.ChangesetApp`), `product_decisions`/`feedback_links` anlegen ab Bearbeiter.

**Entscheidungen/Abweichungen des Bereichs:**

* Aggregationen (Release-Health, Analytics, Trends, Abdeckung, Uplift, GitHub-Feedback-Sync) laufen als schemalose
  Ecto-Queries im Mandantenschema (`Revadra.Intelligence.Util.all/2`), immer mit expliziter App-Liste aus dem Actor;
  Entitätslisten und Schreibvorgänge über Ash mit dem Actor (Policies greifen). Link-Tabellen per `insert_all … on_conflict: :nothing`.
* Formular-Aktionen sind LiveView-Events `phx-submit="intel"` mit verstecktem `endpoint` (frühere Route) und `action`
  (letzter Wert gewinnt) in `RevadraWeb.IntelligenceLive.Actions`; LiveView-bedingte Feldnamen: `_id` statt `id`,
  `endpoint_url` statt `endpoint` (Feedback-Quelle). Nach der Aktion Flash + Neuladen auf derselben Seite statt Redirect.
* Fremde Contracts werden über `Revadra.Intelligence.Util.contract/1` (dynamische Modulreferenz) aufgerufen, damit die
  Typinferenz von Elixir 1.20 die Stub-Rückgabewerte nicht festnagelt (sonst `--warnings-as-errors`-Fehler); Tests
  ersetzen Contracts damit gezielt (`put_contract/2`, z. B. Fake-`Revadra.AI.Drafts` für Follow-ups).
* GitHub: Token zuerst über `Revadra.Settings.Integrations.github_token/3`, Fallback auf den PAT der App
  (`apps.github_token_encrypted`, wie `githubAuthTokenForRepo`). GitHub-Feedback-Quellen (fester Host api.github.com),
  iTunes-RSS und GitHub-Issue-API über `vendor_request/3`; nutzereingegebene JSON-Endpunkte über `request/3`.
  Upstream-Fehler nur als `upstream_error_detail` (kein Rohtext).
* Produktname in UI-Texten und Prompt-Kontext „Revadra“ statt „ReviewRelay“ (GitHub-Titel `[Revadra Incident] …`).
* Gettext: alle Seitentexte `dgettext("intelligence", …)`; `priv/gettext/de/LC_MESSAGES/intelligence.po` wurde aus den
  de/en-Paaren der TS-Quellen erzeugt (517 Einträge). Gespeicherte deutsche Analyse-Texte → `RevadraWeb.IntelI18n`.
* `releaseCanaryScores`/`reviewCoverageByApp`/`incidentTimeline` (nur Anzeige) sind lesend in diesem Bereich
  nachgebaut (`ReleaseSignals`, `IncidentShow`); der Wissensgraph kommt über `Revadra.Insights.Analyst.graph/5`,
  „Analysen aktualisieren“ ruft `Revadra.Insights.Processing.run_tenant(tid, %{advanced: true})` + Severity-SLA.
* `analyticsForReviews` (in der TS-App ungenutzt) wurde nicht portiert; `reviewerJourney` im Evidenzpaket nutzt nur
  den gespeicherten `review_insights.reviewer_key` (ohne Ersatzschlüssel).
* Index-Nachweis in Postgres: `EXPLAIN` mit `enable_seqscan=off` für Kommentar-Backfill-Queue
  (`feedback_items_comment_backfill_idx`) und aktive Incident-Suche (`incidents_active_key_unique`), RT.

**Wünsche an das Fundament:**

1. **Trigger-Fehler (Migration `*_tenant_triggers.exs`):** `rr_incident_github_closed_reopen_reviews` ruft
   `make_interval(hours => CASE … a.sla_low_hours ELSE a.sla_normal_hours END)` mit `bigint` auf; Postgres hat dafür
   keine Funktion → jedes Schließen eines verknüpften GitHub-Issues (Incident-Sync) bricht mit 42883 ab. Fix:
   `make_interval(hours => (CASE … END)::int)`. Die Tests ersetzen die Funktion innerhalb der Testtransaktion (PI).
2. **Settings-Contracts für den Store-Status-Tab:** `Revadra.Settings.ReleaseGates.evaluate(tenant_id)` und
   `Revadra.Settings.ServiceStatus.sync(tenant_id)` (je `{:ok, %{evaluated, warnings, holds}}` bzw.
   `{:ok, %{checked, active, failed}}`), damit „Neu bewerten“/„Jetzt prüfen“ die Zähler wie die TS-App melden.
   Bis dahin ruft der Tab `Revadra.Settings.Processing.run_tenant(tid, %{release_gates: true})` bzw.
   `%{service_status: true}`; „Zur Kenntnis nehmen“ schreibt `release_gates` direkt über die Resource
   (`acknowledgeReleaseGate`-Semantik, `Revadra.Intelligence.StatusSources.acknowledge_gate/3`).
3. **Credo:** `mix credo --strict` meldet in Fundament-Stubs `lib/revadra/notifications/core.ex:9`,
   `lib/revadra/reviews/quality_gate.ex:9`, `lib/revadra/auth/step_up.ex:12` („More than 3 quotes … sigil“); im
   Intelligence-Code gibt es keine Credo-Meldungen. `test/revadra/tenancy_test.exs:5` hat ein ungenutztes `require Ash.Query`.
4. **Routen-Abgleich:** `/insights` steht (laut Auftrag) in `routes/intelligence.ex`; die Insights-Zeile
   `src/app/insights/page.tsx` darf keine zweite Route anlegen.

**Integration (2026-10-31):** `ApprovalRules` schreibt über `Revadra.Notifications.ApprovalPolicies.save/2`/`delete/2`
(Normalisierung und Audit dort, Kopie entfernt). Store-Status-Tab: „Neu bewerten“/„Jetzt prüfen“/„Zur Kenntnis nehmen“
rufen `Revadra.Settings.ReleaseGates.evaluate/1`, `ServiceStatus.sync/1`, `ReleaseGates.acknowledge/3` und melden die
Zähler wie die TS-Route (Test `test/revadra_web/integration/status_tab_test.exs`). `Processing` ist in `run_base/1` und
`run_periodic/2` geteilt, damit der Durchlauf die Reihenfolge von `processTenantWork` hat (Severity-SLA nach der
Advanced Intelligence, Feedback-Polls nach den Insights). `similar_reviews/4` liefert zusätzlich
`published_response_body` (Reviews-Seite „Ähnliche“). Wünsche 1–4 erledigt (Trigger-Fix als Migration
`20261031150000_fix_incident_reopen_trigger`, der Test-Workaround ist entfernt).
<!-- end:Intelligence -->

### Insights

<!-- section:Insights – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Testdateien (Kurzform in der Tabelle): `RT` = `test/revadra/insights/regression_test.exs` (1:1-Port der Insights-Fälle aus
`src/scripts/review-regression-test.ts`), `PL` = `test/revadra/insights/pipelines_test.exs`, `AN` = `test/revadra/insights/analyst_test.exs`,
`PO` = `test/revadra/insights/policies_test.exs` (Mandant A gegen B, App-Zugriff, Admin-Schreibrechte),
`CC` = `test/revadra/insights/collaboration_channels_test.exs`, `AL` = `test/revadra_web/insights/analytics_live_test.exs`,
`AY` = `test/revadra_web/insights/analyst_live_test.exs`.

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| table | response_audits | Revadra.Insights.ResponseAudit | ✅ | PO, PL |
| page | src/app/analytics/page.tsx | RevadraWeb.InsightsLive.Analytics (`/analytics`, Tabs overview/reports/team, Event `insights_run`) | ✅ | AL |
| page | src/app/insights/page.tsx | RevadraWeb.InsightsRedirectController (308 → `/analytics?…&tab=reports`, Query bleibt) | ✅ | AL |
| page | src/app/intelligence/analyst/page.tsx | RevadraWeb.InsightsLive.Analyst (`/intelligence/analyst`) | ✅ | AY |
| route | src/app/api/intelligence/analyst/route.ts | InsightsLive.Analyst-Events refresh, fact_save, fact_reject, policy_sim, sla_sim, share (share_create/share_revoke) über Revadra.Insights.AnalystActions; collab_save/collab_link/collab_delete/collab_test über Revadra.Insights.CollaborationChannels (Formulare auf `/settings/api`, `RevadraWeb.SettingsLive.Api` → `Revadra.Auth.Integrations`) | ✅ | AY, AN, CC, test/revadra_web/auth/live_test.exs |
| route | src/app/api/platform/route.ts (nur `insights_run`) | InsightsLive.Analytics "insights_run" (Admin, Flash, Patch auf `?tab=reports`) | ✅ | AL |
| lib | src/lib/advanced-intelligence.ts | Revadra.Insights.Advanced | ✅ | RT, PL |
| lib | src/lib/insight-engine.ts | Revadra.Insights.InsightEngine (inkl. Port von `releaseHealth` für Retrospektiven) | ✅ | RT, PL |
| lib | src/lib/knowledge-graph.ts | Revadra.Insights.KnowledgeGraph | ✅ | RT, PL, PO |
| lib | src/lib/predictive-intelligence.ts | Revadra.Insights.Predictive | ✅ | RT, PL |
| lib | src/lib/product-analyst.ts | Revadra.Insights.ProductAnalyst | ✅ | AN, AY |
| lib | src/lib/v7-governance.ts | Revadra.Insights.Governance (ohne processCollaborationNotifications → Notifications) | ✅ | RT, PL |
| contract | Revadra.Insights.Processing.run_tenant/2 | advanced (10 min) / hourly: InsightEngine.run + Governance.run, Fehler pro Schritt geloggt | ✅ | PL |
| contract | Revadra.Insights.Analyst | ask/3, search_reviews/4, graph/5 (+ Access.filter_graph_for_actor/2), score_draft_quality/3, draft_quality/3, allowed_app_ids/2 | ✅ | AN, RT |
| lib | src/lib/analytics.ts (nur `analyticsPageData`) + `aiCostDashboard` (ai-usage.ts) | `Revadra.Intelligence.Analytics.page_data/4`, `detect_trends/1` und `Revadra.AI.Usage.cost_dashboard/1`; Revadra.Insights.AnalyticsData nur noch für seitenspezifische Aggregate (Wochenschnitte, offene Incidents, behobene Known Issues) | ✅ | AL |
| lib | src/lib/intel-i18n.ts (Anzeige in Insights-Seiten) | RevadraWeb.IntelI18n (Intelligence; Kopie `IntelText` entfernt) | ✅ | RT, AN |
| lib | src/lib/text-stopwords.ts (Tokenizer der Jobs) | Revadra.Insights.Text (Tokenizer der Jobs) mit der Stoppwortliste aus Revadra.Intelligence.Stopwords | ✅ | RT |
| lib | src/lib/evidence-sharing.ts (create/revoke) | Revadra.Insights.EvidenceShares → Revadra.Public.EvidenceSharing.create_share/2, revoke_shares/2, share_url/2 | ✅ | AY, test/revadra_web/public/evidence_share_test.exs |
| table | insight_reports | Revadra.Insights.InsightReport | ✅ | PO, RT, PL |
| table | review_insights | Revadra.Insights.ReviewInsight | ✅ | PO, PL |
| table | incident_intelligence | Revadra.Insights.IncidentIntelligence | ✅ | PL, RT |
| table | phrase_trends | Revadra.Insights.PhraseTrend | ✅ | RT |
| table | release_evidence | Revadra.Insights.ReleaseEvidence | ✅ | PL |
| table | draft_quality_scores | Revadra.Insights.DraftQualityScore | ✅ | AN |
| table | cross_app_signals | Revadra.Insights.CrossAppSignal | ✅ | PL |
| table | knowledge_nodes | Revadra.Insights.KnowledgeNode | ✅ | PO, RT |
| table | knowledge_edges | Revadra.Insights.KnowledgeEdge | ✅ | PO, RT |
| table | knowledge_facts | Revadra.Insights.KnowledgeFact (Aktion `:reject`) | ✅ | PO, RT, AN |
| table | review_v7_insights | Revadra.Insights.ReviewV7Insight | ✅ | PL |
| table | investigation_briefs | Revadra.Insights.InvestigationBrief | ✅ | PL |
| table | release_risk_scores | Revadra.Insights.ReleaseRiskScore (eine Zeile auch bei NULL-Plattform) | ✅ | RT, PL |
| table | draft_intelligence | Revadra.Insights.DraftIntelligence | ✅ | PL |
| table | simulation_runs | Revadra.Insights.SimulationRun (Aktion `:record`, Lesen nur Admins) | ✅ | AN, PO |
| table | executive_briefs | Revadra.Insights.ExecutiveBrief | ✅ | PL |
| table | board_packs | Revadra.Insights.BoardPack | ✅ | PL |
| table | feature_adoption_snapshots | Revadra.Insights.FeatureAdoptionSnapshot | ✅ | PL |
| table | app_health_scores | Revadra.Insights.AppHealthScore | ✅ | PO, PL |
| component | src/components/insights/AnalyticsOverview.tsx | RevadraWeb.InsightsComponents.overview/1 | ✅ | AL |
| component | src/components/insights/AnalyticsReports.tsx | RevadraWeb.InsightsComponents.reports/1 + team/1 | ✅ | AL |
| component | src/components/insights/Charts.tsx | RevadraWeb.InsightsComponents (pill, delta, kpi_tile, kpi_row, sparkline, stacked_columns, meter, heat_strip, section_head, ix_empty, disclosure, tone_class, severity_tone) | ✅ | AL, AY |
| component | src/components/insights/LegacyHashRedirect.tsx | Hook `InsightsLegacyHashRedirect` (assets/js/hooks/insights.js, Map per `data-map`) | ✅ | AL |
| test | review-regression-test.ts: phrase-trend rerun, NFC-Tokens, NULL-platform risk, team report, rejected facts, adaptive vs. manual incident status, intel text, incremental graph, advancedInsightCandidates, MCP knowledge-graph leak | RT | ✅ | RT |

**Hinweise (Insights)**

* **SQL statt Ash für Aggregate.** Die Jobs und Dashboards sind 1:1 als parametrisierte SQL-Literale portiert
  (`Revadra.Insights.SQL.run/2`: eine Transaktion mit `search_path = tenant_<id>, public`; Tabellennamen bleiben unqualifiziert,
  jede Anweisung ist ein String-Literal an der Aufrufstelle, dynamische Filter über nullable Parameter und `= ANY($n)`).
  So bleibt `mix sobelow --exit` ohne Ausnahmen grün und die Mandantentrennung ist durch das Schema gegeben.
  Autorisierung: alle 20 Resources haben echte Policies (Lesen: Mandantenmitglied **und** zugängliche App – direkt, über
  `review`, `draft.review`, `incident`, Kanten über beide Knoten; App-lose Berichte/Fakten/Knoten sind für alle Mitglieder
  sichtbar; `simulation_runs` nur Admins; Schreiben: Admins, System-Actor alles). Seiten-Aggregate werden – wie in der TS-App –
  mit der App-Liste des Actors (`Analyst.allowed_app_ids/2`) gefiltert; Schreibaktionen der Seiten laufen über Ash-Aktionen mit
  dem Actor (`KnowledgeFact :reject`, `SimulationRun :record`, `EvidenceShareLink`, `CollaborationChannel`/`UserLink`) bzw.
  `Ash.can?` (manuelle Fakten, wegen der `CASE`-Upsert-Logik für verworfene Fakten).
* **LiveView-Module** heißen `RevadraWeb.InsightsLive.*` (Datei-Eigentum `live/insights/`), nicht `IntelligenceLive.*`, damit es keine
  Kollision mit dem Intelligence-Bereich gibt. Chart-Primitives liegen in `RevadraWeb.InsightsComponents` (Intelligence-Seiten können
  sie importieren). Der Hook heißt `InsightsLegacyHashRedirect` (auch für `/intelligence` nutzbar).
* **`score_draft_quality/3`** liefert wie dokumentiert eine Zahl 0–100 (Brand-Voice-Score); Diversity und Warnungen gibt
  `Analyst.draft_quality/3`. Ist `body` ein Draft (`%{id:, body:}`), wird der Score wie in der TS-App in `draft_quality_scores` gespeichert.
* **`Analyst.graph/5`**: Wurzel einer nicht zugänglichen App → `{:error, :forbidden}`, unbekannt → `{:error, :not_found}`; Knoten fremder
  Apps werden weder geliefert noch durchlaufen, danach `Revadra.Auth.Access.filter_graph_for_actor/2`. Das Entfernen von Review-Knoten
  ohne `reviews:read`-Scope und die Tool-Scopes macht der MCP-Endpunkt (Public).
* **KI**: `Revadra.AI.OpenAI.respond/4` mit Operation `review_query_plan` (400 Tokens) bzw. `product_analyst` (1400 Tokens, Payload ≤100k Zeichen).
  Datenschutz-Redaktion (Frage, Review-Texte) wird von `respond/4` erwartet („budget and privacy“); ohne KI greift der Regex-Plan bzw. die
  deterministische, lokalisierte Fallback-Antwort. Tests tauschen den Client per `Application.put_env(:revadra, :insights_ai, Fake)`.
* **Integration (2026-10-31):** die Kopien fremder Logik sind entfernt – `RevadraWeb.IntelI18n` statt `IntelText`, Stoppwörter aus
  `Revadra.Intelligence.Stopwords`, Seitendaten aus `Revadra.Intelligence.Analytics.page_data/4`, KI-Kosten aus
  `Revadra.AI.Usage.cost_dashboard/1`, Release-Retrospektiven über `Revadra.Intelligence.ProductIntelligence.release_health/2`.
  `CollaborationChannels` schreibt über `Revadra.Notifications.Collaboration` (benannte Aktionen, Validierung/Verschlüsselung dort) und
  auditiert nur `collaboration.channel_saved`; `send_test/2` (= `collab_test`) nutzt `Collaboration.send_review/2`. Share-Links entstehen
  über `Revadra.Public.EvidenceSharing` (eine Argon2id-Implementierung, öffentliche Basis-URL, Rate-Limit-Reset beim Widerruf).
* **Abstimmung mit anderen Bereichen**:
  Public – Share-Links werden über `Revadra.Public.EvidenceSharing` erzeugt (Argon2id in `password_hash`, `password_salt` = nil);
  der Analyst-Test prüft, dass der öffentliche Resolver den Link mit Passwort annimmt.
  Auth (`/settings/api`) – die collab_*-Events rufen `Revadra.Insights.CollaborationChannels.save/2`, `delete/2`, `link_user/4`
  (Validierung, Verschlüsselung, Audit `collaboration.channel_saved` wie TS). Notifications – `processCollaborationNotifications` und der
  Sender für collab_test gehören dorthin. Intelligence – `applySeveritySla` läuft in deren Processing; `detect_trends/1` wird für den
  Überblick genutzt. Integration – `Revadra.Workers.Scheduler` ruft `Revadra.Insights.Processing.run_tenant(tenant_id, %{advanced: …, hourly: …})`.
* Der Evidence-Share-Link wird statt auf einer eigenen Reveal-Seite einmalig inline auf der Analyst-Seite angezeigt
  („Dieser Wert wird nur jetzt angezeigt.“).

**Wünsche an das Fundament (Insights)**

1. `mix credo --strict` meldet schon auf dem Fundament-Stand drei Fundstellen außerhalb von Insights („More than 3 quotes found inside
   string literal“): `lib/revadra/notifications/core.ex:9`, `lib/revadra/reviews/quality_gate.ex:9`, `lib/revadra/auth/step_up.ex:12`
   (die `@doc`-Strings mit `~S"""`/`~s` schreiben). Insights selbst ist credo-sauber.
2. Härtung (optional, Code umgeht es bereits NULL-sicher): Unique-Indizes mit nullable Spalten als `NULLS NOT DISTINCT` anlegen –
   `release_risk_unique (app_id, version, platform)`, `insight_reports_unique (type, report_key, app_id)`,
   `board_packs_unique (app_id, period_start, period_end)`, `knowledge_facts_source_unique (app_id, fact_key, source_type, source_id)`.
   Grund: Postgres behandelt NULL dort (wie SQLite) als verschieden, `ON CONFLICT` greift für NULL-Werte nie.
3. Integration: Takt für `Revadra.Insights.Processing.run_tenant/2` mit `clocks[:advanced]` (alle 10 min) und `clocks[:hourly]` (stündlich).

**Integration – Wünsche:** 1 und 3 erledigt; 2 (`NULLS NOT DISTINCT`) ist eine Schemaänderung und bleibt eine Entscheidung
des Fundaments (der Code ist NULL-sicher).
<!-- end:Insights -->

### Settings

<!-- section:Settings – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Tests: **T1** `test/revadra/settings/backups_test.exs` · **T2** `test/revadra/settings/onboarding_test.exs` ·
**T3** `test/revadra/settings/integrations_test.exs` · **T4** `test/revadra/settings/policies_runtime_test.exs` ·
**W1** `test/revadra_web/settings/server_pages_test.exs` · **W2** `test/revadra_web/settings/settings_pages_test.exs` ·
**W3** `test/revadra_web/settings/components_test.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| route | src/app/api/debug/telegram/route.ts | RevadraWeb.SettingsLive.Debug "telegram_test" → `Revadra.Settings.Contracts` `:telegram_test` | ✅ | W2 |
| page | src/app/onboarding/page.tsx | RevadraWeb.OnboardingLive (`/onboarding`) | ✅ | W2, T2 |
| route | src/app/api/debug/openai/route.ts | SettingsLive.Debug "openai_test" → Contracts `:openai_test` | ✅ | W2 |
| route | src/app/api/onboarding/route.ts | OnboardingLive events skip/resume/dismiss/restore; `welcome_dismiss` → `Revadra.Onboarding.dismiss_welcome/2` (dashboard) | ✅ | W2, T2 |
| lib | src/lib/http-feedback.ts | RevadraWeb.Feedback (`friendly_error/3`, `put_error/4`, `put_success/3`) | ✅ | T4 |
| lib | src/lib/onboarding.ts | Revadra.Onboarding (facts, evaluate, summary, flags, claim_redirect, safe_return_to, `nav_summary/1`) | ✅ | T2 |
| table | onboarding_flags | Revadra.Settings.OnboardingFlag (Policies: lesen Mitglied, persönliche Flags selbst, Mandanten-Flags Admin) | ✅ | T2 |
| page | src/app/debug/page.tsx | RevadraWeb.SettingsLive.Debug (`/debug`, DB-Status via Revadra.Settings.DbStatus) | ✅ | W2, T4 |
| page | src/app/github/page.tsx | RevadraWeb.SettingsLive.Github (`/github`) | ✅ | W2 |
| page | src/app/runtime/page.tsx | RevadraWeb.ServerLive.Runtime (`/runtime`) | ✅ | W1, T4 |
| page | src/app/server/tenants/page.tsx | RevadraWeb.ServerLive.Tenants (`/server/tenants`, Hand-off 24 h, Willkommen, 2FA-Hinweis) | ✅ | W1 |
| page | src/app/settings/backups/page.tsx | RevadraWeb.SettingsLive.Backups (+ `backup_save`/`backup_run`/`backup_test`/`restore_drill`) | ✅ | W2, T1 |
| page | src/app/settings/page.tsx | RevadraWeb.SettingsLive.Index (`/settings`) | ✅ | W2 |
| page | src/app/settings/support/page.tsx | RevadraWeb.SettingsLive.Support (+ `support_save/delete`, `issue_save/sync`, `telemetry_save/sync`, `status_save`) | ✅ | W2, T3 |
| page | src/app/setup/page.tsx | RevadraWeb.SetupLive (`/setup`) | ✅ | W1 |
| route | src/app/api/backup/database/route.ts | RevadraWeb.BackupController :download (`GET/POST /api/backup/database`, RVBK1) | ✅ | W2 |
| route | src/app/api/debug/appstore/route.ts | SettingsLive.Debug "appstore_test" → Contracts `:appstore_test` | ✅ | W2 |
| route | src/app/api/debug/poll/route.ts | SettingsLive.Debug "poll_now" → `Revadra.Reviews.Poller.poll_tenant/2` | ✅ | W2 |
| route | src/app/api/debug/transcription/route.ts | SettingsLive.Debug upload "transcribe" (25 MB) → Contracts `:transcribe` | ✅ | W2 |
| route | src/app/api/github-app/manifest/callback/route.ts | RevadraWeb.GithubAppController :callback | ✅ | W2 |
| route | src/app/api/github-app/register/route.ts | RevadraWeb.GithubAppController :register (eigene Nonce-CSP) | ✅ | W2 |
| route | src/app/api/github-app/remove/route.ts | SettingsLive.Github "remove" | ✅ | W2 |
| route | src/app/api/github-app/test/route.ts | SettingsLive.Github "test_repo" | ✅ | W2 |
| route | src/app/api/runtime/route.ts | ServerLive.Runtime "save" | ✅ | W1 |
| route | src/app/api/server/recovery/export/route.ts | RevadraWeb.ServerRecoveryController :export (RVSRK1) | ✅ | W1, T1 |
| route | src/app/api/server/tenants/create/route.ts | ServerLive.Tenants "create" (`Revadra.Tenants.create/2`) | ✅ | W1 |
| route | src/app/api/server/tenants/toggle/route.ts | ServerLive.Tenants "toggle" (`Revadra.Tenants.set_enabled/3`) | ✅ | W1 |
| route | src/app/api/setup/route.ts | RevadraWeb.SetupController (`POST /setup`, Revadra.Settings.Setup) | ✅ | W1 |
| lib | src/lib/backup-format.ts | Revadra.Settings.BackupFormat (RVBK1/RVSRK1, neues Format; RRBK3/RRSRK3 nicht übernommen) | ✅ | T1 |
| lib | src/lib/config-status.ts | Revadra.Settings.ConfigStatus | ✅ | T4 |
| lib | src/lib/control-db.ts | Revadra.Control (Fundament: Revadra.Tenants, LoginDirectory, ControlAudit); Snapshot der Control-Tabellen in Revadra.Settings.ServerRecovery | ✅ | W1, T1, T4 |
| lib | src/lib/extension-automation.ts | Revadra.Settings.Processing.run_tenant/2 (`clocks`) | ✅ | T3 |
| lib | src/lib/external-backup.ts | Revadra.Settings.ExternalBackup (WebDAV, S3 SigV4) | ✅ | T1 |
| lib | src/lib/github-app.ts | Revadra.Settings.GithubApp + Revadra.Settings.TokenCache; Vertrag Revadra.Settings.Integrations.github_token/3 | ✅ | T3, W2 |
| lib | src/lib/issue-sync.ts | Revadra.Settings.IssueSync; Vertrag Integrations.create_issue/4 | ✅ | T3 |
| lib | src/lib/release-gates.ts | Revadra.Settings.ReleaseGates | ✅ | T3 |
| lib | src/lib/restore-drill.ts | Revadra.Settings.RestoreDrills (+ TenantExport, TenantRestore, `mix revadra.tenant_restore`) | ✅ | T1 |
| lib | src/lib/runtime-config.ts | Revadra.RuntimeConfig (Fundament) + Revadra.Settings.RuntimeStatus | ✅ | T4 |
| lib | src/lib/server-recovery.ts | Revadra.Settings.ServerRecovery | ✅ | T1, W1 |
| lib | src/lib/service-status.ts | Revadra.Settings.ServiceStatus | ✅ | T3 |
| lib | src/lib/support-tickets.ts | Revadra.Settings.SupportTickets; Vertrag Integrations.create_support_ticket/4 | ✅ | T3 |
| table | schema_version | obsolete | ✅ |  |
| table | support_integrations | Revadra.Settings.SupportIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | restore_drills | Revadra.Settings.RestoreDrill (nur Admin) | ✅ | T1, T4 |
| table | external_backup_settings | Revadra.Settings.ExternalBackupSetting (nur Admin) | ✅ | T1, T4 |
| table | issue_integrations | Revadra.Settings.IssueIntegration (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | issue_links | Revadra.Settings.IssueLink (lesen: Mitglied, anlegen: Editor, ändern: Admin) | ✅ | T3 |
| table | release_gates | Revadra.Settings.ReleaseGate (lesen: Mitglied + App-Zugriff, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_integrations | Revadra.Settings.ServiceStatusIntegration (lesen: Mitglied, schreiben: Admin) | ✅ | T3, T4 |
| table | service_status_events | Revadra.Settings.ServiceStatusEvent (lesen: Mitglied, schreiben: Admin) | ✅ | T3 |
| table | tenants | Revadra.Control.Tenant (Server-Admin + System) | ✅ | T4, W1 |
| table (lazy) | github_app_config (github-app.ts) | Revadra.Settings.GithubAppConfig (nur Admin) | ✅ | T3, T4, W2 |
| component | src/components/BackupButton.tsx | SettingsComponents.backup_button/1 + Hook `BackupButton` | ✅ | W2 |
| component | src/components/TranscriptionDebugForm.tsx | SettingsLive.Debug (LiveView-Upload) | ✅ | W2 |
| component | src/components/onboarding/CopyButton.tsx | SettingsComponents.copy_button/1 + Hook `CopyButton` | ✅ | W3, W1 |
| component | src/components/onboarding/HashFocus.tsx | Hook `HashFocus` (+ `onb:focus`-Event) | ✅ | W1, W2 |
| component | src/components/onboarding/FocusTargetLink.tsx | SettingsComponents.focus_link/1 + Hook `FocusTargetLink` | ✅ | W1 |
| component | src/components/onboarding/SetupCard.tsx | SettingsComponents.setup_card/1, setup_strip/1, setup_return_bar/1 | ✅ | W3 |
| component | src/components/onboarding/WelcomeCard.tsx | SettingsComponents.welcome_card/1 (Event `welcome_dismiss`) | ✅ | W3 |
| component | src/components/onboarding/copy.ts | RevadraWeb.OnboardingCopy | ✅ | W3 |
| component | src/app/settings/_components/LegacyPlatformHash.tsx | Hook `LegacyPlatformHash` | ✅ | W2 |
| component | src/app/settings/_components/labels.ts | RevadraWeb.SettingsLabels | ✅ | W3 |

**Portierte TS-Testfälle:** `runtime-test.ts` (Laufzeitkonfiguration persistent/idempotent, Secret-Quellen) → T4;
`tenancy-test.ts` (Backup-Bundles → RVBK1: Roundtrip, starke KDF, begrenzte Parameter, falsche Passphrase, zu große
Backups, Restore baut Login-Verzeichnis neu auf, Abbruch bei mandantenübergreifender E-Mail ohne Änderung) → T1;
`security-test.ts` (Recovery-Kit: enthält Master-Key und Control-Tabellen, nie das Session-Secret, falsche Passphrase und
überhöhte KDF-Parameter abgelehnt) → T1, W1; `web-security-test.ts` (Setup-Route: CSRF/Origin, Größenlimit, Rückmeldung per
Flash statt URL) → W1; `review-regression-test.ts` (Release-Gate-Bestätigung, zweisprachige Support-Ticket-Fehler,
Support-Integration bearbeiten/leeren/Löschsperre, Onboarding komplett inkl. returnTo-Whitelist) → T2, T3.

**Entscheidungen / Abweichungen des Bereichs**

1. **Backup-Format RVBK1/RVSRK1** (`Revadra.Settings.BackupFormat`): JSON-Hülle `{format, kdf: "pbkdf2-sha256",
   kdfParams: {iterations: 600000}, salt(16), iv(12), tag(16), ciphertext}` (Base64), AES-256-GCM mit dem Formatnamen als
   AAD über gzip(Payload). Beim Lesen 100 000–5 000 000 Iterationen, Hülle und entpackte Nutzlast je ≤ 256 MiB.
   Mandanten-Payload `revadra-tenant-backup-v1` = JSON Lines (Header mit tenantId, createdAt, Key-Fingerprint, Migrationen,
   Zeilenzahlen; danach pro Tabelle Kopfzeile + eine JSON-Array-Zeile je Datensatz; alle Tabellen des Schemas außer
   `schema_migrations`, gelesen per Ecto mit `prefix:` in einer REPEATABLE-READ-Transaktion). Recovery-Payload
   `revadra-server-recovery-v1` = Header (Master-Key hex + Fingerprint) + Blöcke der Control-Tabellen.
2. **Datenbank-Download** ist jetzt verschlüsselt: das BackupButton-Formular hat ein Pflichtfeld „Backup-Passphrase“
   (≥ 16 Zeichen); Dateiname `revadra-backup-<Zeit>.rvbk`. Restore mit `mix revadra.tenant_restore --file … --confirm-restore`
   (Passphrase aus `REVADRA_BACKUP_PASSPHRASE`).
3. **Restore-Drill** prüft statt SQLite `quick_check`: Export → RVBK1-Roundtrip → Import in ein temporäres Schema →
   Zeilenzahlen je Tabelle vergleichen → Schema löschen. `quick_check` = `ok · <Tabellen> tables · <Zeilen> rows`,
   `schema_version` = Anzahl der Mandanten-Migrationen. Der wöchentliche externe Restore-Test macht dasselbe mit dem
   heruntergeladenen Backup. Externe Objektnamen enden auf `.rvbk`.
4. **Setup** postet an `POST /setup` (Browser-Pipeline mit CSRF-Token) statt `/api/setup`; Fehler kommen als Flash zurück.
5. **Laufzeit-Seite**: Speicherort „runtime_settings (PostgreSQL)“ statt `reviewrelay-runtime.json`; der Debug-Abschnitt
   „Datenbank“ zeigt Migrationen/Tabellen/Trigger/PostgreSQL-Version statt SQLite-Pragmas.
6. **Querverweise auf andere Bereiche ohne Vertrags-Stub** (Debug-Tests App Store/OpenAI/Transkription/Telegram/Testmail,
   Inline-Formulare der Einrichtung, Telemetrie-Quelle speichern) laufen über `Revadra.Settings.Contracts.call/2`: sie
   rufen die unten erbetenen Funktionen auf, sobald es sie gibt, und zeigen bis dahin „Diese Funktion ist in dieser
   Installation noch nicht verfügbar.“ Dokumentierte Verträge (Poller, Insights.Processing, Public.Handoffs.sync_telemetry,
   Auth.StepUp) werden über `apply/3` aufgerufen, damit der Compiler nicht auf die Stub-Rückgabewerte spezialisiert.
7. Texte „ReviewRelay“ → „Revadra“, Coolify-spezifische Hinweise in `RevadraWeb.Feedback` neutral formuliert.
   `Processing.run_tenant/2`: `clocks` = Map Schritt → letzte Ausführung (Unix-ms), Rückgabe `{:ok, %{…, clocks: neu}}`;
   enthält zusätzlich den täglichen Restore-Drill (`runScheduledRestoreDrill`).

**Wünsche an das Fundament**

1. `router.ex`: in den Pipelines `:browser` und `:session_api` fehlt `plug :fetch_session` direkt nach
   `RevadraWeb.Plugs.Session` – anonyme Requests (Setup, Login, öffentliche Seiten, `/api/backup/database` ohne Session)
   scheitern sonst mit „session not fetched“ (die Tests umgehen das mit `init_test_session/2`).
2. `Revadra.Tenants.create/2`: `rescue` fängt keine `exit`s (z. B. Timeout von `AshPostgres.MigrationCompileCache` beim
   ersten Kompilieren der Mandanten-Migration unter Last) – dann bleibt eine Mandantenzeile ohne Schema/Admin zurück.
   Bitte zusätzlich `catch :exit, reason -> rollback(tenant); exit(reason)`. Ebenso `test/test_helper.exs`: die
   Mandanten-Migrationen vor `TestTenants.ensure!/0` ohne 5-s-Timeout vorkompilieren
   (`Revadra.SettingsFixtures.warm_tenant_migrations!/0` zeigt wie).
3. `Layouts.settings/1`: die „Zurück zur Einrichtung“-Leiste (`RevadraWeb.SettingsComponents.setup_return_bar/1` mit
   `Revadra.Onboarding.nav_summary/1`) gehört wie in `SettingsLayout` vor den Seitenkopf; derzeit rendern die
   Settings-Seiten sie selbst unter dem Kopf.
4. `application.ex`: `Revadra.Settings.TokenCache` (ETS-Besitzer für GitHub-Installation-Tokens) unter die Supervision
   stellen; derzeit startet er sich bei der ersten Nutzung selbst als unverlinkter Prozess.
5. Vertrags-Stubs für Funktionen anderer Bereiche, die Debug- und Einrichtungsseite brauchen (Signaturen wie in
   `Revadra.Settings.Contracts` dokumentiert): `Revadra.Reviews.AppStore.test_connection/2`,
   `Revadra.Reviews.Connections.create/3` und `sync_apps/3`, `Revadra.Reviews.GooglePlay.save_connection/3`,
   `Revadra.Reviews.Apps.create_android/3`, `Revadra.AI.OpenAI.test_connection/1` und `transcribe/2`,
   `Revadra.AI.Settings.save/3`, `Revadra.Notifications.Telegram.send_debug_test/2`,
   `Revadra.Notifications.Email.send_test/3`, `Revadra.Public.Telemetry.save_integration/3`.
6. Credo `--strict` meldet im Fundament „More than 3 quotes“ in den Stub-Moduldocs `lib/revadra/auth/step_up.ex`,
   `lib/revadra/notifications/core.ex`, `lib/revadra/reviews/quality_gate.ex` (`~s(...)` verwenden); außerdem
   `unused require Ash.Query` in `test/revadra/tenancy_test.exs`.
7. Dashboard (Reviews): `SettingsComponents.setup_card/1` bzw. `setup_strip/1` und `welcome_card/1` einbinden; das Event
   `welcome_dismiss` mit `Revadra.Onboarding.dismiss_welcome(tenant_id, user_id)` behandeln und die einmalige Weiterleitung
   mit `Revadra.Onboarding.claim_redirect/3`.

**Integration (2026-10-31):** `Revadra.Settings.Contracts` ruft für alle Schlüssel die echten Funktionen der Bereiche auf
(App-Store-Test, OpenAI-Test/Transkription, Telegram-Test, SMTP-Testmail, Verbindungen anlegen/synchronisieren,
Google Play, Android-App, OpenAI-Einstellungen, Telemetrie) und passt nur die Rückgabeform an; `:not_implemented` und
„Diese Funktion ist … noch nicht verfügbar“ sind entfernt (Entscheidung 6 ist damit überholt). Die Testmail der
Debug-Seite zeigt dieselben Meldungen wie die Zustellungsseite; die Onboarding-Formulare zeigen die Erfolgsmeldung des
Eigentümers. Telemetrie speichern schreibt das Audit nur noch einmal (in `Revadra.Public.Telemetry`). Wünsche 1–7 erledigt
(3: Leiste im Layout, 4: `TokenCache` unter Supervision, 5: siehe oben, 7: Dashboard).
<!-- end:Settings -->

### Public

<!-- section:Public – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/help/[tenant]/[token]/page.tsx | RevadraWeb.PublicLive.Handoff (`/help/:tenant/:token`) | ✅ | test/revadra_web/public/handoff_test.exs |
| route | src/app/api/live/route.ts | RevadraWeb.LiveRevisionController (+ `Revadra.Public.LiveRevision`) | ✅ | test/revadra_web/public/web_security_test.exs |
| route | src/app/api/mcp/route.ts | RevadraWeb.MCPController + `Revadra.Public.MCP` | ✅ | test/revadra_web/public/mcp_test.exs, test/revadra_web/public/web_security_test.exs |
| route | src/app/api/public/handoff/[tenant]/[token]/route.ts | RevadraWeb.Public.HandoffController :submit + `Revadra.Public.HandoffAttachments` | ✅ | test/revadra_web/public/handoff_test.exs |
| route | src/app/api/telemetry/ingest/[tenant]/[integrationId]/route.ts | RevadraWeb.TelemetryIngestController | ✅ | test/revadra_web/public/telemetry_ingest_test.exs |
| route | src/app/api/v1/analytics/route.ts | RevadraWeb.API.V1.AnalyticsController | ✅ | test/revadra_web/public/v1_api_test.exs |
| route | src/app/api/v1/incidents/route.ts | RevadraWeb.API.V1.IncidentsController | ✅ | test/revadra_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/notes/route.ts | RevadraWeb.API.V1.NotesController | ✅ | test/revadra_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/[id]/responses/route.ts | RevadraWeb.API.V1.ResponsesController | ✅ | test/revadra_web/public/v1_api_test.exs |
| route | src/app/api/v1/reviews/route.ts | RevadraWeb.API.V1.ReviewsController + `Revadra.Public.API` | ✅ | test/revadra_web/public/v1_api_test.exs |
| route | src/app/share/evidence/[tenant]/[token]/route.ts (+ [tenant]/route.ts → 404) | RevadraWeb.Public.EvidenceShareController + EvidenceShareHTML | ✅ | test/revadra_web/public/evidence_share_test.exs |
| lib | src/lib/evidence-sharing.ts | Revadra.Public.EvidenceSharing (Argon2id statt scrypt) | ✅ | test/revadra_web/public/evidence_share_test.exs |
| lib | src/lib/public-rate-limit.ts | Revadra.Public.RateLimit (+ PublicRateLimit resource) | ✅ | test/revadra/public/rate_limit_test.exs |
| lib | src/lib/public-url.ts | RevadraWeb.PublicURL | ✅ | test/revadra_web/public/public_url_test.exs |
| lib | src/lib/support-handoff.ts | Revadra.Public.SupportHandoffs + Vertrag `Revadra.Public.Handoffs.create_link/4` | ✅ | test/revadra_web/public/handoff_test.exs |
| lib | src/lib/telemetry.ts | Revadra.Public.Telemetry + Vertrag `Revadra.Public.Handoffs.sync_telemetry/1` | ✅ | test/revadra/public/telemetry_test.exs, test/revadra_web/public/telemetry_ingest_test.exs |
| table | evidence_share_links | Revadra.Public.EvidenceShareLink (Policy: nur Admins, öffentlich nur über System-Actor) | ✅ | test/revadra_web/public/evidence_share_test.exs |
| table | support_handoffs | Revadra.Public.SupportHandoff (lesen: App-Zugriff über Review; anlegen: Editor + App-Zugriff) | ✅ | test/revadra_web/public/handoff_test.exs |
| table | support_handoff_submissions | Revadra.Public.SupportHandoffSubmission (lesen: App-Zugriff; schreiben: System) | ✅ | test/revadra_web/public/handoff_test.exs |
| table | telemetry_integrations | Revadra.Public.TelemetryIntegration (nur Admins) | ✅ | test/revadra/public/telemetry_test.exs |
| table | telemetry_signals | Revadra.Public.TelemetrySignal (lesen: App-Zugriff; schreiben: System) | ✅ | test/revadra/public/telemetry_test.exs |
| table | review_telemetry_correlations | Revadra.Public.ReviewTelemetryCorrelation (lesen: App-Zugriff über Review; schreiben: System) | ✅ | test/revadra/public/telemetry_test.exs |
| component | public/sw.js | priv/static/sw.js (Cache `revadra-static-v5`, nur eigene Caches löschen, Same-Origin) | ✅ | test/revadra_web/public/web_security_test.exs |
| component | public/offline.js + offline.html | priv/static | ✅ | test/revadra_web/public/web_security_test.exs |
| component | LiveActions.tsx | PubSub `Revadra.Public.LiveRevision` (`live:<tenant>`) + Hook `LiveRevision` (assets/js/hooks/public.js) | ✅ | test/revadra_web/public/web_security_test.exs |

Portierte TS-Prüfungen: `review-regression-test.ts` – v1-Cursor + App-Filter, Viewer-Notiz 403, MCP initialize /
tools/list-Filter / Scope-Verweigerung / Knowledge-Graph-Leck an der Token-Grenze, Evidence-Share-Sperre pro Client;
`web-security-test.ts` – CSRF-Ausnahme der Maschinen-Endpunkte (`/api/v1`, `/api/mcp`, `/api/telemetry/ingest/`,
`/api/health`, nicht `/api/v1x`). Neu (TS hatte keine): Telemetry-Ingest, Hand-off-POST, Kreuz-Mandanten-Tests.

Hinweise zur Umsetzung:

* Authentifizierung nur über den Auth-Vertrag `Revadra.Auth.ApiTokens.authenticate/2`. Fremde Verträge (Auth,
  Insights.Analyst, Reviews.QualityGate/Publishing, Notifications.ApprovalPolicies) werden über
  `Revadra.Public.Contracts` aufgelöst, damit Tests sie ersetzen können (`Revadra.PublicFixtures.put_contracts/1`).
  `Revadra.PublicFixtures.TestApiAuth` zeigt die erwartete Rückgabe des Auth-Vertrags:
  `%Revadra.Actor{kind: :api_token, tenant_id, tenant_slug, user_id, user, role, app_ids, scopes, token_id}`.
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

1. **`fetch_session` fehlt** in den Pipelines `:browser` und `:session_api` (`router.ex`): `RevadraWeb.Plugs.Session`
   ruft nur `Plug.Session.call/2` auf, danach scheitern `fetch_live_flash`/`fetch_flash` mit „session not fetched“ –
   jede Seite und jeder Session-API-Request ohne vorher gesetzte Session bricht ab. Vorschlag:
   `def call(conn, :runtime), do: conn |> Plug.Session.call(Plug.Session.init(RevadraWeb.SessionConfig.options())) |> Plug.Conn.fetch_session()`.
   Die Public-Tests arbeiten bis dahin mit `init_test_session/2`.
2. **Endpoint-Parser**: in `Plug.Parsers` `:json` durch `RevadraWeb.Public.LenientJSON` ersetzen
   (`parsers: [:urlencoded, :multipart, RevadraWeb.Public.LenientJSON]`). Für `/api/mcp`, `/api/v1/`,
   `/api/telemetry/ingest/` lässt der Parser kaputtes JSON mit leeren Params durch, damit die Controller -32700 /
   `{"error":"invalid_json"}` / "Bad request" antworten; alle anderen Pfade verhalten sich unverändert.
3. **`/sw.js` Cache-Control**: `Plug.Static` überschreibt das `no-cache` von `RevadraWeb.Plugs.StaticHeaders` mit
   `public`. Vorschlag: in `StaticHeaders` für `/sw.js` per `register_before_send` `cache-control: no-cache` setzen.
4. **Body-Limits vor dem Parsen**: `Plug.Parsers` liest bis 27 MB, bevor ein Controller die Grenzen prüft (MCP 128 000,
   Ingest 2 MB, v1 20 000/32 000 Bytes, Hand-off 9 MB). Ein pfadabhängiger Content-Length-Check im Endpoint vor
   `Plug.Parsers` (z. B. `RevadraWeb.Plugs.BodyLimit` mit Pfadtabelle) würde unauthentifizierte Großanfragen früher abweisen.
5. `mix credo --strict` meldet in den Vertrags-Stubs `lib/revadra/notifications/core.ex:9`,
   `lib/revadra/reviews/quality_gate.ex:9` und `lib/revadra/auth/step_up.ex:12` „More than 3 quotes in string literal“
   (Stand Fundament-Commit 0b563da; nicht im Public-Bereich behebbar).

**Integration (2026-10-31):** Der echte `Reviews.QualityGate` warnt ohne OpenAI (`semantic_check_unavailable`, wie
`runQualityGate`) – die v1-Tests für 201/502 setzen deshalb ein bestehendes Gate-Fake, ein neuer Test prüft das 409 des
echten Gates. Notizen und Antworten suchen den Review ohne App-Filter der Leserechte (`Public.API.find_review/2`,
`find_app/2`) und antworten wie die TS-Routen mit 403 statt 404 für Reviews fremder Apps. Evidence-Share-Links von der
Analyst-Seite entstehen über `EvidenceSharing.create_share/2`. Wünsche 1–4 hat das Fundament umgesetzt
(`fetch_session` im Session-Plug, `LenientJSON`, `/sw.js` no-cache, `EarlyBodyLimit`), 5 erledigt.
<!-- end:Public -->

### Integration

<!-- section:Integration – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

Tests: **SCH** `test/revadra/workers/scheduler_test.exs` · **ND** `test/revadra/notifications/delivery_test.exs` ·
**TP** `test/revadra/telegram/poller_test.exs` · **AP** `test/revadra/ai/processing_test.exs` ·
**IA** `test/revadra/intelligence/automation_test.exs` · **IPL** `test/revadra/insights/pipelines_test.exs` ·
**SI** `test/revadra/settings/integrations_test.exs` · **ST** `test/revadra/reviews/stores_test.exs` ·
**INT** `test/revadra_web/integration/*.exs`

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| worker | reconcileTenants | Revadra.Workers.Scheduler (liest die aktiven Mandanten bei jedem Tick) | ✅ | SCH |
| worker | tenantStillEnabled guard | Revadra.Workers.TenantJob.with_enabled_tenant/2 in jedem perform/1 (`{:cancel, :tenant_disabled}`) | ✅ | SCH |
| worker | runDelivery | Revadra.Workers.Delivery → Revadra.Notifications.Delivery.run_tenant/1 (15 s, Queue `delivery`) | ✅ | SCH, ND |
| worker | delivery: new review / SLA / draft-ready notifications | Delivery-Schritte `new_reviews`, `sla`, `drafts` | ✅ | ND |
| worker | delivery: processWebhookEventBridge | Delivery-Schritt `bridge` (Webhooks.process_bridge/1) | ✅ | ND, test/revadra/notifications/webhooks_test.exs |
| worker | delivery: emails, push, telegram notifications | Delivery-Schritte `email`, `push`, `telegram` | ✅ | ND |
| worker | delivery: processDailyDigests | Delivery-Schritt `digests` | ✅ | ND |
| worker | delivery: processWebhookDeliveries(25) | Delivery-Schritt `webhooks` (zuletzt) | ✅ | ND |
| worker | runProcessing | Revadra.Workers.Processing.run/2 (60 s, Queue `processing`, Reihenfolge wie processTenantWork) | ✅ | SCH |
| worker | pollAllReviews + pollAllGooglePlayReviews + mapReviewVersions | Revadra.Workers.StorePoll → Revadra.Reviews.Poller.poll_tenant/2 | ✅ | SCH, ST |
| worker | syncAllReleaseNotes | StorePoll mit Takt `release_notes` (6 h) → Poller.sync_release_notes/1 | ✅ | ST |
| worker | processReviewEnrichment(8), processAutomaticReviewClassifications | Revadra.AI.Processing.run_tenant/2 | ✅ | AP |
| worker | applyTriageRules, detectProductIncidents, detectFeatureRequests, processTrendAlerts | Intelligence.Processing.run_base/1 + Notifications.Delivery.run_trend_alerts/1 | ✅ | IA, test/revadra/notifications/workflow_test.exs |
| worker | syncGithubIssueStates, syncFeatureRequestGithubStates | Intelligence.Processing.run_base/1 | ✅ | IA, test/revadra/intelligence/product_intelligence_test.exs |
| worker | processFollowupCampaigns(5), processDraftBacktranslations(5) | Intelligence.Processing.run_base/1, AI.Processing.run_tenant/2 | ✅ | IA, AP |
| worker | syncSupportTickets(20) → runExtensionAutomation | Revadra.Settings.Processing.run_tenant/2 | ✅ | SI |
| worker | processStyleLearning(40) | AI.Processing.run_tenant/2 mit Takt `style_learning` (10 min) | ✅ | AP |
| worker | runAdvancedIntelligence + applySeveritySla | Insights.Processing (Takt `advanced`) → Intelligence.Processing.run_periodic/2 | ✅ | IPL, IA |
| worker | runScheduledInsights + runV7Governance | Insights.Processing (Takt `hourly`) | ✅ | IPL |
| worker | pollAllCompetitors + pollAllFeedbackSources | Intelligence.Processing.run_periodic/2 (Takt `hourly`) | ✅ | IA |
| worker | processCollaborationNotifications(20) | Notifications.Delivery.run_collaboration/1 (Takt `collaboration`, 5 min) | ✅ | test/revadra/notifications/collaboration_test.exs |
| worker | runScheduledRestoreDrill | Settings.Processing (Takt `restore_check`) | ✅ | SI, test/revadra/settings/backups_test.exs |
| worker | ensureTelegramLoops | Revadra.Telegram.Bots.reconcile/1 (alle 10 s, DynamicSupervisor `Revadra.Telegram.BotSupervisor`) | ✅ | TP |
| worker | runTelegramLoop | Revadra.Telegram.Poller | ✅ | TP |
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
<!-- end:Integration -->
