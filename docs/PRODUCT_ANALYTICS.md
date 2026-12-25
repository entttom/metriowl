# Product analytics

MetriOwl receives usage events from your own iOS, iPadOS, macOS, Android, desktop and web apps and shows how they are
actually used – daily users, active installations, sessions, events, errors, feature adoption and retention – next to
reviews, downloads and revenue.

* **Aptabase-compatible ingestion.** The official, unmodified [Aptabase SDKs](https://github.com/aptabase) send to
  MetriOwl – Swift and Kotlin verified, the web SDK (`@aptabase/web`, CORS for every origin) verified, the others
  (Flutter, React Native, .NET MAUI, Electron, Tauri, Unity, Unreal) speak the same protocol; no Aptabase server, no
  third-party service, no extra database or message broker.
* **Aptabase feature set:** daily users (daily-salted hash of IP and User-Agent), median session duration, hourly to
  monthly charts and the Aptabase period presets, dashboard-wide filters (event, device, country, region, browser,
  debug builds only), countries and regions (GeoIP, optional), a live view with world map and session timelines, past
  sessions, error reports with stack traces, a comparison chart of several events, a customisable dashboard, numeric
  property statistics, builds, feature flags (`GET /api/v0/feature-flags`) and a monthly export – plus what Aptabase
  does not have: installation counts, feature adoption, retention cohorts and release analysis together with reviews
  and sales, REST and MCP.
* **Part of MetriOwl.** Same login, tenants, roles and app permissions, same PostgreSQL, same Oban. Pages under
  **Product analytics** (`/usage`), admin settings under **Settings → Product analytics** (`/settings/usage`), REST
  under `/api/v1/usage/*`, MCP tools `usage_*`.
* **Privacy by design.** No IP address, no User-Agent, no advertising or account ids are stored. The IP address is
  used in memory only, for the daily user hash (salt deleted after two days; can be switched off) and – if a workspace
  enables it – the GeoIP lookup (country/region). An optional random installation id makes installation counts
  possible; without it installation figures are "not available".

Related documents:

| Document | Content |
|---|---|
| [`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md) | integration guides: iOS/iPadOS (Swift), macOS (Swift), Android (Kotlin) with the MetriOwl SDK (recommended) or the Aptabase SDK |
| [`SUPPORT_SDK.md`](SUPPORT_SDK.md) | in-app support, announcements and push with the MetriOwl SDK; App Store / Google Play privacy declarations |
| [`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md) | technical privacy documentation, App Store / Google Play disclosures |
| [`inventory/product_analytics.md`](inventory/product_analytics.md) | developer contract: files, data model, interfaces |

## Quick start for administrators

1. **Settings → Product analytics → App keys:** choose the app and the platform (iOS/iPadOS, macOS, Android) and
   create a key. Copy it (`A-SH-…`).
2. Add the MetriOwl SDK (or, as an alternative, the official Aptabase SDK) to the app and initialise it with the key and **this server as host**
   (`InitOptions(host: "https://metriowl.example.com")`). The in-app guide **Product analytics → Add the SDK**
   (`/usage/setup`) walks through every step per platform (iOS/iPadOS, macOS, Android) with your host and – for
   admins – the real key, ready to copy. It is linked from the empty dashboard, the dashboard header and the settings.
3. Optional but recommended: generate a random installation id in the app and send it as `installation_id` property
   (see the SDK guide). Without it MetriOwl cannot count installations or compute retention.
4. Optional: define the app's features (**Settings → Product analytics → Features**) and send a `feature_state` event
   with their current state.
5. Open **Product analytics** – the first events appear within seconds (the Swift SDK sends every 60 s in release
   builds, every 2 s in debug builds; the Kotlin SDK sends each event immediately).

Debug builds send `isDebug: true`; their events are hidden unless “Include debug builds” is switched on (and are not
stored at all when the setting “Store events of debug builds” is off).

## Architecture

```
App (Aptabase SDK) ──POST /api/v0/events (Swift, array ≤ 25) ──┐   IngestCORS (/api/v0, every origin)
                   ──POST /api/v0/event  (Kotlin, one object) ──┤   MachineRateLimit (per IP, per key)
                   ──POST /api/v0/error  (Swift trackError)  ──┤   EarlyBodyLimit 128 KB
                                                                ▼
                         IngestController ─ Keys.resolve (public.pa_key_directory → tenant)
                                           ─ Payload.normalize (validation, limits, redaction)
                                           ─ Ingest.store: one transaction in tenant_<id>
                                               pa_sessions ⟷ pa_events ⟷ pa_installations (feature_state)
                                           ─ ErrorReports → pa_errors (+ telemetry signals if linked)

Oban (queue maintenance, hourly per tenant) ─ Maintenance.run: key expiry, daily rollups, feature snapshot,
                                              retention cohorts, deletion after the retention periods

Dashboard /usage, /usage/apps/:id ─┐
REST /api/v1/usage/*             ──┼─ Metrics / Events / Features / RetentionAnalysis / Signals
MCP usage_* tools                ──┘   (one Query.ctx per actor: tenant + accessible apps)
```

**Why these decisions**

* *Own protocol implementation instead of an Aptabase server.* The SDKs only need the HTTP contract (two endpoints,
  one header, a JSON shape). Implementing it in MetriOwl keeps one deployment, one database and one permission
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

Web SDK (`aptabase-js` commit `b8b03e7`, `packages/shared.ts`): `POST {host}/api/v0/event`, one object per event,
headers `App-Key` and `Content-Type: application/json` (a CORS preflight in browsers), `credentials: omit`; timestamp
with milliseconds (`toISOString`), numeric session id, `systemProps` without `osName`/`osVersion`/`deviceModel`
(MetriOwl derives OS and browser from the User-Agent and sets the platform `web`), `sdkVersion` `aptabase-web@…`; no
retry.

MetriOwl accepts what both SDKs send:

* `POST /api/v0/event` (object) and `POST /api/v0/events` (array of ≤ 25 events; one object is accepted too).
* Validation per event (`MetriOwl.ProductAnalytics.Payload`): `eventName` 1–60 characters; `timestamp` ISO 8601,
  at most 10 minutes in the future and 7 days in the past; `sessionId` 1–64 characters `[A-Za-z0-9_-]` (or an
  integer); system props truncated to the Aptabase limits (osName 30, osVersion 100, locale 10, appVersion 50,
  appBuildNumber 20, sdkVersion 40, deviceModel 100); `props` an object (or a JSON string of one), ≤ 50 entries,
  keys ≤ 50 characters, values string ≤ 500 / number / boolean, `null` dropped, nested values rejected, ≤ 8 KB.
  Personal data in string values (e-mail and IP addresses, card and phone numbers, tokens) is replaced by `[redacted]`
  (`MetriOwl.ProductAnalytics.PII`).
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
| 202 | – | error report accepted (`/api/v0/error`) |
| 403 | `app_key_disabled`, `error_quota_exceeded` | key paused by an admin; daily error report limit of the workspace (403, not 429, so SDKs drop the report) |
| 413 | `payload_too_large` | body over 128 KB |
| 415 | `unsupported_media_type` | Content-Type other than JSON (an empty one is accepted) |
| 429 | `rate_limited`, `quota_exceeded` | per-IP / per-key rate limit (with `Retry-After`), daily event quota of the workspace |

The Swift SDK drops events on any status below 500 (it does not retry 4xx, including 429), the Kotlin SDK never
retries. Rejections are therefore final on the device, and MetriOwl never answers 5xx for client errors.

**Deduplication.** The Aptabase protocol has no event id. A Swift batch that reached MetriOwl but whose response was
lost (timeout) is sent again and stored twice; identical events within the same second are legitimate (two taps), so
MetriOwl does **not** deduplicate. In practice duplicates need a network failure after the server committed the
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

SDKs send handled and fatal errors (Swift `trackError`, .NET MAUI and others) to `/api/v0/error`, one report per
request: `errorMessage`, `errorType`, `stackTrace`, `timestamp`, `osName`, `osVersion`, `appVersion`, `sdkVersion`,
`sessionId`, `severity` (`fatal`/`error`), `kind` (`crash`/`unhandled`/`taskException`/`handled`), `isDebug`. MetriOwl
stores them in `pa_errors`, apart from usage events (`MetriOwl.ProductAnalytics.ErrorReports`):

* message (≤ 5000) and stack trace (≤ 10 000) are cleaned by `MetriOwl.ProductAnalytics.PII`;
* reports are grouped by a fingerprint of the type and the first five stack frames without addresses;
* unknown severity/kind values become empty, a future timestamp is clamped to now;
* debug reports follow "Store events of debug builds"; a daily limit per workspace (`max_errors_per_day`, 10 000)
  answers 403.

The tab **Errors** lists the groups (reports, affected sessions and users, versions, last seen), filters by type,
severity and kind, shows the reports of a group and one report with its stack trace and a link to its session. If an
admin links the app key to a *generic* telemetry source of the same app, each report additionally becomes an
occurrence of a telemetry signal (review ↔ telemetry correlation). The Kotlin SDK has no error reporting.

## App keys and their security boundary

* Format `A-SH-` + 24 characters base32 (120 random bits). Admins create, show/copy, re-assign (app, platform,
  label), pause (403), rotate and revoke keys; every action is audited (`product_analytics.key_*`). At most 20 active
  keys per app.
* **Rotation:** a new key is created; the old one keeps working for a grace period of 0, 7, 30 or 90 days (app
  versions in use still contain it), then the maintenance job revokes it (`product_analytics.key_expired`).
* **A key is not a secret.** It is embedded in the app binary and can be extracted by anyone. It only authorises
  sending usage events (and error reports) of its own app. It is never accepted by the dashboard, the REST API, MCP or
  any other endpoint, and it reveals no data.
* **Limit of the protection:** anyone who knows a key can send fabricated events for that app. MetriOwl limits the
  damage – validation, size limits, per-IP and per-key rate limits, a daily quota per workspace, a cap on events per
  session, debug separation – but cannot tell real from fabricated events. If a key is abused, rotate it with a short
  grace period and ship an app update.

Limits (all configurable):

| Limit | Default | Where |
|---|---|---|
| Body size | 128 KB | `MetriOwlWeb.Plugs.EarlyBodyLimit` |
| Events per request | 25 | `Ingest.max_batch/0` (as Aptabase) |
| Requests per minute per client IP | 600 | `config :metriowl, MetriOwlWeb.Plugs.MachineRateLimit, ingest_ip:` |
| Requests per minute per app key | 6000 | `… ingest_key:` |
| Events per day per workspace (per node) | 1 000 000 | Settings → Product analytics |
| Events per session | 5000 | Settings → Product analytics |

The per-IP limit is deliberately higher than for the REST API because many phones share one carrier-grade NAT address.

## Data model

Tenant schema (`priv/repo/tenant_migrations/20261121120933_product_analytics.exs`, flags
`20261121145135_product_analytics_flags.exs`), all with Ash resources in
`lib/metriowl/product_analytics/`:

| Table | Purpose |
|---|---|
| `pa_app_keys` | keys: `app_id`, `key`, `platform` (`ios`/`macos`/`android`/`other`), `label`, `status` (`active`/`disabled`/`revoked`), `expires_at`, `replaced_by_id`, `telemetry_integration_id`, `last_used_at`, created/updated |
| `pa_events` | raw events: `app_id`, `key_id`, `platform`, `event_name`, `event_at` (client UTC), `day`, `received_at`, `session_id`, `installation_id`, `is_debug`, `app_version`, `app_build`, `os_name`, `os_version`, `locale`, `device_model`, `sdk_version`, `props` (jsonb), `country_code`, `region_name`, `engine_name`, `engine_version`, `user_hash`. Indexes `(app_id, day)`, `(app_id, event_name, day)`, `(app_id, session_id)`, `(app_id, installation_id, day)` partial, `(day)` |
| `pa_sessions` | one row per SDK session (unique `app_id, session_id`): first/last event, count, installation id once known, OS version, device, country, region, browser, first user hash |
| `pa_errors` | error reports (see above); indexes `(app_id, day)`, `(app_id, fingerprint, day)`, `(app_id, session_id)` |
| `pa_daily_salts` | salt of the daily user hash per app and UTC day, deleted after two days |
| `pa_rejections_daily` | rejected requests/events per UTC day, app key and reason (90 days) |
| `pa_dashboard_layouts` | personal overview layout per user (blocks, order, width, compared events); deleted with the user (foreign key) |
| `pa_installations` | one row per installation id (unique `app_id, installation_id`): first/last seen, first/current version, OS, `feature_state` (jsonb key → boolean), `feature_state_at` |
| `pa_features` | feature definitions: `app_id` (NULL = all apps), `key`, `label`, `description`, `usage_events`, `feature_request_id`, `position` |
| `pa_feature_flags` | flags: `app_id`, `key`, `value`, `environment` (`""`/`debug`/`release`), `description`, `enabled`; unique `(app_id, key, environment)` |
| `pa_settings` | one row of settings (retention, limits, debug storage, state validity) |
| `pa_daily_rollups` | per UTC day × platform × version × OS × debug: events, sessions, active and new installations, users (distinct hashes); `*` rows hold exact day totals |
| `pa_daily_event_rollups` | per UTC day × event × platform × version × debug: events, sessions, installations, users |
| `pa_feature_daily` | daily snapshot per feature (and version, `*` = all): installations with a valid state and with the feature on |
| `pa_retention_cohorts` | final day 1/7/30 retention per cohort day and platform |

Public schema (`priv/repo/migrations/20261121120944_product_analytics.exs`): `pa_key_directory` (`key_hash` → `tenant_id`,
`key_id`; deleted with the tenant).

Apps remain the MetriOwl apps (`apps`): deleting an app deletes its analytics rows (foreign keys `ON DELETE CASCADE`).
The existing tables `feature_adoption_snapshots` (feature requests in reviews) and the telemetry tables
(`telemetry_integrations`, `telemetry_signals`) are unchanged and not used for usage events.

## Metric definitions

All days are **UTC days**. Debug builds are excluded unless requested.

| Metric | Definition |
|---|---|
| Daily users | distinct user hashes per UTC day (they rotate daily), averaged over the days of the period (as Aptabase). Independent of installation ids; a device changing networks during a day can count twice, a session never does |
| Median session duration | median of last − first event of the sessions with events in the period (raw data only); one-event sessions are 0 s |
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

Time series: hours (raw data only), days, weeks (Monday) and months. Weeks and months add up events, sessions, users
and new installations of their days; distinct active installations of a week or month come from the raw events and are
`—` for periods that reach into aggregated days. Dashboard-wide filters (event, device, country, region, browser, the
rolling `24h`/`48h` ranges) need raw events; the aggregated days are then left out and the dashboard says so.

Without installation ids every installation figure is “not available” (`—`), never replaced by sessions. Days before the
raw-data boundary come from the daily aggregates: event and session counts and new installations are exact; distinct
installations over several days are not available; with a version/platform/OS filter the daily active installations
of those days are the sum of the matching aggregate rows (an installation that updated that day can count twice). The
dashboard says so when a range reaches into aggregated days.

## Live view, numeric properties, builds, raw export

* **Live** (tab *Live* on `/usage`, REST `GET /api/v1/usage/live`, MCP `usage_live`): the last 30 minutes by server
  receive time – users and sessions active in the last 5 minutes, sessions and events, events per minute, the 20
  latest sessions and 30 latest events, and with GeoIP a world map (Natural Earth) of the active users of the last
  hour by country and region; refreshed every 10 seconds. Session ids are shortened, installation ids and user hashes
  are never shown.
* **Sessions** (tab *Sessions*, REST `GET /api/v1/usage/sessions(/:appId/:sessionId)`, MCP `usage_sessions`): the
  sessions that started in the range, 50 per page, with duration, events, version, OS, device and country, filtered by
  the dashboard filters; one session as a timeline with the time between events, its properties and its error reports.
* **Comparison chart and layout**: the overview consists of blocks each user can collapse, hide, reorder (drag or
  arrows) and resize; the block *Compare events* shows up to eight events as lines.
* **Export** (tab *Export*): events per month and build mode with downloads per month (daily figures for everyone,
  raw CSV/JSON Lines for admins while the raw data exists). Parquet is not offered: convert a CSV with DuckDB.
* **Numeric properties** (tab *Events* with an event selected, REST `events` → `numeric`, MCP `usage_events`): count,
  sum, average, median, minimum and maximum of every property that carries JSON numbers (raw data period only).
* **Several apps**: without a selected app, and when more than one accessible app has data, the overview shows the block
  *Apps compared* (active installations and sessions with their change, events per app) instead of versions and
  builds: equal version numbers of different apps would fall into one row. The version filter and the CSV kinds
  `versions`, `builds` and `retention` then need an app (400 otherwise), *Retention* picks one like *Feature adoption*,
  and the lists of *Sessions*, *Errors* and *Live* name the app of each row. REST and MCP are unchanged: pass `appId`
  for versions, builds and retention.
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

## Connections with the rest of MetriOwl

* **App overview** (`/usage/apps/:id`): rating and reviews (`MetriOwl.Public.API.analytics/1`), downloads and
  proceeds of 30 days (`MetriOwl.Sales.Metrics.overview/3`, money only for financial users), active installations,
  sessions and feature adoption.
* **Release analysis** on the app overview: for the five newest versions (store releases and versions first seen by
  analytics) 14 days before/after the first day the version appeared: daily active installations, events per day,
  reviews, rating and downloads (`MetriOwl.Sales.ReleaseImpact.compare/3`), the version's share of active
  installations, events seen for the first time, and the most frequent review topics before → after
  (`MetriOwl.Reviews.Labels.label_counts/4`). The wording says “coincides with”, never “caused by”.
* **Feature requests** (`/feedback?tab=features`): linked features show their activation and 30-day usage
  (`MetriOwl.ProductAnalytics.Signals.feature_request_usage_map/3`).
* **Telemetry**: error reports become telemetry signals (see above).

Other areas call only `MetriOwl.ProductAnalytics.Signals` (and the MCP server `MetriOwl.ProductAnalytics.Tools`).

## Permissions and tenancy

* Tenant isolation by schema: every read and write runs in the schema of the actor's tenant (or the key's tenant for
  ingestion). A key of tenant A can never write into tenant B; a user or token of B never reads A.
* Admins: keys, features, settings, deletion on request. Everyone else: statistics of the apps they may access
  (`Actor.app_ids`); an inaccessible app is a 404 on pages and in REST, an error in MCP, and “all apps” means only the
  accessible ones. API tokens need the scope `usage:read` (MCP: `analytics:read` + `usage:read`).
* Ingestion never creates tenants, users or apps: a key must have been created by an admin of an existing, enabled
  workspace.
* Tests with two tenants and restricted app access: `test/metriowl/product_analytics/`,
  `test/metriowl_web/product_analytics/`.

## REST API

Bearer token with scope `usage:read` and `X-MetriOwl-Tenant: <slug>` (same authentication as every `/api/v1`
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
| `GET /api/v1/usage/series` | filters, `g` | buckets in the granularity: `[{date, periodEnd, complete, partial, users, sessions, events, activeInstallations, newInstallations, returningInstallations}]` |
| `GET /api/v1/usage/breakdown` | filters, `by` (`country`, `region`, `browser`, `device`, `os`, `platform`, `version`, `build`) | `[{value, activeInstallations, share, sessions, events}]` |
| `GET /api/v1/usage/sessions` | filters, `page` | `{sessions: [...], total, page, pages}` |
| `GET /api/v1/usage/sessions/:appId/:sessionId` | – | `{session, events: [{name, eventAt, gapS, props, …}], errors}` |
| `GET /api/v1/usage/errors` | filters, `errorType`, `severity`, `kind`, `fingerprint`, `page` | error groups `{groups, total}`; with `fingerprint` the reports `{errors, total}` |
| `GET /api/v1/usage/errors/:appId/:id` | – | one report with `stackTrace` |

Filters: `appId`, `range` (`24h`, `48h`, `today` (`1d`), `yesterday`, `7d`, `14d`, `30d` default, `month`,
`last_month`, `90d`, `180d`, `365d`, `all`, `custom`), `from`/`to` (ISO dates, with `custom`, at most 731 days), `g`
(`hour`, `day`, `week`, `month`), `platform`, `version`, `os`, `debug` (`1` include, `only`), `eventName`, `device`,
`country`, `region`, `browser`. The overview carries `users` and `medianDurationS`. An inaccessible app answers
`404 {"error":"not_found"}`.

```bash
curl -H "Authorization: Bearer mo_…" -H "X-MetriOwl-Tenant: acme" \
  "https://metriowl.example.com/api/v1/usage/overview?appId=…&range=7d"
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
| `usage_breakdown` | by country, region, browser, device, OS, platform, version or build |
| `usage_sessions` | past sessions; with `appId` and `sessionId` one session's timeline |
| `usage_errors` | error groups; with `fingerprint` the reports, with `appId` and `errorId` one report with stack trace |

## Retention, deletion and background work

`MetriOwl.Workers.ProductAnalyticsMaintenance` runs hourly per tenant (queue `maintenance`, scheduled by
`MetriOwl.Workers.Scheduler`, also in demo mode – it never leaves the server):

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
| Raw data of debug builds | 0 (= as release builds) | 0 or 7–730 (only aggregated days are deleted) |
| Error reports per day | 10 000 | 100–1 000 000 |
| Daily user hash | on | on/off (off deletes the salts) |
| GeoIP | off | on/off (server: `METRIOWL_GEOIP=country` default, `city`, `off`) |

The hourly job also deletes user hash salts older than two days, error reports with the raw data and rejection counts
after 90 days. Rejected requests are counted in memory and written once a minute (`MetriOwl.ProductAnalytics.Rejections`);
the settings page shows them per key for the last 7 days.

Admins can delete everything stored for one installation id (raw events, sessions, installation and feature state) or
all analytics data of an app (**Settings → Product analytics → Delete data on request**, audited).

## Performance

Measured on the demo workspace (≈ 20 000 events, 340 installations, Apple M4, PostgreSQL 17, warm): overview 55 ms,
daily series 32 ms, breakdown 34 ms, top events 46 ms, retention 16 ms. Distinct counts compare text with
`COLLATE "C"` (with the default `en_US.UTF-8` collation the same count took 340 ms instead of 8 ms). Ingestion of a
25-event batch is one transaction with five statements. Daily aggregation is incremental. For much larger volumes
the natural next steps are monthly partitions of `pa_events` and reading long ranges from the aggregates only.

## Deployment

`mix ash_postgres.migrate` and `mix ash_postgres.migrate --tenants` (or the release's `MetriOwl.Release.migrate/0`)
create the tables. A reverse proxy must forward `GET/POST/OPTIONS /api/v0/*` like the other `/api` routes and must not
strip the `App-Key` header; set `X-Forwarded-For` handling as for the rest of the app so the per-IP limit, the daily
user hash and GeoIP see client addresses. `/api/v0/*` answers CORS for every origin (`MetriOwlWeb.Plugs.IngestCORS`,
also on 413/429), without credentials.

GeoIP: every node downloads the DB-IP Lite database itself (`MetriOwl.ProductAnalytics.GeoDB`) 20 s after the start
and then checks daily (refresh after 35 days) into `<METRIOWL_DATA_DIR>/geoip/`; outbound HTTPS to
`download.db-ip.com` is needed. `METRIOWL_GEOIP=country` (default; ~4 MB download, ~8–10 MB RAM), `city` (regions;
~60 MB download, ~120–130 MB RAM) or `off`. A CDN country header (`CF-IPCountry`, CloudFront, Vercel) from a trusted proxy is
used first only when `METRIOWL_GEOIP_HEADERS=cloudflare|cloudfront|vercel` names that CDN (otherwise a client could
send the header through a plain reverse proxy). Workspaces still have to switch GeoIP on.

## Licences

| Component | Licence | Use in MetriOwl |
|---|---|---|
| `aptabase-swift` | MIT | used by app developers in their apps, unchanged; MetriOwl contains no SDK code |
| `aptabase-kotlin` | MIT | as above |
| Aptabase server (`aptabase/aptabase`) | AGPL-3.0 | **not used**; no code taken. Its source was read to understand the HTTP contract and the feature set (endpoint paths, batch size, response semantics, which figures and pages exist); the implementation in MetriOwl is independent |
| `aptabase-js` (web SDK) | MIT | used by app developers in their web apps, unchanged |
| DB-IP Lite (IP to Country/City Lite) | CC BY 4.0 | downloaded at runtime; attribution "IP Geolocation by DB-IP" on pages with geo data |
| Natural Earth admin-0 countries (1:110m map, 1:50m names and label points) | public domain | `priv/static/world.svg`, `MetriOwl.ProductAnalytics.Countries` |
| `geolix`, `geolix_adapter_mmdb2`, `mmdb2_decoder` | Apache-2.0 | MMDB lookups |
| MetriOwl | Elastic License 2.0 | – |

Implementing a compatible HTTP interface (paths, header name, JSON field names) does not copy protected expression of
the AGPL server, and MIT-licensed SDKs in third-party apps impose no obligations on MetriOwl. Apps that ship an SDK
must include its MIT notice (usually done by the package manager's licence listing). Not legal advice; review with your
counsel if in doubt.

## Compared with the Aptabase server

| Aptabase | MetriOwl |
|---|---|
| event ingestion, batch ingestion | yes |
| error reports: storage, PII sanitizer, error page with groups, filters, stack trace | yes (plus optional forwarding to telemetry signals) |
| feature flags endpoint | yes, plus build-specific values and an on/off switch; unknown key answers 404 instead of an empty 200 |
| key metrics: daily users, sessions, median session duration, events, with change | yes, plus installations |
| periods (24h, 48h, today, yesterday, 7/14/30 days, month, last month, 90/180/365 days, all), hourly/daily/monthly charts | yes (plus weeks), UTC instead of the browser's time zone |
| filters: event, OS, version, device, country; build mode debug/release | yes, plus platform, region, browser, debug and release together |
| top events, versions, builds, OS, devices, countries, regions, browsers, props, numeric props | yes |
| custom chart with several events, collapsible/reorderable widgets | yes (blocks of the overview, per user) |
| live view with world map, recent sessions, session timeline | yes |
| past sessions page | yes |
| “daily users” from a hash of IP address, User-Agent and a daily salt | yes (can be switched off per workspace) |
| countries and regions (GeoIP) | yes, off by default per workspace; DB-IP Lite instead of MaxMind |
| web SDK (CORS, OS and browser from the User-Agent) | yes |
| export: monthly overview, CSV, Parquet | CSV and JSON Lines; no Parquet (convert with DuckDB) |
| debug data kept shorter than release data | yes (`debug_raw_retention_days`, optional) |
| rejection statistics | yes, per key and reason in the settings (Aptabase only logs them) |
| accounts, app sharing by e-mail, ownership transfer, app icons, billing and quotas per app | replaced by MetriOwl users, roles, app access and tenants |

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
* Only the official Swift, Kotlin and web SDKs were verified. Other Aptabase SDKs (Flutter, React Native, .NET MAUI,
  Electron, Tauri, Unity, Unreal) speak the same protocol but were not tested.
* Daily users count senders, not people: several devices behind one NAT address with the same User-Agent count once,
  one device switching networks during a day can count twice.
* GeoIP depends on the database's accuracy; countries of mobile networks and VPNs can be wrong.
* Region dots of the live map sit on the country's label point (no coordinates per region are kept).
