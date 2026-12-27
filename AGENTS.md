# MetriOwl (Elixir) – Regeln für alle, die hier Code schreiben

Elixir 1.18+/OTP 27+, Phoenix 1.8 (LiveView), Ash 3 (AshPostgres), Oban, PostgreSQL 17.
Diese App ist die Quelle der Wahrheit für Verhalten, Texte und Grenzwerte. Sie ist aus einer Next.js-Version
hervorgegangen (`entttom/reviewrelay-node`); Parität zu ihr ist **kein Ziel mehr**: neue Funktionen und bewusste
Abweichungen sind erlaubt, wenn sie getestet und in beiden Sprachen übersetzt sind. `PORTING.md`,
`docs/ELIXIR_PORT.md`, `docs/inventory/*.md` und `docs/reviews/parity-review.md` sind Historie der Portierung und
keine Vorgabe.

## Befehle

```
mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test
```

Postgres läuft lokal auf `localhost:5432` (postgres/postgres). Parallele Arbeitskopien setzen
`MIX_TEST_PARTITION=_<bereich>` (eigene Testdatenbank) und für `mix phx.server` `PORT`.

## Dateien und Zuständigkeit

* Jeder Bereich schreibt nur in seine Dateien: `lib/metriowl/<bereich>/`, `lib/metriowl_web/live/<bereich>/`,
  `lib/metriowl_web/controllers/<bereich>/`, `lib/metriowl_web/components/<bereich>_components.ex`,
  `lib/metriowl_web/routes/<bereich>.ex`, `assets/js/hooks/<bereich>.js`, `assets/css/areas/<bereich>.css`,
  `priv/gettext/de/LC_MESSAGES/<bereich>.po`, `test/metriowl/<bereich>/`, `test/metriowl_web/<bereich>/`,
  `test/support/fixtures/<bereich>.ex`.
  (Bereiche: `auth`, `reviews`, `notifications`, `ai`, `intelligence`, `insights`, `settings`, `public`, `sales`, `aso`,
  `product_analytics`, `support`, `push_relay`.)
  Zuständigkeiten, Datenmodell, Schnittstellen und Produktregeln der Bereiche `sales` (Verkaufsdaten, Revenue
  Intelligence) und `aso` (ASO-Light) stehen in `docs/inventory/sales.md`, die von `product_analytics` (Nutzungsanalyse,
  Aptabase-kompatible Ingestion unter `/api/v0/*`) in `docs/inventory/product_analytics.md`, die von `support`
  (In-App-Konversationen, Posteingang, Ankündigungen, Push an App-Nutzer; Verhalten in
  `openspec/changes/add-in-app-support`) in `docs/inventory/support.md`, die von `push_relay` (Push-Relay zwischen
  Instanzen und Apple/Google als eigene Betriebsart `METRIOWL_ROLE=push_relay` ohne Datenbank; Endpoint, Router und
  Controller in `lib/metriowl_web/controllers/push_relay/`) in `docs/MOBILE.md`.
* Gemeinsame Dateien (Router, Layouts, CoreComponents, Nav, Actor/Policies/Tenancy, ExternalHTTP, PushGateway, Crypto,
  Audit, config, mix.exs, Migrationen, application.ex, `rel/`, Dockerfile) gehören dem Fundament. Wer dort etwas ändert, prüft die Wirkung auf alle
  Bereiche (alle Tests, Seiten in beiden Themes und Sprachen).
* **„Was ist neu“ in Apps mit MetriOwl:** Bei großen neuen Funktionen, grundlegenden Änderungen oder wichtigen
  Fehlerbehebungen gehört zur neuen App-Version eine Ankündigung (Deutsch und Englisch). Bei kleinen Änderungen, kleinen
  Bugfixes und Unwichtigem entfällt sie. Die letzte Ankündigung ist in den Einstellungen der App erneut aufrufbar. Details:
  `docs/SUPPORT_SDK.md`, Abschnitt 8.
* **Schnittstellen zwischen Bereichen** sind die Schnittstellenmodule der Bereiche (z. B. `MetriOwl.Reviews.Publishing`,
  `MetriOwl.Notifications.Core`, `MetriOwl.AI.Drafts`, `MetriOwl.Insights.Analyst`, `MetriOwl.Auth.StepUp`).
  Andere Bereiche rufen nur diese Funktionen auf; ihre Signaturen bleiben stabil, weitere öffentliche Funktionen
  darf der Eigentümer jederzeit ergänzen.

## Datenmodell (Ash)

* Alle Tabellen existieren als Ash-Resources (`lib/metriowl/<domain>/*.ex`, ursprünglich aus dem SQLite-Schema
  der Node-Version generiert) mit Migrationen. Mandantentabellen: `multitenancy strategy: :context`, Schema `tenant_<id>`.
* Bevorzugt ohne Schemaänderung arbeiten: Aktionen, Validierungen, Changes, Calculations, Aggregates,
  `has_many`/`has_one`, Policies, `code_interface`, Preparations. Braucht ein Feature wirklich eine neue Spalte oder
  Tabelle (Attribute, `belongs_to`, Identities, Indizes), dann Resource und Migration zusammen ändern und beides
  testen.
* Jeder Aufruf mit Mandant: `Ash.read!(query, MetriOwl.Tenancy.opts(actor))`; Hintergrundarbeit:
  `MetriOwl.Tenancy.system_opts(tenant_id)`. Ein Aufruf ohne `tenant:` scheitert absichtlich.
* Der Actor ist immer `%MetriOwl.Actor{}` (`kind: :user | :api_token | :server_admin | :system`).
* **Jede Autorisierung über Ash Policies.** Die generierten Resources haben eine Grund-Policy (lesen: Mitglied des
  Mandanten, schreiben: Admin, System-Actor: alles). Ersetze sie in deinen Resources durch die echten Regeln
  (`MetriOwl.Policies.Checks.TenantMember/TenantEditor/TenantAdmin/ServerAdmin/SystemActor`,
  `{MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}` für app-bezogene Daten). Schreibe für deinen Bereich
  Tests, die mit zwei Mandanten (`MetriOwl.TestTenants.a/0`, `b/0`) Zugriffe über Kreuz versuchen.
* Secrets: `MetriOwl.Crypto.encrypt_secret(tenant_id, value)` / `decrypt_secret/2` (Format `v2t.`), Server-Secrets
  `encrypt_control_secret/1`. Geheimnisse nie in Logs, Audit-Details oder Fehlermeldungen.
* Audit für jede Admin- und Sicherheitsaktion: `MetriOwl.Audit.log(tenant_id, "event.name", entity_type:, entity_id:,
  detail:, actor:)`; Server-Ebene: `MetriOwl.ControlAudit.log/2`. Bestehende Eventnamen bleiben stabil; neue folgen
  dem Muster `bereich.aktion`.

## Web

* Alle Seiten sind LiveViews (`MetriOwlWeb.<Bereich>Live.<Name>`), registriert in `lib/metriowl_web/routes/<bereich>.ex`
  mit voll qualifizierten Modulnamen. Live-Sessions: `:public`, `:tenant` (eingeloggt), `:tenant_admin`, `:server`.
  Controller nur für JSON-APIs, Webhooks/Callbacks, Datei-Downloads und Cookie-setzende Logins.
* Layouts: `<Layouts.app flash={@flash} current_actor={@current_actor} current_path={@current_path} locale={@locale} theme={@theme} main_class="…">`,
  für Admin-Einstellungsseiten `<Layouts.settings … title="…" description="…">`, Server-Admin `<Layouts.server …>`,
  Login/öffentliche Seiten `<Layouts.auth …>`. Assigns `current_actor`, `current_user`, `current_tenant`, `locale`,
  `theme`, `current_path` setzen die on_mount-Hooks.
* Markup und CSS-Klassen folgen dem Design-System in `assets/css` (kein Tailwind); gleiche Dinge sehen auf allen
  Seiten gleich aus und heißen gleich.
  Komponenten aus `MetriOwlWeb.CoreComponents` (`icon`, `page_header`, `section`, `adm_section`, `tabs`, `stat_tile`,
  `status_pill`, `empty_state`, `field`, `check_field`, `secret_field`, `fact_list`, `inline_error`, `button`).
  Formatierung: `MetriOwlWeb.Format`, Status-Labels: `MetriOwlWeb.UILabels`.
* Formulare sind LiveView-Events (`phx-submit`); Validierung und Grenzwerte liegen im Domänencode, Meldungen
  kommen als Flash. JSON-Endpunkte, die eigene Seiten per `fetch` nutzen, sind Controller in der
  Pipeline `:session_api` (Origin-Prüfung, Session).
* Texte: Gettext mit Bereichsdomäne, `dgettext("reviews", "English text")`, deutsche Übersetzung in
  `priv/gettext/de/LC_MESSAGES/reviews.po` (Standardsprache ist Deutsch). Für deutsch/englische Paare aus Domänencode
  (`%MetriOwl.UserError{de:, en:}`) gibt es `MetriOwlWeb.I18n.tr/3` und `error_message/2`. Kein globales
  `mix gettext.extract --merge`.
* Benutzerfehler: `MetriOwl.UserError.new(de, en)`; nie rohe Exceptions oder Upstream-Antworten anzeigen
  (`MetriOwl.ExternalHTTP.upstream_error_detail/1`, `sanitize_upstream_text/2`).
* JS-Hooks nur in `assets/js/hooks/<bereich>.js` (Default-Export: Objekt mit Hooks). Inline-Skripte sind durch die
  CSP verboten.

## Externe Dienste

* HTTP nur über `MetriOwl.ExternalHTTP`: `request/3` für vom Nutzer eingegebene Ziele (SSRF-Schutz, IP-Pinning),
  `vendor_request/3` für feste Vendor-Hosts (Apple, Google, GitHub, Telegram, OpenAI). Kein direktes Req/Finch/Mint.
* Versand an Apple (APNs) und Google (FCM) nur über `MetriOwl.PushGateway` (`APNs.deliver/4`, `FCM.deliver/3`;
  Zugangsdaten und fertige Nachricht kommen vom Aufrufer, Ergebnis ohne Wortlaut des Anbieters).
* Tests mocken HTTP mit `Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> … end)` und DNS mit
  `MetriOwl.TestDNS.put/2`. Keine echten Zugangsdaten, keine echten Netzaufrufe.
* E-Mail über Swoosh (`Swoosh.Adapters.SMTP`/gen_smtp) mit pro Mandant gebauter Konfiguration.

## Hintergrundarbeit

* Oban-Queues: `delivery` (4), `processing` (3), `polling` (3), `default`, `maintenance`. Jeder Job trägt `tenant_id`
  in den Args, prüft zu Beginn, ob der Mandant noch aktiv ist, und arbeitet mit `MetriOwl.Tenancy.system_opts/1`.
* Die Takte (Zustellung 15 s, Verarbeitung 60 s, Store-Poll nach Fälligkeit) plant `MetriOwl.Workers.Scheduler`
  (Fundament/Integration). Bereiche liefern die Schritte über `…Processing.run_tenant/2`, `Notifications.Delivery.run_tenant/1`
  und `Reviews.Poller.poll_tenant/2`.

## Tests

* `use MetriOwl.DataCase` / `use MetriOwlWeb.ConnCase`; Fixtures in `MetriOwl.Fixtures` (`user_fixture`, `app_fixture`,
  `review_fixture`, `actor/2`, `as/2`), Login in Tests: `log_in_user(conn, tenant, user)`.
* Jede Verhaltensänderung und jedes neue Feature bekommt ExUnit-Tests. Tests, deren Name einen Fall der
  Node-Version nennt, bleiben als Regressionstests; ändert sich das Verhalten bewusst, wird der Test angepasst.
* Elixir-Hinweise: kein Index-Zugriff auf Listen mit `list[i]`, in `if`/`case` gebundene Werte zurückgeben,
  `Ash.Query.filter` braucht `require Ash.Query`, `~H` nur in Funktionskomponenten.
