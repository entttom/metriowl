# MetriOwl – technical reference

Self-hosted, multi-tenant workspace for App Store and Google Play reviews and product feedback, built on Elixir. Public
interfaces: REST `/api/v1`, MCP `/api/mcp` (API token or OAuth 2.1 sign-in of AI apps, see `docs/MCP.md`), telemetry ingest, Aptabase-compatible product analytics ingest
`/api/v0/event(s)`, Slack/Teams callbacks, share and hand-off links. (The
earlier Node.js version lives in the separate repository `reviewrelay-node`.) Stack:

| Area | Technology |
|---|---|
| Web | Phoenix 1.8, LiveView for every page, controllers for JSON APIs, callbacks and downloads |
| Domain | Ash 3 with AshPostgres; every authorization rule is an Ash policy |
| Database | PostgreSQL 17, **one schema per tenant** (`tenant_<id>`), server data in `public` |
| Background work | Oban (open source) + a per-tenant scheduler; Telegram long polling as one process per bot |
| Outbound HTTP | one module (`MetriOwl.ExternalHTTP`) with SSRF protection and DNS/IP pinning |
| Passwords / login | Argon2id, passkeys (WebAuthn), TOTP, OIDC, API tokens |

History of the port from the Node version (finished; parity is no longer a goal): [`PORTING.md`](../PORTING.md). Rules for contributors:
[`AGENTS.md`](../AGENTS.md).

## Quick start (Docker)

```bash
docker compose up -d
```

The compose file pulls `ghcr.io/entttom/metriowl:${METRIOWL_VERSION:-latest}`. To build from the checkout instead:

```bash
docker compose -f docker-compose.yaml -f docker-compose.build.yaml up --build
```

Open http://localhost:3100. On a fresh database `/setup` creates the first server administrator; the server admin
then creates tenants under `/server/tenants`. `GET /api/health` answers `200` with
`{"ok":true,"service":"metriowl","controlDb":"ok",…}`.

The compose file runs two services, `app` (this application, port 3100) and `postgres:17`, with the volumes
`postgres-data` and `metriowl-data` (generated secrets and support hand-off attachments in `/data`).

For production put a TLS-terminating reverse proxy in front and set the public URL:

```bash
METRIOWL_BASE_URL=https://app.metriowl.com docker compose up -d
```

With an `https://` base URL the app uses `__Host-` cookies, redirects HTTP to HTTPS and sends HSTS.

### Published image

`.github/workflows/docker-image.yml` builds the `Dockerfile` natively for `linux/amd64` and `linux/arm64` and pushes
a multi-arch image to `ghcr.io/entttom/metriowl` and, when the repository secret `DOCKERHUB_TOKEN` (a Docker Hub
access token of the user `entttom` with read/write scope) is set, to `docker.io/entttom/metriowl`:

| Trigger | Tags |
|---|---|
| push to `main` | `latest`, `main`, `sha-<short>` |
| tag `v1.2.3` | `1.2.3`, `1.2`, `1`, `sha-<short>` |
| pull request touching the build | built only, not pushed |

Update an installation with `docker compose pull && docker compose up -d`; migrations run on container start.

## Configuration

Product settings use the prefix `METRIOWL_` only.

| Variable | Meaning |
|---|---|
| `DATABASE_URL` | Postgres URL, e.g. `ecto://user:pass@host/metriowl` (required in production) |
| `METRIOWL_BASE_URL` | public URL (links, cookies, passkey origin, OIDC redirect, HTTPS enforcement) |
| `METRIOWL_DATA_DIR` | data directory (default `/data`): generated secrets, hand-off attachments |
| `APP_ENCRYPTION_KEY` | 64 hex characters; master key for encrypted secrets (generated into the data dir if unset) |
| `SESSION_SECRET` | ≥ 24 characters; signs sessions and handles (generated into the data dir if unset) |
| `SECRET_KEY_BASE` | optional; otherwise derived from `SESSION_SECRET` |
| `METRIOWL_TRUSTED_PROXY_HOPS` | reverse proxies in front of the app (client IP for throttles); `0` without proxy |
| `METRIOWL_CLIENT_IP_HEADER` | header with the client IP set by your proxy (e.g. `cf-connecting-ip`) |
| `METRIOWL_CSP` | `off` disables the page CSP (emergency switch; a baseline CSP stays) |
| `METRIOWL_TENANT_ID` | limit all background work to one tenant (debugging) |
| `METRIOWL_WEBAUTHN_ORIGIN`, `METRIOWL_WEBAUTHN_RP_ID` | override the passkey origin / RP ID |
| `METRIOWL_DEMO_MODE` | `1` turns on the public demo mode (see below) |
| `METRIOWL_DEMO_POOL_SIZE`, `METRIOWL_DEMO_MAX_SANDBOXES` | demo mode: sandboxes kept ready (default 3) and in use at most (default 100) |
| `METRIOWL_DEMO_SANDBOX_HOURS`, `METRIOWL_DEMO_IDLE_HOURS` | demo mode: sandbox lifetime (default 24) and deletion after inactivity (default 3) |
| `METRIOWL_DEMO_STARTS_PER_IP_HOUR` | demo mode: demo starts per client IP and hour (default 5) |
| `METRIOWL_API_RATE_LIMIT`, `METRIOWL_API_RATE_LIMIT_IP` | machine API requests per minute per token/secret (default 120) and per client IP (default 300) |
| `POLL_INTERVAL_SECONDS` | default store poll interval before one is saved under `/runtime` (≥ 60) |
| `ALLOW_PRIVATE_INTEGRATION_URLS`, `ALLOW_INSECURE_INTEGRATION_URLS`, `ALLOW_CUSTOM_SMTP_PORTS` | operator overrides for integration targets |
| `EXTERNAL_HTTP_TIMEOUT_MS` | timeout for outbound requests (default 15000) |
| `METRIOWL_MOBILE_APPS` | `off` is the server-wide emergency switch for the MetriOwl apps: no new device sign-ins, every device token is refused at once, `device-sign-in` disappears from `/api/v1/meta` (default on; each workspace has its own switch under Settings → Security) |
| `METRIOWL_PUSH_RELAY_URL` | push relay of the MetriOwl apps (default `https://push.metriowl.com`); empty disables push and refresh signals to devices |
| `METRIOWL_APP_CLIENTS` | additional fixed app clients for device sign-in, `id=redirect_uri,…` (own builds of the apps) |
| `PORT` | HTTP port (default 3100) |

Keep `APP_ENCRYPTION_KEY` safe: without it encrypted integration secrets (store keys, tokens, SMTP passwords …)
cannot be decrypted. The server recovery kit (below) contains it.

## Development

Requirements: Elixir ≥ 1.18 / OTP ≥ 27, PostgreSQL 17 on `localhost:5432` (postgres/postgres).

```bash
mix setup                     # deps, database, migrations, assets
mix metriowl.demo_seed     # optional: demo tenant with sample data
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

`mix metriowl.demo_seed [--force]` creates the tenant "Demo Workspace" (slug `demo`) with three apps, about 200
reviews in four languages over the last 90 days and data for every page (drafts, approvals, quality gate, notes,
incidents, feature requests, insights, knowledge graph, executive briefs, synthetic Apple sales/analytics/finance data, sales insights and
reports, ASO listings, suggestions and keyword ideas …). Accounts: `server-admin@demo.test`,
`admin@demo.test`, `editor@demo.test`, `viewer@demo.test`; password from `DEMO_PASSWORD` or the local default in
`MetriOwl.DemoSeed` (never logged).

**Demo mode** (`METRIOWL_DEMO_MODE=1`, for a public demo website):

* **Own sandbox per visitor**: `/demo` (and the login page) has a "Start your own demo" button. Every visitor gets
  an own tenant with the full demo data, signed in as its admin, and can switch to editor or viewer or reset it from
  the banner on every page. Sandboxes are kept ready in a pool and deleted after 24 hours or 3 hours without
  activity. Link to it from your website with `https://<host>/demo?utm_source=website`.
* **Demo AI, never real money**: drafts, translations, classification, quality gate and analyst answers come from a
  simulated demo AI (`MetriOwl.AI.DemoResponder`). No AI provider is called, no key is used, nothing is billed;
  saving own providers or server keys is refused.
* **Statistics** (`/server/demo-stats`, real server admins only): visitors, time spent (visible tab), bounce rate,
  funnel, pages, actions, sources (`utm_*`, referrer host), devices and languages. Counted on the server per sandbox,
  without tracking cookies, IP addresses or third parties; events older than 90 days are deleted.
* Blocks every outbound connection (stores, AI providers, email, push, Telegram, webhooks) and refuses account and
  server actions on the shared accounts (passwords, 2FA, passkeys, user changes, API tokens, tenant management,
  backups). The shared demo tenant (slug `demo`) is still seeded on first start and reset nightly at 03:30 UTC.

Never enable it on a real installation.

## Sales analytics and ASO-Light

Apple sales, subscription, finance and analytics reports are imported per tenant by the Oban worker
`MetriOwl.Workers.SalesSync` (queue `sales`, enqueued about every 30 minutes by the scheduler, not in demo mode),
normalised into the tenant tables `sales_*`, and evaluated by `MetriOwl.Sales.*` (metrics, insights, reports, alerts).
ASO-Light (`MetriOwl.ASO.*`, tables `aso_*`) reads store listings once a day (read only) and uses the existing AI
infrastructure for suggestions. No new environment variables or dependencies; `config :metriowl,
:sales_finance_regions` selects the Apple finance region codes (default `ZZ`). Financial columns are protected by Ash field
policies and by `MetriOwl.Actor.financial?/1` (admins and users with a `sales_financial_access` grant). Setup,
permissions, metric definitions, import behaviour and limitations: [`docs/SALES.md`](SALES.md); developer contract and
data model: [`docs/inventory/sales.md`](inventory/sales.md).

## Product analytics

Usage events of the tenants' own apps arrive from the official Aptabase SDKs (Swift, Kotlin) at `POST /api/v0/event`
and `/api/v0/events` with a public per-app key (`A-SH-…`, header `App-Key`); handled errors of the Swift SDK at
`/api/v0/error` become telemetry signals. Raw events, sessions and installations live in the tenant tables `pa_*`; the
key → tenant lookup is the server table `public.pa_key_directory`. `MetriOwl.Workers.ProductAnalyticsMaintenance`
(queue `maintenance`, hourly per tenant via the scheduler) writes daily aggregates, feature snapshots and retention
cohorts and deletes raw data after the retention period (default 180 days, aggregates kept). Pages `/usage`,
`/usage/apps/:id`, `/settings/usage`; REST `GET /api/v1/usage/*` (scope `usage:read`); MCP tools `usage_*`. No new
environment variables, services or dependencies. Rate limits of the ingest are set with `config :metriowl,
MetriOwlWeb.Plugs.MachineRateLimit, ingest_ip: …, ingest_key: …`. Documentation: [`PRODUCT_ANALYTICS.md`](PRODUCT_ANALYTICS.md),
SDK guides [`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md) (MetriOwl SDK, Aptabase SDK as alternative) and, for in-app support, announcements and push, [`SUPPORT_SDK.md`](SUPPORT_SDK.md), privacy
[`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md), developer contract
[`inventory/product_analytics.md`](inventory/product_analytics.md).

## Backups and recovery

MetriOwl uses its own encrypted formats (`MetriOwl.Settings.BackupFormat`):

* **Tenant backup (MOBK1)** — download under *Settings → Backups* (admin + step-up + passphrase ≥ 16 characters) or
  to WebDAV/S3 (daily/weekly/monthly objects). Content: a logical export of every table of the tenant schema
  (JSON Lines, one consistent snapshot), gzip, AES-256-GCM; the key is derived from the passphrase with
  PBKDF2-SHA256 (600 000 iterations), the format name is authenticated data.
* **Server recovery kit (MOSRK1)** — export under *Server → Security* (server step-up + passphrase): control tables,
  the master key (`APP_ENCRYPTION_KEY`) and its fingerprint; never the session secret.
* **Restore drill** — restores the latest backup into a scratch schema and compares row counts (weekly, and on
  demand).

Restore commands (release, inside the container): see `bin/restore-tenant`, `bin/restore-server` and
`bin/db-check` (documented in PORTING.md, section Settings).

## Mobile apps (in preparation)

The MetriOwl apps for iPhone, iPad and Android are not released yet; the server side is in place. Devices sign in
through the OAuth server, use the REST API with device tokens and get push through the push relay
(`push.metriowl.com`, the same image with `METRIOWL_ROLE=push_relay`). `GET /api/v1/meta` tells an app what the server
offers. Switches: `METRIOWL_MOBILE_APPS=off` (whole server), Settings → Security → Mobile apps (per workspace),
`METRIOWL_PUSH_RELAY_URL` (empty: no push to devices). Everything else, including running your own relay, is in
[MOBILE.md](MOBILE.md).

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
* Devices of the MetriOwl apps sign in through the OAuth server (PKCE, confirmation in the browser, at most 10 devices
  per person); their tokens only work at the REST API, never with Manage permissions, and end with the account
  (password, role, removal), the workspace switch or `METRIOWL_MOBILE_APPS=off`. Push to devices is end-to-end
  encrypted (RFC 8291); the relay only sees the urgency. See [MOBILE.md](MOBILE.md).

## Resource usage and benchmark (2026-10-31)

Both versions as native production builds on the same machine (Apple M4, macOS 27, PostgreSQL 17 local), each
with its own demo data set (Node: `npm run demo:seed`, Elixir: `mix metriowl.demo_seed`, ~200 reviews). Memory
is the macOS *physical footprint* (includes compressed pages; plain RSS is misleading under memory compression),
measured 60 s after start and one warm-up request per page. Load: ApacheBench, 1500 requests, keep-alive.

| | Node.js (Next.js web + worker) | Elixir (one BEAM) |
|---|---|---|
| Start until `/api/health` = 200 | 2.1 s | 1.4 s ¹ |
| Idle, 1 tenant | 276 MB (web 114 + worker 162) | 262 MB |
| Idle, 5 tenants | 316 MB | 261 MB |
| After the load run, 1 tenant | 237 MB | 310 MB |

| Requests/s (mean / p95 latency) | Node c=10 | Elixir c=10 | Node c=50 | Elixir c=50 |
|---|---|---|---|---|
| `/api/health` | 3 140 (3 / 5 ms) | 4 527 (2 / 9 ms) | 4 098 (12 / 17 ms) | 13 832 (4 / 6 ms) |
| `/login` | 676 (15 / 22 ms) | 10 215 (1 / 2 ms) | 764 (65 / 79 ms) | 12 119 (4 / 7 ms) |
| `/reviews` (work queue) | 63 (159 / 182 ms) | 171 (58 / 131 ms) | 63 (788 / 834 ms) | 228 (219 / 336 ms) |
| `/reviews/:id` | 134 (75 / 86 ms) | 330 (30 / 67 ms) | 133 (375 / 422 ms) | 339 (147 / 271 ms) |
| `/analytics` | 103 (97 / 113 ms) | 318 (31 / 70 ms) | 100 (501 / 571 ms) | 330 (152 / 252 ms) |
| `GET /api/v1/reviews?limit=50` ² | 2 323 (4 / 6 ms) | 510 (20 / 65 ms) | 1 954 (26 / 36 ms) | 746 (67 / 112 ms) |

¹ With `RELEASE_DISTRIBUTION=none` (set in the Docker image; the app needs no Erlang distribution). With
distribution enabled the release waited ~11 s for the macOS hostname lookup of the Erlang node.
² The Elixir machine API is rate-limited (120 requests/min per token by default); for the measurement the limit was
raised with `METRIOWL_API_RATE_LIMIT`. Node reads its in-process SQLite file per request, Elixir authenticates the
token, user and tenant in PostgreSQL and evaluates Ash policies on every call.

Notes:

* Pages render 2.5–3.5× faster and with lower tail latency on Elixir; the server-rendered pages are also about half
  the size (e.g. `/reviews` 221 KB vs. 422 KB). Elixir memory does not grow with the number of idle tenants (one
  scheduler process instead of per-tenant loops).
* PostgreSQL is an additional service for the Elixir version (Node uses embedded SQLite). An idle `postgres:17`
  container used ~81 MiB in the compose setup; per-connection memory grows with `POOL_SIZE` (default 10).
* In the Linux container the BEAM shows a higher RSS than the native footprint (≈ 430–550 MB idle) although
  `:erlang.memory()` reports ~65 MB in use: the VM keeps allocator carriers cached and the JIT maps its code area
  twice. This memory is reserved, not leaking; `ERL_FLAGS="+MMmcs 0 +MBacul 0 +MHacul 0"` lowers it somewhat.
