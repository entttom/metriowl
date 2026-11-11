# Auftrag: ReviewRelay nach Elixir / Phoenix / Ash portieren

> **Historisches Dokument.** Die Portierung ist abgeschlossen; Parität zur Node-Version ist kein Ziel mehr. Maßgeblich
> ist die Elixir-App selbst, neue Funktionen und bewusste Abweichungen sind erlaubt (siehe [`AGENTS.md`](../AGENTS.md)).
> Der folgende Text hält den Stand und die Entscheidungen der Portierung fest und ist keine Vorgabe.

## Goal

> Im Unterordner `elixir/` existiert eine Elixir-/Phoenix-/Ash-Anwendung, die den kompletten Funktionsumfang der
> bestehenden Next.js-Anwendung abdeckt.
>
> - Jede Zeile der Paritätsmatrix `elixir/PORTING.md` steht auf ✅.
> - `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix credo --strict`, `mix sobelow` und
>   `mix test` laufen grün.
> - `docker compose -f elixir/docker-compose.yaml up` startet App und Postgres. `/api/health` antwortet mit 200.
> - Der Import `mix reviewrelay.import_sqlite` übernimmt die Demo-Daten aus `npm run demo:seed` vollständig, und die
>   Login- und Review-Abläufe funktionieren danach.

Arbeite so lange, bis alle Bedingungen erfüllt sind. Halte den Fortschritt laufend in `elixir/PORTING.md` fest, damit
eine neue Session jederzeit übernehmen kann.

---

## 1. Ausgangslage

- Die **Quelle der Wahrheit** ist die bestehende TypeScript-Anwendung in diesem Repository (Next.js 16, React 19,
  better-sqlite3 + Drizzle). Sie bleibt **unverändert**. Lies sie nur, ändere außerhalb von `elixir/` nichts.
- Umfang:
  - etwa 29.500 Zeilen TypeScript
  - 51 Seiten (`src/app/**/page.tsx`) und rund 110 API-Routen (`src/app/api/**/route.ts`)
  - rund 125 Tabellen, verteilt auf diese Dateien:
    - `src/lib/db/schema-v1.ts` (Mandanten-DB)
    - `src/lib/tenant-extensions.ts` (Mandanten-DB)
    - `src/lib/control-db.ts` (Control-DB)
  - ein Hintergrund-Worker `src/worker.ts`
- Einstieg zum Verstehen:
  - `README.md`, insbesondere die Abschnitte Multi-tenant architecture, Authentication, Runtime secrets, Backup,
    API and MCP, Security notes
  - `AUTOMATION.md`, `AI_COST_CONTROL.md`, `SECURITY.md`
  - die Tests in `src/scripts/*-test.ts`
- Lege den Branch `elixir-port` vom aktuellen HEAD an (Basis `review-fixes-and-ui`). Committe nach jeder Phase.
  **Pushe nicht.**

## 2. Zielarchitektur (verbindlich)

| Bereich | Wahl |
|---|---|
| Sprache/Runtime | Elixir ≥ 1.18, OTP ≥ 27 |
| Web | Phoenix 1.8, LiveView für alle Seiten, Controller nur für JSON-API, Webhooks und Dateidownloads |
| Domäne | Ash 3, AshPostgres, AshPhoenix (Formulare), Ash Policies für jede Autorisierung |
| Datenbank | PostgreSQL 17 |
| Multitenancy | Ash-Multitenancy `strategy :context`: ein Postgres-Schema pro Mandant (`tenant_<id>`). Server- bzw. Control-Daten liegen im Schema `public`. Das entspricht der heutigen Isolation „eine SQLite-Datei pro Mandant“. Eine Abfrage ohne Mandant muss scheitern statt global zu lesen, so wie heute `requireTenantId`. |
| Jobs | Oban (Open Source, **kein Oban Pro**) mit Cron-Plugin, Pruner und Lifeline. Fairness pro Mandant entsteht durch Jobs pro Mandant mit `unique`; Queue-Limits entsprechen den heutigen Semaphoren (delivery 4, processing 3). |
| Langläufer | Telegram-Long-Polling als GenServer pro Bot unter einem `DynamicSupervisor`. Abgleich mit der DB alle 30 s, wie `reconcileTenants` heute. |
| HTTP raus | Req/Finch über **ein** zentrales Modul, das `src/lib/external-http.ts` nachbildet: SSRF-Schutz, DNS-Auflösung mit IP-Pinning, Sperre privater und lokaler Adressen, Größen- und Zeitlimits, keine Redirects auf interne Ziele. Kein anderer Code darf direkt Req aufrufen. |
| Passwörter | Neue Hashes mit `argon2_elixir` (Argon2id). Bestehende `scrypt2$…`- und `scrypt$…`-Hashes (Format siehe `src/lib/passwords.ts`) prüft eine kleine Rustler-NIF mit dem `scrypt`-Crate auf einem Dirty-CPU-Scheduler. Nach erfolgreichem Login wird auf Argon2id umgehasht. Die Parallelität bleibt begrenzt, wie heute in `src/lib/scrypt-params.ts`. |
| Login-Faktoren | Passkeys mit `wax_` (WebAuthn), TOTP mit `nimble_totp`, OIDC mit `oidcc` oder `assent`, JWT mit `joken` + `jose` |
| Stores | App Store Connect: ES256-JWT selbst signieren und die REST-API per Req ansprechen. Google Play: Service-Account-JWT → OAuth-Token (`goth` oder selbst), dann die Android-Publisher-REST-API per Req. Logik siehe `src/lib/appstore.ts` und `src/lib/google-play.ts`. |
| OpenAI | Direkt per Req gegen die REST-API (es gibt kein offizielles Elixir-SDK). Budget- und Datenschutzlogik aus `src/lib/ai-budget.ts` und `src/lib/ai-privacy.ts` übernehmen. |
| E-Mail | Swoosh + gen_smtp, SMTP-Einstellungen pro Mandant |
| Web Push | `web_push_elixir` oder `web_push_encryption`, VAPID-Daten pro Mandant. Zustellung über das zentrale HTTP-Modul mit IP-Pinning. |
| Rate Limits | Hammer (ETS-Backend), Login-Throttle wie in `src/lib/login-throttle.ts` persistent in der DB |
| i18n | Gettext, Deutsch und Englisch (Texte aus `src/lib/i18n.ts`, `src/lib/ui-labels.ts`, `src/lib/intel-i18n.ts`) |
| Frontend | Die vorhandenen CSS-Dateien aus `src/app/styles/` übernehmen (Tokens, Layout, Komponenten), Tailwind nicht erzwingen. Die PWA-Dateien aus `public/` übernehmen (`sw.js`, `manifest.webmanifest`, Offline-Queue). |
| Betrieb | `mix release`, mehrstufiges Dockerfile (Laufzeit-Image Debian slim, ohne root), `elixir/docker-compose.yaml` mit den Diensten `app` und `postgres:17` sowie Volumes |

Weicht eine Bibliothek ab, weil sie nicht gepflegt ist oder für OTP 27 nicht baut, wähle die beste gepflegte
Alternative und begründe das in `elixir/PORTING.md` unter „Abweichungen“.

## 3. Kompatibilität, die erhalten bleiben muss

1. **Verschlüsselte Secrets** (`src/lib/crypto.ts`):
   - Schlüssel: `HMAC-SHA256(APP_ENCRYPTION_KEY, "reviewrelay:tenant:<id>")` für Mandanten,
     `"reviewrelay:control"` für den Server.
   - Verfahren: AES-256-GCM.
   - Format: `v2t.<iv>.<tag>.<ciphertext>` bzw. `v2c.…`, alles in base64url.
   - Importierte Secrets müssen ohne Neueingabe entschlüsselbar sein.
2. **Passwort-Hashes:** Siehe oben. Die Hashes werden übernommen, kein Passwort-Reset nötig.
3. **Webhook-Signaturen:** Die Header `X-ReviewRelay-Event`, `X-ReviewRelay-Signature: sha256=<hex HMAC des Bodys>`
   und `X-ReviewRelay-Delivery` bleiben, ebenso Retry und Backoff (5 Versuche, 2^n Minuten, maximal 6 h).
4. **Öffentliche Schnittstellen**, gleich in Pfad, Auth, Scopes und JSON-Form:
   - REST-API `/api/v1/*`
   - MCP-Endpunkt `/api/mcp` (JSON-RPC 2.0, Tool-Scopes)
   - Telemetrie-Ingest
   - Slack-/Teams-Callbacks
   - öffentliche Handoff- und Evidence-Links
   - API-Tokens bleiben gültig
5. **Umgebungsvariablen:** Alle `REVIEWRELAY_*`- und `APP_*`-Variablen aus README und Dockerfile behalten ihre
   Bedeutung, zum Beispiel `REVIEWRELAY_BASE_URL`, `REVIEWRELAY_DATA_DIR`, `REVIEWRELAY_TRUSTED_PROXY_HOPS`,
   `REVIEWRELAY_CLIENT_IP_HEADER`, `REVIEWRELAY_CSP` und `APP_ENCRYPTION_KEY`. Neu hinzu kommt `DATABASE_URL`.
6. **Sessions müssen nicht kompatibel sein.** Nach der Umstellung melden sich alle einmal neu an.
7. **Backups:**
   - Neu: ein eigenes, verschlüsseltes Format pro Mandant (Schema-Dump) und ein Server-Recovery-Kit, dokumentiert in
     `elixir/README.md`.
   - Optional: Wiederherstellung von RRBK3/RRSRK3 (`src/lib/backup-format.ts`). Der Migrationsweg ist der
     SQLite-Import.

## 4. Sicherheit (mindestens wie heute)

- Absicherung von Cookies, Requests und Ausgaben:
  - `__Host-`-Cookies unter HTTPS
  - CSRF-Schutz für alle Formulare
  - Origin-Prüfung für zustandsändernde Requests (`src/lib/request-origin.ts`)
  - strikte CSP mit Nonces und Security-Header wie in `next.config.mjs` und `src/proxy.ts`
- Bei Logins und Sessions:
  - Step-up vor kritischen Admin-Aktionen (`src/lib/security-step-up.ts`)
  - Sitzungs-Widerruf, „überall abmelden“
  - Login-Throttle pro Konto und IP
  - TOTP-Replay-Schutz
- Server- und Mandantenadmin sind strikt getrennt. Ein Mandantenadmin erreicht nie Daten eines anderen Mandanten.
  Dafür gibt es eigene Tests, die mit zwei Mandanten Zugriffe über Kreuz versuchen.
- Audit-Log für alle Admin- und Sicherheitsaktionen, wie in `src/lib/audit.ts`.
- Request-Größenlimits (`src/lib/request-limits.ts`) und Missbrauchserkennung (`src/lib/abuse-detection.ts`).
- Die Prüfungen aus `src/scripts/security-test.ts`, `web-security-test.ts` und `tenancy-test.ts` werden als ExUnit-Tests
  1:1 portiert.
- `mix sobelow --exit` ohne ungeklärte Findings. Jede bewusste Ausnahme wird begründet.
- Keine echten Zugangsdaten. Externe Dienste (Stores, OpenAI, SMTP, Telegram, Push, GitHub) werden in Tests mit
  Bypass bzw. Req.Test gemockt.

## 5. Vorgehen mit Subagenten

Setze so viele Subagenten ein, wie sinnvoll sind. Gib jedem Subagenten einen klar abgegrenzten Ordner bzw. eine
Ash-Domain und die passenden TS-Quelldateien. Zwei Subagenten schreiben nie gleichzeitig dieselben Dateien.
Nutze für parallele Schreiber eigene Worktrees und führe sie danach selbst zusammen.

### Phase 0: Inventar (parallel, nur lesen)

Erstelle `elixir/PORTING.md` mit einer Matrix:

- jede Seite, jede API-Route, jede Tabelle, jedes `src/lib`-Modul und jede Worker-Schleife
- jeweils das Ziel (Ash-Resource, LiveView, Controller, Oban-Worker, GenServer)
- jeweils den Status ⬜ / 🟡 / ✅ und die zugehörigen Tests

Teile die Lese-Arbeit nach Bereichen auf Explore-Subagenten auf (Reviews, Auth/Sicherheit, Benachrichtigungen,
Intelligence/KI, Einstellungen/Server, öffentliche API).

### Phase 1: Fundament (seriell, du selbst)

Diese Teile entscheiden die Architektur. Mach sie selbst, bevor die Parallelarbeit beginnt:

- Projekt anlegen mit `mix igniter.new` bzw. `phx.new` + `ash_postgres`
- Repo, Multitenancy mit Schema pro Mandant, Mandanten anlegen und migrieren (`mix ash_postgres.migrate --tenants`)
- Crypto-Modul (Format aus Abschnitt 3)
- Passwort-Modul samt scrypt-NIF
- Session und Auth-Plugs, Policies-Grundgerüst
- zentrales HTTP-Modul mit SSRF-Schutz
- Layout, Navigation, CSS, Gettext
- Oban-Konfiguration, Health-Endpunkt
- Testhilfen: zwei Mandanten, Fixtures, HTTP-Mocks

Commit: „elixir: foundation“.

### Phase 2: Fachbereiche (parallel)

Jeder Subagent portiert seine Domain vollständig: Ash-Resources, Migrationen, Policies, LiveViews bzw. Controller,
Oban-Worker und Tests. Danach setzt er die Matrixzeilen auf ✅. Vorschlag für den Schnitt:

1. **Reviews:** Apps, Store-Verbindungen, Poll, Reviews, Entwürfe, Veröffentlichen, Labels, Notizen, Ansichten,
   Bulk-Aktionen, Inbox Zero, Export, Quality Gate, Vorlagen
2. **Auth und Sicherheit:** Login, Passkeys, TOTP, OIDC/SSO, Server-Login, Benutzer, App-Zugriffe, Sitzungen, Step-up,
   API-Tokens, Audit
3. **Benachrichtigungen:** In-App, E-Mail/SMTP, Web Push, Telegram (Bots, Ziele, Freigaben), Webhooks, Digests,
   Slack/Teams-Kollaboration
4. **Intelligence und KI:** OpenAI, Budget, Klassifizierung, Triage, Incidents, Feature Requests, Trends, Insights,
   Analyst, erweiterte Intelligence, Style Learning, Knowledge Graph
5. **Server und Einstellungen:** Mandantenverwaltung, Onboarding, Setup, Laufzeit-Einstellungen, GitHub-App,
   Issue-Sync, Support-Tickets, Backups, Restore-Drill
6. **Öffentlich:** `/api/v1`, MCP, Telemetrie-Ingest, Evidence- und Handoff-Links, Feedback-Formular, PWA und Offline-Sync

### Phase 3: Integration (seriell)

- Worker-Takte wie heute einplanen (Zustellung alle 15 s, Verarbeitung alle 60 s, Store-Poll nach Fälligkeit)
- den Mix-Task `mix reviewrelay.import_sqlite --data-dir <pfad>` schreiben:
  - liest Control-DB und alle Mandanten-DBs mit `exqlite`
  - ist idempotent
  - prüft am Ende die Zeilenzahlen pro Tabelle
- Docker und Compose bauen, `elixir/README.md` schreiben (Start, Konfiguration, Migration, Backup)

### Phase 4: Unabhängige Prüfung (parallel, frische Subagenten)

- **Ein Sicherheits-Review:** Gib ihm nur den Code und Abschnitt 4, nicht deine Einschätzung.
- **Ein Paritäts-Review:** Er vergleicht TS-Routen und -Seiten gegen Elixir und meldet Lücken.
- Behebe alle bestätigten Findings und lass danach alle Prüfungen aus dem Goal laufen.

## 6. Verifikation, bevor du „fertig“ sagst

1. Statische Prüfungen und Tests:
   ```
   cd elixir
   mix deps.get && mix compile --warnings-as-errors && mix format --check-formatted
   mix credo --strict && mix sobelow --exit && mix test
   ```
2. In einem Scratch-Ordner `npm run demo:seed` ausführen, dann `mix reviewrelay.import_sqlite`. Danach mit den
   Demo-Zugangsdaten aus `src/scripts/demo-seed.ts` einloggen (nur lokal, die Werte nicht in Logs oder Chat ausgeben).
3. Im Browser prüfen: Review öffnen, KI-Entwurf mit gemocktem OpenAI erstellen, Antwort veröffentlichen gegen einen
   gemockten Store.
4. `docker compose -f elixir/docker-compose.yaml up --build`, dann `/api/health` aufrufen.
5. RAM im Leerlauf mit 1 und mit 5 Mandanten messen und mit der heutigen Node-Version vergleichen (etwa 270 MB
   gesamt). Das Ergebnis kommt in `elixir/README.md`.

## 7. Abschlussbericht

Am Ende in Deutsch berichten:

- was fertig ist und was davon verifiziert ist
- welche Abweichungen es gab und warum
- welche Punkte offen sind
- die gemessenen RAM-Werte
- wie man von der Node-Version migriert

Nichts pushen, keinen PR öffnen ohne Rückfrage.
