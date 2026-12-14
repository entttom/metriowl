# MetriOwl

**Turn app reviews into replies, decisions and roadmap.**

MetriOwl brings App Store and Google Play reviews and customer feedback into one self-hosted workspace: AI drafts in
your brand voice, approvals and a quality check, sales and revenue analytics, privacy-friendly product analytics,
in-app support and insights for your product team. The interface is available in German and English, in light and
dark mode.

[Website](https://metriowl.com) · [Live demo](https://demo.metriowl.com/demo?utm_source=dockerhub) ·
[Source code on GitHub](https://github.com/entttom/metriowl) ·
[Technical reference](https://github.com/entttom/metriowl/blob/main/docs/TECHNICAL.md)

![MetriOwl overview](https://raw.githubusercontent.com/entttom/metriowl/main/docs/screenshots/en-dashboard-light.jpg)

### In-app support

Add a "Help & Feedback" chat to your iOS, iPadOS, macOS and Android apps with the open-source MetriOwl SDK
([Swift](https://github.com/entttom/metriowl-swift), [Kotlin](https://github.com/entttom/metriowl-kotlin)). Users send
problems, bugs, ideas and questions with photos and, if they agree, diagnostic data; your team answers from a shared
inbox with templates, AI drafts, translation and links to known issues. One-time announcements and optional push
notifications reach your app's users too, without any user accounts.
[SDK guide](https://github.com/entttom/metriowl/blob/main/docs/SUPPORT_SDK.md)

![A support conversation in MetriOwl](https://raw.githubusercontent.com/entttom/metriowl/main/docs/screenshots/en-support-light.jpg)

![The MetriOwl SDK inside an iPhone app](https://raw.githubusercontent.com/entttom/metriowl/main/docs/screenshots/en-support-sdk-light.jpg)

## Quick start

MetriOwl runs as one container plus PostgreSQL 17. Get the compose file and start it:

```bash
curl -fsSLO https://raw.githubusercontent.com/entttom/metriowl/main/docker-compose.yaml
docker compose up -d
```

Open <http://localhost:3100>. On the first visit a short setup creates the first administrator; then you add your
team and your apps. Database migrations run when the container starts.

Update with `docker compose pull && docker compose up -d`.

## Running the container yourself

```bash
docker run -d --name metriowl -p 3100:3100 \
  -e DATABASE_URL=ecto://metriowl:secret@db-host/metriowl \
  -e METRIOWL_BASE_URL=https://reviews.example.com \
  -v metriowl-data:/data \
  entttom/metriowl:latest
```

| Variable | Meaning |
|---|---|
| `DATABASE_URL` | PostgreSQL 17 connection, e.g. `ecto://user:pass@host/metriowl` (required) |
| `METRIOWL_BASE_URL` | Public URL. With `https://` the app uses `__Host-` cookies, redirects to HTTPS and sends HSTS |
| `APP_ENCRYPTION_KEY` | 64 hex characters, master key for encrypted secrets. Generated into `/data` if unset |
| `SESSION_SECRET` | At least 24 characters. Generated into `/data` if unset |
| `METRIOWL_SETUP_TOKEN` | Optional: the first-run form at `/setup` then requires this token |
| `METRIOWL_TRUSTED_PROXY_HOPS` | Reverse proxies in front of the app; `0` without a proxy |

Keep the `/data` volume and back it up together with the database: it holds the generated keys. The container runs
as an unprivileged user (uid 10001), listens on port 3100 and answers `GET /api/health`.

All settings: [configuration reference](https://github.com/entttom/metriowl/blob/main/docs/TECHNICAL.md#configuration).

## Tags

| Tag | Content |
|---|---|
| `latest`, `main` | Current state of the `main` branch |
| `1.2.3`, `1.2`, `1` | Releases (when a version tag is published) |
| `sha-<commit>` | One exact build |

Every image is built for `linux/amd64` and `linux/arm64`. The same image is published as `ghcr.io/entttom/metriowl`.

## License

MetriOwl is source-available under the
[Elastic License 2.0](https://github.com/entttom/metriowl/blob/main/LICENSE). You may use, modify and self-host it,
including commercially inside your own organization. You may not offer it to third parties as a hosted or managed
service.

Questions and bug reports: [GitHub issues](https://github.com/entttom/metriowl/issues).
