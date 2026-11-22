# Product analytics

ReviewRelay receives usage events from your own iOS, iPadOS, macOS and Android apps and shows how they are actually
used – active installations, sessions, events, feature adoption and retention – next to reviews, downloads and revenue.

* **Aptabase-compatible ingestion.** The official, unmodified [Aptabase SDKs](https://github.com/aptabase) for Swift
  and Kotlin send to ReviewRelay; no Aptabase server, no third-party service, no extra database or message broker.
* **Aptabase feature set on top:** live view with session details, statistics of numeric properties (sum, average,
  median, min, max), breakdown by build number, Aptabase-compatible feature flags (`GET /api/v0/feature-flags`) and a
  raw event export for admins – plus what Aptabase does not have: installation counts, feature adoption, retention
  cohorts and release analysis together with reviews and sales.
* **Part of ReviewRelay.** Same login, tenants, roles and app permissions, same PostgreSQL, same Oban. Pages under
  **Product analytics** (`/usage`), admin settings under **Settings → Product analytics** (`/settings/usage`), REST
  under `/api/v1/usage/*`, MCP tools `usage_*`.
* **Privacy by design.** No IP address, no User-Agent, no geo lookup, no advertising or account ids are stored. An
  optional random installation id makes installation counts possible; without it the dashboard shows sessions and says
  that installation figures are not available.

Related documents:

| Document | Content |
|---|---|
| [`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md) | integration guides: iOS/iPadOS (Swift), macOS (Swift), Android (Kotlin) |
| [`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md) | technical privacy documentation, App Store / Google Play disclosures |
| [`inventory/product_analytics.md`](inventory/product_analytics.md) | developer contract: files, data model, interfaces |

## Quick start for administrators

1. **Settings → Product analytics → App keys:** choose the app and the platform (iOS/iPadOS, macOS, Android) and
   create a key. Copy it (`A-SH-…`).
2. Add the official Aptabase SDK to the app and initialise it with the key and **this server as host**
   (`InitOptions(host: "https://reviewrelay.example.com")`). The in-app guide **Product analytics → Add the SDK**
   (`/usage/setup`) walks through every step per platform (iOS/iPadOS, macOS, Android) with your host and – for
   admins – the real key, ready to copy. It is linked from the empty dashboard, the dashboard header and the settings.
3. Optional but recommended: generate a random installation id in the app and send it as `installation_id` property
   (see the SDK guide). Without it ReviewRelay cannot count installations or compute retention.
4. Optional: define the app's features (**Settings → Product analytics → Features**) and send a `feature_state` event
   with their current state.
5. Open **Product analytics** – the first events appear within seconds (the Swift SDK sends every 60 s in release
   builds, every 2 s in debug builds; the Kotlin SDK sends each event immediately).

Debug builds send `isDebug: true`; their events are hidden unless “Include debug builds” is switched on (and are not
stored at all when the setting “Store events of debug builds” is off).

## Architecture

```
App (Aptabase SDK) ──POST /api/v0/events (Swift, array ≤ 25) ──┐
                   ──POST /api/v0/event  (Kotlin, one object) ──┤   MachineRateLimit (per IP, per key)
                   ──POST /api/v0/error  (Swift trackError)  ──┤   EarlyBodyLimit 128 KB
                                                                ▼
                         IngestController ─ Keys.resolve (public.pa_key_directory → tenant)
                                           ─ Payload.normalize (validation, limits, redaction)
                                           ─ Ingest.store: one transaction in tenant_<id>
                                               pa_sessions ⟷ pa_events ⟷ pa_installations (feature_state)
                                           ─ ErrorReports → existing telemetry signals (not usage events)

Oban (queue maintenance, hourly per tenant) ─ Maintenance.run: key expiry, daily rollups, feature snapshot,
                                              retention cohorts, deletion after the retention periods

Dashboard /usage, /usage/apps/:id ─┐
REST /api/v1/usage/*             ──┼─ Metrics / Events / Features / RetentionAnalysis / Signals
MCP usage_* tools                ──┘   (one Query.ctx per actor: tenant + accessible apps)
```

**Why these decisions**

* *Own protocol implementation instead of an Aptabase server.* The SDKs only need the HTTP contract (two endpoints,
  one header, a JSON shape). Implementing it in ReviewRelay keeps one deployment, one database and one permission
  model, and avoids the AGPL-licensed Aptabase server (see *Licences*).
* *Key → tenant directory in `public`.* The Aptabase key format `A-SH-<random>` has no room for a tenant, and the SDKs
  only accept keys with exactly three dash-separated parts. A server-wide table maps the sha256 of the key to its
  tenant; everything else stays in the tenant schema.
* *Raw events + daily aggregates in PostgreSQL.* Exact distinct counts (active installations of a period) need raw
  events; long histories do not. Raw events are kept for a configurable period (default 180 days), daily aggregates
  without installation ids can be kept forever. No ClickHouse, Redis, Kafka or extra service: at low to moderate
  volume (up to a few million events per tenant) PostgreSQL with the indexes below answers the dashboard in tens of
  milliseconds.
* *Bulk SQL for ingestion, Ash for everything else.* A request inserts ≤ 25 events with one `INSERT … SELECT FROM
  unnest(…)` and upserts sessions and installations with `ON CONFLICT`. It runs only after the key check, as system
  work scoped to the key's app. Every user-facing read goes through a context built from the actor, so dashboard,
  CSV, REST and MCP apply the same app permissions; management data (keys, features, settings) uses Ash resources
  with policies.
* *Feature adoption from state, not from events.* “How many installations have the feature enabled” is computed from
  the last known `feature_state` per installation, never by counting activation events (which double-count re-enables
  and miss disables).

## Ingestion contract (verified against the SDK sources)

Checked against the source code (not only the README) of `aptabase-swift` (commit `a1ee53e`, 2026-10-23, SDK version
`aptabase-swift@0.4.0`) and `aptabase-kotlin` (commit `5696f5c`, 2026-10-10, `aptabase-kotlin@0.1.0`).

| | Swift SDK | Kotlin SDK |
|---|---|---|
| Endpoint | `POST {host}/api/v0/events` | `POST {host}/api/v0/event` |
| Body | JSON array, ≤ 25 events per request (`EventDispatcher.maximumBatchSize`) | one JSON object per event |
| Headers | `App-Key`, `Content-Type: application/json`, `User-Agent: <osName>/<osVersion> <locale>` | `App-Key`, `Content-Type: application/json` |
| `timestamp` | `yyyy-MM-dd'T'HH:mm:ss'Z'` (UTC, seconds) | same format |
| `sessionId` | digits: epoch seconds × 10⁸ + random; new after 1 h inactivity | lower-case UUID; new after 1 h inactivity |
| `systemProps` | `isDebug, locale, osName (iOS/iPadOS/macOS/watchOS/tvOS/visionOS), osVersion, appVersion, appBuildNumber, sdkVersion, deviceModel` | same keys, `osName` always `Android` |
| `props` | `[String: String/Int/Double/Float/Bool]` | `Map<String, Any>` (JSON numbers, booleans, strings) |
| Delivery | in-memory queue, flush every 60 s (2 s debug) and on background | one HTTP request per event on a thread pool |
| Retry | status ≥ 500 and network errors (queue in memory, lost when the app is killed); < 500 dropped | never |
| Errors | `POST /api/v0/error`, one object per request (`ErrorReport`) | – |

ReviewRelay accepts what both SDKs send:

* `POST /api/v0/event` (object) and `POST /api/v0/events` (array of ≤ 25 events; one object is accepted too).
* Validation per event (`ReviewRelay.ProductAnalytics.Payload`): `eventName` 1–60 characters; `timestamp` ISO 8601,
  at most 10 minutes in the future and 7 days in the past; `sessionId` 1–64 characters `[A-Za-z0-9_-]` (or an
  integer); system props truncated to the Aptabase limits (osName 30, osVersion 100, locale 10, appVersion 50,
  appBuildNumber 20, sdkVersion 40, deviceModel 100); `props` an object (or a JSON string of one), ≤ 50 entries,
  keys ≤ 50 characters, values string ≤ 500 / number / boolean, `null` dropped, nested values rejected, ≤ 8 KB.
  String values that look like an e-mail address are replaced by `[redacted]`.
* Invalid events of a batch are skipped and listed in the response; the request still succeeds (200) when at least
  one event was valid. A single invalid event, or a batch without any valid event, is 400.
* `props.installation_id` (8–64 characters `[A-Za-z0-9_-]`, normalised to lower case) is moved out of `props`. Events
  without it inherit the installation id of another event of the same session (also retroactively).
* Platform per event from `osName` (`ios`, `ipados`, `macos`, `android`, …), fallback: the key's platform.

**Responses** (JSON, `Cache-Control: no-store`):

| Status | `error` | Meaning |
|---|---|---|
| 200 | – | `{"accepted": n, "rejected": m, "errors": [{"index", "error", "detail"}]}` (first five) |
| 400 | `invalid_json`, `invalid_event`, `too_many_events` | malformed body, no valid event, more than 25 events |
| 401 | `missing_app_key`, `invalid_app_key` | no key; unknown, revoked or expired key, or key of a disabled workspace (not distinguished) |
| 403 | `app_key_disabled`, `error_reports_disabled` | key paused by an admin; no telemetry source linked for error reports |
| 413 | `payload_too_large` | body over 128 KB |
| 415 | `unsupported_media_type` | Content-Type other than JSON (an empty one is accepted) |
| 429 | `rate_limited`, `quota_exceeded` | per-IP / per-key rate limit (with `Retry-After`), daily event quota of the workspace |

The Swift SDK drops events on any status below 500 (it does not retry 4xx, including 429), the Kotlin SDK never
retries. Rejections are therefore final on the device, and ReviewRelay never answers 5xx for client errors.

**Deduplication.** The Aptabase protocol has no event id. A Swift batch that reached ReviewRelay but whose response was
lost (timeout) is sent again and stored twice; identical events within the same second are legitimate (two taps), so
ReviewRelay does **not** deduplicate. In practice duplicates need a network failure after the server committed the
request; they affect event counts, not installation or session counts (distinct values). Feature states and
installation data are idempotent (last state by client timestamp wins; first/last seen use `LEAST`/`GREATEST`).

### Feature flags (`/api/v0/feature-flags`)

Admins define flags per app under **Settings → Product analytics → Feature flags**: a key (1–50 characters
`A-Za-z0-9_.:-`), a string value (≤ 1000 characters), the builds it applies to (all, release, debug) and whether it is
delivered; at most 50 per app, audited as `product_analytics.flag_*`. Apps read them with their key, as from the
Aptabase server:

| Request | Answer |
|---|---|
| `GET /api/v0/feature-flags` (header `App-Key`) | 200 `[{"key", "value", "environment"}]`, at most 50, only enabled flags |
| `GET /api/v0/feature-flags/{key}` | 200 `{"key", "value", "environment"}`; unknown or disabled key: 404 `{"error": "not_found"}` (the Aptabase server answers an empty 200 instead) |

The build is `debug` with `?environment=debug` or a JSON body `{"systemProps": {"isDebug": true}}` (as the Aptabase
server accepts), otherwise `release`; a flag for the specific build overrides the one for all builds. Neither official
SDK (Swift, Kotlin) has a flag API – call the endpoint with `URLSession`/`HttpURLConnection`. Flags are readable by
anyone with the public key: never store secrets in them.

### Error reports (`/api/v0/error`)

The Swift SDK sends handled errors (`trackError`) to `/api/v0/error`, one report per request. ReviewRelay keeps them
apart from usage events and reuses the existing crash/telemetry infrastructure: an admin links the app key to a
*generic* telemetry source of the same app (**Settings → Product analytics → App keys → Edit**). Each report becomes
an occurrence of a telemetry signal (`kind` `crash` for fatal reports, otherwise `error`; grouped by error type and a
digest of the first five stack frames; e-mail addresses in the message redacted). The stack trace itself is not
stored. Without a linked source the endpoint answers 403, which the SDK treats as “do not retry”. The Kotlin SDK has no
error reporting.

## App keys and their security boundary

* Format `A-SH-` + 24 characters base32 (120 random bits). Admins create, show/copy, re-assign (app, platform,
  label), pause (403), rotate and revoke keys; every action is audited (`product_analytics.key_*`). At most 20 active
  keys per app.
* **Rotation:** a new key is created; the old one keeps working for a grace period of 0, 7, 30 or 90 days (app
  versions in use still contain it), then the maintenance job revokes it (`product_analytics.key_expired`).
* **A key is not a secret.** It is embedded in the app binary and can be extracted by anyone. It only authorises
  sending usage events (and error reports) of its own app. It is never accepted by the dashboard, the REST API, MCP or
  any other endpoint, and it reveals no data.
* **Limit of the protection:** anyone who knows a key can send fabricated events for that app. ReviewRelay limits the
  damage – validation, size limits, per-IP and per-key rate limits, a daily quota per workspace, a cap on events per
  session, debug separation – but cannot tell real from fabricated events. If a key is abused, rotate it with a short
  grace period and ship an app update.

Limits (all configurable):

| Limit | Default | Where |
|---|---|---|
| Body size | 128 KB | `ReviewRelayWeb.Plugs.EarlyBodyLimit` |
| Events per request | 25 | `Ingest.max_batch/0` (as Aptabase) |
| Requests per minute per client IP | 600 | `config :reviewrelay, ReviewRelayWeb.Plugs.MachineRateLimit, ingest_ip:` |
| Requests per minute per app key | 6000 | `… ingest_key:` |
| Events per day per workspace (per node) | 1 000 000 | Settings → Product analytics |
| Events per session | 5000 | Settings → Product analytics |

The per-IP limit is deliberately higher than for the REST API because many phones share one carrier-grade NAT address.

## Data model

Tenant schema (`priv/repo/tenant_migrations/20261121120933_product_analytics.exs`, flags
`20261121145135_product_analytics_flags.exs`), all with Ash resources in
`lib/reviewrelay/product_analytics/`:

| Table | Purpose |
|---|---|
| `pa_app_keys` | keys: `app_id`, `key`, `platform` (`ios`/`macos`/`android`/`other`), `label`, `status` (`active`/`disabled`/`revoked`), `expires_at`, `replaced_by_id`, `telemetry_integration_id`, `last_used_at`, created/updated |
| `pa_events` | raw events: `app_id`, `key_id`, `platform`, `event_name`, `event_at` (client UTC), `day`, `received_at`, `session_id`, `installation_id`, `is_debug`, `app_version`, `app_build`, `os_name`, `os_version`, `locale`, `device_model`, `sdk_version`, `props` (jsonb). Indexes `(app_id, day)`, `(app_id, event_name, day)`, `(app_id, session_id)`, `(app_id, installation_id, day)` partial, `(day)` |
| `pa_sessions` | one row per SDK session (unique `app_id, session_id`): first/last event, count, installation id once known |
| `pa_installations` | one row per installation id (unique `app_id, installation_id`): first/last seen, first/current version, OS, `feature_state` (jsonb key → boolean), `feature_state_at` |
| `pa_features` | feature definitions: `app_id` (NULL = all apps), `key`, `label`, `description`, `usage_events`, `feature_request_id`, `position` |
| `pa_feature_flags` | flags: `app_id`, `key`, `value`, `environment` (`""`/`debug`/`release`), `description`, `enabled`; unique `(app_id, key, environment)` |
| `pa_settings` | one row of settings (retention, limits, debug storage, state validity) |
| `pa_daily_rollups` | per UTC day × platform × version × OS × debug: events, sessions, active and new installations; `*` rows hold exact day totals |
| `pa_daily_event_rollups` | per UTC day × event × platform × version × debug: events, sessions, installations |
| `pa_feature_daily` | daily snapshot per feature (and version, `*` = all): installations with a valid state and with the feature on |
| `pa_retention_cohorts` | final day 1/7/30 retention per cohort day and platform |

Public schema (`priv/repo/migrations/20261121120944_product_analytics.exs`): `pa_key_directory` (`key_hash` → `tenant_id`,
`key_id`; deleted with the tenant).

Apps remain the ReviewRelay apps (`apps`): deleting an app deletes its analytics rows (foreign keys `ON DELETE CASCADE`).
The existing tables `feature_adoption_snapshots` (feature requests in reviews) and the telemetry tables
(`telemetry_integrations`, `telemetry_signals`) are unchanged and not used for usage events.

## Metric definitions

All days are **UTC days**. Debug builds are excluded unless requested.

| Metric | Definition |
|---|---|
| Active installations (period) | distinct installation ids with ≥ 1 event in the period. Never the sum of daily values. |
| Active installations 1/7/30/90 days | the same for the 1, 7, 30, 90 UTC days ending with the last day of the range |
| Daily active installations | per day: distinct installations with ≥ 1 event that day (summing days ≠ distinct installations) |
| New installations | installations whose first event ever received lies in the period |
| Returning installations | active in the period (day) and first seen before it |
| Sessions | distinct session ids with ≥ 1 event in the period; a session is not an installation |
| Events per session | events ÷ sessions of the period |
| Installation coverage | share of events with an installation id (own or inherited from the session) |
| Change | (current − previous) ÷ previous against the period of equal length right before; `—` without a baseline |
| Breakdown share | installations with the value ÷ active installations of the period (an installation that updated counts for each version, so shares can add up to more than 100 %) |
| Feature usage | events listed as `usage_events` of the feature in the range, and the installations that sent them |
| Feature enabled | installations whose newest `feature_state` (≤ `feature_state_max_age_days` old, default 30) has the key `true` |
| Share (with valid state) | enabled ÷ installations whose valid state reports the key |
| Share of active installations | active installations of the range with the feature enabled ÷ all active installations (installations without a valid state are unknown → lower bound); plus the state coverage |
| Stale state | the newest state reports the key but is older than the validity period (not counted as enabled) |
| Day-N retention (1/7/30) | share of a cohort (installations first seen on a UTC day) with ≥ 1 event on exactly day N after it; only cohorts whose day N is over count; summary = Σ returned ÷ Σ cohort size |

Without installation ids every installation figure is “not available” (`—`), never replaced by sessions. Days before the
raw-data boundary come from the daily aggregates: event and session counts and new installations are exact; distinct
installations over several days are not available; with a version/platform/OS filter the daily active installations
of those days are the sum of the matching aggregate rows (an installation that updated that day can count twice). The
dashboard says so when a range reaches into aggregated days.

## Live view, numeric properties, builds, raw export

* **Live** (tab *Live* on `/usage`, REST `GET /api/v1/usage/live`, MCP `usage_live`): the last 30 minutes by server
  receive time – sessions active in the last 5 minutes, sessions and events, events per minute, the 20 latest sessions
  and 30 latest events; refreshed every 10 seconds. A session opens its events in order with their properties. Session
  ids are shortened, installation ids are never shown.
* **Numeric properties** (tab *Events* with an event selected, REST `events` → `numeric`, MCP `usage_events`): count,
  sum, average, median, minimum and maximum of every property that carries JSON numbers (raw data period only).
* **Builds** (overview table, CSV `builds`, REST `versions?by=build`, MCP `usage_versions` → `builds`): active
  installations, sessions and events per app version and build number.
* **Raw export** (export menu, admins only; `GET /api/usage/export/raw?format=csv|json&<filters>`): every raw event of
  the filtered range with session and installation ids, as CSV or JSON Lines, streamed in chunks of 5000 rows (at most
  5 000 000), audited as `product_analytics.raw_exported`.

## Feature adoption

Two figures, kept apart on every surface:

* **Feature usage** – how often a feature was used (events such as `absence_created`).
* **Feature activation** – how many installations currently have it enabled, from the last known complete state.

The app sends its complete state as event `feature_state` with `installation_id` and one property per feature
(`1`/`0`; `true`/`false` and `"1"`/`"0"`/`"on"`/`"off"`/`"yes"`/`"no"` are accepted too): when analytics starts for the
first time, after every change of a feature, and at most once a day on later launches. The newest report per
installation (by client timestamp) replaces the stored state; a feature missing in the newest report is *unknown* for
that installation. Features are defined per app (or for all apps) by admins; keys reported but not defined are listed
as “reported but not defined yet”. Feature requests can be linked to a feature; the feature request list then shows the
observed usage, worded as observation, not as cause.

## Connections with the rest of ReviewRelay

* **App overview** (`/usage/apps/:id`): rating and reviews (`ReviewRelay.Public.API.analytics/1`), downloads and
  proceeds of 30 days (`ReviewRelay.Sales.Metrics.overview/3`, money only for financial users), active installations,
  sessions and feature adoption.
* **Release analysis** on the app overview: for the five newest versions (store releases and versions first seen by
  analytics) 14 days before/after the first day the version appeared: daily active installations, events per day,
  reviews, rating and downloads (`ReviewRelay.Sales.ReleaseImpact.compare/3`), the version's share of active
  installations, events seen for the first time, and the most frequent review topics before → after
  (`ReviewRelay.Reviews.Labels.label_counts/4`). The wording says “coincides with”, never “caused by”.
* **Feature requests** (`/feedback?tab=features`): linked features show their activation and 30-day usage
  (`ReviewRelay.ProductAnalytics.Signals.feature_request_usage_map/3`).
* **Telemetry**: error reports become telemetry signals (see above).

Other areas call only `ReviewRelay.ProductAnalytics.Signals` (and the MCP server `ReviewRelay.ProductAnalytics.Tools`).

## Permissions and tenancy

* Tenant isolation by schema: every read and write runs in the schema of the actor's tenant (or the key's tenant for
  ingestion). A key of tenant A can never write into tenant B; a user or token of B never reads A.
* Admins: keys, features, settings, deletion on request. Everyone else: statistics of the apps they may access
  (`Actor.app_ids`); an inaccessible app is a 404 on pages and in REST, an error in MCP, and “all apps” means only the
  accessible ones. API tokens need the scope `usage:read` (MCP: `analytics:read` + `usage:read`).
* Ingestion never creates tenants, users or apps: a key must have been created by an admin of an existing, enabled
  workspace.
* Tests with two tenants and restricted app access: `test/reviewrelay/product_analytics/`,
  `test/reviewrelay_web/product_analytics/`.

## REST API

Bearer token with scope `usage:read` and `X-ReviewRelay-Tenant: <slug>` (same authentication as every `/api/v1`
endpoint). Results are wrapped in `data`, keys are camelCase, days are ISO dates.

| Endpoint | Query | Result |
|---|---|---|
| `GET /api/v1/usage/apps` | – | `[{appId, name, hasData, lastEventAt}]` |
| `GET /api/v1/usage/overview` | filters | `{current, previous, change, windows: {d1, d7, d30, d90}, rawFrom, partial, hasInstallations}` |
| `GET /api/v1/usage/daily` | filters | `[{date, activeInstallations, newInstallations, returningInstallations, sessions, events, source}]` |
| `GET /api/v1/usage/events` | filters, `event`, `propKey`, `propValue` | `{top: [{name, events, previousEvents, change, sessions, installations}], series, properties, numeric}` |
| `GET /api/v1/usage/features` | filters, `appId` (required) | `{features: [...], discovered, totals, maxAgeDays, byVersion}` |
| `GET /api/v1/usage/versions` | filters, `by=build` | `[{value, activeInstallations, share, sessions, events}]` (per version, or version and build) |
| `GET /api/v1/usage/live` | `appId`, `debug` | `{activeSessions, sessions, events, perMinute, recentSessions, recentEvents, windowMinutes}` |
| `GET /api/v1/usage/retention` | filters | `{cohorts: [{day, size, d1, d7, d30, returned, small, source}], summary: {d1, d7, d30}, rawFrom}` |

Filters: `appId`, `range` (`1d`, `7d`, `30d` default, `90d`, `180d`, `365d`, `custom`), `from`/`to` (ISO dates, with
`custom`, at most 731 days), `platform`, `version`, `os`, `debug=1`. An inaccessible app answers
`404 {"error":"not_found"}`.

```bash
curl -H "Authorization: Bearer rr_…" -H "X-ReviewRelay-Tenant: acme" \
  "https://reviewrelay.example.com/api/v1/usage/overview?appId=…&range=7d"
```

## MCP tools

Available at `POST /api/mcp` for tokens with `analytics:read` (endpoint scope) and `usage:read`; `tools/list` hides
them for other tokens. Arguments as the REST filters.

| Tool | Returns |
|---|---|
| `usage_apps` | accessible apps and whether data arrives |
| `usage_overview` | overview of a period incl. change |
| `usage_active_installations` | active installations 1/7/30/90 days and the daily series |
| `usage_events` | top events; with `event` its series, property values and numeric statistics |
| `usage_features` | feature adoption of one app (`appId` required) incl. by version |
| `usage_versions` | breakdown by version and by build; for one app the newest versions with before/after usage |
| `usage_live` | last 30 minutes: active sessions, events per minute, recent sessions and events |
| `usage_retention` | cohorts and day 1/7/30 summary |

## Retention, deletion and background work

`ReviewRelay.Workers.ProductAnalyticsMaintenance` runs hourly per tenant (queue `maintenance`, scheduled by
`ReviewRelay.Workers.Scheduler`, also in demo mode – it never leaves the server):

1. revoke keys whose rotation grace period is over; remove directory rows of deleted keys
2. recompute the daily aggregates of every day that is not final (two days back for late events of the in-memory SDK
   queues) – only while all raw events of the day exist
3. store today's feature snapshot; store final retention cohorts (day 30 over, raw data still there)
4. delete raw events of days before the raw-data boundary (only aggregated days, in chunks of 20 000 rows), sessions
   and installations without activity since then, and aggregates older than the aggregate retention (if set)

| Setting | Default | Range |
|---|---|---|
| Raw data (events, sessions, inactive installations) | 180 days | 60–730 |
| Daily aggregates | 0 = keep | 0 or 365–3650 days |
| Feature state validity | 30 days | 1–365 |

Admins can delete everything stored for one installation id (raw events, sessions, installation and feature state) or
all analytics data of an app (**Settings → Product analytics → Delete data on request**, audited).

## Performance

Measured on the demo workspace (≈ 20 000 events, 340 installations, Apple M4, PostgreSQL 17, warm): overview 55 ms,
daily series 32 ms, breakdown 34 ms, top events 46 ms, retention 16 ms. Distinct counts compare text with
`COLLATE "C"` (with the default `en_US.UTF-8` collation the same count took 340 ms instead of 8 ms). Ingestion of a
25-event batch is one transaction with five statements. Daily aggregation is incremental. For much larger volumes
the natural next steps are monthly partitions of `pa_events` and reading long ranges from the aggregates only.

## Deployment

Nothing new to operate: no environment variables, services or dependencies. `mix ash_postgres.migrate` and
`mix ash_postgres.migrate --tenants` (or the release's `ReviewRelay.Release.migrate/0`) create the tables. A reverse
proxy must forward `POST /api/v0/*` like the other `/api` routes and must not strip the `App-Key` header; set `RemoteIP`/`X-Forwarded-For` handling as for the rest of the app so the per-IP limit sees client addresses.
The ingestion endpoints send no CORS headers (native SDKs only; the Aptabase web SDK is not supported).

## Licences

| Component | Licence | Use in ReviewRelay |
|---|---|---|
| `aptabase-swift` | MIT | used by app developers in their apps, unchanged; ReviewRelay contains no SDK code |
| `aptabase-kotlin` | MIT | as above |
| Aptabase server (`aptabase/aptabase`) | AGPL-3.0 | **not used**; no code taken. Its source was read only to understand the HTTP contract (endpoint paths, batch size, response semantics); the implementation in ReviewRelay is independent |
| ReviewRelay | Elastic License 2.0 | – |

Implementing a compatible HTTP interface (paths, header name, JSON field names) does not copy protected expression of
the AGPL server, and MIT-licensed SDKs in third-party apps impose no obligations on ReviewRelay. Apps that ship an SDK
must include its MIT notice (usually done by the package manager's licence listing). Not legal advice; review with your
counsel if in doubt.

## Compared with the Aptabase server

| Aptabase | ReviewRelay |
|---|---|
| event ingestion, batch ingestion, error reports | yes (error reports become telemetry signals) |
| feature flags endpoint | yes, plus build-specific values; unknown key answers 404 instead of an empty 200 |
| dashboard: events, versions, builds, OS, devices, props, numeric props, live sessions, export | yes (raw export admins only) |
| countries and regions (GeoIP) | **no, deliberately** – IP addresses are not used for analytics |
| “daily users” from a hash of IP address, User-Agent and a daily salt | **no, deliberately** – installations are counted only with the app's own random installation id |
| web SDK (CORS, browser parsing from the User-Agent) | no (native apps only) |
| accounts, app sharing by e-mail, billing | replaced by ReviewRelay users, roles, app access and tenants |

## Known limitations

* Fabricated events with a known key cannot be prevented (see *App keys*).
* No deduplication (no event id in the protocol); rare duplicates after Swift retries.
* Swift SDK: events are queued in memory only – events of an app that is killed while offline are lost. Kotlin SDK: no
  queue and no retry at all – events sent while offline are lost.
* Timestamps older than 7 days are rejected (stale clocks, very long offline periods).
* Installations are only countable with an installation id; an app reinstall or a reset id is a new installation;
  installations inactive for longer than the raw retention are deleted and count as new when they return.
* Feature adoption history starts when the maintenance job first runs (one snapshot per day, taken at the last run of
  the day); the current activation is always live.
* The daily event quota is counted per node (several nodes each allow the limit).
* Retention cohorts older than the raw retention are stored per platform only (no version filter) and exclude debug
  builds.
* Only the official Swift and Kotlin SDKs were verified. Other Aptabase SDKs (Flutter, React Native, .NET, …) were
  not tested; the web SDK would additionally need CORS headers, which the ingestion endpoints do not send.
