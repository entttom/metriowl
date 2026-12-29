# Inventory: Sales Analytics, Revenue Intelligence, ASO-Light (new areas `sales` and `aso`)

This is a **new feature** (not a port). It adds two areas to the list in `AGENTS.md`:

* `sales` – Apple sales/analytics/finance import, metrics, insights, reports, alerts, UI under `/sales`.
* `aso` – store listing analysis, AI suggestions, review keyword ideas, localizations, UI under `/aso`.

The rules of `AGENTS.md` apply (area-owned files, Ash policies, `Tenancy.opts/system_opts`, `ExternalHTTP`, `UserError`,
gettext domains, no inline scripts, German is the default language). **Exceptions for this feature** (the "no schema
changes" rule exists for the port): the foundation (main agent) owns exactly one new tenant migration set for the tables
below; nobody else adds tables, columns or migrations – ask for it in "Wünsche an das Fundament" of the PORTING.md
section. Project root is the repo root (`AGENTS.md` still says `cd elixir`, ignore that).

## Hard product rules (from the task, binding for every agent)

1. Never show invented numbers. Missing data = "—"/empty state with an explanation, never `0`, never estimates.
   No search volumes, no rankings, no competitor revenue. **Deliberate exceptions** (product decision 2026-11-26,
   `docs/SALES_DASHBOARDS_CONCEPT.md`): the Google Play earnings of unsettled days are estimated from the customer
   billing with the quote of the last settled months (`Sales.Earnings`), and the monthly goal shows a forecast
   (`Sales.Goals.forecast/3`). Neither is labelled as an estimate in the UI; the definitions explain them once.
2. Keep the vocabulary apart: **downloads** (first-time + re-downloads, units of app rows), **units sold**
   (paid-app and IAP units), **transactions** (report rows / purchases), **revenue/customer billing**
   (`customer_price × units`, includes taxes, shown only where useful and labelled), **proceeds**
   (`developer_proceeds × units`, after Apple commission/tax), **payouts** (Finance reports, fiscal month; actual bank
   payments are *not* available through the API – say so).
3. **Currencies are never converted by default** (no invented FX rates). Money is always grouped per currency
   (`%{"EUR" => Decimal, "USD" => Decimal}`) and formatted with `MetriOwlWeb.Format.money/3`. **Exception:** the
   earnings views convert on request (filter `amounts: "converted"` of a saved view) with the ECB reference rates of
   the day (`Sales.FX`, table `exchange_rates`), and the monthly goal is always measured in the team's target
   currency (`Sales.Preferences`). Reports, alerts, MCP and the CSV export stay per currency; amounts without a rate
   are shown separately, never dropped.
4. Dates: Apple report days are **Pacific time days**; store them as `Date` (`report_date`), never as datetimes.
   Show "Apple report days (PT)" in the UI footnote.
5. Correlation is not causation. Wording in UI, insights and AI prompts: "coincides with", "in the same period" – never
   "caused by". Low data (small baselines, incomplete days) must lower confidence or suppress the insight.
6. **Financial data is protected separately** (see "Financial access"). Downloads, engagement and ASO are visible to
   anyone with app access; proceeds/revenue/payout/finance data only to actors with `Actor.financial?/1`.
7. No change to production store listings. ASO output is always a *suggestion* shown for review.
8. Demo mode (`MetriOwl.DemoMode.enabled?/0`): synthetic seeded data only, **no** Apple/Google/AI requests (AI goes
   through `DemoResponder`), the sync worker does nothing for demo sources.
9. All user-visible text exists in German **and** English. Domain code returns `UserError`/`{de, en}`; LiveViews use
   `dgettext("sales"|"aso", "English msgid")` with the German translation in `priv/gettext/de/LC_MESSAGES/<domain>.po`.
10. Secrets never in logs, audit details, error messages. Audit every admin/security action (`MetriOwl.Audit.log/3`).

## Ownership

| Agent | Owns (writes only here) |
|---|---|
| Foundation / main | `config/*`, `lib/metriowl_web/{routes.ex,router.ex}`, `components/{nav,settings_nav,core_components,layouts}.ex`, `priv/static/icons.svg`, `assets/css/{app.css,tokens.css}`, `assets/js/app.js`, `workers/scheduler.ex`, `lib/metriowl/demo_seed/workspace.ex` hook line, `AGENTS.md`, `PORTING.md` (index), `docs/*` |
| 1 Architecture/Data | `lib/metriowl/sales/*` resources + `lib/metriowl/aso/*` resources, `sales.ex`, `aso.ex`, `priv/repo/tenant_migrations/*sales*`, `priv/resource_snapshots/**` (new only), `lib/metriowl/actor.ex`, `lib/metriowl/auth/access.ex`, `lib/metriowl/sales/{access,checks}`, notifications type constraint migration, `test/support/fixtures/sales.ex`, `test/metriowl/sales/policy_*_test.exs` |
| 2 Apple | `lib/metriowl/sales/apple/**`, `sales/{sources,sync,aggregates,importer}.ex`, `lib/metriowl/workers/sales_sync.ex`, `dev/vendor_mock.ex` (sales paths only), `test/metriowl/sales/apple/**` |
| 3 Intelligence | `lib/metriowl/sales/{stats,metrics,compare,combined,release_impact,insights,reports,export,ai_summary,demo_data}.ex`, `test/metriowl/sales/{metrics,insights,...}_test.exs` |
| 4 ASO | `lib/metriowl/aso/**` (except resources), `lib/metriowl/aso/{metadata_sync,rules,keyword_ideas,suggestions,localization,conversion}.ex`, `priv/gettext/de/LC_MESSAGES/aso_rules.po` not needed, `test/metriowl/aso/**` |
| 5 UI | `lib/metriowl_web/live/{sales,aso}/**`, `components/{sales,aso}_components.ex`, `controllers/sales/**`, `routes/{sales,aso}.ex`, `assets/css/areas/{sales,aso}.css`, `assets/js/hooks/sales.js`, `priv/gettext/de/LC_MESSAGES/{sales,aso}.po`, `test/metriowl_web/{sales,aso}/**` |
| 6 Notifications | `lib/metriowl/sales/{alerts,report_delivery}.ex`, `lib/metriowl/notifications/**` (only for the new type), `lib/metriowl_web/live/notifications/**` (labels only), `test/metriowl/sales/alerts_test.exs` |
| 7 QA/Security | `test/metriowl/sales/security/**`, `test/metriowl_web/parity/sales_access_checks_test.exs`; reports findings, fixes small things in coordination |

## Data model (tenant schema, Ash `multitenancy strategy: :context`)

Conventions (copy `lib/metriowl/reviews/release_note.ex`): string uuid PK `id`, `create_timestamp :created_at`,
`update_timestamp :updated_at`, `public?: true`, `belongs_to … define_attribute?: false, attribute_type: :string`,
JSON blobs as text columns named `*_json` (decode with `Jason`), money as `:decimal` (`numeric(18,4)`), dates as `:date`.
Generate the migration with `mix ash_postgres.generate_migrations --name sales_aso` and review it (must touch only new
tables + the notification constraint); keep the snapshots. Idempotency is enforced by unique indexes (`row_key`).

### Domain `MetriOwl.Sales` (`lib/metriowl/sales/`)

| Resource / table | Purpose and columns (beyond id/created_at/updated_at) |
|---|---|
| `SalesSource` `sales_sources` | one data source per store account. `store` ("apple" | "google_play"; Google: no `vendor_number`/`connection_id`, instead `google_play_connection_id` → `google_play_connections` (nullable, on_delete nilify, indexed) and `gcs_bucket` (validated Cloud Storage bucket name, unique `[:store, :gcs_bucket]`), capability keys `"sales"` (`sales/`), `"finance"` (`earnings/`), `"analytics"` (`stats/installs/`) with values `ok|forbidden|empty|unknown`, `sales_synced_through` = last day covered by the newest sales file), `name`, `connection_id` → `app_store_connections` (**nullable, on_delete nilify**; null = disconnected), `vendor_number` (digits), `enabled` bool, `sales_enabled`, `subscriptions_enabled`, `finance_enabled`, `analytics_enabled` (bool), `demo` bool, `status` ("new","backfilling","ok","attention","error","paused","disconnected"), `capabilities_json` (result of the permission probe per report type: `{"sales":"ok"|"forbidden"|"unknown", …, "checked_at":…}`), `sales_synced_through` date (last contiguous imported day), `history_from` date (first day we may import), `finance_synced_through` text "YYYY-MM", `last_sync_started_at`, `last_success_at` (utc), `last_error` text (sanitised), `last_error_at`, `rate_limited_until` utc, `analytics_json` (per app: request ids/state), `resync_requested_at`. Unique `[:store, :vendor_number]` (nils distinct). |
| `SalesImport` `sales_imports` | import reference per fetched report (traceability, no raw payload stored). `source_id` (cascade), `kind` ("sales","subscription_event","subscription_state","finance","analytics"; Google: "google_sales","google_earnings","google_installs"), `frequency` ("DAILY","MONTHLY"…; Google is always "MONTHLY", `period_start` = first day of the file's month, `discriminator` = object base name), `period_start`, `period_end` dates, `discriminator` text default "" (finance region code, analytics report name+app), `status` ("pending","complete","not_available","partial","error"), `row_count`, `byte_size`, `checksum` (sha256 of the decompressed body; Google: the change token of the bucket object = its MD5 as hex, else `gen-<generation>`, so an unchanged object is never downloaded again), `revision` int (bumped when a re-fetch changes the checksum = Apple correction), `attempts`, `next_attempt_at`, `fetched_at`, `last_error`. Unique `[:source_id,:kind,:frequency,:period_start,:discriminator]`. |
| `SalesProduct` `sales_products` | product metadata discovered in reports (apps, IAPs, subscriptions). `source_id` (cascade), `sku`, `apple_identifier`, `title`, `product_type_identifier`, `kind` ("app","iap","subscription","bundle","other"), `parent_sku`, `app_id` → apps (nullable, nilify), `first_seen_on`, `last_seen_on`. Unique `[:source_id,:sku]`. Mapping: app rows → `apps.apple_id == apple_identifier`; IAP/subscription → via `parent_sku` to the app product. |
| `SalesFact` `sales_facts` | normalised **Sales/Summary** rows, one per report row. `source_id` (cascade), `import_id` (cascade), `app_id` (nullable → apps, delete), `report_date`, `begin_date`, `end_date`, `sku`, `apple_identifier`, `parent_identifier`, `title`, `version`, `product_type_identifier`, `product_kind` ("download","redownload","update","paid_app"? → see mapping below), `units` int (negative = refund), `developer_proceeds` decimal (**per unit**), `proceeds_currency`, `customer_price` decimal (per unit), `customer_currency`, `country_code`, `device`, `supported_platforms`, `platform` ("ios","macos","tvos","visionos","android","other"; "android" = Google Play), `subscription` ("new"|"renew"|nil), `period`, `category`, `proceeds_reason`, `preserved_pricing` bool, `client`, `order_type`, `promo_code`, `proceeds_total` decimal (= units × developer_proceeds, stored), `customer_total` decimal (= units × customer_price), `row_key` (sha256 over all natural dimensions). Unique `[:source_id,:row_key]`; indexes `[:app_id,:report_date]`, `[:source_id,:report_date]`. |
| `SalesDaily` `sales_daily` | historical aggregation rebuilt from facts per (source, day): `source_id` (cascade), `app_id` (not null, cascade), `report_date`, `country_code`, `platform`, `kind` (see mapping), `proceeds_currency` (text, "" if none), `units` (net), `gross_units` (positive units), `refund_units` (abs of negative), `transactions` (row count), `proceeds` (net), `refund_proceeds` (abs of negative), `customer_total` (net). `customer_currency` (text, "" = "same as `proceeds_currency`" for Apple; an Apple row whose Customer Currency differs from its Currency of Proceeds — Apple pays some storefronts in USD while billing in the local currency — carries the customer currency here, so its `customer_total` is kept in that currency and never dropped or mixed; Google rows carry the buyer currency here and `proceeds_currency` ""). `proceeds`, `refund_proceeds`, `customer_total` are **nullable**: `NULL` = the store reports no such amount (Google: `proceeds`/`refund_proceeds` always `NULL`), never `0`. Unique `[:source_id,:app_id,:report_date,:country_code,:platform,:kind,:proceeds_currency,:customer_currency]`; index `[:app_id,:report_date]`. Rows with `app_id == nil` stay only in `sales_facts` ("nicht zugeordnet"). |
| `SalesEngagement` `sales_engagement` | normalised Analytics-Reports rows (Discovery & Engagement, Downloads, Purchases). `source_id` (cascade), `import_id` (cascade), `app_id` (delete), `metric_date`, `measure` (Apple: "impression","page_view","tap","first_time_download","redownload","manual_update","auto_update","restore"; Google: "install_user" (users that installed on at least one device that day), "uninstall_user", "install_device", "uninstall_device", "update_device", "active_device" (snapshot, not additive), reserved "listing_visitor", "listing_acquisition"; Google rows: `device` nil, `unique_count` nil, `source_type` "overview" (totals) or "country" (per `territory`) – the two describe the same installs, never add them), `source_type`, `page_type`, `device`, `territory`, `count` int, `unique_count` int (nullable), `row_key`. Platform version / page title / campaign are **not** stored (collapsed by summing; unique counts are summed over OS versions only). Unique `[:source_id,:row_key]`; index `[:app_id,:metric_date,:measure]`. |
| `SalesFinanceLine` `sales_finance_lines` | rows of Finance reports (FINANCIAL) and Google earnings reports (`store` "apple"|"google_play", default "apple"; `transaction_type` = Google's transaction type such as "Charge", "Charge refund", "Google fee", "Tax"; Google: `fiscal_month` = calendar month, `region_code` "GP", `partner_share` nil, `extended_partner_share` = merchant-currency amount with the report's sign, `apple_identifier` = Product ID (package name), `quantity` 1/-1 for charge/refund lines, 0 for fee/tax lines). `source_id` (cascade), `import_id` (cascade), `fiscal_month` ("YYYY-MM"), `region_code`, `start_date`, `end_date`, `sku`, `apple_identifier`, `title`, `product_type_identifier`, `country_of_sale`, `quantity` int, `partner_share` decimal (per unit), `extended_partner_share` decimal, `partner_share_currency`, `sale_or_return` ("S"/"R"), `customer_price`, `customer_currency`, `app_id` (nullable), `row_key`. Unique `[:source_id,:row_key]`. **Whole resource financial-only.** |
| `SalesSubscriptionEvent` `sales_subscription_events` | SUBSCRIPTION_EVENT rows: `source_id`, `import_id`, `app_id`, `event_date`, `event` text, `subscription_apple_id`, `subscription_name`, `duration`, `offer_type`, `country_code`, `device`, `cancellation_reason`, `quantity` int, `row_key`. Unique `[:source_id,:row_key]`. Counts only → not financial. |
| `SalesSubscriptionState` `sales_subscription_states` | SUBSCRIPTION (state) rows aggregated per `(source, app, report_date, subscription_apple_id, country_code)`: `subscription_name`, `active_standard`, `active_intro`, `active_promo`, `billing_retry`, `grace_period`, `subscribers` ints, `row_key`. Unique `[:source_id,:row_key]`. Not financial. |
| `SalesInsight` `sales_insights` | detected changes. `insight_key` (unique, deterministic → no duplicates on re-runs), `app_id` (nullable = workspace-wide), `kind` ("sales_drop","sales_surge","downloads_drop","downloads_surge","conversion_decline","rating_drop_after_release","revenue_up_negative_reviews_up","negative_reviews_sales_down","release_effect","sync_failure"), `metric`, `severity` ("info","warning","critical"), `state` ("open","acknowledged","resolved"), `period_start`, `period_end`, `observed_value`, `baseline_value`, `change_pct` (decimals, null allowed), `currency`, `sample_size` int, `confidence` ("low","medium","high"), `caveats_json`, `evidence_json` (series snippets, release, review counts), `financial` bool (true if observed/baseline are money → hidden from non-financial actors), `release_version`, `ai_summary`, `ai_model`, `detected_at`, `notified_at`, `resolved_at`. |
| `SalesAlertRule` `sales_alert_rules` | notification rules. `kind` ("revenue_drop","download_change","conversion_change","post_release","review_revenue_combo","sync_failure"), `app_id` (nullable = all apps; unique `[:kind,:app_id]` with `nils_distinct?: false`), `enabled`, `threshold_pct` decimal, `min_sample` int, `min_history_days` int, `cooldown_hours` int, `min_severity`. Defaults are created lazily by `Sales.Alerts`. |
| `SalesReport` `sales_reports` | periodic performance reports. `kind` ("weekly","monthly"), `app_id` (nullable, unique `[:kind,:period_start,:app_id]` nils not distinct), `period_start`, `period_end`, `body_json` (non-financial: downloads, engagement, reviews, insights), `finance_json` (**financial-only field**), `summary_text`, `recommendations_json`, `ai_summary`, `ai_model`, `delivered_at`. |
| `SalesFinancialAccess` `sales_financial_access` | explicit grant of financial visibility to non-admins. `user_id` (unique, → users, cascade), `granted_by` text. Admins always have financial access. |
| `SalesDashboard` `sales_dashboards` | saved views of `/sales` (`Sales.Dashboards`, block model `Sales.DashboardLayout`). `user_id` (nullable, → users, cascade; `NULL` = **team template**, readable by every member, written by admins only; set = personal dashboard, owner only), `name` (1–60), `position` int, `filters_json` (URL params of `Sales.Filters`, a relative `period` stays relative), `layout_json` (blocks in display order: `id`, `width` full/half, `collapsed`, `hidden`, `settings`), `last_used_at` (the dashboard `/sales` opens on every device). Index `[:user_id, :position]`. Limits: 20 personal dashboards per user, 20 templates. Audit: `sales.dashboard_template_published`, `sales.dashboard_template_deleted`. Not part of the SQLite import (no counterpart in the Node.js schema). |

### Google Play import (second source of the same module)

Files: `lib/metriowl/sales/google/{client,csv,archive,errors,sync,sales_report,earnings_report,installs_report}.ex`,
`Sales.Importer.import_google/5`, `relink_google/2`, `reset_orphaned_installs/2`, `Sales.Sources` (store `google_play`),
`Sales.Sync` (dispatches to `Sales.Google.Sync`), fixtures `test/support/fixtures/sales_google.ex`, tests
`test/metriowl/sales/google/**`. Reports come from the Play Console bucket `pubsite_prod_rev_<developer id>`
(Cloud Storage JSON API, scope `devstorage.read_only`, the service account of the Google Play connection); the layout
of the report files is **UNVERIFIED** (see `docs/SALES.md`, *Known limitations*).

| What a Google source fills | Semantics |
|---|---|
| `sales_facts` (from `sales/salesreport_YYYYMM.zip`) | one row per charge/refund; `platform` "android", `report_date` = UTC order date, `sku` = SKU ID (else Product ID), `parent_identifier` = Product ID = package name, `apple_identifier` nil, `product_kind` `download` (paid app purchase) \| `iap` \| `subscription` \| `other`, `units` +1/-1, `customer_price` (per unit, absolute) / `customer_total` (signed) / `customer_currency` = buyer currency incl. taxes, `country_code` = buyer country, `device` = device model, `subscription` `new`/`renew` for subscriptions only (order number suffix `..<n>`), **`developer_proceeds`, `proceeds_total`, `proceeds_currency` always nil** |
| `sales_daily` | grouped like Apple plus `customer_currency`; `proceeds`/`refund_proceeds` NULL, `customer_total` net per buyer currency, `proceeds_currency` ""; a free app install is never a row (not in the report) |
| `sales_products` | per SKU, kind `app`/`iap`/`subscription`/`other`, `parent_sku` = package for non-app SKUs, `app_id` via `apps.google_package_name` (unmatched: nil, relinked by `relink_google/2`) |
| `sales_finance_lines` (from `earnings/…`) | see the table above; read policy unchanged (financial and all apps) |
| `sales_engagement` (from `stats/installs/…`) | measures above, only for packages of apps of the source's Google Play connection |

Financial rule: customer billing, earnings and every amount of a Google source are financial (field policies and
`Actor.financial?` apply unchanged); counts (units, installs) are not. `Sales.Query` selects `customer_currency` for the
money rows (`COALESCE(NULLIF(customer_currency, ''), proceeds_currency)`), `Sales.Rollup` books customer billing under
it; a Google `download` row is a **paid purchase** (units sold, transactions) and never a download. Finance queries are
per store (`finance_rows` Apple fiscal months, `google_finance_rows` calendar months); install measures are not in the
Apple analytics queries (explicit measure lists per family).

### Multi-store presentation (second step of the Google feature)

Contract of the read model with two stores (details for users: `docs/SALES.md`, *App Store and Google Play together*):

* **Store of a row.** `sales_daily`/`sales_facts`: `platform = 'android'` ⇔ `google_play`, everything else `apple`
  (SQL `CASE` in `Sales.Query`, every row carries `store`). `sales_engagement`: Apple measures (`impression`, `page_view`,
  `first_time_download`, `redownload`) vs. Google measures (`install_user` ... `active_device`). `sales_finance_lines.store`.
  Sources have `store`.
* **Filters.** `Filters.store` (`nil | "apple" | "google_play"`, URL param `store`), platform `"android"`;
  `Filters.store_of_platform/1`, `Filters.stores/0`. `Metrics.stores/2` lists the stores that have a source.
* **Kpis.** New count keys `installs`, `uninstalls`, `device_installs`, `device_uninstalls`, `device_updates` (Google install
  statistics, `overview` rows only - `country` rows are the same installs per territory and are only read with a country
  filter or for the country table; `active_device` is a snapshot and only appears in `Metrics.funnel/3`).
  `downloads`/`first_downloads`/`redownloads`/`updates` are `nil` without Apple rows; `proceeds`/`refund_proceeds` are `nil`
  without Apple rows; `units_sold`, `refund_units`, `transactions` and `revenue` (customer billing per customer currency)
  combine both stores.
* **Metrics.** `overview/3` gains `stores` (per-store KPIs, comparison and availability) and `comparison` (`through` = last
  day all stores have imported when the stores differ); `by_store/3` (per store: KPIs, purchase counts incl. new/renewed
  subscriptions, `customer_billing`, `proceeds` (Apple), `earnings` lines by type (Google), availability); `apps_overview/3`
  rows gain `stores`, `by_store`, `sparklines`; `funnel/3` gains `stores` and `google` (installs, uninstalls, device
  installs/updates, active-device snapshot, series, countries, availability, note); `payouts/3` gains `google`
  (calendar months per merchant currency and transaction type, never netted); `by_country`/`by_product` rows carry
  `stores`/`store`; `availability` carries `stores` (per store) and `measures.installs`. `Metrics.restrict/2` gives the loaded
  data of one store; `covered_days/5` treats Google by imported months.
* **Combined.** buckets gain `installs`, `units_sold`, `revenue`, `reviews_by_store`; release markers `source`/`store`.
* **ReleaseImpact.** impacts gain `store` and `primary_metric` (`:downloads` | `:installs`); windows read the store of the
  release.
* **Insights.** evaluation units are `{app, store}` plus `{app, "all"}` for customer billing; `insight.store`
  (`evidence["params"]["store"]`, legacy insights are Apple's); keys: Apple unchanged, others end with the store.
* **Export.** `store` columns, kind `installs`, `payouts` with Google lines; **Reports** body `stores`, finance `stores`.
* **UI.** store chips in `SalesComponents.filter_bar/1`, `store_badge/1`, `Sections.stores_section/1`,
  `Sections.google_installs_section/1`, Google section of `/sales/payouts`, Google form and panel in `/settings/sales`.
* **Demo.** `Sales.DemoData.GoogleModel` (pure, deterministic) + `Sales.DemoData.seed/1` insert a `google_play` demo source,
  daily rows, facts (90 days), install statistics and earnings lines.

Fact kind mapping (`product_kind`, also used in `sales_daily.kind`), by `Product Type Identifier`:
`1, 1F, 1T, F1, 1E, 1EP, 1EU, 1-B, F1-B` → `"download"` (first-time purchase/download; if proceeds > 0 it is a
*paid* app unit – `paid` is derived from `developer_proceeds > 0`, not stored as a kind); `3, 3F` → `"redownload"`;
`7, 7F, 7T, F7` → `"update"`; `IA1, IA1-M, FI1, IA3` → `"iap"`; `IA9, IA9-M` → `"iap"` (non-renewing subscription,
sub-type in `product_type_identifier`); `IAY, IAY-M` → `"subscription"`; anything else → `"other"`.

### Domain `MetriOwl.ASO` (`lib/metriowl/aso/`)

| Resource / table | Columns |
|---|---|
| `AsoListing` `aso_listings` | current store listing per app/store/locale: `app_id` (cascade), `store` ("apple"|"google_play"), `locale`, `name`, `subtitle`, `description`, `keywords`, `promotional_text`, `whats_new`, `short_description`, `marketing_url`, `support_url`, `version_label`, `source` ("api"|"manual"), `content_hash`, `fetched_at`. Unique `[:app_id,:store,:locale]`. |
| `AsoListingSnapshot` `aso_listing_snapshots` | change history, appended only when `content_hash` differs from the latest: `app_id`, `store`, `locale`, `content_hash`, `fields_json`, `observed_at`. (We only know *when we saw* a change, never when it was published – say so in the UI.) |
| `AsoAnalysis` `aso_analyses` | rule-based result: `app_id`, `store`, `locale` (nullable = overall), `listing_hash`, `score` int 0..100, `findings_json`, `stats_json`. |
| `AsoSuggestion` `aso_suggestions` | proposals: `app_id`, `store`, `locale`, `field`, `kind` ("ai"|"rule"), `current_text`, `suggested_text`, `rationale`, `checks_json` (limit/rule validation of the suggestion), `status` ("proposed","accepted","dismissed"), `model`, `listing_hash`, `requested_by`, `decided_by`, `decided_at`. "accepted" means "the user will apply it manually in the store". |
| `AsoKeywordIdea` `aso_keyword_ideas` | from reviews: `app_id`, `locale`, `term`, `category` ("existing_feature","use_case","strength","descriptive","requested_feature"), `mentions` int, `rating_avg` decimal, `evidence_json` (≤5 review ids), `status` ("suggested","accepted","dismissed"), `generated_at`. Unique `[:app_id,:locale,:term]`. |

### Policies (Ash)

* Standard: SystemActor bypass; read = `TenantMember` + `AccessibleApp(app_id)`; write = `TenantAdmin` (+ `TenantEditor` for ASO suggestion status/keyword idea status, ASO analyses requests are domain-code not resource writes).
* **Financial** (new checks in `MetriOwl.Sales.Checks`): `Financial` (simple check: `Actor.financial?/1`), `FinancialRows` (filter check: non-financial actors only see rows with `financial == false`). `SalesFinanceLine`: read requires `Financial` **and** `app_ids == :all`. `SalesFact`/`SalesDaily`: money fields (`developer_proceeds`, `customer_price`, `proceeds_total`, `customer_total`, `proceeds`, `refund_proceeds`) via `field_policies` only for `Financial` (others get `%Ash.ForbiddenField{}`/nil). `SalesInsight`: `FinancialRows`. `SalesReport.finance_json`: field policy.
* `SalesSource`, `SalesImport`, `SalesAlertRule`, `SalesFinancialAccess`: tenant admin only (rules readable by members).
* `Actor` gets `financial?: false` (struct field) + `Actor.financial?/1` (true for `:system`, admins, and users with a `sales_financial_access` row; `:api_token` → false). `Auth.Access.actor_for_user/3` fills it.
* Raw-SQL aggregations (`MetriOwl.Insights.SQL`) bypass Ash: **every** function in `Sales.Metrics`/`Combined`/… takes the actor, restricts to `Sales.Access.scope(actor).app_ids`, and omits all money keys unless `financial?`. Tests with two tenants and a restricted + non-financial viewer are mandatory.

## Public interfaces (stub modules exist from the foundation step; owners keep signatures, may add functions)

```elixir
# Access (agent 1) – lib/metriowl/sales/access.ex
Sales.Access.scope(actor)            :: %{app_ids: :all | [String.t()], financial?: boolean}
Sales.Access.financial?(actor)       :: boolean
Sales.Access.list_grants(actor) / grant(actor, user_id) / revoke(actor, user_id)  # admin + audit "sales.financial_access_granted/revoked"

# Sources, sync (agent 2)
Sales.Sources.list(actor) / get(actor, id)
Sales.Sources.connect(actor, attrs)            :: {:ok, source} | {:error, UserError.t()}   # attrs: connection_id, vendor_number, sales_enabled…, history_from
Sales.Sources.update(actor, id, attrs) / disconnect(actor, id) (keeps data) / purge(actor, id) (deletes all data, step-up in UI)
Sales.Sources.check_access(actor, id)          :: {:ok, capabilities_map} | {:error, UserError.t()}   # probes sales/finance/analytics permissions, stores capabilities_json
Sales.Sources.request_analytics(actor, id, opts \\ []) :: {:ok, tally} | {:error, UserError.t()}   # adopts/creates analytics requests of all apps; admin_key: one-off Admin key, never stored (new apps: Sales.Sync does it automatically)
Sales.Sources.request_resync(actor, id, from_date, to_date) :: :ok | {:error, UserError.t()}
Sales.Sources.status(actor)                    :: [%{source: …, freshness: …, gaps: [Date.t()], pending_imports: n, last_error: …}]
Sales.Sync.run_tenant(tenant_id, opts \\ [])   :: :ok         # called by Workers.SalesSync; imports then calls Insights.run_tenant/1 and Alerts.run_tenant/1
Sales.Aggregates.rebuild(tenant_id, source_id, dates :: [Date.t()]) :: :ok

# Metrics (agent 3) – all take the actor, return plain maps (no Ash structs); filters map:
#   %{app_ids: nil|[id], from: Date, to: Date, granularity: :day|:week|:month|:year,
#     compare: :previous_period|:previous_year|:none, country: nil|"DE", platform: nil|"ios"|…, currency: nil|"EUR"}
Sales.Metrics.overview(actor, filters)    :: %{filters:, kpis: %{current:, previous:, delta:}, series: [bucket], currencies: [..], availability: availability}
Sales.Metrics.by_country(actor, filters) / by_platform(actor, filters) / by_product(actor, filters) :: [row]
Sales.Metrics.apps_overview(actor, filters) :: [%{app: …, kpis:, delta:, sparkline: [..]}]
Sales.Metrics.funnel(actor, filters)      :: %{impressions:, page_views:, first_downloads:, redownloads:, conversion: %{…definition…}, series:, by_country:, availability:}
Sales.Metrics.subscriptions(actor, filters) :: %{events: …, states: …}
Sales.Metrics.payouts(actor, filters)     :: {:ok, %{months: [..]}} | {:error, :forbidden}   # financial only
Sales.Metrics.availability(actor, filters) :: %{status: :ok|:empty|:stale|:partial|:no_source, last_success_at:, data_through:, missing_days: [..], note: …}
Sales.Combined.series(actor, filters)     :: %{buckets: [%{date, downloads, proceeds, review_count, avg_rating, negative_reviews, releases: […]}], …}
Sales.ReleaseImpact.compare(actor, app_id, opts) :: [%{release: …, before: kpis, after: kpis, window_days:, confidence:, caveats:}]
Sales.Insights.run_tenant(tenant_id) :: :ok            # detects + upserts SalesInsight
Sales.Insights.list(actor, opts) / acknowledge(actor, id)
Sales.Reports.generate_due(tenant_id, now) / list(actor, opts) / get(actor, id)
Sales.Export.csv_stream(actor, kind, filters) :: {:ok, Enumerable.t(), filename} | {:error, UserError.t()}
Sales.AISummary.explain(actor, insight_or_report) :: {:ok, text} | {:error, UserError.t()}   # evidence-bound, via AI.OpenAI.respond/4, operation "sales_insight"
Sales.DemoData.seed(ctx)                      :: :ok   # called from DemoSeed workspace step, synthetic data only

# Alerts (agent 6)
Sales.Alerts.run_tenant(tenant_id) :: :ok
Sales.Alerts.list_rules(actor) / save_rule(actor, attrs)
Sales.ReportDelivery.deliver_due(tenant_id) :: :ok

# ASO (agent 4) – all take the actor, check app access
ASO.MetadataSync.sync_tenant(tenant_id) / sync_app(actor, app_id)  :: {:ok, summary} | {:error, UserError.t()}    # Apple appInfo+version localisations; Google Play listings (edit opened and deleted, never committed)
ASO.Listings.list(actor, app_id) / save_manual(actor, app_id, store, locale, attrs) / history(actor, app_id, store, locale)
ASO.Rules.analyze(listing_map, opts) :: %{score:, findings: [%{id, severity, field, message_de, message_en, …}], stats: …}   # pure, no DB
ASO.Analyses.run(actor, app_id, opts) :: {:ok, [analysis]} ; ASO.Analyses.latest(actor, app_id)
ASO.KeywordIdeas.generate(actor, app_id, opts) / list(actor, app_id, opts) / set_status(actor, id, status)
ASO.Suggestions.generate(actor, app_id, store, locale, fields, opts) :: {:ok, [suggestion]} | {:error, UserError.t()}   # AI, operation "aso_suggest"
ASO.Suggestions.list(actor, app_id, opts) / decide(actor, id, :accepted|:dismissed) / compare(suggestion) :: variant diff
ASO.Localization.overview(actor, app_id) :: %{locales: […], missing: […], duplicates: […], mismatches: […], limits: …}
ASO.Localization.suggest(actor, app_id, from_locale, to_locale, fields) :: {:ok, [suggestion]}
ASO.Conversion.report(actor, app_id, filters) :: %{before_after: [..], by_country: [..], availability: …}
```

Result bucket shapes are defined in the `@moduledoc`/`@type` of each stub module; the stubs return well-formed *empty*
results (never fake numbers).

## Import behaviour (agent 2) – facts from the Apple documentation (checked 2026-11-04)

* **Auth**: JWT ES256, `kid`, `aud=appstoreconnect-v1`, lifetime ≤ 20 min (team key: `iss`; individual key: `sub="user"`).
  Reuse `Reviews.AppStore.token/2`; cache the token per connection (~15 min) for backfills. Rate limit: header
  `X-Rate-Limit: user-hour-lim:3500;user-hour-rem:500;`, HTTP 429 `RATE_LIMIT_EXCEEDED` → set `rate_limited_until`,
  stop the pass, retry later; pace requests, keep a safety margin when `user-hour-rem` is low.
* **Requests** only via `MetriOwl.ExternalHTTP.vendor_request/3` (gzip comes back raw: `:zlib.gunzip` with a size cap,
  e.g. 256 MiB decompressed; compressed cap larger than the 16 MiB default if needed). Same-origin guard for any URL.
  Analytics segment URLs are pre-signed S3 URLs (valid 5 min) – download immediately via the vendor path with an
  explicit host allow-check (https, `amazonaws.com`/Apple CDN host from the response, no redirects to elsewhere).
* **Sales and Trends** `GET /v1/salesReports` `filter[frequency]=DAILY&filter[reportType]=SALES&filter[reportSubType]=SUMMARY
  &filter[vendorNumber]=…&filter[reportDate]=YYYY-MM-DD&filter[version]=1_0` (omit/adjust on 400 "latest version is X").
  Needs role Sales/Finance/Admin/Account Holder. Daily reports are available after ~8 am PT next day and kept **one year**
  → initial backfill fetches up to 365 days (newest first; config `history_from`), then incremental from
  `sales_synced_through + 1` up to "yesterday PT". **404 = no sales that day or not yet published**: for days older than
  2 days treat as "no data" (`not_available`, retried only on resync), for yesterday/day-before retry later; never an error
  and never a zero row. Re-fetch the last 7 days each pass and compare checksums (Apple corrections) → update the import
  `revision`, rebuild facts of that day **replace-by-day in one transaction** (delete the day's facts of that import, insert, rebuild `sales_daily`).
  Columns (parse by header name, tab separated, first line header): Provider, Provider Country, SKU, Developer, Title,
  Version, Product Type Identifier, Units, Developer Proceeds, Begin Date, End Date (MM/DD/YYYY), Customer Currency,
  Country Code, Currency of Proceeds, Apple Identifier, Customer Price, Promo Code, Parent Identifier, Subscription
  (New/Renew), Period, Category, CMB, Device, Supported Platforms, Proceeds Reason, Preserved Pricing, Client, Order Type.
  Units negative = refunds; proceeds are per unit. Validate: required headers present, numeric parsing, dates; a file with
  unexpected headers → import `status: "error"` with a clear message, nothing written.
* **Subscription event / state** (`reportType=SUBSCRIPTION_EVENT|SUBSCRIPTION`, subType `SUMMARY`, version `1_3`, DAILY)
  → `sales_subscription_events` / `sales_subscription_states` (same availability rules).
* **Finance** `GET /v1/financeReports` `filter[regionCode]=…&filter[reportDate]=YYYY-MM&filter[reportType]=FINANCIAL&
  filter[vendorNumber]=…` (Apple *fiscal* month; region codes e.g. `ZZ` consolidated, `EU`, `US`, `WW` …; role Finance/Admin/
  Account Holder). Only when `finance_enabled` and the probe says allowed. Fiscal month report is published after the
  fiscal month closed (about the first Friday of the next fiscal month); retry monthly until available. Money columns:
  Quantity, Partner Share (per unit), Extended Partner Share, Partner Share Currency, Sale or Return, Country of Sale,
  Customer Price/Currency … After the data rows of `ZZ` come `Total_Rows` and a summary per country with its own header
  line (not documented by Apple; skipped, `Total_Rows` counts the data rows only). There is no parent column either: lines
  of in-app purchases and subscriptions carry their own Apple ID and SKU and get their app from `sales_products` (Apple ID,
  then SKU), at import or by `Importer.relink/2` at the start of the next pass. `payouts/3` sums the lines of an app into
  one row titled with the app name; lines without an app stay one row per product with the report title. The report is
  *earnings per fiscal month*; the actual bank transfer is not exposed.
* **Analytics Reports** (needs an `ONGOING` `analyticsReportRequests` per app; **creating a request needs the Admin
  role, listing/downloading works with Sales/Finance/Admin**): `POST /v1/analyticsReportRequests` (accessType ONGOING; a
  one-time snapshot for history is optional, 409 STATE_ERROR must be handled), `GET /v1/apps/{id}/analyticsReportRequests`,
  `GET …/{id}/reports?filter[category]=APP_STORE_ENGAGEMENT|COMMERCE`, `GET /v1/analyticsReports/{id}/instances?filter[granularity]=DAILY`,
  `GET /v1/analyticsReportInstances/{id}/segments` (`url`, `checksum` MD5, `sizeInBytes`; gzip TSV; several segments possible).
  First data arrives 24–48 h after the request; completeness 2–3 days. **A newer `processingDate` instance replaces older data
  for the same `Date` values – replace, never merge.** Requests can become `stoppedDueToInactivity` → recreate (only if
  the key may). Imported reports: "App Store Discovery and Engagement Standard" (Date, App Name, App Apple Identifier,
  Event [Impression|Page view|Tap], Page Type, Source Type, Engagement Type, Device, Platform Version, Territory,
  Counts, Unique Counts) and "App Store Downloads Standard" (Date, App Name, App Apple Identifier, Download Type
  [First-time Download|Redownload|Manual update|Auto-update|Restore], App Version, Device, Platform Version, Source Type,
  Page Type, Pre-Order, Territory, Counts). Privacy: Apple omits rows with <5 users → absent row = withheld, **not zero**.
  Request setup is an explicit admin action ("Analytics-Berichte anfordern"), never silent.
* **Official definitions** (show them in the UI, tooltips/footnotes): Impressions = app viewed on Today/Games/Apps/Search tabs for
  more than one second (includes product page views); Product Page Views = times the product page was viewed; Conversion
  Rate (Apple) = total downloads and pre-orders ÷ **unique device impressions**; First-time downloads; Redownloads
  (excl. auto-updates/restores); Total downloads = first-time + redownloads. Our figures are derived from Standard report
  rows, unique counts are not additive across source types, so label any ratio with its exact formula and never claim it
  equals Apple's dashboard.
* **Resilience**: every report fetch is its own idempotent unit (unique `sales_imports` row); Oban job `Workers.SalesSync`
  (queue `sales`, `max_attempts: 3`, unique per tenant while queued/executing), step isolation via `TenantJob.step/3`,
  per-pass time budget (~4 min) and request budget, resumable (`sales_synced_through` only advances over a contiguous run of
  `complete`/`not_available(old)` days), backoff with `rate_limited_until`, `Retry-After`, 5xx → retry next pass, 401/403 →
  `status: "attention"` + friendly error (never retry in a tight loop). Demo sources and `DemoMode.outbound_allowed?() == false` → skip.
  A node-global lock per source (see `Reviews.Poller`) prevents concurrent passes. "Sync now" and resync are noted in
  `resync_requested_at` (`Sales.SyncRequest`): a request newer than the last start of a pass forces the next pass; one made
  during a pass leads to one more pass right after it. A waiting job is brought forward (`SalesSync.enqueue_now/2`).
* **Deletion/deactivation**: connection disabled → source `paused` (data kept); connection deleted → FK nilify → `disconnected`
  (data kept, read-only); `Sources.purge/2` deletes the source and (cascade) all of its data; app deleted → its facts cascade.
  All audited (`sales.source_connected|updated|disconnected|purged`, `sales.sync_requested`).

## ASO facts (agent 4)

* Apple metadata (read only): `GET /v1/apps/{id}/appInfos?include=appInfoLocalizations` (name ≤ 30, subtitle ≤ 30),
  `GET /v1/apps/{id}/appStoreVersions?filter[platform]=IOS` → `GET /v1/appStoreVersions/{id}/appStoreVersionLocalizations`
  (description ≤ 4000, **keywords ≤ 100 bytes**, each keyword > 2 chars, comma separated, promotionalText ≤ 170, whatsNew ≤ 4000).
  Prefer the live version, else the editable one; record the version/state in `version_label`. Needs an App Manager/Admin/
  Developer capable key – on 403 mark the listing source `manual` possible and say what is missing.
* Google Play: title ≤ 30, short description ≤ 80, full description ≤ 4000 (verify in `docs`). Listing read needs
  `androidpublisher` edits: `edits.insert` → `edits.listings.list` → `edits.delete` (**never commit**). On failure fall back to manual entry.
* Manual entry/paste of listing texts is supported for both stores (needed when the API role is missing).
* Rule checks (no AI): length limits per field/store, empty fields, keyword field duplicates / words repeated from title or subtitle /
  spaces after commas wasting bytes / plural-singular duplicates, title stuffing, subtitle duplicates title, description:
  first-paragraph length, readability (sentence length, German/English heuristics), repeated terms, ALL CAPS, emoji/special
  characters, prohibited claims ("#1", "best", "free" in title, store names, competitor names, price/promotion terms), URL
  presence, localisation completeness (missing locales vs app's primary locale and review languages), identical text across
  locales, language mismatch (detected language of text vs locale), per-locale limits. Every finding has stable `id`, severity,
  field and a de/en message.
* Keyword ideas from reviews: rule-based n-gram/term extraction per review language (stopwords de/en/fr/es/it…, min mentions,
  rating-aware), classification into existing feature (term also appears in description or release notes / in the review as
  praise) vs requested feature (patterns "wish", "missing", "please add", "wünsche", "fehlt", …) vs use case vs descriptive; always
  labelled *Vorschlag*, never with volume/ranking; AI optional only to group/label, bounded by evidence.
* AI (operation names `aso_suggest`, `aso_localize`, `aso_keywords`): `MetriOwl.AI.OpenAI.respond(tenant_id, op, params, user_id:, app_id:)` after
  `OpenAI.configured?/1`; all user text through `AI.Privacy.redact_text/2`; prompt includes only verified facts (current listing,
  `AppMetadataExpectation` expected/unsupported capabilities, top feature terms from reviews, supported platforms) and forbids
  promoting unlisted functions, unverifiable superlatives, competitor names, price claims; output JSON, parsed leniently, **every suggestion is
  re-validated by `ASO.Rules`** (limits, bytes, forbidden terms) and flagged; invalid ones are shown with their violations, not hidden. Add the three
  operations to demo responder (`lib/metriowl/ai/demo_responder.ex` – agent 4 may edit only the new clauses).

## UI (agent 5)

Routes (tenant live session unless noted; `/settings/*` in tenant_admin session):
`/sales` (overview), `/sales/apps/:id`, `/sales/insights`, `/sales/reports` (+ `/sales/reports/:id`), `/sales/payouts` (financial),
`/aso` (apps overview), `/aso/apps/:id` (tabs: listing, analysis, suggestions, keywords, localizations, conversion),
`/settings/sales` (sources, access probe, sync status, resync, analytics request, financial access, alert rules link),
`/settings/sales/alerts` (alert rules), `GET /api/sales/export` (CSV, `session_api`, audited as `sales.exported`).
Filters (URL state, `push_patch`, same style as `/analytics` and the review work queue): period presets (7/30/90/365/custom
from–to), granularity (day/week/month/year), compare (previous period / previous year / none), apps (restricted to
accessible apps), country, platform, currency. States: loading (`assign_async`), empty (no source / no data yet / missing role),
error (friendly `UserError`), stale-data banner, "data through <date> PT" footnote. Charts: server-rendered SVG + hidden accessible
data table (see `InsightsComponents.sparkline/1`), categorical series colours as new tokens in `tokens.css` for light+dark.
Mobile first (≥ 360 px), keyboard operable, `aria-*`, no colour-only meaning. Demo mode: banner "Beispieldaten" via existing demo banner.

## Notifications (agent 6)

New event type `sales_alert` (preferences matrix + constraint migration by agent 1, labels by agent 6). Producers:
`Sales.Alerts.run_tenant/1` evaluates enabled `SalesAlertRule`s against open `SalesInsight`s (never against raw data), skips insights
created by a **historical import** (insight `period_end` older than 3 days or sync marked `backfilling`), dedupes on
`insight_key` + `notified_at` + `cooldown_hours`, caps floods (max N notifications per tenant per hour, then one summary), and
only notifies **recipients with app access**; financial insights only to `financial?` recipients, others get a version without
money (or nothing). Channels, quiet hours and per-user toggles come from the existing preference matrix. Reports:
`Sales.Reports` produce weekly (Mondays after data is complete) and monthly (after the 5th) reports; `ReportDelivery` announces
them as `sales_alert`/`trend_alert`-style notifications and, for the daily digest, reuses the existing e-mail digest.

## Tests (every agent)

ExUnit, `use MetriOwl.DataCase`/`ConnCase`, fixtures in `test/support/fixtures/sales.ex` (agent 1 provides the base; others
may add functions in their own fixture files `sales_*.ex`). HTTP only with `Req.Test.stub(MetriOwl.ExternalHTTP, …)`, gzip
bodies via `:zlib.gzip/1`. Two tenants (`TestTenants.a/0`, `b/0`) for isolation; restricted-app + non-financial viewer for permission tests.
Name tests after the behaviour. Quality gate: `mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`.
Parallel partitions: `MIX_TEST_PARTITION=_<area>`; environment helper: `. /tmp/env.sh` (Elixir 1.19 / OTP 28 on this machine, Postgres 16).
