# Phase 4 – independent security review (2026-10-31)

Read-only review by a fresh agent that only got the code and section 4 of the brief. Result: no cross-tenant
access path and no critical issue found. Findings (most severe first) and their status:

| # | Severity | Finding | Fix |
|---|---|---|---|
| 1 | high | Open LiveView connections keep role/app access after demotion, disabling or tenant disable (actor cached in socket; `Users.update` neither bumps the epoch nor disconnects; `tenants` topic unused; StepUp does not check role) | bump epoch + disconnect on user changes; subscribe LiveViews to tenant disable; re-verify session in a `handle_event` hook; StepUp checks role |
| 2 | medium | Per-IP throttles bypassable: hops=1 trusts client X-Forwarded-For when no proxy; missing/garbage header → nil IP → unlimited | fall back to `remote_ip`; nil never unlimited; default hops documented |
| 3 | medium | MFA step not serialized; `record_failure` read-then-upsert → parallel TOTP guessing | KeyLock around tenant/server MFA; atomic failure counter |
| 4 | medium | No step-up for outbound destinations/credentials (webhooks, SMTP, Telegram, Slack/Teams channels + user links, store credentials, OpenAI key, GitHub App) and server tenant create/toggle, runtime | require StepUp (window) |
| 5 | medium | `GET /api/backup/database` takes secrets in the query string, skips Origin check | remove GET route |
| 6 | medium | No rate limits on machine API (v1, MCP, Slack); telemetry ingest parses before auth | per-token/per-IP limits in machine pipeline; verify ingest secret first |
| 7 | medium | OIDC first login links any existing local account by email (incl. TOTP admins), SSO skips local 2FA; empty allowed_domains = all | no auto-link of existing accounts (or exclude admins/TOTP users); require allowed_domains |
| 8 | medium | Audit gaps: failed logins/MFA, step-up success/failure/lockout, logout, collaboration link/unlink/channel delete | add events |
| 9 | low | WebAuthn origin/RP ID and OIDC redirect_uri from forwarded headers when env unset | derive from REVIEWRELAY_BASE_URL |
| 10 | low | Secret columns readable by all members (no field policies); audit log readable by all members; missing app filters on some resources; own-row on create; server admin can modify control audit; system fallback in intelligence util | field policies / public? false; TenantAdmin for audit log; app filters; own-row checks; read-only audit; remove fallback |
| 11 | low | Cross-tenant email enumeration via "already used across the server" | generic message |
| 12 | low | CSV formula injection; `javascript:` URLs in hrefs (project_url, html_url); internal error text in API responses | neutralise cells; http(s) only; generic errors |
| 13 | low | Recovery code race; filter_parameters incomplete; GitHub manifest state replayable 1 h; webhook signature without timestamp; Teams tokens in URL (mitigated); setup without bootstrap token | lock; filter list; single-use state; timestamp header; (documented) |
| 14 | low | Chunked bodies parsed up to 10 MB before routing; address classifier gaps (::ffff:0:0/96, 2001::/32, 100::/64, 192.88.99.0/24) | per-path length in RawBody; extend classifier |
| info | – | cowlib advisory only via test-only `bypass` | update/remove bypass |

Requirements verified as met: `__Host-` cookies, CSRF + Origin, CSP/headers, session version digest + revocation,
login throttles (besides 2/3), TOTP replay guard, step-up window, tenant isolation (no `authorize?: false`, schema
names only from `Tenancy.prefix/1`, parameterised SQL), server/tenant admin separation, all outbound HTTP via
`ExternalHTTP` with DNS pinning, secrets at rest, Slack HMAC + window, single-use tokens, WebAuthn checks, OIDC
state/PKCE/nonce/iss/aud, file handling, no injection sinks, request size limits (besides 6/14).
