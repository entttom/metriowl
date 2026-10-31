# ReviewRelay (Elixir / Phoenix / Ash)

Self-hosted, multi-tenant workspace for App Store and Google Play reviews and product feedback — the Elixir port of
the Next.js application in the repository root. Same features, same public interfaces (REST `/api/v1`, MCP
`/api/mcp`, telemetry ingest, Slack/Teams callbacks, share and hand-off links), rebuilt on:

| Area | Technology |
|---|---|
| Web | Phoenix 1.8, LiveView for every page, controllers for JSON APIs, callbacks and downloads |
| Domain | Ash 3 with AshPostgres; every authorization rule is an Ash policy |
| Database | PostgreSQL 17, **one schema per tenant** (`tenant_<id>`), server data in `public` |
| Background work | Oban (open source) + a per-tenant scheduler; Telegram long polling as one process per bot |
| Outbound HTTP | one module (`ReviewRelay.ExternalHTTP`) with SSRF protection and DNS/IP pinning |
| Passwords / login | Argon2id, passkeys (WebAuthn), TOTP, OIDC, API tokens |

Porting status, decisions and the full parity matrix: [`PORTING.md`](PORTING.md). Rules for contributors:
[`AGENTS.md`](AGENTS.md).

## Quick start (Docker)

```bash
docker compose -f elixir/docker-compose.yaml up --build
```

Open http://localhost:3100. On a fresh database `/setup` creates the first server administrator; the server admin
then creates tenants under `/server/tenants`. `GET /api/health` answers `200` with
`{"ok":true,"service":"reviewrelay","controlDb":"ok",…}`.

The compose file runs two services, `app` (this application, port 3100) and `postgres:17`, with the volumes
`postgres-data` and `reviewrelay-data` (generated secrets and support hand-off attachments in `/data`).

For production put a TLS-terminating reverse proxy in front and set the public URL:

```bash
REVIEWRELAY_BASE_URL=https://app.reviewrelay.org docker compose -f elixir/docker-compose.yaml up -d
```

With an `https://` base URL the app uses `__Host-` cookies, redirects HTTP to HTTPS and sends HSTS.

## Configuration

Product settings use the prefix `REVIEWRELAY_` only.

| Variable | Meaning |
|---|---|
| `DATABASE_URL` | Postgres URL, e.g. `ecto://user:pass@host/reviewrelay` (required in production) |
| `REVIEWRELAY_BASE_URL` | public URL (links, cookies, passkey origin, OIDC redirect, HTTPS enforcement) |
| `REVIEWRELAY_DATA_DIR` | data directory (default `/data`): generated secrets, hand-off attachments |
| `APP_ENCRYPTION_KEY` | 64 hex characters; master key for encrypted secrets (generated into the data dir if unset) |
| `SESSION_SECRET` | ≥ 24 characters; signs sessions and handles (generated into the data dir if unset) |
| `SECRET_KEY_BASE` | optional; otherwise derived from `SESSION_SECRET` |
| `REVIEWRELAY_TRUSTED_PROXY_HOPS` | reverse proxies in front of the app (client IP for throttles); `0` without proxy |
| `REVIEWRELAY_CLIENT_IP_HEADER` | header with the client IP set by your proxy (e.g. `cf-connecting-ip`) |
| `REVIEWRELAY_CSP` | `off` disables the page CSP (emergency switch; a baseline CSP stays) |
| `REVIEWRELAY_TENANT_ID` | limit all background work to one tenant (debugging) |
| `REVIEWRELAY_WEBAUTHN_ORIGIN`, `REVIEWRELAY_WEBAUTHN_RP_ID` | override the passkey origin / RP ID |
| `REVIEWRELAY_DEMO_MODE` | `1` turns on the public demo mode (see below) |
| `POLL_INTERVAL_SECONDS` | default store poll interval before one is saved under `/runtime` (≥ 60) |
| `ALLOW_PRIVATE_INTEGRATION_URLS`, `ALLOW_INSECURE_INTEGRATION_URLS`, `ALLOW_CUSTOM_SMTP_PORTS` | operator overrides for integration targets |
| `EXTERNAL_HTTP_TIMEOUT_MS` | timeout for outbound requests (default 15000) |
| `PORT` | HTTP port (default 3100) |

Keep `APP_ENCRYPTION_KEY` safe: without it encrypted integration secrets (store keys, tokens, SMTP passwords …)
cannot be decrypted. The server recovery kit (below) contains it.

## Development

Requirements: Elixir ≥ 1.18 / OTP ≥ 27, PostgreSQL 17 on `localhost:5432` (postgres/postgres).

```bash
cd elixir
mix setup                     # deps, database, migrations, assets
mix reviewrelay.demo_seed     # optional: demo tenant with sample data
mix phx.server                # http://localhost:3100
```

Checks (all must stay green):

```bash
mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test
```

## Multi-tenancy

Every tenant lives in its own Postgres schema `tenant_<uuid>`; server data (tenants, server admins, login directory,
throttles, audit) lives in `public`. Ash resources for tenant data use context multitenancy: a query without a
tenant raises instead of reading globally, and every policy additionally checks that the actor belongs to the
queried tenant. Creating a tenant creates and migrates its schema; `bin/migrate` (and the container start) migrate
the public schema and every tenant schema.

## Demo

`mix reviewrelay.demo_seed [--force]` creates the tenant "Demo Workspace" (slug `demo`) with three apps, about 200
reviews in four languages over the last 90 days and data for every page (drafts, approvals, quality gate, notes,
incidents, feature requests, insights, knowledge graph, executive briefs …). Accounts: `server-admin@demo.test`,
`admin@demo.test`, `editor@demo.test`, `viewer@demo.test`; password from `DEMO_PASSWORD` or the local default in
`ReviewRelay.DemoSeed` (never logged).

**Demo mode** (`REVIEWRELAY_DEMO_MODE=1`, for a public demo website): seeds the demo tenant on first start, resets
it nightly at 03:30 UTC, shows the demo accounts on the login page, blocks every outbound connection (stores,
OpenAI, email, push, Telegram, webhooks) and refuses actions that would lock other visitors out (passwords, 2FA,
passkeys, user changes, API tokens, tenant management, backups). Never enable it on a real installation.

## Backups and recovery

ReviewRelay uses its own encrypted formats (`ReviewRelay.Settings.BackupFormat`):

* **Tenant backup (RVBK1)** — download under *Settings → Backups* (admin + step-up + passphrase ≥ 16 characters) or
  to WebDAV/S3 (daily/weekly/monthly objects). Content: a logical export of every table of the tenant schema
  (JSON Lines, one consistent snapshot), gzip, AES-256-GCM; the key is derived from the passphrase with
  PBKDF2-SHA256 (600 000 iterations), the format name is authenticated data.
* **Server recovery kit (RVSRK1)** — export under *Server → Security* (server step-up + passphrase): control tables,
  the master key (`APP_ENCRYPTION_KEY`) and its fingerprint; never the session secret.
* **Restore drill** — restores the latest backup into a scratch schema and compares row counts (weekly, and on
  demand).

Restore commands (release, inside the container): see `bin/restore-tenant`, `bin/restore-server` and
`bin/db-check` (documented in PORTING.md, section Settings).

## Migration from the Node.js version

There are no existing installations, so no data migration is provided (decision of 2026-10-31): set up a new
instance with `/setup`. Passwords, sessions and backups of the Node.js version are not compatible.

## Security notes

* Strict CSP with per-request nonces, `frame-ancestors 'none'`, nosniff, Referrer-Policy, Permissions-Policy, COOP.
* CSRF tokens for forms, Origin/Sec-Fetch-Site checks for every state-changing `/api` request (machine endpoints use
  tokens or signatures instead).
* Sessions: encrypted cookie, version digest (password, role, MFA) re-checked on every request, revocation on
  logout, "sign out everywhere", step-up (10-minute window) before critical admin actions.
* Login throttles per account and per IP, TOTP replay guard, passkeys with user verification, OIDC with PKCE and
  nonce.
* Server administrators never reach tenant data; tenant isolation is enforced by schema and by policy.
* Outbound requests to user-entered URLs are validated, DNS-resolved, checked against private/reserved ranges and
  pinned to the checked address; redirects only within the same origin.
* Integration secrets are encrypted at rest (AES-256-GCM, key per tenant).

## Resource usage and benchmark

Measured on the same machine and dataset as the Node.js version — see the section below (filled in by the final
benchmark run).
