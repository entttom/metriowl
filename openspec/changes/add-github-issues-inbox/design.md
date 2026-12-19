# Design

## Context

Motivation und Umfang: siehe `proposal.md`. Anforderungen: `specs/support/github-issues`, `specs/settings/github-app`
und die Deltas für `support/team-inbox` und `mobile/server-compatibility`.

Ausgangslage im Code:

- `support_conversations` gehört immer zu einer Installation (`installation_ref` NOT NULL, Identität
  `(installation_ref, idempotency_key)`). `support_messages.author_kind` ist `user`, `team` oder `system`.
- `MetriOwl.Support.Team` (`reply/4`, `set_status/3`, `assign/3`, `block/2`, …) ist der einzige Schreibweg des
  Teams; Web, REST, MCP und die mobilen Apps rufen ihn auf. `Events` verteilt Änderungen per PubSub,
  `Notifications.Core.notify_support_message/3` benachrichtigt, `KnownIssues.reconcile/1` sendet Abschlussnachrichten.
- Die GitHub App ist pro Mandant (`github_app_config`, Singleton im Mandanten-Schema): App-ID, Client-ID, Slug,
  privater Schlüssel. Das Manifest hat `default_events: []`, keinen Webhook und kein OAuth. Client-Secret und
  Webhook-Secret aus der Manifest-Umwandlung werden heute verworfen.
- `MetriOwl.Intelligence.FeedbackHub` ruft GitHub-Issues schon per Polling als Feedback ab (`external_id`
  `github:<issue id>`) und kennt Systemquellen (`ensure_system_source/3`, `add_system_feedback/3`) für In-App.
- Repositories einer App liegen in `app_repositories` (Bereich `reviews`, Schnittstelle `Reviews.Repositories`).

## Goals / Non-Goals

**Goals:**
- Ein Schreibweg für beide Kanäle: Web, API, MCP und mobile Apps gehen weiter über `Support.Team`.
- Webhook und Polling teilen dieselben idempotenten Upsert-Funktionen, damit Reihenfolge und Wiederholung egal sind.
- Keine neuen Berechtigungen der GitHub App; bestehende Installationen müssen nicht neu zustimmen.

**Non-Goals:**
- Markdown von GitHub als HTML darstellen. Texte erscheinen wie bisher als escapter Text mit Zeilenumbrüchen.
- Erkennen gelöschter Kommentare per Polling (nur per Webhook).

## Decisions

### 1. GitHub-Issues in `support_conversations` statt eigener Tabelle

Neue Spalte `channel` (`in_app` | `github`, Standard `in_app`). Für `github`: `installation_ref` NULL,
`github_repo`, `github_issue_id` (bigint, global eindeutig), `github_issue_number`, `github_state` (`open` | `closed`),
`github_labels` (Liste), `github_author`, `github_updated_at`. Check-Constraints erzwingen je Kanal die Pflichtfelder;
ein partieller Unique-Index auf `github_issue_id` (`WHERE channel = 'github'`) verhindert doppelte Gespräche.
`support_messages` bekommt `external_id` (Kommentar-ID, für den Issue-Text `issue:<id>`) und `external_author`
(GitHub-Login), Unique-Index `(conversation_id, external_id)`.

*Alternative:* eigene Tabellen und Zusammenführen nur in der Liste. Verworfen, weil Lesestand, Zuweisung, Notizen,
Benachrichtigung, Known-Issue-Verknüpfung, API und mobile Apps dann doppelt gebaut werden müssten.

*Folge:* Alle Stellen, die eine Installation voraussetzen (`State`, Diagnose, `block`/`unblock`, Bewertung, Push an
App-Nutzer, `Privacy.erase_installation`, Bild-Upload), filtern auf `channel = 'in_app'` bzw. lehnen GitHub-Gespräche
mit `UserError` ab. Tests decken jede dieser Stellen ab.

### 2. Kanal-Adapter hinter `Support.Team`

`MetriOwl.Support.GitHubChannel` kapselt alles GitHub-Spezifische: Kommentar senden, Issue schließen/öffnen, Upsert
aus Webhook oder Polling. `Team.reply/4` und `Team.set_status/3` verzweigen nach `channel`:

- **Antwort:** zuerst Kommentar auf GitHub mit dem Benutzer-Token, dann lokal speichern mit der zurückgegebenen
  Kommentar-ID als `external_id`. Scheitert GitHub, wird nichts gespeichert (Spec „GitHub lehnt ab“). Kommt das
  Webhook-Echo vor dem lokalen Insert an, greift der Unique-Index; beide Wege nutzen Upsert.
- **Antwort mit `resolved`:** Kommentar, dann Schließen. Scheitert nur das Schließen, bleibt die Nachricht,
  der Status wird `waiting_for_user`, und die Meldung sagt, dass das Issue offen geblieben ist.
- **Status:** erst GitHub (`PATCH state`, `state_reason: completed` bzw. `reopened`), dann lokal. Wechsel zwischen
  `open` und `waiting_for_user` ändern auf GitHub nichts.
- **Interne Notizen** gehen nie an den Adapter.

### 3. Webhook: Endpunkt pro Mandant, Verarbeitung asynchron

Route `POST /api/github-app/webhook/:tenant_id` (Controller im Bereich `settings`, Pipeline ohne Session und CSRF).
Der Controller liest den Rohtext selbst (wie die Support-Pfade bei Multipart), Grenze 1 MB, prüft
`X-Hub-Signature-256` mit `Plug.Crypto.secure_compare` gegen das Webhook-Secret des Mandanten und antwortet bei
unbekanntem Mandanten, fehlender App oder falscher Signatur einheitlich mit 401. Bei gültiger Signatur zieht er die
benötigten Felder aus dem Payload (Issue, Kommentar, Repository, Aktion) und legt einen Oban-Job in `processing` an,
eindeutig über `X-GitHub-Delivery` für 24 h; Antwort 202. `ping` wird nur quittiert und als „letztes Ereignis“
gespeichert.

*Alternative:* undurchsichtige Hook-ID mit Zuordnungstabelle im Kontroll-Schema. Verworfen: Mehraufwand ohne
Sicherheitsgewinn, die Signatur schützt ohnehin; die Mandanten-ID sieht nur GitHub.

Der Job ruft `GitHubChannel.apply_event/2` über die Schnittstelle `MetriOwl.Support.GitHubIssues` auf. Ereignisse für
nicht freigeschaltete Repositories werden verworfen. Ältere Stände (`updated_at` kleiner als gespeichert) ändern
nichts.

### 4. Nachholen per Polling

Neuer Job `Workers.SupportGitHubSync` (Queue `polling`, stündlich je Mandant über `Workers.Scheduler`). Je
freigeschaltetem Repository: `GET /repos/{repo}/issues?state=all&since=<cursor − 5 min>` (Pull Requests verwerfen)
und `GET /repos/{repo}/issues/comments?since=…`, beides seitenweise mit Budget je Lauf. Unbekannte, geschlossene
Issues werden nicht angelegt. Der Cursor steht in `support_github_repos.synced_at`.

Die **Übernahme beim Einschalten** ist derselbe Job im Modus `backfill` (`state=open`, Kommentare je Issue), mit
Fortsetzung über mehrere Läufe, bis `backfill_complete` gesetzt ist. Übernommene Gespräche lösen keine
Benachrichtigung aus (Flag am Upsert), sind aber ungelesen.

### 5. Freischaltung in eigener Tabelle `support_github_repos`

`(app_id, repo)`, `enabled`, `synced_at`, `backfill_complete`, `last_error`; eindeutig auf `repo` je Mandant
(Spec: höchstens eine App). Die Tabelle gehört dem Bereich `support`, nicht `app_repositories` (Bereich `reviews`).
Gültig ist ein Eintrag nur, solange `Reviews.Repositories` das Repository noch bei der App führt; sonst gilt es als
ausgeschaltet. Bedienung: Abschnitt „GitHub-Issues“ in `/settings/in-app-support` mit einem Schalter je Repository.

### 6. Benutzerverbindung über GitHub-App-User-Tokens

Neue Ressource `MetriOwl.Settings.GithubUserConnection` (Tabelle `github_user_connections`): `user_id` (eindeutig),
`github_user_id`, `github_login`, `access_token_encrypted`, `access_expires_at`, `refresh_token_encrypted`,
`refresh_expires_at`. Ablauf: `GET /api/github-app/oauth/start` (Controller, Session) leitet mit signiertem Zustand
(gleiches HMAC-Muster wie `create_state/3`, Zweck `github-user-oauth:v1`) zu `github.com/login/oauth/authorize`;
`GET /api/github-app/oauth/callback` tauscht den Code gegen Tokens (`POST github.com/login/oauth/access_token` mit
Client-ID und Client-Secret) und liest `GET /user`.

Vor jeder Nutzung: abgelaufenes Access-Token mit dem Refresh-Token erneuern, in einer Transaktion mit
`SELECT … FOR UPDATE`, weil GitHub Refresh-Tokens nur einmal annimmt. Lehnt GitHub ab, wird die Verbindung gelöscht.

*Alternative:* persönlicher Token je Benutzer. Verworfen auf Wunsch des Nutzers (Ablauf selbst verwalten).

Automatische Nachrichten (Known Issue) laufen über das Installations-Token der App (`GithubApp`), weil kein Benutzer
handelt.

Teamkommentare, die direkt auf github.com geschrieben werden, erkennt der Upsert am `github_user_id` einer Verbindung
des Mandanten: `author_kind = team`, `author_user_id` gesetzt.

### 7. Einrichtung der GitHub App

- **Manifest neu:** `hook_attributes: %{url: …/webhook/<tenant>, active: true}`, `default_events: ["issues",
  "issue_comment"]`, `callback_urls: [<origin>/api/github-app/oauth/callback]`. Die Umwandlung speichert zusätzlich
  `client_secret` und `webhook_secret` verschlüsselt (neue Spalten in `github_app_config`).
- **Nachrüsten:** `PATCH /app/hook/config` (JWT) setzt URL, `content_type: json` und ein neu erzeugtes Secret.
  Client-Secret trägt der Admin ein (nur schreibbar). Die Checkliste prüft `GET /app` (`events` enthält beide
  Ereignisse), `GET /app/hook/config` (URL stimmt), das Vorhandensein des Client-Secrets und den Zeitpunkt des letzten
  angenommenen Ereignisses. Callback-Adresse und „Webhook aktiv“ lassen sich nicht per API lesen; die Seite zeigt sie
  als Schritt mit Link und bestätigt sie indirekt (erfolgreiche Verbindung bzw. angekommenes Ereignis).

### 8. Feedback-Hub

Neue Schnittstellenfunktion `FeedbackHub.github_issue_item(tenant_id, repo, issue_id)` sucht einen Eintrag mit
`external_id = "github:<id>"` aus einer Quelle, die dasselbe Repository abruft. Gibt es keinen, legt das Gespräch über
`ensure_system_source/3` eine Systemquelle neuer Art `support_github` an (Check-Constraint erweitern) und darin einen
Eintrag mit derselben `external_id`. Damit bleibt ein Issue im Hub einmalig.

### 9. API und mobile Apps

Die Support-Formen (`Support.ApiShapes`) liefern `channel` und, bei GitHub, `github: {repository, number, url, state,
labels, author}`. Operationen für Repository-Freischaltung (`support_github_repos_list`, `…_update`) und für die
eigene Verbindung (`me_github_connection_get`, `…_delete`; Verbinden selbst nur im Browser). `Public.Meta` meldet
`support-github`, außer im Demo-Modus. Die Oberfläche der mobilen Apps folgt in deren Repositories.

## Risks / Trade-offs

- [Viele Stellen setzen eine Installation voraus] → Liste der Stellen in den Tasks, je eine Test-Zeile „GitHub-Gespräch
  wird abgelehnt/ausgeblendet“, und ein Schema-Test, dass `installation_ref` nur bei `in_app` gesetzt ist.
- [Webhook-Echo eigener Aktionen erzeugt Doppelungen oder Benachrichtigungen] → Upsert über `external_id`,
  Statuswechsel auf denselben Wert ist ein No-op, Teamkommentare lösen keine Benachrichtigung aus.
- [Ereignisse in falscher Reihenfolge] → Vergleich über `updated_at` des Issues bzw. Kommentars.
- [Rate-Limit von GitHub beim Backfill großer Repositories] → Budget je Lauf, Fortsetzung über mehrere Läufe,
  `last_error` sichtbar in den Einstellungen.
- [Gelöschte Kommentare ohne Webhook bleiben stehen] → bewusst hingenommen; mit eingerichtetem Webhook korrekt.
- [Refresh-Token-Wettlauf zwischen Web und mobiler App] → Zeilensperre beim Erneuern.
- [Öffentliches Repository, GitHub-Markdown mit HTML] → Ausgabe nur escapet; Bilder-Links bleiben Text.
- [Doppelte Daten mit vorhandener Feedback-Quelle „GitHub Issues“] → Entscheidung 8; die Quelle darf weiterlaufen.

## Migration Plan

1. Migration (Mandanten-Schema): Spalten an `support_conversations` und `support_messages`, `installation_ref`
   nullable mit Check-Constraint je Kanal, Indizes; Tabellen `support_github_repos` und `github_user_connections`;
   Spalten `client_secret_encrypted`, `webhook_secret_encrypted`, `webhook_last_event_at` an `github_app_config`;
   Feedback-Quellenart `support_github`. Bestehende Zeilen erhalten `channel = 'in_app'`.
2. Deploy. Ohne eingeschaltetes Repository ändert sich für bestehende Mandanten nichts.
3. Eigene Instanz: in `/github` „Webhook einrichten“, Client-Secret eintragen, Checkliste bei GitHub abarbeiten,
   dann je `-public`-Repository einschalten und das eigene Konto verbinden.

Rückweg: Repositories ausschalten (Gespräche bleiben lesbar). Die Migration ist additiv; ein Rollback des Codes lässt
die neuen Spalten ungenutzt, solange keine GitHub-Gespräche ohne Installation existieren. Vor einem Code-Rollback
deshalb GitHub-Gespräche löschen (Wartungsaufgabe in den Tasks).
