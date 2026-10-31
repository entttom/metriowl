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
| 2 | Fachbereiche parallel (Auth, Reviews, Notifications, AI, Intelligence, Insights, Settings, Public) | ⬜ |
| 3 | Integration: Worker-Takte, Demo-Seed, Docker/Compose, README | ⬜ |
| 4 | Unabhängige Sicherheits- und Paritäts-Reviews, Fixes, Abschlussprüfung | ⬜ |

## Entscheidungen und Abweichungen

1. **Keine Kompatibilität zur Node-Version, keine Migration** (Vorgabe des Nutzers am 2026-10-31: „Es gibt noch keine
   Installationen. Keine Migrationen notwendig“). Folgen:
   * Passwörter nur Argon2id, keine scrypt-NIF (spart die Rust-Toolchain im Docker-Build).
   * Kein `mix revadra.import_sqlite`. Demo- und Testdaten kommen aus `mix revadra.demo_seed` (Phase 3).
   * Keine Wiederherstellung von RRBK3/RRSRK3; Backups nur im neuen, eigenen Format.
   * Sessions, API-Tokens usw. werden neu ausgestellt.
2. **Name Revadra** (Vorgabe des Nutzers): OTP-App `:revadra`, Module `Revadra`/`RevadraWeb`, Mix-Tasks `revadra.*`.
   Umgebungsvariablen nur mit Präfix `REVADRA_` (kein Fallback auf `REVIEWRELAY_`, Vorgabe des Nutzers), dazu die
   unpräfixierten `APP_ENCRYPTION_KEY`, `SESSION_SECRET`, `DATABASE_URL`, `ALLOW_*`, `EXTERNAL_HTTP_TIMEOUT_MS`, `PORT`.
   Schlüsselableitung `HMAC-SHA256(APP_ENCRYPTION_KEY, "revadra:tenant:<id>")` bzw. `"revadra:control"`, Format `v2t.`/`v2c.`.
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
<!-- end:Fundament -->

### Auth

<!-- section:Auth – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/activity/page.tsx | RevadraWeb.ActivityLive.Index | ⬜ |  |
| page | src/app/login/page.tsx | RevadraWeb.AuthLive.Login | ⬜ |  |
| page | src/app/login/verify/page.tsx | RevadraWeb.AuthLive.LoginVerify | ⬜ |  |
| page | src/app/security/page.tsx | RevadraWeb.SecurityLive.Index | ⬜ |  |
| page | src/app/server/login/page.tsx | RevadraWeb.ServerAuthLive.Login | ⬜ |  |
| page | src/app/server/login/verify/page.tsx | RevadraWeb.ServerAuthLive.LoginVerify | ⬜ |  |
| page | src/app/server/security/page.tsx | RevadraWeb.ServerLive.Security | ⬜ |  |
| page | src/app/settings/api/page.tsx | RevadraWeb.SettingsLive.Api | ⬜ |  |
| page | src/app/settings/sso/page.tsx | RevadraWeb.SettingsLive.Sso | ⬜ |  |
| page | src/app/users/page.tsx | RevadraWeb.UsersLive.Index | ⬜ |  |
| route | src/app/api/auth/login/route.ts | RevadraWeb.SessionController.create | ⬜ |  |
| route | src/app/api/auth/login/verify/route.ts | SessionController.verify_mfa | ⬜ |  |
| route | src/app/api/auth/logout/route.ts | SessionController.delete | ⬜ |  |
| route | src/app/api/auth/oidc/callback/route.ts | RevadraWeb.OidcController.callback | ⬜ |  |
| route | src/app/api/auth/oidc/start/route.ts | OidcController.start | ⬜ |  |
| route | src/app/api/auth/passkey/options/route.ts | RevadraWeb.PasskeyController.login_options | ⬜ |  |
| route | src/app/api/auth/passkey/verify/route.ts | PasskeyController.login_verify | ⬜ |  |
| route | src/app/api/auth/server-passkey/options/route.ts | RevadraWeb.ServerPasskeyController.login_options | ⬜ |  |
| route | src/app/api/auth/server-passkey/verify/route.ts | ServerPasskeyController.login_verify | ⬜ |  |
| route | src/app/api/auth/server/login/route.ts | SessionController.create_server | ⬜ |  |
| route | src/app/api/auth/server/login/verify/route.ts | SessionController.verify_server_mfa | ⬜ |  |
| route | src/app/api/security/passkeys/delete/route.ts | SecurityLive.Index "delete_passkey" | ⬜ |  |
| route | src/app/api/security/passkeys/register/options/route.ts | PasskeyController.register_options | ⬜ |  |
| route | src/app/api/security/passkeys/register/verify/route.ts | PasskeyController.register_verify | ⬜ |  |
| route | src/app/api/security/password/route.ts | SecurityLive.Index "change_password" | ⬜ |  |
| route | src/app/api/security/sessions/route.ts | SecurityLive.Index "revoke_sessions" | ⬜ |  |
| route | src/app/api/security/totp/route.ts | SecurityLive.Index totp_start/confirm/disable | ⬜ |  |
| route | src/app/api/server/security/passkeys/delete/route.ts | ServerLive.Security "delete_passkey" | ⬜ |  |
| route | src/app/api/server/security/passkeys/register/options/route.ts | ServerPasskeyController.register_options | ⬜ |  |
| route | src/app/api/server/security/passkeys/register/verify/route.ts | ServerPasskeyController.register_verify | ⬜ |  |
| route | src/app/api/users/create/route.ts | UsersLive.Index "create" | ⬜ |  |
| route | src/app/api/users/telegram-link/route.ts | UsersLive.Index "telegram_link" | ⬜ |  |
| route | src/app/api/users/update/route.ts | UsersLive.Index "update" | ⬜ |  |
| lib | src/lib/access.ts | Revadra.Auth.Access + policy checks | ⬜ |  |
| lib | src/lib/api-tokens.ts | Revadra.Auth.ApiTokens + RevadraWeb.Plugs.ApiAuth | ⬜ |  |
| lib | src/lib/audit.ts | Revadra.Audit | ⬜ |  |
| lib | src/lib/auth.ts | Revadra.Auth.Session + RevadraWeb.UserAuth | ⬜ |  |
| lib | src/lib/ip-throttle-http.ts | RevadraWeb.ThrottleResponses | ⬜ |  |
| lib | src/lib/login-throttle.ts | Revadra.Auth.LoginThrottle + IpThrottle | ⬜ |  |
| lib | src/lib/oidc.ts | Revadra.Auth.OIDC | ⬜ |  |
| lib | src/lib/passkeys.ts | Revadra.Auth.Passkeys (wax_) | ⬜ |  |
| lib | src/lib/password-change.ts | Revadra.Auth.PasswordChange | ⬜ |  |
| lib | src/lib/passwords.ts | Revadra.Auth.Passwords | ⬜ |  |
| lib | src/lib/security-step-up.ts | Revadra.Auth.StepUp | ⬜ |  |
| lib | src/lib/server-passkeys.ts | Revadra.Auth.ServerPasskeys | ⬜ |  |
| lib | src/lib/session-revocation.ts | Revadra.Auth.SessionRevocation | ⬜ |  |
| lib | src/lib/totp.ts | Revadra.Auth.TOTP (NimbleTOTP) | ⬜ |  |
| table | users | Revadra.Accounts.User | 🟡 |  |
| table | user_app_access | Revadra.Accounts.UserAppAccess | 🟡 |  |
| table | audit_logs | Revadra.Accounts.AuditLog | 🟡 |  |
| table | oidc_settings | Revadra.Accounts.OidcSetting | 🟡 |  |
| table | oidc_states | Revadra.Accounts.OidcState | 🟡 |  |
| table | api_tokens | Revadra.Accounts.ApiToken | 🟡 |  |
| table | webauthn_credentials | Revadra.Accounts.WebauthnCredential | 🟡 |  |
| table | webauthn_challenges | Revadra.Accounts.WebauthnChallenge | 🟡 |  |
| table | oidc_identities | Revadra.Accounts.OidcIdentity | 🟡 |  |
| table | server_admins | Revadra.Control.ServerAdmin | 🟡 |  |
| table | login_directory | Revadra.Control.LoginDirectory | 🟡 |  |
| table | control_audit_log | Revadra.Control.ControlAuditLog | 🟡 |  |
| table | login_throttles | Revadra.Control.LoginThrottle | 🟡 |  |
| table | server_webauthn_credentials | Revadra.Control.ServerWebauthnCredential | 🟡 |  |
| table | server_webauthn_challenges | Revadra.Control.ServerWebauthnChallenge | 🟡 |  |
| table | mfa_totp_replay_guard | Revadra.Control.MfaTotpReplayGuard | 🟡 |  |
| table (lazy) | revoked_sessions | Revadra.Control.RevokedSession | 🟡 |  |
| table (lazy) | account_session_epoch | Revadra.Control.AccountSessionEpoch | 🟡 |  |
| table (lazy) | ip_throttles | Revadra.Control.IpThrottle | 🟡 |  |
| table (lazy) | security_step_up_windows | Revadra.Control.StepUpWindow | 🟡 |  |
| component | src/components/PasskeyLogin.tsx | hook PasskeyLogin | ⬜ |  |
| component | src/components/ServerPasskeyLogin.tsx | same hook, data-endpoint | ⬜ |  |
| component | src/components/PasskeyRegister.tsx | hook PasskeyRegister | ⬜ |  |
| component | src/components/StepUpFields.tsx | SecurityComponents.step_up_fields/1 | ⬜ |  |
<!-- end:Auth -->

### Reviews

<!-- section:Reviews – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/apps/page.tsx | RevadraWeb.AppsLive.Index | ⬜ |  |
| page | src/app/connections/page.tsx | RevadraWeb.ConnectionsLive.Index | ⬜ |  |
| page | src/app/page.tsx | RevadraWeb.DashboardLive | ⬜ |  |
| page | src/app/reviews/[id]/handoff/page.tsx | RevadraWeb.ReviewsLive.Handoff | ⬜ |  |
| page | src/app/reviews/[id]/journey/page.tsx | RevadraWeb.ReviewsLive.Journey | ⬜ |  |
| page | src/app/reviews/[id]/page.tsx | RevadraWeb.ReviewsLive.Show | ⬜ |  |
| page | src/app/reviews/[id]/quality-gate/page.tsx | RevadraWeb.ReviewsLive.QualityGate | ⬜ |  |
| page | src/app/reviews/[id]/similar/page.tsx | RevadraWeb.ReviewsLive.Similar | ⬜ |  |
| page | src/app/reviews/[id]/tools/page.tsx | RevadraWeb.ReviewsLive.Tools | ⬜ |  |
| page | src/app/reviews/inbox-zero/page.tsx | RevadraWeb.ReviewsLive.InboxZero | ⬜ |  |
| page | src/app/reviews/page.tsx | RevadraWeb.ReviewsLive.Index | ⬜ |  |
| page | src/app/reviews/views/page.tsx | RevadraWeb.ReviewsLive.SavedViews | ⬜ |  |
| page | src/app/templates/page.tsx | RevadraWeb.TemplatesLive.Index | ⬜ |  |
| route | src/app/api/apps/create-android/route.ts | AppsLive.Index "create_android" | ⬜ |  |
| route | src/app/api/apps/update/route.ts | AppsLive.Index "save_app" | ⬜ |  |
| route | src/app/api/connections/create/route.ts | ConnectionsLive.Index "create" (.p8 ≤64KB) | ⬜ |  |
| route | src/app/api/connections/delete/route.ts | ConnectionsLive.Index "delete" | ⬜ |  |
| route | src/app/api/connections/sync/route.ts | ConnectionsLive.Index "sync_apps" | ⬜ |  |
| route | src/app/api/connections/update/route.ts | ConnectionsLive.Index "update" | ⬜ |  |
| route | src/app/api/reviews/assign/route.ts | ReviewsLive.Show/Index "assign" | ⬜ |  |
| route | src/app/api/reviews/bulk/route.ts | ReviewsLive.Index "bulk" → Revadra.Reviews.Bulk | ⬜ |  |
| route | src/app/api/reviews/escalate/route.ts | ReviewsLive.Tools "escalate" | ⬜ |  |
| route | src/app/api/reviews/export/route.ts | RevadraWeb.ReviewExportController | ⬜ |  |
| route | src/app/api/reviews/handoff/attachment/[submissionId]/route.ts | RevadraWeb.HandoffAttachmentController | ⬜ |  |
| route | src/app/api/reviews/handoff/route.ts | ReviewsLive.Handoff "create_link" | ⬜ |  |
| route | src/app/api/reviews/inbox-zero/route.ts | ReviewsLive.InboxZero "decide" | ⬜ |  |
| route | src/app/api/reviews/integrations/route.ts | ReviewsLive.Tools translate_review/backtranslate_draft/support_ticket/spam_set | ⬜ |  |
| route | src/app/api/reviews/notes/route.ts | ReviewsLive.Show "add_note" | ⬜ |  |
| route | src/app/api/reviews/poll/route.ts | DashboardLive/OnboardingLive "poll_now" | ⬜ |  |
| route | src/app/api/reviews/templates/use/route.ts | ReviewsLive.Show "apply_template" | ⬜ |  |
| route | src/app/api/reviews/views/create/route.ts | ReviewsLive.SavedViews "save" | ⬜ |  |
| route | src/app/api/reviews/views/delete/route.ts | ReviewsLive.SavedViews "delete" | ⬜ |  |
| route | src/app/api/reviews/web/ai/route.ts | ReviewsLive.Show "ai_draft" (start_async) | ⬜ |  |
| route | src/app/api/reviews/web/draft/delete/route.ts | ReviewsLive.Show "delete_draft" | ⬜ |  |
| route | src/app/api/reviews/web/manual/route.ts | ReviewsLive.Show "save_manual_draft" | ⬜ |  |
| route | src/app/api/reviews/web/publish/route.ts | ReviewsLive.Show/QualityGate "publish" → Revadra.Reviews.Publisher | ⬜ |  |
| route | src/app/api/templates/create/route.ts | TemplatesLive.Index "create" | ⬜ |  |
| route | src/app/api/templates/update/route.ts | TemplatesLive.Index "update" | ⬜ |  |
| lib | src/lib/android-apps.ts | Revadra.Reviews.AndroidApps | ⬜ |  |
| lib | src/lib/appstore.ts | Revadra.Reviews.AppStore | ⬜ |  |
| lib | src/lib/detail-requests.ts | Revadra.Reviews.DetailRequests | ⬜ |  |
| lib | src/lib/google-play.ts | Revadra.Reviews.GooglePlay + token cache (ETS) | ⬜ |  |
| lib | src/lib/inbox-zero.ts | Revadra.Reviews.InboxZero | ⬜ |  |
| lib | src/lib/quality-gate.ts | Revadra.Reviews.QualityGate | ⬜ |  |
| lib | src/lib/release-notes.ts | Revadra.Reviews.ReleaseNotes | ⬜ |  |
| lib | src/lib/review-actions.ts | Revadra.Reviews.Actions | ⬜ |  |
| lib | src/lib/review-bulk.ts | Revadra.Reviews.Bulk | ⬜ |  |
| lib | src/lib/review-display.ts | Revadra.Reviews.Display + RevadraWeb.ReviewComponents | ⬜ |  |
| lib | src/lib/review-service.ts | Revadra.Reviews.Poller (poll, snoozes, pending refresh); Telegram bot part → Notifications | ⬜ |  |
| lib | src/lib/review-work-queue.ts | Revadra.Reviews.WorkQueue | ⬜ |  |
| lib | src/lib/saved-views.ts | Revadra.Reviews.SavedReviewView actions | ⬜ |  |
| lib | src/lib/store-links.ts | Revadra.Reviews.StoreLinks | ⬜ |  |
| lib | src/lib/templates.ts | Revadra.Reviews.Templates | ⬜ |  |
| table | app_store_connections | Revadra.Reviews.AppStoreConnection | 🟡 |  |
| table | google_play_connections | Revadra.Reviews.GooglePlayConnection | 🟡 |  |
| table | apps | Revadra.Reviews.App | 🟡 |  |
| table | reviews | Revadra.Reviews.Review | 🟡 |  |
| table | review_notes | Revadra.Reviews.ReviewNote | 🟡 |  |
| table | review_label_assignments | Revadra.Reviews.ReviewLabelAssignment | 🟡 |  |
| table | response_templates | Revadra.Reviews.ResponseTemplate | 🟡 |  |
| table | review_deliveries | Revadra.Reviews.ReviewDelivery | 🟡 |  |
| table | review_drafts | Revadra.Reviews.ReviewDraft | 🟡 |  |
| table | saved_review_views | Revadra.Reviews.SavedReviewView | 🟡 |  |
| table | review_revisions | Revadra.Reviews.ReviewRevision | 🟡 |  |
| table | quality_gate_results | Revadra.Reviews.QualityGateResult | 🟡 |  |
| table | release_notes | Revadra.Reviews.ReleaseNote | 🟡 |  |
| table | review_external_tickets | Revadra.Reviews.ReviewExternalTicket | 🟡 |  |
| table | inbox_actions | Revadra.Reviews.InboxAction | 🟡 |  |
| table | review_detail_requests | Revadra.Reviews.ReviewDetailRequest | 🟡 |  |
| table | review_publish_attempts | Revadra.Reviews.ReviewPublishAttempt | 🟡 |  |
| component | src/components/reviews/ReviewComposer.tsx | ReviewsLive.Show composer | ⬜ |  |
| component | src/components/reviews/ComposerLoadButton.tsx | JS.dispatch "composer:load" | ⬜ |  |
| component | src/components/ReviewAiDrafts.tsx | streams + PubSub in ReviewsLive.Show | ⬜ |  |
| component | src/components/ReviewBulkSelection.tsx | Index assigns (MapSet) | ⬜ |  |
| component | src/components/ReviewClickableRow.tsx | RowLink hook | ⬜ |  |
| component | src/components/InboxZeroKeys.tsx | InboxZeroKeys hook | ⬜ |  |
| component | src/components/MentionTextarea.tsx | MentionTextarea hook | ⬜ |  |
| component | src/components/ReviewWorkspaceHeader.tsx | ReviewComponents.workspace_header/1 | ⬜ |  |
| component | src/components/ReviewBits.tsx | ReviewComponents helpers | ⬜ |  |
| component | src/components/ConfirmSubmitButton.tsx | data-confirm | ⬜ |  |
| lib | src/lib/review-collaboration.ts | Revadra.Reviews.Collaboration | ⬜ |  |
| route | src/app/api/reviews/escalations/resolve/route.ts | ReviewsLive.Tools "resolve_escalation" | ⬜ |  |
| page | src/app/reviews/[id]/operations/page.tsx | RevadraWeb.ReviewsLive.Operations | ⬜ |  |
| route | src/app/api/reviews/labels/classify/route.ts | ReviewsLive.Tools "classify" | ⬜ |  |
| route | src/app/api/reviews/labels/set/route.ts | ReviewsLive.Tools "set_label" | ⬜ |  |
| route | src/app/api/reviews/operations/route.ts | ReviewsLive.Operations events | ⬜ |  |
| lib | src/lib/dashboard.ts | Revadra.Reviews.Dashboard | ⬜ |  |
| page | src/app/settings/google-play/page.tsx | RevadraWeb.SettingsLive.GooglePlay | ⬜ |  |
| route | src/app/api/offline/sync/route.ts | RevadraWeb.OfflineSyncController | ⬜ |  |
| lib | src/lib/offline-queue-client.ts | assets/js/hooks/offline_queue.js | ⬜ |  |
| component | OfflineReviewComposer.tsx + offline queue | hook OfflineComposer | ⬜ |  |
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
<!-- end:Notifications -->

### AI

<!-- section:AI – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/openai/page.tsx | RevadraWeb.IntelligenceLive.AiSettings | ⬜ |  |
| route | src/app/api/labels/create/route.ts | TemplatesLive.Index "label_create" | ⬜ |  |
| route | src/app/api/labels/update/route.ts | TemplatesLive.Index "label_update" | ⬜ |  |
| route | src/app/api/openai/save/route.ts | AiSettings "save_openai" (+OnboardingLive) | ⬜ |  |
| lib | src/lib/ai-budget.ts | Revadra.AI.Budget | ⬜ |  |
| lib | src/lib/ai-privacy.ts | Revadra.AI.Privacy | ⬜ |  |
| lib | src/lib/ai-usage.ts | Revadra.AI.Usage | ⬜ |  |
| lib | src/lib/brand-rules.ts | Revadra.Intelligence.BrandRules | ⬜ |  |
| lib | src/lib/draft-explanations.ts | Revadra.Intelligence.DraftExplanations | ⬜ |  |
| lib | src/lib/openai-models.ts | Revadra.AI.Models | ⬜ |  |
| lib | src/lib/openai.ts | Revadra.AI.OpenAI + Revadra.AI.Drafts | ⬜ |  |
| lib | src/lib/response-memory.ts | Revadra.AI.ResponseMemory | ⬜ |  |
| lib | src/lib/review-enrichment.ts | Revadra.AI.Enrichment | ⬜ |  |
| lib | src/lib/review-labels.ts | Revadra.Intelligence.Classification | ⬜ |  |
| lib | src/lib/style-learning.ts | Revadra.Intelligence.StyleLearning | ⬜ |  |
| lib | src/lib/voc-context.ts | Revadra.AI.VocContext | ⬜ |  |
| table | openai_settings | Revadra.Intelligence.OpenaiSetting | 🟡 |  |
| table | review_labels | Revadra.Intelligence.ReviewLabel | 🟡 |  |
| table | response_style_suggestions | Revadra.Intelligence.ResponseStyleSuggestion | 🟡 |  |
| table | ai_privacy_settings | Revadra.Intelligence.AiPrivacySetting | 🟡 |  |
| table | ai_usage | Revadra.Intelligence.AiUsage | 🟡 |  |
| table | ai_model_prices | Revadra.Intelligence.AiModelPrice | 🟡 |  |
| table | review_translations | Revadra.Intelligence.ReviewTranslation | 🟡 |  |
| table | brand_rules | Revadra.Intelligence.BrandRule | 🟡 |  |
| table | ai_draft_explanations | Revadra.Intelligence.AiDraftExplanation | 🟡 |  |
| table | review_classification_state | Revadra.Intelligence.ReviewClassificationState | 🟡 |  |
<!-- end:AI -->

### Intelligence

<!-- section:Intelligence – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| lib | src/lib/abuse-detection.ts | Revadra.Intelligence.AbuseDetection | ⬜ |  |
| table | abuse_signals | Revadra.Intelligence.AbuseSignal | 🟡 |  |
| page | src/app/intelligence/advanced/page.tsx | redirect (TAB_TARGETS map) | ⬜ |  |
| page | src/app/intelligence/automation/page.tsx | RevadraWeb.IntelligenceLive.Automation | ⬜ |  |
| page | src/app/intelligence/incidents/[id]/page.tsx | RevadraWeb.IntelligenceLive.IncidentShow | ⬜ |  |
| page | src/app/intelligence/page.tsx | RevadraWeb.IntelligenceLive.Index | ⬜ |  |
| page | src/app/operations/page.tsx | redirect → /intelligence?tab=status | ⬜ |  |
| page | src/app/platform/page.tsx | redirect → /settings | ⬜ |  |
| page | src/app/feedback/page.tsx | RevadraWeb.FeedbackLive.Index | ⬜ |  |
| route | src/app/api/intelligence/advanced/route.ts | events in IntelligenceLive.* / FeedbackLive | ⬜ |  |
| route | src/app/api/intelligence/automation/route.ts | IntelligenceLive.Automation / FeedbackLive events | ⬜ |  |
| route | src/app/api/intelligence/route.ts | IntelligenceLive.Index / IncidentShow events | ⬜ |  |
| route | src/app/api/operations/route.ts | brand_* in AiSettings; backup/telemetry/status/issue → Server | ⬜ |  |
| route | src/app/api/platform/route.ts | privacy_save/ai_price_save/style_decide in AiSettings; insights_run in Analytics; rest (Google, OIDC, tokens, webhooks, support, approvals) → Server/Auth/Notifications pages | ⬜ |  |
| route | src/app/api/feedback/route.ts | FeedbackLive.Index events | ⬜ |  |
| lib | src/lib/analytics.ts | Revadra.Intelligence.Analytics | ⬜ |  |
| lib | src/lib/intel-i18n.ts | RevadraWeb.IntelI18n | ⬜ |  |
| lib | src/lib/product-intelligence.ts | Revadra.Intelligence.ProductIntelligence | ⬜ |  |
| lib | src/lib/severity-triage.ts | Revadra.Intelligence.SeveritySla | ⬜ |  |
| lib | src/lib/text-stopwords.ts | Revadra.Intelligence.Stopwords | ⬜ |  |
| lib | src/lib/voc-management.ts | Revadra.Intelligence.VocManagement | ⬜ |  |
| lib | src/lib/feedback-automation.ts | (barrel) | ⬜ |  |
| lib | src/lib/feedback-hub.ts | Revadra.Intelligence.FeedbackHub | ⬜ |  |
| lib | src/lib/feedback/feature-requests.ts | Revadra.Intelligence.FeatureRequests | ⬜ |  |
| lib | src/lib/feedback/followups.ts | Revadra.Intelligence.Followups | ⬜ |  |
| lib | src/lib/feedback/rating-uplift.ts | Revadra.Intelligence.RatingUplift | ⬜ |  |
| lib | src/lib/feedback/triage.ts | Revadra.Intelligence.Triage | ⬜ |  |
| table | known_issues | Revadra.Intelligence.KnownIssue | 🟡 |  |
| table | incidents | Revadra.Intelligence.Incident | 🟡 |  |
| table | incident_reviews | Revadra.Intelligence.IncidentReview | 🟡 |  |
| table | triage_rules | Revadra.Intelligence.TriageRule | 🟡 |  |
| table | triage_rule_applications | Revadra.Intelligence.TriageRuleApplication | 🟡 |  |
| table | review_triage_state | Revadra.Intelligence.ReviewTriageState | 🟡 |  |
| table | feature_requests | Revadra.Intelligence.FeatureRequest | 🟡 |  |
| table | feature_request_reviews | Revadra.Intelligence.FeatureRequestReview | 🟡 |  |
| table | known_issue_reviews | Revadra.Intelligence.KnownIssueReview | 🟡 |  |
| table | followup_campaigns | Revadra.Intelligence.FollowupCampaign | 🟡 |  |
| table | followup_campaign_reviews | Revadra.Intelligence.FollowupCampaignReview | 🟡 |  |
| table | release_watchlists | Revadra.Intelligence.ReleaseWatchlist | 🟡 |  |
| table | outage_modes | Revadra.Intelligence.OutageMode | 🟡 |  |
| table | competitor_apps | Revadra.Intelligence.CompetitorApp | 🟡 |  |
| table | competitor_reviews | Revadra.Intelligence.CompetitorReview | 🟡 |  |
| table | feature_roadmap_links | Revadra.Intelligence.FeatureRoadmapLink | 🟡 |  |
| table | evidence_packs | Revadra.Intelligence.EvidencePack | 🟡 |  |
| table | product_decisions | Revadra.Intelligence.ProductDecision | 🟡 |  |
| table | known_issue_app_links | Revadra.Intelligence.KnownIssueAppLink | 🟡 |  |
| table | feedback_sources | Revadra.Intelligence.FeedbackSource | 🟡 |  |
| table | feedback_items | Revadra.Intelligence.FeedbackItem | 🟡 |  |
| table | feedback_links | Revadra.Intelligence.FeedbackLink | 🟡 |  |
| table | policy_guardrails | Revadra.Intelligence.PolicyGuardrail | 🟡 |  |
| table | app_metadata_expectations | Revadra.Intelligence.AppMetadataExpectation | 🟡 |  |
| component | src/components/intelligence/IncidentsTab.tsx | IntelligenceComponents.incidents_tab/1 | ⬜ |  |
| component | src/components/intelligence/ReleasesTab.tsx | IntelligenceComponents.releases_tab/1 | ⬜ |  |
| component | src/components/intelligence/SignalsTab.tsx | IntelligenceComponents.signals_tab/1 | ⬜ |  |
| component | src/components/intelligence/StatusTab.tsx | IntelligenceComponents.status_tab/1 | ⬜ |  |
| component | src/components/intelligence/shared.tsx | IntelligenceComponents.decision_form/1 | ⬜ |  |
| component | src/components/insights/event-labels.ts | RevadraWeb.AuditLabels | ⬜ |  |
| component | src/components/automation/DetectionSections.tsx | AutomationComponents.detection/1 | ⬜ |  |
| component | src/components/automation/ApprovalRules.tsx | AutomationComponents.approval_rules/1 | ⬜ |  |
| component | src/components/feedback/FeatureRequests.tsx | FeedbackComponents.feature_requests/1 | ⬜ |  |
| component | src/components/feedback/FeedbackInbox.tsx | FeedbackComponents.inbox/1 | ⬜ |  |
<!-- end:Intelligence -->

### Insights

<!-- section:Insights – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| table | response_audits | Revadra.Intelligence.ResponseAudit | 🟡 |  |
| page | src/app/analytics/page.tsx | RevadraWeb.IntelligenceLive.Analytics | ⬜ |  |
| page | src/app/insights/page.tsx | redirect → /analytics?tab=reports | ⬜ |  |
| page | src/app/intelligence/analyst/page.tsx | RevadraWeb.IntelligenceLive.Analyst | ⬜ |  |
| route | src/app/api/intelligence/analyst/route.ts | IntelligenceLive.Analyst events | ⬜ |  |
| lib | src/lib/advanced-intelligence.ts | Revadra.Intelligence.Advanced | ⬜ |  |
| lib | src/lib/insight-engine.ts | Revadra.Intelligence.InsightEngine | ⬜ |  |
| lib | src/lib/knowledge-graph.ts | Revadra.Intelligence.KnowledgeGraph | ⬜ |  |
| lib | src/lib/predictive-intelligence.ts | Revadra.Intelligence.Predictive | ⬜ |  |
| lib | src/lib/product-analyst.ts | Revadra.Intelligence.ProductAnalyst | ⬜ |  |
| lib | src/lib/v7-governance.ts | Revadra.Intelligence.Governance | ⬜ |  |
| table | insight_reports | Revadra.Intelligence.InsightReport | 🟡 |  |
| table | review_insights | Revadra.Intelligence.ReviewInsight | 🟡 |  |
| table | incident_intelligence | Revadra.Intelligence.IncidentIntelligence | 🟡 |  |
| table | phrase_trends | Revadra.Intelligence.PhraseTrend | 🟡 |  |
| table | release_evidence | Revadra.Intelligence.ReleaseEvidence | 🟡 |  |
| table | draft_quality_scores | Revadra.Intelligence.DraftQualityScore | 🟡 |  |
| table | cross_app_signals | Revadra.Intelligence.CrossAppSignal | 🟡 |  |
| table | knowledge_nodes | Revadra.Intelligence.KnowledgeNode | 🟡 |  |
| table | knowledge_edges | Revadra.Intelligence.KnowledgeEdge | 🟡 |  |
| table | knowledge_facts | Revadra.Intelligence.KnowledgeFact | 🟡 |  |
| table | review_v7_insights | Revadra.Intelligence.ReviewV7Insight | 🟡 |  |
| table | investigation_briefs | Revadra.Intelligence.InvestigationBrief | 🟡 |  |
| table | release_risk_scores | Revadra.Intelligence.ReleaseRiskScore | 🟡 |  |
| table | draft_intelligence | Revadra.Intelligence.DraftIntelligence | 🟡 |  |
| table | simulation_runs | Revadra.Intelligence.SimulationRun | 🟡 |  |
| table | executive_briefs | Revadra.Intelligence.ExecutiveBrief | 🟡 |  |
| table | board_packs | Revadra.Intelligence.BoardPack | 🟡 |  |
| table | feature_adoption_snapshots | Revadra.Intelligence.FeatureAdoptionSnapshot | 🟡 |  |
| table | app_health_scores | Revadra.Intelligence.AppHealthScore | 🟡 |  |
| component | src/components/insights/AnalyticsOverview.tsx | AnalyticsComponents.overview/1 | ⬜ |  |
| component | src/components/insights/AnalyticsReports.tsx | AnalyticsComponents.reports/1 | ⬜ |  |
| component | src/components/insights/Charts.tsx | RevadraWeb.ChartComponents | ⬜ |  |
| component | src/components/insights/LegacyHashRedirect.tsx | hook | ⬜ |  |
<!-- end:Insights -->

### Settings

<!-- section:Settings – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| route | src/app/api/debug/telegram/route.ts | RevadraWeb.DebugLive "telegram_test" | ⬜ |  |
| page | src/app/onboarding/page.tsx | RevadraWeb.OnboardingLive | ⬜ |  |
| route | src/app/api/debug/openai/route.ts | SettingsLive.Debug "openai_test" | ⬜ |  |
| route | src/app/api/onboarding/route.ts | OnboardingLive events | ⬜ |  |
| lib | src/lib/http-feedback.ts | RevadraWeb.Feedback (friendly_error) | ⬜ |  |
| lib | src/lib/onboarding.ts | Revadra.Onboarding | ⬜ |  |
| table | onboarding_flags | Revadra.Settings.OnboardingFlag | 🟡 |  |
| page | src/app/debug/page.tsx | RevadraWeb.SettingsLive.Debug | ⬜ |  |
| page | src/app/github/page.tsx | RevadraWeb.SettingsLive.Github | ⬜ |  |
| page | src/app/runtime/page.tsx | RevadraWeb.ServerLive.Runtime | ⬜ |  |
| page | src/app/server/tenants/page.tsx | RevadraWeb.ServerLive.Tenants | ⬜ |  |
| page | src/app/settings/backups/page.tsx | RevadraWeb.SettingsLive.Backups | ⬜ |  |
| page | src/app/settings/page.tsx | RevadraWeb.SettingsLive.Index | ⬜ |  |
| page | src/app/settings/support/page.tsx | RevadraWeb.SettingsLive.Support | ⬜ |  |
| page | src/app/setup/page.tsx | RevadraWeb.SetupLive | ⬜ |  |
| route | src/app/api/backup/database/route.ts | RevadraWeb.BackupController :download | ⬜ |  |
| route | src/app/api/debug/appstore/route.ts | SettingsLive.Debug "test_appstore" | ⬜ |  |
| route | src/app/api/debug/poll/route.ts | SettingsLive.Debug "poll_now" | ⬜ |  |
| route | src/app/api/debug/transcription/route.ts | SettingsLive.Debug upload "transcribe" | ⬜ |  |
| route | src/app/api/github-app/manifest/callback/route.ts | RevadraWeb.GithubAppController :callback | ⬜ |  |
| route | src/app/api/github-app/register/route.ts | RevadraWeb.GithubAppController :register | ⬜ |  |
| route | src/app/api/github-app/remove/route.ts | SettingsLive.Github "remove" | ⬜ |  |
| route | src/app/api/github-app/test/route.ts | SettingsLive.Github "test_repo" | ⬜ |  |
| route | src/app/api/runtime/route.ts | ServerLive.Runtime "save" | ⬜ |  |
| route | src/app/api/server/recovery/export/route.ts | RevadraWeb.ServerRecoveryController :export | ⬜ |  |
| route | src/app/api/server/tenants/create/route.ts | ServerLive.Tenants "create" | ⬜ |  |
| route | src/app/api/server/tenants/toggle/route.ts | ServerLive.Tenants "toggle" | ⬜ |  |
| route | src/app/api/setup/route.ts | SetupLive + SessionController | ⬜ |  |
| lib | src/lib/backup-format.ts | RRBK3/RRSRK3 nicht übernommen (keine Kompatibilität nötig, Nutzer 2026-10-31); eigenes Format im Settings-Bereich | ✅ |  |
| lib | src/lib/config-status.ts | Revadra.ConfigStatus | ⬜ |  |
| lib | src/lib/control-db.ts | Revadra.Control domain | ⬜ |  |
| lib | src/lib/extension-automation.ts | Revadra.Workers.ExtensionAutomation | ⬜ |  |
| lib | src/lib/external-backup.ts | Revadra.Backup.External | ⬜ |  |
| lib | src/lib/github-app.ts | Revadra.GithubApp + Settings.GithubAppConfig | ⬜ |  |
| lib | src/lib/issue-sync.ts | Revadra.IssueSync | ⬜ |  |
| lib | src/lib/release-gates.ts | Revadra.ReleaseGates | ⬜ |  |
| lib | src/lib/restore-drill.ts | Revadra.Backup.RestoreDrill | ⬜ |  |
| lib | src/lib/runtime-config.ts | Revadra.RuntimeConfig | ⬜ |  |
| lib | src/lib/server-recovery.ts | Revadra.Backup.ServerRecovery | ⬜ |  |
| lib | src/lib/service-status.ts | Revadra.ServiceStatus | ⬜ |  |
| lib | src/lib/support-tickets.ts | Revadra.SupportTickets | ⬜ |  |
| table | schema_version | obsolete | ✅ |  |
| table | support_integrations | Revadra.Settings.SupportIntegration | 🟡 |  |
| table | restore_drills | Revadra.Settings.RestoreDrill | 🟡 |  |
| table | external_backup_settings | Revadra.Settings.ExternalBackupSetting | 🟡 |  |
| table | issue_integrations | Revadra.Settings.IssueIntegration | 🟡 |  |
| table | issue_links | Revadra.Settings.IssueLink | 🟡 |  |
| table | release_gates | Revadra.Settings.ReleaseGate | 🟡 |  |
| table | service_status_integrations | Revadra.Settings.ServiceStatusIntegration | 🟡 |  |
| table | service_status_events | Revadra.Settings.ServiceStatusEvent | 🟡 |  |
| table | tenants | Revadra.Control.Tenant | 🟡 |  |
| table (lazy) | github_app_config (github-app.ts) | Revadra.Settings.GithubAppConfig | 🟡 |  |
| component | src/components/BackupButton.tsx | backup button + hook | ⬜ |  |
| component | src/components/TranscriptionDebugForm.tsx | SettingsLive.Debug | ⬜ |  |
| component | src/components/onboarding/CopyButton.tsx | CopyButton hook | ⬜ |  |
| component | src/components/onboarding/HashFocus.tsx | HashFocus hook | ⬜ |  |
| component | src/components/onboarding/FocusTargetLink.tsx | FocusTargetLink hook | ⬜ |  |
| component | src/components/onboarding/SetupCard.tsx | Onboarding components | ⬜ |  |
| component | src/components/onboarding/WelcomeCard.tsx | Onboarding components | ⬜ |  |
| component | src/components/onboarding/copy.ts | RevadraWeb.OnboardingCopy | ⬜ |  |
| component | src/app/settings/_components/LegacyPlatformHash.tsx | hook | ⬜ |  |
| component | src/app/settings/_components/labels.ts | RevadraWeb.SettingsLabels | ⬜ |  |
<!-- end:Settings -->

### Public

<!-- section:Public – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| page | src/app/help/[tenant]/[token]/page.tsx | RevadraWeb.PublicLive.Handoff (`/help/:tenant/:token`) | ⬜ |  |
| route | src/app/api/live/route.ts | RevadraWeb.LiveRevisionController | ⬜ |  |
| route | src/app/api/mcp/route.ts | RevadraWeb.MCPController | ⬜ |  |
| route | src/app/api/public/handoff/[tenant]/[token]/route.ts | RevadraWeb.Public.HandoffController :submit | ⬜ |  |
| route | src/app/api/telemetry/ingest/[tenant]/[integrationId]/route.ts | RevadraWeb.TelemetryIngestController | ⬜ |  |
| route | src/app/api/v1/analytics/route.ts | RevadraWeb.API.V1.AnalyticsController | ⬜ |  |
| route | src/app/api/v1/incidents/route.ts | RevadraWeb.API.V1.IncidentsController | ⬜ |  |
| route | src/app/api/v1/reviews/[id]/notes/route.ts | RevadraWeb.API.V1.NotesController | ⬜ |  |
| route | src/app/api/v1/reviews/[id]/responses/route.ts | RevadraWeb.API.V1.ResponsesController | ⬜ |  |
| route | src/app/api/v1/reviews/route.ts | RevadraWeb.API.V1.ReviewsController | ⬜ |  |
| route | src/app/share/evidence/[tenant]/[token]/route.ts (+ [tenant]/route.ts → 404) | RevadraWeb.Public.EvidenceShareController | ⬜ |  |
| lib | src/lib/evidence-sharing.ts | Revadra.Public.EvidenceSharing | ⬜ |  |
| lib | src/lib/public-rate-limit.ts | Revadra.Public.RateLimit (+ PublicRateLimit resource) | ⬜ |  |
| lib | src/lib/public-url.ts | RevadraWeb.PublicURL | ⬜ |  |
| lib | src/lib/support-handoff.ts | Revadra.Public.SupportHandoffs | ⬜ |  |
| lib | src/lib/telemetry.ts | Revadra.Public.Telemetry | ⬜ |  |
| table | evidence_share_links | Revadra.Public.EvidenceShareLink | 🟡 |  |
| table | support_handoffs | Revadra.Public.SupportHandoff | 🟡 |  |
| table | support_handoff_submissions | Revadra.Public.SupportHandoffSubmission | 🟡 |  |
| table | telemetry_integrations | Revadra.Public.TelemetryIntegration | 🟡 |  |
| table | telemetry_signals | Revadra.Public.TelemetrySignal | 🟡 |  |
| table | review_telemetry_correlations | Revadra.Public.ReviewTelemetryCorrelation | 🟡 |  |
| component | public/sw.js | priv/static/sw.js | ⬜ |  |
| component | public/offline.js + offline.html | priv/static | ⬜ |  |
| component | LiveActions.tsx | PubSub + hook | ⬜ |  |
<!-- end:Public -->

### Integration

<!-- section:Integration – nur der zuständige Bereich bearbeitet diesen Abschnitt -->

| Art | TS-Quelle | Elixir-Ziel | Status | Tests |
|---|---|---|---|---|
| worker | reconcileTenants | Revadra.Workers.TenantReconciler (GenServer) | ⬜ |  |
| worker | tenantStillEnabled guard | check in every job perform/1 | ⬜ |  |
| worker | runDelivery | Revadra.Workers.Delivery (per tenant, 15s) | ⬜ |  |
| worker | delivery: new review / SLA / draft-ready notifications | Delivery step 1 | ⬜ |  |
| worker | delivery: processWebhookEventBridge | Delivery step 2 | ⬜ |  |
| worker | delivery: emails, push, telegram notifications | Delivery step 3 | ⬜ |  |
| worker | delivery: processDailyDigests | Delivery step 4 | ⬜ |  |
| worker | delivery: processWebhookDeliveries(25) | Delivery step 5 (last) | ⬜ |  |
| worker | runProcessing | Revadra.Workers.Processing (per tenant, 60s) | ⬜ |  |
| worker | pollAllReviews + pollAllGooglePlayReviews + mapReviewVersions | Revadra.Workers.StorePoll | ⬜ |  |
| worker | syncAllReleaseNotes | Revadra.Workers.ReleaseNotesSync | ⬜ |  |
| worker | processReviewEnrichment(8), processAutomaticReviewClassifications | Processing steps | ⬜ |  |
| worker | applyTriageRules, detectProductIncidents, detectFeatureRequests, processTrendAlerts | Processing steps | ⬜ |  |
| worker | syncGithubIssueStates, syncFeatureRequestGithubStates | Processing steps | ⬜ |  |
| worker | processFollowupCampaigns(5), processDraftBacktranslations(5) | Processing steps | ⬜ |  |
| worker | syncSupportTickets(20) → runExtensionAutomation | SupportTicketSync + ExtensionAutomation | ⬜ |  |
| worker | processStyleLearning(40) | StyleLearning | ⬜ |  |
| worker | runAdvancedIntelligence + applySeveritySla | AdvancedIntelligence | ⬜ |  |
| worker | runScheduledInsights + runV7Governance | InsightRun | ⬜ |  |
| worker | pollAllCompetitors + pollAllFeedbackSources | ExternalFeedbackPoll | ⬜ |  |
| worker | processCollaborationNotifications(20) | CollaborationNotify | ⬜ |  |
| worker | runScheduledRestoreDrill | RestoreCheck | ⬜ |  |
| worker | ensureTelegramLoops | Revadra.Telegram.BotSupervisor | ⬜ |  |
| worker | runTelegramLoop | Revadra.Telegram.Poller | ⬜ |  |
<!-- end:Integration -->
