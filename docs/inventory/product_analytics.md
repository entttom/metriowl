# Inventory: Product analytics (area `product_analytics`)

New area (not a port). Product and user documentation: [`docs/PRODUCT_ANALYTICS.md`](../PRODUCT_ANALYTICS.md), SDK
guides: [`docs/PRODUCT_ANALYTICS_SDK.md`](../PRODUCT_ANALYTICS_SDK.md), privacy:
[`docs/PRODUCT_ANALYTICS_PRIVACY.md`](../PRODUCT_ANALYTICS_PRIVACY.md). The rules of `AGENTS.md` apply.

## Files

| Kind | Files |
|---|---|
| Domain | `lib/reviewrelay/product_analytics.ex` (Ash domain), `lib/reviewrelay/product_analytics/*.ex` |
| Resources | `feature_flag`, `app_key`, `key_directory` (public schema), `setting`, `event`, `session`, `installation`, `feature`, `daily_rollup`, `daily_event_rollup`, `feature_daily`, `retention_cohort` |
| Context modules | `keys` (key management, `resolve/1`), `payload` (validation), `ingest` (storage), `feature_state`, `error_reports`, `config` (settings), `filters`, `query` (actor context), `sql_macros`, `retention` (raw boundary), `metrics`, `events`, `features`, `flags`, `live`, `retention_analysis`, `maintenance`, `privacy`, `export`, `json`, `signals` (interface), `tools` (MCP interface), `demo_data` |
| Worker | `lib/reviewrelay/workers/product_analytics_maintenance.ex` (queue `maintenance`, hourly via the scheduler) |
| Web | `lib/reviewrelay_web/live/product_analytics/{dashboard,app_overview,settings,setup}.ex`, `components/product_analytics_components.ex`, `controllers/product_analytics/{ingest_controller,export_controller,usage_api_controller}.ex`, `routes/product_analytics.ex`, `assets/css/areas/product_analytics.css`, `priv/gettext/de/LC_MESSAGES/product_analytics.po` |
| Migrations | `priv/repo/tenant_migrations/20261121120933_product_analytics.exs`, `…/20261121145135_product_analytics_flags.exs`, `priv/repo/migrations/20261121120944_product_analytics.exs`, snapshots under `priv/resource_snapshots/repo/{pa_key_directory,tenants/pa_*}` |
| Tests | `test/reviewrelay/product_analytics/{ingest,metrics}_test.exs`, `test/reviewrelay_web/product_analytics/{ingest_controller,web}_test.exs`, fixtures `test/support/fixtures/product_analytics.ex` |

Foundation/shared files touched (reviewed for all areas): `config/config.exs` (domain list), `routes.ex`, `nav.ex`,
`settings_nav.ex`, `assets/css/app.css`, `workers/scheduler.ex`, `plugs/{machine_rate_limit,early_body_limit}.ex`,
`raw_body.ex`, `public/lenient_json.ex`, `demo_seed/workspace.ex` (one hook line). Other areas got additive interface
functions only: `ReviewRelay.Public.Telemetry.{integration_for_reports/3, record_occurrence/3}`,
`ReviewRelay.Reviews.Labels.label_counts/4`, `ReviewRelay.Public.MCP` (registers `ReviewRelay.ProductAnalytics.Tools`),
`ReviewRelay.Auth.ApiTokens` scope `usage:read`, `ReviewRelay.Auth.EventLabels` (audit labels),
`ReviewRelayWeb.SalesComponents.chart/1` (optional `incomplete_label`), feedback page (observed usage line).

## Interfaces

* Inbound HTTP: `POST /api/v0/event`, `/api/v0/events`, `/api/v0/error`, `GET /api/v0/feature-flags(/:key)`
  (machine pipeline, `App-Key`).
* Raw export `GET /api/usage/export/raw` (session API, admins).
* `ReviewRelay.ProductAnalytics.Signals` – for other areas: `app_summary/3`, `versions/3`, `release_usage/4`,
  `feature_request_usage/3`, `feature_request_usage_map/3`.
* `ReviewRelay.ProductAnalytics.Tools` – MCP tool definitions and `call/3` (registered by `ReviewRelay.Public.MCP`).
* REST `GET /api/v1/usage/*` (scope `usage:read`), CSV `GET /api/usage/export` (session API).
* Calls into other areas: `ReviewRelay.Public.API.analytics/1`, `ReviewRelay.Sales.Metrics.overview/3`,
  `ReviewRelay.Sales.ReleaseImpact.compare/3`, `ReviewRelay.Reviews.Labels.label_counts/4`,
  `ReviewRelay.Public.Telemetry.*` (error reports), `ReviewRelay.Intelligence.FeatureRequests.list/2` (settings select),
  `ReviewRelay.Insights.SQL.run/2` (tenant-scoped SQL transaction).

## Policies

| Resource | Read | Write |
|---|---|---|
| `AppKey` | tenant admins (with app access) | tenant admins |
| `KeyDirectory` | system only | system only |
| `Setting` | tenant members | tenant admins |
| `Event`, `Session`, `Installation`, rollups | members with app access | system only (ingestion, maintenance, privacy after an admin check) |
| `Feature` | members with app access (`app_id` NULL = all) | tenant admins |
| `FeatureFlag` | members with app access; apps via `GET /api/v0/feature-flags` with their key | tenant admins |

Raw-SQL reads go through `Query.ctx/2` + `Query.scope/2` (tenant + accessible apps); an inaccessible requested app is
`:none`, never "all".

## Audit events

`product_analytics.key_created`, `key_updated`, `key_disabled`, `key_enabled`, `key_rotated`, `key_revoked`,
`key_expired`, `feature_created`, `feature_updated`, `feature_deleted`, `settings_updated`, `exported`,
`installation_erased`, `app_data_erased`, `flag_created`, `flag_updated`, `flag_deleted`, `raw_exported`.
