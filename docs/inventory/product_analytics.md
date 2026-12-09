# Inventory: Product analytics (area `product_analytics`)

New area (not a port). Product and user documentation: [`docs/PRODUCT_ANALYTICS.md`](../PRODUCT_ANALYTICS.md), SDK
guides: [`docs/PRODUCT_ANALYTICS_SDK.md`](../PRODUCT_ANALYTICS_SDK.md) (support and push with the same SDK:
[`docs/SUPPORT_SDK.md`](../SUPPORT_SDK.md)), privacy:
[`docs/PRODUCT_ANALYTICS_PRIVACY.md`](../PRODUCT_ANALYTICS_PRIVACY.md). The rules of `AGENTS.md` apply.

## Files

| Kind | Files |
|---|---|
| Domain | `lib/metriowl/product_analytics.ex` (Ash domain), `lib/metriowl/product_analytics/*.ex` |
| Resources | `feature_flag`, `app_key`, `key_directory` (public schema), `setting`, `event`, `session`, `installation`, `feature`, `daily_rollup`, `daily_event_rollup`, `feature_daily`, `retention_cohort`, `error`, `daily_salt`, `rejection_daily`, `dashboard_layout_record` |
| Context modules | `keys` (key management, `resolve/1`), `payload` (validation), `ingest` (storage), `feature_state`, `error_reports` (error ingestion), `errors` (error reads), `config` (settings), `filters`, `query` (actor context), `sql_macros`, `retention` (raw boundary), `metrics`, `events`, `features`, `flags`, `live`, `sessions`, `retention_analysis`, `maintenance`, `privacy`, `export`, `monthly_export`, `json`, `signals` (interface), `tools` (MCP interface), `demo_data`, `user_agent`, `user_hash`, `geo`, `geo_db` (per-node GeoIP database process), `pii`, `rejections` (counter process), `countries` (Natural Earth data), `dashboard_layout` |
| Worker | `lib/metriowl/workers/product_analytics_maintenance.ex` (queue `maintenance`, hourly via the scheduler); processes `Rejections` and `GeoDB` in the application supervisor |
| Web | `lib/metriowl_web/live/product_analytics/{dashboard,errors_tab,sessions_tab,export_tab,app_overview,settings,setup}.ex`, `components/product_analytics_components.ex`, `controllers/product_analytics/{ingest_controller,export_controller,usage_api_controller}.ex`, `routes/product_analytics.ex`, `assets/css/areas/product_analytics.css`, `priv/gettext/de/LC_MESSAGES/product_analytics.po`, `priv/static/world.svg` |
| Migrations | `priv/repo/tenant_migrations/20261121120933_product_analytics.exs`, `…/20261121145135_product_analytics_flags.exs`, `…/20261126134307_product_analytics_aptabase.exs`, `priv/repo/migrations/20261121120944_product_analytics.exs`, snapshots under `priv/resource_snapshots/repo/{pa_key_directory,tenants/pa_*}` |
| Tests | `test/metriowl/product_analytics/{ingest,metrics,filters,keys_privacy,dashboard_layout}_test.exs`, `test/metriowl_web/product_analytics/{ingest_controller,aptabase_ingest,errors_sessions,extensions,setup_live,web}_test.exs`, fixtures `test/support/fixtures/product_analytics.ex` |

Foundation/shared files touched (reviewed for all areas): `config/config.exs` (domain list), `routes.ex`, `nav.ex`,
`settings_nav.ex`, `assets/css/app.css`, `workers/scheduler.ex`, `plugs/{machine_rate_limit,early_body_limit}.ex`,
`raw_body.ex`, `public/lenient_json.ex`, `demo_seed/workspace.ex` (one hook line); for Aptabase parity
`endpoint.ex` (`MetriOwlWeb.Plugs.IngestCORS` before the limits), `plugs/ingest_cors.ex`, `machine_rate_limit.ex`
(telemetry event `[:metriowl, :machine_rate_limit, :rejected]`), `application.ex` (two children), `metriowl_web.ex`
(static `world.svg`), `mix.exs` (`geolix`, `geolix_adapter_mmdb2`), `config/test.exs` (`geoip_autostart`),
`MetriOwlWeb.SalesComponents.chart/1` (`:hour` buckets). The overview reuses `MetriOwlWeb.SalesLive.Board` and the
`SalesBoard` hook unchanged. Other areas got additive interface
functions only: `MetriOwl.Public.Telemetry.{integration_for_reports/3, record_occurrence/3}`,
`MetriOwl.Reviews.Labels.label_counts/4`, `MetriOwl.Public.MCP` (registers `MetriOwl.ProductAnalytics.Tools`),
`MetriOwl.Auth.ApiTokens` scope `usage:read`, `MetriOwl.Auth.EventLabels` (audit labels),
`MetriOwlWeb.SalesComponents.chart/1` (optional `incomplete_label`), feedback page (observed usage line).

## Interfaces

* Inbound HTTP: `POST /api/v0/event`, `/api/v0/events`, `/api/v0/error`, `GET /api/v0/feature-flags(/:key)`
  (machine pipeline, `App-Key`, CORS for every origin).
* Raw export `GET /api/usage/export/raw` (session API, admins).
* `MetriOwl.ProductAnalytics.Signals` – for other areas: `app_summary/3`, `versions/3`, `release_usage/4`,
  `feature_request_usage/3`, `feature_request_usage_map/3`.
* `MetriOwl.ProductAnalytics.Tools` – MCP tool definitions and `call/3` (registered by `MetriOwl.Public.MCP`).
* REST `GET /api/v1/usage/*` incl. `breakdown`, `sessions`, `errors` (scope `usage:read`), CSV `GET /api/usage/export`
  (session API, kinds incl. `countries`, `errors`).
* Outbound HTTP: `download.db-ip.com` (GeoIP database, `ExternalHTTP.vendor_request/3`, per node, not in demo mode).
* Calls into other areas: `MetriOwl.Public.API.analytics/1`, `MetriOwl.Sales.Metrics.overview/3`,
  `MetriOwl.Sales.ReleaseImpact.compare/3`, `MetriOwl.Reviews.Labels.label_counts/4`,
  `MetriOwl.Public.Telemetry.*` (error reports), `MetriOwl.Intelligence.FeatureRequests.list/2` (settings select),
  `MetriOwl.Insights.SQL.run/2` (tenant-scoped SQL transaction).

## Policies

| Resource | Read | Write |
|---|---|---|
| `AppKey` | tenant admins (with app access) | tenant admins |
| `KeyDirectory` | system only | system only |
| `Setting` | tenant members | tenant admins |
| `Event`, `Session`, `Installation`, rollups | members with app access | system only (ingestion, maintenance, privacy after an admin check) |
| `Feature` | members with app access (`app_id` NULL = all) | tenant admins |
| `FeatureFlag` | members with app access; apps via `GET /api/v0/feature-flags` with their key | tenant admins |
| `Error` | members with app access | system only (ingestion, maintenance, privacy) |
| `DailySalt` | system only | system only |
| `RejectionDaily` | tenant admins | system only |
| `DashboardLayoutRecord` | its owner | its owner |

Raw-SQL reads go through `Query.ctx/2` + `Query.scope/2` (tenant + accessible apps); an inaccessible requested app is
`:none`, never "all".

## Audit events

`product_analytics.key_created`, `key_updated`, `key_disabled`, `key_enabled`, `key_rotated`, `key_revoked`,
`key_expired`, `feature_created`, `feature_updated`, `feature_deleted`, `settings_updated`, `exported`,
`installation_erased`, `app_data_erased`, `flag_created`, `flag_updated`, `flag_deleted`, `raw_exported`.
