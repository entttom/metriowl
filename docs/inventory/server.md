# Inventory: Server & Settings (Phase 0)

Product name today is **ReviewRelay**; "reviewrelay" remains in crypto derivation strings, payload format names and legacy env/file names (must not change).

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/debug/page.tsx | ReviewRelayWeb.SettingsLive.Debug | Tenant admin; config warnings, DB status, poll, tests (appstore/openai/telegram/email/poll/transcription/release_sync/insights_run). |
| page | src/app/github/page.tsx | ReviewRelayWeb.SettingsLive.Github | GithubAppConfig, install URL; events test_repo, remove; register link → controller. |
| page | src/app/runtime/page.tsx | ReviewRelayWeb.ServerLive.Runtime | Server admin; poll interval + secret source facts. |
| page | src/app/server/tenants/page.tsx | ReviewRelayWeb.ServerLive.Tenants | List, create, toggle; 24h hand-off panel (?created=), welcome checklist, passkey nudge. |
| page | src/app/settings/backups/page.tsx | ReviewRelayWeb.SettingsLive.Backups | Download (BackupButton), external backup form, drills; inline step-up. |
| page | src/app/settings/google-play/page.tsx | ReviewRelayWeb.SettingsLive.GooglePlay | Store connections (Reviews data); google_connection_save/delete, google_app_save, google_test. |
| page | src/app/settings/page.tsx | ReviewRelayWeb.SettingsLive.Index | Hub from SettingsNav, status pills, onboarding summary. |
| page | src/app/settings/support/page.tsx | ReviewRelayWeb.SettingsLive.Support | Support/issue/telemetry/status integrations. |
| page | src/app/setup/page.tsx | ReviewRelayWeb.SetupLive | First-run wizard; redirect to /server/login when an admin exists. |
| route | src/app/api/backup/database/route.ts | ReviewRelayWeb.BackupController :download | Admin + step-up; now encrypted tenant schema dump; audit backup.database_downloaded. |
| route | src/app/api/debug/appstore/route.ts | SettingsLive.Debug "test_appstore" | audit debug.appstore_test_completed. |
| route | src/app/api/debug/poll/route.ts | SettingsLive.Debug "poll_now" | audit debug.review_poll_completed. |
| route | src/app/api/debug/transcription/route.ts | SettingsLive.Debug upload "transcribe" | 25MB audio → OpenAI transcription. |
| route | src/app/api/github-app/manifest/callback/route.ts | ReviewRelayWeb.GithubAppController :callback | verify signed state, manifest conversion, save, 303 install URL. |
| route | src/app/api/github-app/register/route.ts | ReviewRelayWeb.GithubAppController :register | auto-submit manifest form with own nonce CSP; refused if configured. |
| route | src/app/api/github-app/remove/route.ts | SettingsLive.Github "remove" | audit github_app.disconnected. |
| route | src/app/api/github-app/test/route.ts | SettingsLive.Github "test_repo" | verify repo via installation token. |
| route | src/app/api/runtime/route.ts | ServerLive.Runtime "save" | pollIntervalSeconds 60..86400; control audit runtime.settings_updated. |
| route | src/app/api/server/recovery/export/route.ts | ReviewRelayWeb.ServerRecoveryController :export | server step-up, passphrase ≥16, recovery kit download. |
| route | src/app/api/server/tenants/create/route.ts | ServerLive.Tenants "create" | slug/admin validation; schema + seed + admin + login_directory; compensate on failure. |
| route | src/app/api/server/tenants/toggle/route.ts | ServerLive.Tenants "toggle" | flip enabled; evict caches; OIDC domain cache; audit tenant.enabled/disabled. |
| route | src/app/api/setup/route.ts | SetupLive + SessionController | atomic server admin bootstrap; cookie via controller. |
| lib | src/lib/action-response.ts | obsolete | LiveView events + flash. |
| lib | src/lib/async-lock.ts | ReviewRelay.KeyLock (pg_advisory_xact_lock) | serialize throttle checks; sorted keys. |
| lib | src/lib/backup-format.ts | ReviewRelay.Backup.Format | RRBK3/RRSRK3 (+2) seal/open; scrypt + AES-GCM. |
| lib | src/lib/config-status.ts | ReviewRelay.ConfigStatus | warnings: poll interval, secrets, SMTP/push/telegram mismatches. |
| lib | src/lib/control-db.ts | ReviewRelay.Control domain | Tenant, ServerAdmin, LoginDirectory, ControlAuditLog, throttles, server webauthn; email digest HMAC. |
| lib | src/lib/crypto.ts | ReviewRelay.Crypto | v2t/v2c, byte-compatible. |
| lib | src/lib/data-dir.ts | ReviewRelay.Env / DataDir | REVIEWRELAY_* then REVIEWRELAY_*; file fallbacks. |
| lib | src/lib/db.ts | obsolete | Repo + Ash tenant. |
| lib | src/lib/db/busy-retry.ts | obsolete | SQLite only. |
| lib | src/lib/db/connection.ts | obsolete → ReviewRelay.Tenancy | only enabled tenants. |
| lib | src/lib/db/integrity.ts | ReviewRelay.DBCheck | pending tenant migrations. |
| lib | src/lib/db/performance-indexes.ts | obsolete → tenant migration indexes | |
| lib | src/lib/db/schema-v1.ts | obsolete → Ash resources + tenant migrations | |
| lib | src/lib/db/seed.ts | ReviewRelay.Tenancy.Seeds | default labels + AI model prices on tenant create. |
| lib | src/lib/db/triggers.ts | tenant migration triggers | edit_version, draft version/source, incident reopen. |
| lib | src/lib/extension-automation.ts | ReviewRelay.Workers.ExtensionAutomation | telemetry/issues 15m, abuse/gates/status 10m, backup 1h, restore test 6h. |
| lib | src/lib/external-backup.ts | ReviewRelay.Backup.External | WebDAV/S3 (SigV4); daily/weekly/monthly names; 23h due rule. |
| lib | src/lib/external-http.ts | ReviewRelay.ExternalHTTP | SSRF guard, DNS pinning, same-origin redirects, timeouts, bounded reads, vendor_fetch. |
| lib | src/lib/flash.ts | obsolete | Phoenix flash. |
| lib | src/lib/format.ts | ReviewRelayWeb.Format | de-AT / en-US date/datetime/relative/duration/number; nil → —. |
| lib | src/lib/github-app.ts | ReviewRelay.GithubApp + Settings.GithubAppConfig | manifest state HMAC, RS256 JWT, installation tokens, PAT fallback. |
| lib | src/lib/i18n.ts | Gettext + ReviewRelayWeb.Plugs.Locale | cookie reviewrelay_locale, default de. |
| lib | src/lib/issue-sync.ts | ReviewRelay.IssueSync | GitHub/Jira/Linear create; 15-min state sync with backoff. |
| lib | src/lib/release-gates.ts | ReviewRelay.ReleaseGates | 7-day per-version score, thresholds, ack baseline +10. |
| lib | src/lib/restore-drill.ts | ReviewRelay.Backup.RestoreDrill | snapshot verification (restore into scratch schema). |
| lib | src/lib/runtime-config.ts | ReviewRelay.RuntimeConfig | pollIntervalSeconds only (default 300, 60..86400). |
| lib | src/lib/runtime-secrets.ts | ReviewRelay.RuntimeSecrets | env else generated files (0600, atomic). |
| lib | src/lib/schema.ts | obsolete | |
| lib | src/lib/server-recovery.ts | ReviewRelay.Backup.ServerRecovery | control snapshot + master key + fingerprint. |
| lib | src/lib/service-status.ts | ReviewRelay.ServiceStatus | generic/statuspage/apple/google parsing; upsert events, auto-resolve. |
| lib | src/lib/settings-nav.ts | ReviewRelayWeb.SettingsNav | 7 groups. |
| lib | src/lib/support-tickets.ts | ReviewRelay.SupportTickets | encrypted endpoint/token/status template; sync; delete blocked when tickets exist. |
| lib | src/lib/tenant-context.ts | obsolete → Ash tenant + on_mount | Oban args carry tenant_id. |
| lib | src/lib/tenant-extensions.ts | obsolete → tenant migrations | |
| table | schema_version | obsolete | schema_migrations. |
| table | support_integrations | ReviewRelay.Settings.SupportIntegration | encrypted fields. |
| table | restore_drills | ReviewRelay.Settings.RestoreDrill | running/passed/failed. |
| table | external_backup_settings | ReviewRelay.Settings.ExternalBackupSetting | singleton; webdav/s3. |
| table | issue_integrations | ReviewRelay.Settings.IssueIntegration | github/jira/linear. |
| table | issue_links | ReviewRelay.Settings.IssueLink | unique (integration_id, external_id). |
| table | release_gates | ReviewRelay.Settings.ReleaseGate | unique (app_id, app_version). |
| table | service_status_integrations | ReviewRelay.Settings.ServiceStatusIntegration | |
| table | service_status_events | ReviewRelay.Settings.ServiceStatusEvent | unique (integration_id, external_id). |
| table | control_schema_version | obsolete | |
| table | tenants | ReviewRelay.Control.Tenant | schema `tenant_<id with _>`. No delete anywhere. |
| table (lazy) | github_app_config (github-app.ts) | ReviewRelay.Settings.GithubAppConfig | singleton, created lazily in TS. |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | src/components/BackupButton.tsx | backup button + hook | 403 stepUpRequired → reveal fields, retry. |
| component | src/components/ServerNav.tsx | Layouts server nav | Tenants, Runtime, Security; theme cookie reviewrelay_theme. |
| component | src/components/TranscriptionDebugForm.tsx | SettingsLive.Debug | |
| component | src/components/onboarding/CopyButton.tsx | CopyButton hook | |
| component | src/components/onboarding/HashFocus.tsx | HashFocus hook | |
| component | src/components/onboarding/FocusTargetLink.tsx | FocusTargetLink hook | |
| component | src/components/onboarding/SetupCard.tsx | Onboarding components | |
| component | src/components/onboarding/WelcomeCard.tsx | Onboarding components | dismiss → event. |
| component | src/components/onboarding/copy.ts | ReviewRelayWeb.OnboardingCopy | |
| component | src/app/settings/_components/ui.tsx | ReviewRelayWeb.SettingsComponents | SecretField: blank keeps, clear removes. |
| component | src/app/settings/_components/SettingsSubnav.tsx | SettingsComponents.subnav | |
| component | src/app/settings/_components/LegacyPlatformHash.tsx | hook | old /platform#hash links. |
| component | src/app/settings/_components/labels.ts | ReviewRelayWeb.SettingsLabels | |

## Porting notes

- **Env**: every REVIEWRELAY_X first, then REVIEWRELAY_X. REVIEWRELAY_DATA_DIR (/data), REVIEWRELAY_TENANT_ID (worker only), REVIEWRELAY_BASE_URL (→ NEXT_PUBLIC_BASE_URL), REVIEWRELAY_TRUSTED_PROXY_HOPS (1), REVIEWRELAY_CLIENT_IP_HEADER, REVIEWRELAY_CSP=off, REVIEWRELAY_RUN_AS_ROOT, REVIEWRELAY_RECOVERY_PASSPHRASE / REVIEWRELAY_BACKUP_PASSPHRASE, APP_ENCRYPTION_KEY (64 hex), SESSION_SECRET (≥24), CONTROL_DATABASE_PATH/TENANT_DATABASE_DIR (obsolete → DATABASE_URL, import task only), POLL_INTERVAL_SECONDS, ALLOW_PRIVATE_INTEGRATION_URLS, ALLOW_INSECURE_INTEGRATION_URLS, ALLOW_CUSTOM_SMTP_PORTS (1/true/yes/on), EXTERNAL_HTTP_TIMEOUT_MS (15000, 1000..120000), WEBAUTHN_ORIGIN, WEBAUTHN_RP_ID, DEMO_PASSWORD. Port 3100.
- **Runtime config**: `<data>/reviewrelay-runtime.json` → public singleton table; re-read each worker pass.
- **Runtime secrets**: env wins (invalid → fatal); else `reviewrelay-session.secret` (48B base64url), `reviewrelay-encryption.key` (32B hex); generated once (tmp 0600 + hard link); legacy `reviewrelay-*` files.
- **crypto**: key = HMAC-SHA256(hex-decoded master, "reviewrelay:" <> scope), AES-256-GCM, 12B IV, 16B tag, no AAD, `v2t.<iv>.<tag>.<ct>` unpadded base64url; `v2c` for control. Login email digest = b64url(HMAC-SHA256(master bytes, "reviewrelay-login-email:v1\x1f" <> lowercase(trim(email)))).
- **Tenant create**: name 1–100; slug `^[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?$` ≥2; reserved server, admin, api, setup, login, help, share, health, www; admin display name ≤100, email ≤254 `\S+@\S+\.\S+`, password 12–1024 + confirmation; email globally unique (login_directory). Steps: tenant → schema + migrate + seed → admin user (role admin, access_all_apps, username = email local part ≤40) → login_directory → control audit `tenant.created`. Failure → delete tenant row. Redirect `?created=<id>#created`; hand-off panel 24h.
- **Toggle**: enabled flag; stop worker/bots; OIDC domain cache. No delete.
- **Setup**: required when 0 server_admins; same-origin, ≤32KB, locale de/en, password 12–1024 + confirm, poll interval 60–86400; tx re-check count=0 → insert; runtime config; audit `server_admin.bootstrap_created`; server session cookie + reviewrelay_locale (1y); redirect `/server/tenants?welcome=1`.
- **GitHub App**: manifest name `ReviewRelay-<first 8 hex of tenantId>`, redirect `/api/github-app/manifest/callback`, setup `/github?github_setup=1`, public, `issues: write`. State = b64url(JSON{tenantId,userId,exp:+60min,nonce}) "." b64url(HMAC-SHA256(session secret, "github-app-manifest:v1:" <> payload)). Register: auto-submit POST to `https://github.com/settings/apps/new?state=` with CSP `form-action https://github.com`. Callback: POST `/app-manifests/{code}/conversions`; store app_id, client_id, slug, name, owner_login, pem (v2t); 303 `github.com/apps/<slug>/installations/new`. Tokens: RS256 JWT (iat −60s, exp +9min, iss client_id) → `/repos/{o}/{r}/installation` → access_tokens (repo-scoped, issues:write); cache until 60s before expiry. PAT fallback. `X-GitHub-Api-Version: 2026-03-10`.
- **Issue sync**: title `[Review N★] <title/body 160>`; Jira REST v3 Task ADF (30k); Linear GraphQL issueCreate. Sync ≤100 (max 500) links not synced for 15 min; failures still bump last_synced_at.
- **Backup formats**: JSON envelope `{format, kdf:"scrypt", kdfParams:{N:2^17,r:8,p:1}, salt(16), iv(12), tag(16), ciphertext}` base64, AES-256-GCM over gzip(JSON); ≤256MiB; N power of two 2^14..2^20, r 1..16, p 1..4; v2 formats N=16384. RRBK3 payload `{format:"reviewrelay-tenant-backup-v2", tenantId, createdAt, encryptionKeyFingerprint=sha256hex(master hex string), database: base64 SQLite}`. RRSRK3 `{format:"reviewrelay-server-recovery-v2", controlDb, encryptionKey, encryptionKeyFingerprint, createdAt}`. External names `daily-<0..6>.rrbk`, `weekly-<week%4>.rrbk`, `monthly-<0..11>.rrbk`.
- **SSRF**: see src/lib/external-http.ts (ported 1:1 in ReviewRelay.ExternalHTTP).
- **Tests**: security-test.ts (SSRF, validateExternalHttpUrl, recovery kit, login_directory); tenancy-test.ts (isolation, v2t/v2c, bundles, LoginDirectory); runtime-test.ts (runtime config + secrets); web-security-test.ts (flash, setup route); db-test.ts; review-regression-test.ts (release gate ack, support tickets).
