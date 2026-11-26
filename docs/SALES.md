# Sales analytics, revenue intelligence and ASO-Light

ReviewRelay combines your reviews with the commercial performance of your apps: downloads, units sold, in-app
purchases, subscriptions, proceeds and payouts from App Store Connect, **installs, purchases and earnings from the
Google Play Console reports**, the product-page funnel (impressions, product page views, conversion), automatic
performance insights, periodic reports and a lightweight store listing optimiser (ASO-Light). App Store and Google
Play are shown **together but never merged where their definitions differ** (see *App Store and Google Play
together*). Everything runs inside ReviewRelay: same login, same tenants, same roles, same notification channels, same
AI provider settings and budget, no paid analytics or ASO subscription.

Developer contract and architecture: [`docs/inventory/sales.md`](inventory/sales.md). Technical reference:
[`docs/TECHNICAL.md`](TECHNICAL.md).

## What you get

| Where | What |
|---|---|
| **Sales & revenue** (`/sales`) | store filter (all / App Store / Google Play), KPI tiles with change vs. previous period or previous year, the two stores side by side, time series (day / week / month / year), reviews and sales on one timeline with release and incident markers (per store), per-app overview with store badges, countries, platforms (incl. Android), products, funnel, subscriptions, CSV export |
| **App detail** (`/sales/apps/:id`) | tabs: overview (with the store cards), countries & platforms, funnel (Apple: impressions → product page views → downloads; Google Play: installs, uninstalls, device installs/updates, active-device snapshot), subscriptions, releases (before/after, per store), reviews & revenue |
| **Performance insights** (`/sales/insights`) | rule-based detection of notable changes **per store** with confidence and caveats, store filter; optional AI explanation that is bound to the evidence |
| **Reports** (`/sales/reports`) | weekly (Mon–Sun) and monthly performance summaries with a section per store, changes, notable developments and recommended next steps; finance section only for authorised users |
| **Payouts** (`/sales/payouts`) | Apple Finance reports per fiscal month and region, **and in a section of its own** the Google earnings report per calendar month (authorised users only) |
| **ASO** (`/aso`, `/aso/apps/:id`) | store listing view per locale, rule-based analysis, AI suggestions to review, keyword ideas from reviews, localisations, conversion before/after listing changes |
| **Settings → Stores → Sales data** (`/settings/sales`) | connect App Store Connect and Google Play sources, access check per report type (Google: with the missing Play Console permission), sync status, manual refresh, analytics request (Apple), financial access, alert rules |

The existing ReviewRelay features are unchanged. The public demo (`REVIEWRELAY_DEMO_MODE=1`) contains synthetic sales,
analytics, ASO data, insights and notifications and never contacts Apple, Google or an AI provider.

## Connecting Apple sales data

Sales data uses the same App Store Connect API as the review sync, with its own connection of report access.

1. **Create an API key** in App Store Connect → *Users and Access* → *Integrations* → *App Store Connect API*. A *team*
   key needs the Account Holder or Admin role to be created. Give the key the access it needs (table below).
2. **Add the key in ReviewRelay** under *Settings → Stores → App Store Connect* if you have not done so already. You can
   use the existing connection of your review sync if its key has sufficient access, or add a second connection with a
   dedicated reporting key (recommended: a *Finance* or *Sales* key for reports, kept separate from a more privileged
   key). Keys are stored encrypted per tenant (AES-256-GCM) and never shown again.
3. **Find your vendor number** in App Store Connect → *Payments and Financial Reports* (or *Sales and Trends*, top left).
4. **Connect the source** under *Settings → Stores → Sales data*, form *Connect an App Store source*: pick the connection, enter the vendor number,
   choose which data to import and run **Check access**. The check tells you per report type whether the key may read it.
5. ReviewRelay starts importing in the background. The status card shows the progress, the last successful sync and
   problems in plain language.

### Required permissions

| Data | API endpoint | Minimum key access |
|---|---|---|
| Sales and Trends (downloads, units, proceeds, IAP, subscriptions) | `salesReports` | Sales (*Sales and Reports*), Finance, Admin or Account Holder |
| Subscription events and states | `salesReports` (`SUBSCRIPTION_EVENT`, `SUBSCRIPTION`) | same |
| Finance reports (payouts per fiscal month) | `financeReports` | Finance, Admin or Account Holder |
| Analytics Reports: **requesting** a report for an app the first time | `analyticsReportRequests` (POST) | **Admin** (or Account Holder) |
| Analytics Reports: listing and **downloading** | `analyticsReportRequests`, `analyticsReportInstances` | Sales, Finance or Admin |
| Store listing texts for ASO | `appInfos`, `appStoreVersionLocalizations` (read only) | App Manager, Admin or Developer |

The creation of analytics report requests needs a different (higher) permission than downloading them later. A request
belongs to the app at Apple, not to the key, so it only has to be created once per app:

* With *Analytics reports* switched on, every import takes on apps of the connection that have no request yet: an
  existing live request is adopted (Sales/Finance is enough), otherwise one is created, which only works with an Admin
  key. Each automatic creation is audited (`sales.analytics_requested`, `automatic: true`).
* If the stored key may not create the request, the app is shown as *no Analytics request yet* and checked again a day
  later. *Create requests with a one-off admin key* in the source card takes an Admin team key (issuer ID, key ID,
  `.p8` content) for this single action: it is not stored, logged or audited, only `one_off_key: true` is recorded.
  Afterwards the stored Sales/Finance key keeps downloading.
* *Request analytics reports* does the same for all apps with the stored key.
* Requests that Apple stopped for inactivity are reported and not recreated automatically; the button creates them anew.

## How the import works

* **History.** Apple keeps *daily* sales reports for one year. The first import therefore loads up to 365 days, newest
  first, so recent data appears first. Finance reports are loaded per fiscal month, analytics reports from the first
  available instance. Older data cannot be fetched from Apple; ReviewRelay keeps what it has imported.
* **Ongoing sync.** About every 30 minutes the worker checks what is due. Apple publishes the previous day's report in the
  morning Pacific time; ReviewRelay retries until it appears.
* **Corrections.** The last 7 days are re-fetched on every pass. If Apple changed a report (checksum differs), the day
  is replaced atomically (never added on top), the import revision is increased and the daily aggregates are rebuilt.
  Analytics instances with a newer processing date replace older ones for the same dates.
* **No duplicates.** Every report is an idempotent unit: a unique import reference per source, report type, period and
  discriminator, and a deterministic row key per normalised row. Re-running, resyncing or running twice changes nothing.
* **Missing is not zero.** A `404` from Apple means "no sales that day" or "not published yet". Recent days are retried;
  older days are marked *not available* and shown as a gap, never as `0`. Analytics rows that Apple withholds for privacy
  (fewer than 5 users) are absent, not zero.
* **Rate limits and errors.** The hourly API limit of the key is respected (`X-Rate-Limit`), a `429` pauses the source
  until the limit resets, `5xx` errors retry on the next pass, `401/403` set the source to *needs attention* with an
  explanation (no tight retry loops). Every pass has a time and request budget and resumes where it stopped.
* **Manual refresh.** *Sync now* runs a pass immediately. *Resync* re-imports a date range of daily reports. Finance
  months and analytics instances are refreshed by the normal passes.
* **Dates and currencies.** Apple report days are **Pacific time** days and are stored as dates. Amounts keep the
  currency of the report (*proceeds currency* / *customer currency*). **Currencies are never converted**; totals are shown
  per currency. Some storefronts bill customers in the local currency and pay proceeds in another (e.g. USD): their
  customer billing is shown under the customer's currency, their proceeds under the proceeds currency. Days imported
  before this was handled (November 2026) left such billing out; a *Resync* of those days rebuilds it.
* **Disconnecting.** Disabling the App Store Connect connection pauses the source. Deleting the connection keeps the
  imported data read-only (*disconnected*). *Delete all data* in the settings (admin, step-up) removes the source and all
  its imported data. Deleting an app removes its sales data.

## Metrics: what the numbers mean

ReviewRelay keeps these terms apart on purpose.

| Term | Meaning | Source |
|---|---|---|
| **Downloads** | first-time downloads + re-downloads of the app (gross units of app rows; updates are not downloads) | Sales and Trends |
| **First-time downloads / Re-downloads** | split by Apple's product type identifiers (`1`, `1F`, `1T`, `F1` …; `3`, `3F`) | Sales and Trends |
| **Units sold** | net units of paid app downloads, in-app purchases and subscriptions (refunds reduce it) | Sales and Trends |
| **Transactions** | number of report rows / purchases | Sales and Trends |
| **Customer billing** | `customer price × units` in the customer's currency (may include taxes); informational. It can differ from the proceeds currency (some storefronts bill locally and pay out in USD): such amounts appear under the customer's currency | Sales and Trends |
| **Proceeds** | `developer proceeds × units` in the proceeds currency, **after** Apple's commission and taxes; not your payout | Sales and Trends |
| **Refunds** | negative units and their proceeds, shown separately | Sales and Trends |
| **Payouts / earnings per fiscal month** | partner share per fiscal month and region from the Finance reports. Apple's fiscal months differ from calendar months and the money transfer itself is not part of the API | Finance reports |
| **Impressions** | times your app was viewed on the Today, Games, Apps or Search tabs for more than one second (Apple definition, includes product page views) | Analytics Reports |
| **Product page views** | times the product page was viewed | Analytics Reports |
| **Conversion rate (Apple)** | total downloads and pre-orders ÷ unique device impressions | Apple definition |

ReviewRelay computes conversion figures from the *Standard* analytics rows. Unique counts cannot be added across source
types, so every derived ratio is labelled with its exact formula (for example *first-time downloads ÷ product page
views*) and is **not** claimed to be identical to the number in App Store Connect. The footnote on each page names the
data it is based on and the last complete Apple report day.

### Availability and delays

* Daily Sales and Trends reports: next morning (Pacific time); weekly on Mondays; monthly about 5 days after the month.
* Analytics reports: the first report arrives 1–2 days after the request; a day is complete after about 2–3 days.
  Recent days are therefore drawn dashed / marked *incomplete* and never used as an insight baseline.
* Finance reports: after the fiscal month closed (about the first Friday of the next fiscal month).
* Pages show a **stale data** banner when the newest day is more than two days behind and an explanation when a source
  is paused, rate limited or needs attention.

## Google Play

Google Play data is imported as a **second source of the same module**: it lands in the same tables as the Apple data
(`platform: "android"`, `store: "google_play"`) and is kept apart from Apple wherever the semantics differ. Google offers
no sales API like Apple's; the Play Console writes **bulk reports as files into a Cloud Storage bucket** that belongs to
your developer account, and ReviewRelay reads those files (read only, nothing is ever written to Google).

### Setup

1. **Find the bucket ID** in the Play Console under *Download reports* (button *Copy Cloud Storage URI*). It looks like
   `pubsite_prod_rev_01234567890987654321`. Pasting `gs://pubsite_prod_rev_…/` is fine, the ID is extracted.
2. **Use the service account of your Google Play connection** (*Settings → Stores → Google Play*, the one the review sync
   uses). In the Play Console under *Users and permissions* the service account's e-mail address must be invited with the
   **account-level** permissions below. An app-level grant is not enough for the bulk-report bucket (UNVERIFIED, but the
   usual reason for a `403`). ReviewRelay requests only the OAuth scope `devstorage.read_only`.
3. **Connect the source** (`Sales.Sources.connect/2` with `store: "google_play"`, the Google Play connection and the bucket
   ID) and run **Check access**: the check lists one object per report type and tells you per type whether it is
   readable (`ok`), permitted but still empty (`empty`), or missing a permission (`forbidden`, with the name of the
   permission). One source per bucket; `history_from` defaults to 24 months back. In the interface this is the form
   *Connect a Google Play source* under *Settings → Stores → Sales data* (connection, bucket ID or pasted `gs://…` address,
   report types); the page explains the steps and the permissions - with the note *according to Google's documentation,
   please check in your Play Console* because Google's permission names and requirements can change.

| Report | Bucket path | Play Console permission |
|---|---|---|
| Estimated sales | `sales/salesreport_YYYYMM.zip` | *View financial data* (and *Download bulk reports*) |
| Earnings | `earnings/earnings_YYYYMM_*.zip` | *View financial data* |
| Install statistics | `stats/installs/installs_<package>_YYYYMM_{overview,country}.csv` | *Download bulk reports* |

The names of the Play Console permissions are shown in the language of your Play Console and may change; the check
reports the missing report type, not a permission name you have to match.

### What is imported

| Data | Stored as | Notes |
|---|---|---|
| Orders (charges, refunds) | `sales_facts` / `sales_daily` (`platform: "android"`) | one fact per order row; kinds `download` (paid app purchase), `iap`, `subscription`; refunds are negative units; subscription renewals are told from new subscriptions by the order number (`…..0`, `..1` are renewals) |
| Earnings | `sales_finance_lines` (`store: "google_play"`, `region_code: "GP"`) | one line per transaction type (*Charge*, *Charge refund*, *Google fee*, *Tax* ...), amounts in the merchant currency with the report's sign; fees, taxes and refunds are separate lines |
| Install statistics | `sales_engagement` | measures `install_user`, `uninstall_user`, `install_device`, `uninstall_device`, `update_device`, `active_device`; `overview` = all countries (`source_type: "overview"`), `country` = per country (use one of the two, never add them up); only for apps whose package name is set |

Buyer city, state and postal code are never read or stored. Order numbers are only part of the row key and are not stored.

### Money: what exists and what does not

* **Customer billing** (the amount charged to the buyer, including taxes, in the **buyer's currency**) exists and is
  stored as `customer_price` / `customer_total` with `customer_currency`. It is **financial data** exactly like Apple
  proceeds: only administrators and users with financial access see it. Currencies are never converted.
* **Developer proceeds per sale do not exist** in Google's sales report. `proceeds`, `refund_proceeds`, `developer_proceeds`
  and `proceeds_total` of Google rows are therefore **unknown (`NULL`), never `0`**, and a currency without known
  proceeds does not appear in proceeds totals. Google's real earnings (after Google's fee and taxes) are in the
  earnings lines and are shown as monthly earnings, not per sale.
* The payout view reads earnings **per calendar month** (UTC), separate from Apple's fiscal months. Actual bank
  transfers are not part of the bulk reports.

### Definitions: installs are not Apple downloads

* **Daily user installs** (`install_user`) are users who installed the app on at least one device that day; **daily device
  installs** (`install_device`) count installs per device (a user with two devices counts twice). Neither is the same as
  Apple's *first-time downloads* or *total downloads*; the interface must not add them to Apple downloads without the
  label of the measure.
* Google does **not** report free installs in the sales report, only paid purchases (kind `download` with customer
  billing). Free-app volume comes from the install statistics only.
* **Active device installs** (`active_device`) is a snapshot of the day (devices on which the app is installed and
  active). It is not additive over days.
* Not available from the bulk reports: exact developer proceeds per sale, **re-downloads** (Google has no Apple-style
  re-download count), impressions and product page views (store listing performance exists as separate files; the
  measures `listing_visitor` and `listing_acquisition` are reserved but not imported yet), subscription state reports.

### Delays, freshness and days

* Google writes **one file per month** that grows during the month and is updated daily; closed months can still be
  corrected for some days. A day's orders therefore appear with the next update of the month file, not as a separate daily
  report. Every pass compares the MD5 of each file in the bucket listing with the stored import; only **new or changed**
  files are downloaded, newest month first. Because the comparison is free (one listing), corrections of past months
  are found without re-downloading anything.
* A changed file **replaces** its rows as a whole in one transaction (never added on top); the daily aggregates of the
  affected days are rebuilt and the import `revision` increases.
* `sales_synced_through` = the last day covered by the newest imported sales file: the last day of a closed month, the
  date of the latest order row in the running month. It does not claim that older months are complete; missing months
  are listed in the source status.
* **Time zones.** Orders carry `Order Charged Date` in **UTC** (documented by Google); Apple's report days are Pacific
  days. Install statistics use the day of the report, documented by Google as Pacific time (UNVERIFIED). Dates are
  stored as they are; nothing is shifted. When Apple and Google are shown together, the day axes differ by up to a day.
* The Play Console keeps the history since the account's start in the bucket (UNVERIFIED); ReviewRelay imports from
  `history_from` (default 24 months) and keeps what it has imported.
* Rate limits and errors: `429` pauses the source until the limit resets, `5xx` retries on the next pass, `401`/`403`
  set the source to *needs attention* with the missing permission named, `404` on the bucket means a wrong bucket ID.
  A pass has a time and request budget and resumes where it stopped; nothing loops.

### Security

The service-account key never leaves the server: the access token is requested with the read-only scope, cached in memory
for at most 50 minutes and never logged. All requests go to `storage.googleapis.com` over HTTPS (no redirects), size
limits apply to the download and to the unpacked data (ZIP entry and size caps), and report content or upstream text is
never copied into error messages. Connecting, checking, changing, disconnecting and deleting a source are audited
(`sales.source_connected` with `store: "google_play"`, `sales.access_checked`, ...).

## App Store and Google Play together

Both stores can feed the same workspace and even the same app (an app has an Apple ID and/or a Google package name).
The rule is: **combine what means the same, show side by side what does not, never invent equivalence.**

### Definitions side by side

| Measure | App Store | Google Play | Combined? |
|---|---|---|---|
| **Downloads** | first-time + re-downloads of app rows (Sales and Trends) | does not exist | no - Apple only (`nil` for Google, never 0) |
| **Installs** | not reported | daily **user installs** (`install_user`: users who installed on at least one device that day), install statistics, `overview` rows | no - Google only |
| **Uninstalls / device installs / device updates** | not reported (Apple "updates" are a different count) | `uninstall_user`, `install_device`, `update_device` | no |
| **Active devices** | - | snapshot of one day (`active_device`), **not additive** | never added over days |
| **Paid app purchases** | a download row with proceeds is a *paid* unit | a `download` row of the sales report = a *purchase* (free installs are not in the report) | yes, as **units sold** |
| **Units sold** | paid apps + IAP + subscriptions, net of refunds | the same definition | **yes** |
| **Transactions, refunds** | report rows / returned units | report rows / refunds (partial refunds count as one refunded unit, UNVERIFIED) | **yes** |
| **Customer billing** | `customer price × units`, incl. taxes, customer currency | the amount charged to the buyer, incl. taxes, buyer currency | **yes, per currency** (never converted) |
| **Proceeds** | developer proceeds after Apple's commission | **not reported per sale** - unknown, never 0 | no - Apple only |
| **Earnings / payouts** | Finance reports per **fiscal month** | earnings report per **calendar month** (lines: charge, refund, Google fee, tax) | no - two sections |
| **Impressions, page views, conversion** | Analytics reports | not in the files read today | no - Apple only |
| **Day** | Pacific report day | UTC order day; install day of the report (zone UNVERIFIED) | axes may differ by a day |

### What you see where

* **Filter bar:** *Store* chips (all / App Store / Google Play, only when two stores have a source) and the platform
  *Android*; both live in the URL (`?store=google_play&platform=android`).
* **Key figures:** downloads (App Store) and installs (Google Play) are separate tiles; units sold, refunds, transactions
  and customer billing are combined and say so; proceeds are labelled *App Store*. Every figure in the cards below shows
  the per-store value.
* **App Store and Google Play side by side:** one card per store with its own measures, purchase counts (paid apps,
  in-app purchases, new/renewed subscriptions), customer billing, proceeds (App Store) or the note that Google reports none,
  the Google earnings lines of the period (not netted) and the **availability of that store** (data through …).
* **Charts:** stable colour per store (App Store blue, Google Play green, combined units orange, combined billing
  purple), legends name the series, tables for screen readers list every value.
* **Apps overview:** store badges, Apple downloads and Google installs as two figures with two sparklines.
* **Funnel tab:** the Apple funnel and - separate - the Google install statistics with country table; impressions and page
  views of Google are shown as *not reported*.
* **Releases:** every release belongs to one store; the before/after windows read that store's figures
  (downloads for the App Store, installs for Google Play).
* **Combined timeline:** Apple downloads and Google installs as two lines, reviews of both stores (average rating per
  store when both have reviews), release markers named with their store.

### Coverage: when is a combined figure valid?

Each store has its own imported days (Apple: report days; Google: the months with a complete sales-file import, the running
month up to its newest order day). A **combined figure is only complete for days that every active store has imported**:

* buckets with days outside that set are drawn as incomplete;
* the change against the comparison period is computed over the days up to the last day both stores cover (the note under
  the tiles names that day) - a store that lags a day behind cannot make the newest days look like a collapse;
* the availability banner names the lagging store; the status of the combination is *partial* when the stores differ;
* insights never use days a store has not imported, and a store that is backfilling or stale is skipped on its own while
  the other one is still evaluated.

### Insights, alerts, reports, export

* **Insights run per app and store:** downloads rules for the App Store (`metric: "downloads"`), the same rules on
  Google **installs** (`metric: "installs"`, kind `downloads_drop`/`downloads_surge`), conversion for the App Store only,
  units sold per store, proceeds for the App Store, and **customer billing per currency** (`metric: "customer_billing"`,
  financial) for apps that sell on Google Play - across both stores when the app is in both (`store: "all"`, only days
  both stores imported). Keys stay as before for the App Store and end with `|google_play` / `|all` otherwise; every
  insight carries `store`, titles and texts name it.
* **Alerts** name the store in the title (Google Play / both stores) and in the first line of the body; a failing Google
  source alerts administrators with the localised cause (`gp_*`); a Google source that is still warming up does not hold back
  App Store alerts. Financial Google insights only go to financial recipients.
* **Reports** have a section per store (counts) and, for authorised readers, customer billing per store; the summary
  names Apple downloads and Google installs separately.
* **CSV export** has a `store` column (`daily`, `daily_detail`, `platforms`, `products`, `payouts`; `stores` in
  `countries`), the new kind `installs` (Google install statistics), and `payouts` lists Apple fiscal months and Google
  earnings lines (per transaction type) in one file told apart by `store`. Proceeds columns of Google rows are empty.
* **AI explanations** are told the store and that Apple downloads and Google installs must not be added or compared.

### Payouts

`/sales/payouts` (financial actors only) shows two sections that are never mixed: *Apple fiscal months* (per region and
currency) and *Google Play: earnings per calendar month* - per merchant currency and transaction type exactly as reported,
labelled *Berechnet aus dem Google-Earnings-Bericht / Calculated from the Google earnings report*. **No net amount is
computed**, because the sign of fee and tax lines is not verified; neither section is a bank transfer.

### Demo

The demo workspace contains a synthetic Google Play source next to the App Store one for the apps that have a Google
package (Kochbuch Pro, Haushaltsbuch Plus): purchases and refunds in EUR/CHF/GBP/USD/PLN, install statistics (overview
and country), monthly earnings lines and insights that fit the demo release notes (a purchase dip with more refunds after
Kochbuch Pro 5.2.1, halved in-app purchases for Haushaltsbuch Plus). Nothing leaves the server.

## Earnings, charts and the personal overview

Concept and decisions: [SALES_DASHBOARDS_CONCEPT.md](SALES_DASHBOARDS_CONCEPT.md).

* **Earnings** ("Einnahmen") are what you keep: App Store proceeds of the sold rows (before refunds) and, for Google
  Play, the earnings report lines of the transaction day. Days of a month Google has not settled yet are estimated:
  the customer billing of the sales report times the quote "net earnings ÷ charged amount" of the last three settled
  months (per app and buyer country, falling back to app and currency, then currency, then a fixed 0.70). The real
  figures replace the estimate when the earnings report arrives. **Refunds** are shown next to the earnings, never
  subtracted.
* **Amounts** (filter, stored per saved view): per currency (default, nothing converted), converted into the target
  currency with the ECB reference rate of each day, or the actual payouts per month. The team's target currency is set
  by admins under *Settings → Earnings goal & currency*; everyone can pick another one for themselves on `/sales`.
  Exchange rates are fetched from the ECB every 6 hours (server-wide, table `exchange_rates`); an amount in a currency
  without a rate is listed separately, never dropped. Reports, alerts, MCP and the CSV export stay per currency.
* **Chart blocks** on `/sales`: add as many as you like (at most 12 blocks are visible at once), pick the measure
  (earnings, refunds, units sold, downloads, installs, new/active/cancelled subscriptions, MRR, earnings per download or
  per active user), the split (app, store, country, type, product), the display (stacked bars, lines, area, by
  weekday), the interval, top 3/5/10 + rest, a comparison line (previous period or year) and layers (releases, average
  rating, days with many 1-star reviews). A click on the legend hides a series, a click on a period opens its details
  (by app, country and product plus the reviews of that period). The preset *Earnings* starts with "earnings per day by
  app".
* **The overview `/`** is personal: move, resize, collapse and hide its blocks, pin charts from `/sales`, switch the
  money mode. Admins publish team templates and mark one as the start for new members. Financial actors get the
  earnings (yesterday = the last day every store has reported, last 7 days, this month), the top apps by earnings and
  the **monthly goal** with a forecast (average of the same weekday over the last 28 days, from 14 days of history).
  Goals are set by admins for the team and optionally per app; a goal applies from its month until it is changed.

## Revenue & review intelligence

Sales data is joined with reviews, ratings, incidents and release information:

* revenue and downloads next to rating, new reviews and negative reviews on one timeline with release/incident markers,
* before/after comparison around releases (equal windows, release day excluded, same-weekday alignment),
* conversion before/after store listing changes,
* comparison of apps within the workspace.

**Correlation is not causation.** The interface, the reports and the AI explanations say "in the same period" and
"coincides with", never "caused by".

### Automatic insights

Insights are produced by transparent statistical rules (`Sales.Insights`), not by AI:

* **Baseline:** the median of the same weekday over the previous four weeks, noise estimated from the median absolute
  deviation (floored at the Poisson level); the observation window is the last 7 complete days.
* **Thresholds:** drops of 25 % or more and surges of 40 % or more with |z| ≥ 2; minimum baseline levels (20 downloads,
  5 units or 10 currency units per day); at least 21 of 28 baseline days of data.
* **Quality guards:** nothing is detected while a source is backfilling, the data is stale or the window is incomplete;
  two or more releases near the window lower the confidence; low-confidence findings never raise notifications.
* **Rules:** sales/proceeds drop and surge, downloads drop and surge, conversion decline while downloads grow, rating
  drop after a release, more negative reviews while revenue rises or sales fall, release effect (≥ 20 % and at least
  medium confidence), sync failures.
* **Determinism:** every insight has a stable key (kind, app, metric, currency, week), so reruns update instead of
  duplicating; resolved insights are not reopened.

An optional **AI explanation** uses your configured AI provider, model and budget. It only receives aggregated figures
(never review texts or customer data), must cite evidence IDs that exist, may only use numbers that are in the supplied
facts, and is rejected if it claims a cause. If the answer does not pass these checks a labelled rule-based text is
shown. In demo mode no AI is called.

## ASO-Light

ASO-Light helps you improve your store listings with the data you have; it is deliberately limited.

* **Not included:** keyword ranking tracking, search-volume data, competitor keyword analysis, revenue estimates of other
  apps, mass scraping of store search results.
* **Listings.** Apple: name, subtitle, description, keywords, promotional text, what's new and URLs per locale are read
  with the App Store Connect API (read only; needs a key with App Manager/Admin/Developer access). Google Play: title,
  short and full description are read through the Play Developer API by opening an edit and deleting it again — an edit is
  **never committed**. If the API role is missing you can enter or paste the texts manually. ReviewRelay never changes
  store listings.
* **History.** Every change of a listing is stored as a snapshot. ReviewRelay knows when it *observed* a change, not when
  it was published.
* **Rule-based analysis (no AI needed).** Character and byte limits per store and field (Apple keywords: 100 bytes),
  empty fields, keyword-field waste (spaces, duplicates, plural forms, words already in title/subtitle), repetition,
  stuffing and shouting, subtitle repeating the title, readability, links, prohibited or misleading claims, language
  mismatch per locale, identical texts in several locales, missing locales (compared with the primary locale and the
  languages of your reviews). Each finding has an ID, severity, field and a German/English explanation. The score is
  `100 − penalties` (error 15, warning 6, info 1).
* **AI suggestions.** Titles, subtitles, descriptions, keywords and localisations through your AI provider (operations
  `aso_suggest`, `aso_localize`, `aso_keywords`). The prompt contains only verified facts: the current listing, store
  limits, the app's expected and *unsupported* capabilities (*Intelligence → App metadata*), frequent review terms
  (redacted) and the supported platforms; the model is told not to promote functions that do not exist, not to use
  unverifiable superlatives, competitor names or price claims. **Every suggestion is re-checked by the rule engine**
  (limits, bytes, forbidden terms); violations are shown, not hidden. Suggestions are displayed for review and are never
  published; "accepted" means you apply the text yourself in the store.
* **Keyword ideas from reviews.** Frequent terms per review language, classified as an existing feature, use case,
  strength, descriptive term or *requested feature* (wishes are not features). They are labelled as suggestions; no search
  volume or ranking is implied.
* **Conversion.** Impressions, product page views, downloads and the derived ratios before/after a listing change with
  equal-length windows, a minimum sample and the correlation caveat; comparison by country where data exists.

## Notifications and reports

A new notification event type **Sales alert** (*My notifications* matrix) uses your existing channels (in-app, e-mail,
push, Telegram), quiet hours, digest and per-user toggles. Alert rules (*Settings → Sales data → Alert rules*) are
configurable per kind and per app: revenue drop, download change, conversion change, change after a release, combined
review/revenue anomaly and sync errors, each with threshold, minimum sample, minimum history, cooldown and minimum severity.

Defaults (editable): revenue drop 20 %, download change 30 %, conversion 15 %, post-release 10 %, combined 15 %.

* **No false alarms from imports:** insights older than 3 days, sources that are still backfilling or imported their first
  report less than 48 hours ago, and sources with less than the minimum history never alert.
* **No duplicates:** one notification per insight until it is resolved and the cooldown passed; a re-notification only for
  a higher severity. Sync problems alert once per failure episode.
* **No floods:** at most five alerts per hour per tenant; further ones are summarised in one notification.
* **Weekly and monthly reports** are generated once the data of the period is complete and announced through the same
  notification system. Financial recipients see proceeds per currency; other recipients get the report without any money.
* An optional webhook event `sales.insight.created` carries identifiers, kind, severity and dates but no figures.

## Security and privacy

* **Financial data is protected separately.** Downloads, engagement and ASO are visible to everyone with access to the
  app. Proceeds, customer billing, payouts and financial insights are only visible to **administrators and to users who
  were granted financial access** (*Settings → Sales data → Financial access*, audited). API tokens never see financial
  data. The protection is enforced in Ash policies (field policies on the money columns, finance lines only for
  financial actors with access to all apps), and again in every aggregate query, the CSV export, notifications, reports
  and AI prompts. A revoked grant (or revoked app access) applies on the user's next request, event or URL patch of an open page, and the user's inbox of sales alerts is cleared.
* **Tenant and app separation.** Every table lives in the tenant schema; every query is scoped to the apps the user may
  access; aggregations never cross tenants.
* **Secrets.** API keys are encrypted per tenant, tokens are short-lived and cached in memory only, nothing sensitive is
  written to logs, audit details or error messages; upstream error text is sanitised.
* **Audit.** `sales.source_connected|updated|disconnected|purged`, `sales.access_checked`, `sales.resync_requested`,
  `sales.sync_requested`, `sales.analytics_requested`,
  `sales.financial_access_granted|revoked`, `sales.alert_rule_saved`, `sales.report_delivered`, `sales.exported`,
  `aso.listing_saved`, `aso.suggestion_decided` and others are written to the audit log.
* **Imported data.** No raw payloads are stored, only normalised rows plus an import reference (period, row count,
  checksum). The data is part of the encrypted tenant backup (admin only), is removed with *Delete all data* and by
  dropping the tenant.
* **AI.** Only aggregated figures and redacted terms are sent; the existing provider, model and cost limits apply; in demo
  mode nothing is sent.
* **Exports.** CSV exports use the same filters and permissions as the pages, neutralise spreadsheet formulas and are
  audited.

## Known limitations

* **Google Play** is imported from the Play Console bulk reports (see the *Google Play* section): customer billing and
  monthly earnings exist, developer proceeds per sale do not (they stay unknown, never zero), free installs are not in the
  sales report, there are no re-downloads. Metrics, charts, insights, reports, alerts, export, payouts and the settings
  form show both stores (see *App Store and Google Play together*). **Everything about the exact file and column layout of the Google reports is UNVERIFIED** against a live
  bucket (Google's documentation could not be reached while this was written): the sales columns (`Order Number`,
  `Order Charged Date`, `Financial Status`, `Product ID`, `Product Type`, `SKU ID`, `Currency of Sale`, `Item Price`,
  `Taxes Collected`, `Charged Amount`, `Country of Buyer`), the earnings columns (`Transaction Date`, `Transaction
  Type`, `Amount (Merchant Currency)`, `Merchant Currency`, `Buyer Country` ...), the install columns (`Daily User
  Installs`, `Daily Device Installs` ... `Active Device Installs`), the UTF-16 encoding of the install files, the values of
  `Financial Status`, `Product Type` and `Transaction Type`, how partial refunds are marked (they count as one refunded
  unit, so refund units can be overstated), the renewal marker `..<n>` in subscription order numbers, whether install days
  are Pacific days, whether transaction times are UTC, the sign of fee/tax lines, and the bucket retention. The parsers
  work by header name, accept extra and re-ordered columns, and refuse a file with a missing required column without
  writing anything, so a different layout shows up as a clear "unexpected format" error instead of wrong numbers.
  Store listing performance files (`stats/store_performance`) and subscription statistics are not imported yet, so a
  Google store-listing funnel (visitors, acquisition) and Google subscription states do not exist in the interface.
* **Two stores on one day axis.** Apple report days are Pacific days, Google orders are UTC days and the install
  statistics use the day of the report (time zone UNVERIFIED); nothing is shifted, so a combined day axis can be off by a
  day. Combined figures are only complete for days that **every** store has imported.
* **No combined "new users".** Apple downloads and Google user installs are different measures; ReviewRelay does not add
  them or put them in one ranking. Customer billing, units sold, transactions and refunds are the combined measures.
* **Google earnings are not netted.** The sign convention of the fee and tax lines is unverified, so the payout view lists
  the lines per transaction type exactly as reported and computes no net amount.
* Google subscription events/states (counts of active subscribers) do not exist; new and renewed Google subscriptions
  are counted from the sales report (by order number) in the store comparison.
* A Google ZIP/CSV is processed in memory: at most 64 MiB compressed, 128 MiB per CSV, 600 000 rows per file; larger
  files are refused with a size error.
* Apple keeps daily sales reports for one year; older history cannot be imported. Analytics history starts with the first
  report request.
* Actual bank transfers are not exposed by Apple's API; the payout view shows the earnings of each fiscal month. The
  region used for finance reports defaults to `ZZ` (consolidated) and can be configured with
  `config :reviewrelay, :sales_finance_regions`.
* Analytics reports: rows withheld by Apple (privacy thresholds) are absent; platform version, app version, pre-order flag
  and campaign are not kept; unique counts are not additive and are only used where they are not collapsed.
* The column layout of Apple's subscription state and event reports follows Apple's documentation; unknown extra columns
  are ignored, missing required columns reject the file (nothing is written).
* Reviews cannot be filtered by country or platform in the combined views.
* Insights are per app (no workspace-wide metric insights); they need at least four weeks of history.
* ASO: language detection and claim lists are heuristics (de, en, fr, es, it, pt, nl); store limits are as documented by
  Apple and Google at the time of writing; a change is known from the time it was observed.
* Sales alerts and report announcements are written in the recipient's language: the UI language the user last used
  while signed in (remembered per user when a page loads; German until the user has opened the app in English). Other
  existing notification producers (reviews, drafts, …) still write German texts.
