<div align="center">

<img src="website/src/favicon.svg" width="72" height="72" alt="MetriOwl logo">

# MetriOwl

**Turn app reviews into replies, decisions and roadmap.**

MetriOwl brings App Store and Google Play reviews and customer feedback into one self-hosted workspace.
AI writes the drafts, your team approves them, and the insights land straight with product.

[Live demo](https://demo.metriowl.com/demo?utm_source=github) · [Website](https://metriowl.com) · [GitHub](https://github.com/entttom/metriowl) · [Docker Hub](https://hub.docker.com/r/entttom/metriowl) · [Deutsch](README.de.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-dashboard-dark.jpg">
  <img src="docs/screenshots/en-dashboard-light.jpg" alt="MetriOwl overview with open reviews, approvals and active issues" width="900">
</picture>

</div>

## Try it in one click

No installation and no sign-up: the **live demo** gives you your own workspace with sample data — three apps,
around 200 reviews, drafts, approvals, incidents and analytics, plus sales for the App Store and Google Play, product analytics and store listings.

**[Start your own demo →](https://demo.metriowl.com/demo?utm_source=github)**

- Only you see what you do there, and you can switch between admin, editor and viewer.
- The AI is simulated, so no AI provider is called and nothing costs money.
- Stores, email, push, Telegram and webhooks are never contacted.
- Your demo is deleted after 24 hours (or a few hours without activity). You can reset it at any time.

## What it does

| | |
|---|---|
| **One inbox for every store** | Reviews from the App Store and Google Play in one place, with saved views, bulk actions and assignments. Load all your apps straight from App Store Connect and the Google Play Console, and merge an Android app with its iOS twin into one product. All store connections live on one **Store accounts** page that shows what already works for each account: reviews, sales and statistics. |
| **AI drafts in your brand voice** | Replies in the reviewer's language that follow your brand rules and learn from the replies you approve. |
| **Quality check and approvals** | Rules decide what needs sign-off. Every draft is scored before it is published. |
| **Feedback beyond the stores** | Collect customer feedback and turn it into feature requests and follow-ups. |
| **Insights and trends** | Trends, recurring topics and an analyst you can ask questions about your reviews. |
| **Sales and revenue** | Downloads, installs, in-app purchases, subscriptions, proceeds and payouts from App Store Connect **and Google Play** side by side and next to your reviews. Personal dashboards you arrange yourself with configurable charts (for example earnings per day by app), amounts per currency or converted with daily ECB rates, a monthly earnings goal with forecast, filters that are remembered across devices, automatic insights and weekly/monthly reports. The overview page is personal too: arrange its blocks and see yesterday's earnings at a glance. [Details](docs/SALES.md) |
| **Product analytics** | How your apps are really used: active installations, sessions, events, feature adoption and retention, received from the official Aptabase SDKs (Swift, Kotlin) by MetriOwl itself – no analytics service, no extra database. [Details](docs/PRODUCT_ANALYTICS.md) |
| **ASO-Light** | Analyse your store listings, get reviewable AI suggestions and keyword ideas from reviews, check localisations and conversion. No paid ASO service needed. |
| **In-app support** | A "Help & Feedback" chat inside your iOS, iPadOS, macOS and Android apps with the open-source MetriOwl SDK (Swift, Kotlin): users send problems, bugs, ideas and questions with photos and, if they agree, diagnostic data, and your team answers from a shared inbox with templates, AI drafts, translation and links to known issues. One-time announcements and optional push notifications reach your app's users too. No user accounts needed. [Details](docs/SUPPORT_SDK.md) |
| **Incidents** | Recurring problems are grouped, rated by severity and tracked against deadlines. |
| **Notifications** | Slack, Microsoft Teams, Telegram, email and push, plus hand-off links for support. Three urgency classes keep the noise down: reports arrive as one digest, push and Telegram send at most six notes an hour before they collapse into a summary, and you can mute single apps. |
| **Open interfaces** | A REST API and an MCP endpoint. AI apps such as Claude, ChatGPT or Codex connect with a normal sign-in (OAuth 2.1) and always work with the permissions of the person who signed in: search and read reviews, product health, incidents and usage figures, add internal notes. [Details](docs/MCP.md) |

## A look inside

Light and dark mode, German and English.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-review-detail-dark.jpg">
  <img src="docs/screenshots/en-review-detail-light.jpg" alt="A review with translation, classification and an AI draft" width="900">
</picture>

*A review with translation, classification and an AI draft.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-approvals-dark.jpg">
  <img src="docs/screenshots/en-approvals-light.jpg" alt="Approvals waiting for a decision" width="900">
</picture>

*Drafts waiting for approval.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-analytics-dark.jpg">
  <img src="docs/screenshots/en-analytics-light.jpg" alt="Rating trend, reply rate and topics" width="900">
</picture>

*Rating trend, reply rate and topics.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-sales-dark.jpg">
  <img src="docs/screenshots/en-sales-light.jpg" alt="Sales and revenue with App Store and Google Play side by side" width="900">
</picture>

*Sales and revenue: App Store and Google Play side by side, with personal dashboards.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-usage-dark.jpg">
  <img src="docs/screenshots/en-usage-light.jpg" alt="Product analytics with active installations and sessions" width="900">
</picture>

*Product analytics: active installations, sessions and feature adoption from your own apps.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-aso-dark.jpg">
  <img src="docs/screenshots/en-aso-light.jpg" alt="ASO-Light with a reviewable suggestion for a store listing" width="900">
</picture>

*ASO-Light: suggestions for your store listing that you review and apply yourself.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-support-dark.jpg">
  <img src="docs/screenshots/en-support-light.jpg" alt="A support conversation with reply, internal note, AI draft and diagnostics" width="900">
</picture>

*In-app support: answer users from MetriOwl, with internal notes, templates, AI draft, translation and diagnostics.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en-support-sdk-dark.jpg">
  <img src="docs/screenshots/en-support-sdk-light.jpg" alt="The MetriOwl SDK's new-conversation screen inside an iPhone app" width="900">
</picture>

*Inside your app: ready-made SwiftUI and Compose screens from the MetriOwl SDK.*

## Your data stays with you

MetriOwl runs on your own server, as one container plus a PostgreSQL database. Every team (tenant) has its own
separated data, secrets are encrypted with your own key, and you decide what the AI gets to see and what it may cost.
Sign-in works with passkeys, authenticator apps or your own identity provider.

## Get started

You need [Docker](https://docs.docker.com/get-docker/). A ready-made image for `linux/amd64` and `linux/arm64` is
published with every change on [GitHub Container Registry](https://github.com/entttom/metriowl/pkgs/container/metriowl) (`ghcr.io/entttom/metriowl`) and
[Docker Hub](https://hub.docker.com/r/entttom/metriowl) (`entttom/metriowl`). Download [`docker-compose.yaml`](docker-compose.yaml) and
start it:

```bash
curl -fsSLO https://raw.githubusercontent.com/entttom/metriowl/main/docker-compose.yaml
docker compose up -d
```

Update later with `docker compose pull && docker compose up -d`. To pin a release, set `METRIOWL_VERSION`
(for example `METRIOWL_VERSION=1.0.0`).

Open <http://localhost:3100>. On the first visit a short setup creates the first administrator, then you add your
team and your apps.

For a public installation, put a reverse proxy with HTTPS in front and set `METRIOWL_BASE_URL` to your address.

## More

- [Sales analytics, revenue intelligence and ASO-Light](docs/SALES.md): App Store and Google Play connection, permissions, metrics, import behaviour, limits
- [Product analytics](docs/PRODUCT_ANALYTICS.md): Aptabase-compatible ingestion, SDK guides, privacy
- [In-app support, announcements and push](docs/SUPPORT_SDK.md): SDK guide for app developers (MetriOwl SDK for Swift and Kotlin), App Store and Google Play privacy declarations
- [AI access via MCP](docs/MCP.md): connecting Claude, ChatGPT and Codex, scopes, tools
- [Technical reference](docs/TECHNICAL.md): configuration, development, backups, demo mode settings
- [Contributor rules](AGENTS.md) and the [history of the port](PORTING.md) from the Node version
- Running your own public demo: set `METRIOWL_DEMO_MODE=1` on a separate instance (never on a real installation)

## Mobile apps (in development)

The iPhone, iPad and Android apps bring reviews, approvals and support messages together in Today.
On the web, open **My account → Connect mobile app**, scan the QR code or enter the HTTPS address of
your instance, then confirm the address and sign in through your browser. The app uses your permissions
without administrative access. [Pairing, privacy and server setup](docs/MOBILE.md)

<img src="website/src/mobile-en.svg" width="560" alt="Illustration with sample data: Today and Support on two phones">

## License

MetriOwl is source-available under the [Elastic License 2.0](LICENSE) (ELv2).

In short (the [license text](LICENSE) is authoritative):

- You may use, copy, modify and self-host MetriOwl, including commercially inside your own company or organization.
- You may **not** provide MetriOwl to third parties as a hosted or managed service (SaaS) that gives them access to a substantial set of its features.
- You may not remove or obscure licensing, copyright or other notices, and modified copies must carry a prominent notice that they were modified.

For other licensing arrangements, contact the copyright holder.

© 2026 MetriOwl
