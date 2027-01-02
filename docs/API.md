# REST-API

MetriOwl lässt sich über die REST-API unter `/api/v1/` und gleichwertig über den MCP-Server (`POST /api/mcp`, siehe
[MCP.md](MCP.md)) bedienen. Ausgenommen sind Server-Verwaltung, Backups, Wiederherstellung sowie Abläufe, die eine
Person im Browser brauchen (eigene Anmeldedaten, OAuth-Zustimmung, Registrierung der GitHub App, Demo-Modus).

Die vollständige, maschinenlesbare Beschreibung aller Endpunkte steht unter **`GET /api/v1/openapi.json`**
(OpenAPI 3.1, ohne Token abrufbar). Jede Operation nennt dort ihre Berechtigungen (`x-metriowl-permissions`).

Code: `MetriOwl.Public.Operations` (Verzeichnis), `MetriOwl.Public.Operation` (eine Operation),
`MetriOwl.Public.Executor` (Prüfung und Ausführung), `MetriOwlWeb.API.V1.OperationController` (REST),
`MetriOwl.Public.MCP` (MCP), `MetriOwl.Public.OpenAPI`. Jeder Bereich liefert seine Operationen in
`lib/metriowl/<bereich>/api_operations.ex`. Berechtigungen: `MetriOwl.Auth.Permissions`.

## Anmeldung

```bash
curl https://<domain>/api/v1/permissions/me \
  -H "Authorization: Bearer mo_…" \
  -H "X-MetriOwl-Tenant: <slug>"
```

Tokens legt ein Admin unter **Einstellungen → API & Webhooks → Öffentliche API** an (mit Passwort oder 2FA bestätigt).
Ein Token handelt immer als sein Benutzer: Rolle, App-Zugriff, Zuweisungen, Freigaberegeln und Quality Gate gelten wie
in der Weboberfläche.

### Geräte-Sitzungen der MetriOwl-Apps

Die MetriOwl-Apps für iPhone, iPad und Android melden sich nicht mit einem API-Token an, sondern über den
OAuth-Server (Autorisierungscode mit PKCE `S256`, feste Clients `metriowl-ios` und `metriowl-android`, Rücksprung
`com.metriowl.app:/oauth/callback`, Ressource `<issuer>/api/v1`). Die Person bestätigt die Anmeldung im Browser; ein
Gerät erhält ein Zugriffstoken `mo_app_at_…` (1 Stunde) und ein Erneuerungstoken `mo_app_rt_…`, das bei jeder Nutzung
um 90 Tage weitergleitet. Wird ein altes Erneuerungstoken erneut benutzt, endet die Sitzung.

```bash
curl https://<domain>/api/v1/devices/self -H "Authorization: Bearer mo_app_at_…"
```

* Der Header `X-MetriOwl-Tenant` ist für Geräte-Tokens optional; weicht er vom Arbeitsbereich des Geräts ab → 401.
* Ein Gerät handelt wie seine Person im Web, aber ohne `…:manage`-Berechtigungen. Die Berechtigungsmatrix gilt für
  Geräte nicht; `GET /v1/permissions/me` nennt bei den Verwalten-Berechtigungen den Grund `device_session`.
* Geräte-Tokens gelten nur an der REST-API; der MCP-Endpunkt lehnt sie ab, MCP-Tokens gelten umgekehrt nicht an der
  REST-API. Operationen mit `x-metriowl-rest-only` stehen nicht im MCP-Katalog.
* Grenzwerte zählen je Gerät (wie je Token).
* Höchstens 10 Geräte je Person. Admins schalten die Apps pro Arbeitsbereich unter **Einstellungen → Sicherheit →
  Mobile Apps** ab (alle Geräte werden abgemeldet); der Serverbetreiber mit `METRIOWL_MOBILE_APPS=off` für den ganzen
  Server.

Operationen für Geräte:

| Operation | Methode und Pfad | Wer |
|---|---|---|
| `devices_self_get` | `GET /v1/devices/self` | nur Geräte: Gerät, Arbeitsbereich, Person, Push-Angaben (`push.available`, `relay`, `senderKey`, `target`) |
| `devices_self_update` | `PATCH /v1/devices/self` | nur Geräte: Name, App- und OS-Version, Sprache |
| `devices_self_sign_out` | `DELETE /v1/devices/self` | nur Geräte: beendet die Sitzung |
| `devices_self_push_set` | `PUT /v1/devices/self/push` | nur Geräte: Push-Ziel beim Relay (`endpoint`, `p256dh`, `auth`, optional `signalEndpoint`, `signalTopics`) |
| `devices_self_push_delete` | `DELETE /v1/devices/self/push` | nur Geräte |
| `security_device_list` | `GET /v1/devices` | `security:manage` (Admin): alle Geräte des Arbeitsbereichs |
| `security_device_remove` | `DELETE /v1/devices/:id` | `security:manage` (Admin) |
| `security_mobile_apps_get` | `GET /v1/mobile-apps/settings` | `security:manage` (Admin) |
| `security_mobile_apps_update` | `PATCH /v1/mobile-apps/settings` | `security:manage` (Admin); Einschalten nur im Web mit Bestätigung → 403 `confirmation_required` |

Ein API-Token an den `devices_self_*`-Operationen → 403 `forbidden`.

## Versionsabgleich

`GET /api/v1/meta` (ohne Anmeldung, `Cache-Control: public, max-age=300`) nennt Version, `apiLevel` (derzeit 3), die
Fähigkeiten des Servers (`device-sign-in`, `device-push`, `refresh-signals`, …) und die Adresse des Push-Relays. Die
Apps prüfen damit vor der Anmeldung, ob der Server passt. Die Antwort enthält keine Daten eines Arbeitsbereichs. Mit
`support-reply-images` nennt `supportImages` die Grenzen für Bilder in Support-Antworten (`formats`, `maxBytes`,
`maxImagesPerReply`).

Operationen für die Apps 1.0 (API-Stand 2), jede mit eigener Fähigkeit in `meta`:

| Operation | Endpunkt | Berechtigung | Fähigkeit |
|---|---|---|---|
| `reviews_review_note_add` | `POST /v1/reviews/:id/internal-notes` | `notes:write` (Editor) | `review-notes` |
| `reviews_review_reopen` | `POST /v1/reviews/:id/reopen` | `reviews:write` (Editor) | `review-notes` |
| `insights_rating_distribution_get` | `GET /v1/insights/apps/:app_id/rating-distribution` | `analytics:read` | `rating-distribution` |
| `usage_app_overview_get` | `GET /v1/usage/apps/:app_id/overview` | `usage:read` | `usage-read` |
| `usage_app_versions_get` | `GET /v1/usage/apps/:app_id/versions` | `usage:read` | `usage-read` |
| `usage_app_errors_list` | `GET /v1/usage/apps/:app_id/errors` | `usage:read` | `usage-read` |
| `intelligence_anomaly_acknowledge` | `POST /v1/intelligence/anomalies/:id/acknowledge` | `intelligence:write` (Editor) | `anomaly-acknowledge` |
| `sales_goal_progress_get` | `GET /v1/sales/goals/progress` | `sales:read`, Beträge nur mit Finanzzugriff | `sales-goal-read` |
| `support_conversation_messages_list` | `GET /v1/support/conversations/:id/messages` | `support:read` | `support-message-paging` |
| `support_apps_list` | `GET /v1/support/apps` | `support:read` | `support-apps` |

Mit der Fähigkeit `last-day` gibt es zusätzlich zu 7, 30, 90 (365) Tagen einen einzelnen Tag: `period=1` bei den
Verkaufsabfragen, `insights_overview_get` und `insights_rating_distribution_get`, `range=last_day` bei `usage_app_*`.
Es ist überall derselbe Tag: der letzte, für den alle Stores ihre Verkaufsberichte geliefert haben (ohne Verkaufsquelle
gestern, Pazifikzeit). Verkäufe zählen nach dem Berichtstag des Stores, Bewertungen und Nutzung nach dem UTC-Tag mit
demselben Datum. Verglichen wird mit dem Tag davor. `sales_overview_get` und die Bewertungsabfragen nennen den Tag in
`day`; `sales_overview_get` liefert außerdem `trend`, die Tageswerte der 14 Tage bis dahin.

Ab API-Stand 3 (Fähigkeit `support-github`, nicht im Demo-Modus) liefern alle Support-Gespräche `channel` (`in_app`
oder `github`) und `github` (`repository`, `number`, `url`, `state`, `labels`, `author`; bei In-App-Gesprächen `null`),
Nachrichten zusätzlich `externalAuthor` (GitHub-Login). Antworten und Statuswechsel in GitHub-Gesprächen laufen unter
dem GitHub-Konto des Benutzers hinter dem Zugang; ohne Verbindung antworten sie mit 422 und einem Hinweis, auf GitHub
entsteht nichts. Bilder, Sperren und Löschen von Installationsdaten gelten nur für In-App-Gespräche.

| Operation | Endpunkt | Berechtigung | Fähigkeit |
|---|---|---|---|
| `support_github_repos_list` | `GET /v1/support/github-repos?app_id=` | `support:read` | `support-github` |
| `support_github_repos_update` | `PUT /v1/support/github-repos` (`app_id`, `repository`, `enabled`) | `support:manage` (Admin) | `support-github` |
| `me_github_connection_get` | `GET /v1/me/github-connection` | `support:read` | `support-github` |
| `me_github_connection_delete` | `DELETE /v1/me/github-connection` | `support:read` (nur die eigene Verbindung) | `support-github` |

Verbinden des GitHub-Kontos geht nur im Browser (`/security`); Tokens verlassen den Server nie.

`reviews_review_reopen` macht „keine Antwort nötig“ bzw. „ignoriert“ rückgängig (der Status davor kehrt zurück); die
Nutzungs-Operationen antworten für eine App ohne Nutzungsanalyse mit `configured: false`.

```bash
curl https://<domain>/api/v1/meta
```

## Berechtigungen und Matrix

Jeder Token hat Berechtigungen nach dem Muster `<bereich>:read|write|manage` (dazu `sales:financial`,
`reviews:publish`, `notes:write`, `responses:write`). Welche Rolle welche Berechtigung über die API nutzen darf, legt
der Admin unter **Einstellungen → API & Webhooks → Berechtigungen** fest.

- **Wirksam** ist, was der Token hat und die Matrix der aktuellen Rolle seines Benutzers erlaubt. Das wird bei jedem
  Aufruf neu berechnet: Schaltet der Admin etwas aus, gilt das sofort; schaltet er etwas ein, bekommen es nur neue
  Tokens.
- **Mindestrolle:** `read` ab Viewer, `write` ab Editor, `manage` nur Admin.
- **Verwalten (`manage`)** ist standardmäßig aus. Ein Token damit gehört einem Admin, wird im Web mit Passwort oder
  2FA angelegt und läuft nach höchstens 90 Tagen ab. Er ersetzt die Bestätigung, die das Web für kritische Aktionen
  verlangt (Audit-Ereignis `security.step_up_credential`).
- **Finanzdaten** (`sales:financial`) wirken nur für Benutzer mit Finanzzugriff im Web.
- `GET /api/v1/permissions/me` zeigt die wirksamen Berechtigungen und warum die anderen fehlen,
  `GET /api/v1/permissions/catalog` alle Berechtigungen. Die Matrix ist mit `security:manage` lesbar
  (`GET /api/v1/permissions/matrix`), aber nie über die API änderbar.
- **Admins entstehen nur im Web:** Admin anlegen, zum Admin machen, Passwort eines Admins setzen und SSO mit
  automatischer Admin-Anlage antworten über die API mit 403 `confirmation_required`.
- Verkaufs-Warnungen und -Berichte im Posteingang zeigen Beträge nur mit `sales:financial` (sonst
  `textWithheld: true`).
- Über die API angelegte Tokens (`POST /api/v1/tokens`) bekommen höchstens die Rechte des aufrufenden Tokens, nie
  `manage`, und laufen nach höchstens 90 Tagen ab. `DELETE /api/v1/tokens/self` widerruft den eigenen Token.

## Formate

- JSON mit Feldnamen in camelCase. Einzelobjekte `{"data": {…}}`, Listen `{"data": […], "nextCursor": "…"}`.
- Blättern: `limit` (1–200, Standard 50) und `cursor=<nextCursor>`. Ohne `nextCursor` ist die Liste zu Ende.
- Schreibende Anfragen mit Inhalt brauchen `Content-Type: application/json`.
- `201` für Angelegtes, `202` für angestoßene Hintergrundarbeit (Abruf, Synchronisation, Analysen).
- Geheimnisse (Schlüssel, Passwörter, Secrets) lassen sich setzen, werden aber nie zurückgegeben; Antworten zeigen
  höchstens `…Configured: true` oder ein Präfix.
- Die bisherigen Endpunkte (`/v1/reviews`, `/v1/analytics`, `/v1/incidents`, `/v1/reviews/:id/notes`,
  `/v1/reviews/:id/responses`, `/v1/usage/*`) behalten ihr Format.

## Fehler

```json
{"error": "missing_permission", "detail": "Missing permission: reviews:write.",
 "requiredPermissions": ["reviews:write"], "missingPermissions": ["reviews:write"]}
```

| Status | `error` | Bedeutung |
|---|---|---|
| 400 | `invalid_json`, `json_object_required`, `invalid_cursor` | Inhalt oder Cursor nicht lesbar |
| 401 | `unauthorized` | Token oder `X-MetriOwl-Tenant` fehlt oder ist ungültig |
| 403 | `missing_permission` | Der Token hat die Berechtigung nicht (wirksam) |
| 403 | `permission_disabled` | Der Admin hat die Berechtigung für die Rolle ausgeschaltet |
| 403 | `forbidden` | Rolle, App-Zugriff oder Zuweisung erlauben die Aktion nicht |
| 404 | `not_found` | Unbekannter Pfad oder Objekt |
| 405 | `method_not_allowed` | Pfad bekannt, Methode nicht (`Allow`-Header) |
| 409 | `idempotency_conflict`, `idempotency_in_progress` | siehe unten |
| 413 | `payload_too_large` | Inhalt zu groß (Standard 64 KB) |
| 415 | `content_type_required` | `Content-Type: application/json` fehlt |
| 422 | `validation_failed` (mit `fields`), `unprocessable` | Eingabe ungültig oder Aktion abgelehnt |
| 429 | `rate_limited` | Grenze erreicht (`Retry-After`) |

`detail` ist bei `Accept-Language: de` deutsch, sonst englisch.

## Wiederholbare Anlage

`POST`-Anfragen nehmen den Header `Idempotency-Key` (1–200 Zeichen). Eine Wiederholung mit gleichem Schlüssel und
gleichem Inhalt innerhalb von 24 Stunden liefert die erste Antwort (`Idempotent-Replayed: true`), ohne die Aktion
erneut auszuführen. Anderer Inhalt → 409 `idempotency_conflict`; läuft die erste noch → 409
`idempotency_in_progress`.

## Grenzen

Pro Minute: 300 Aufrufe je IP, 120 je Token, davon höchstens 60 schreibende (alle Methoden außer `GET`). Anpassbar
über `METRIOWL_API_RATE_LIMIT`, `METRIOWL_API_RATE_LIMIT_IP` und `METRIOWL_API_WRITE_RATE_LIMIT`.

## Support (In-App-Konversationen)

Die Operationen unter `/v1/support/…` bedienen das Team-Postfach der In-App-Konversationen (App-Seite:
[SUPPORT_PROTOCOL.md](SUPPORT_PROTOCOL.md)). Sie rufen dieselben Funktionen wie die Weboberfläche auf: Rolle, App-Zugriff,
Push an die App und Aktivitätsprotokoll (Token als Akteur) sind gleich; Inhalte gesperrter Installationen erscheinen
nur in der Liste gesperrter Installationen.

| Berechtigung | Operationen |
|---|---|
| `support:read` | `GET /v1/support/conversations` (Filter `app_id`, `status`, `category`, `platform`, Suche `q`, `assigned=me`, `unread=true`), `GET /v1/support/counts` (offen, wartend, erledigt, ungelesen), `GET /v1/support/conversations/:id` (Nachrichten, interne Notizen, Diagnose-Kontext, Bilder), `PUT /v1/support/conversations/:id/read` (als gelesen markieren), `GET /v1/support/templates?app_id=` (Antwortvorlagen), `GET /v1/support/ratings`, `GET /v1/support/attachments/:id` (Bild, nur REST), `GET /v1/support/announcements?app_id=` mit Zählern, `GET /v1/support/announcements/:id`, `GET /v1/support/settings?app_id=`, `GET /v1/support/github-repos?app_id=`, `GET`/`DELETE /v1/me/github-connection` (eigenes GitHub-Konto) |
| `support:write` (Editor) | `POST …/conversations/:id/replies` (Text und/oder Bilder über `attachmentIds`, endgültig), `POST /v1/support/attachments` (ein Bild hochladen, nur REST), `POST …/conversations/:id/draft` (KI-Entwurf), `POST …/conversations/:id/translate` (Übersetzung), `POST …/notes`, `PUT …/status`, `PUT …/assignee`, `PUT`/`DELETE …/known-issue` |
| `support:manage` (Admin) | `GET /v1/support/installations/blocked`, `POST /v1/support/installations/:id/block`, `/unblock`, `/erase`, `DELETE /v1/support/conversations/:id`, Ankündigungen anlegen, ändern, `/publish`, `/pause`, `/finish`, löschen, `PATCH /v1/support/settings`, `PUT /v1/support/github-repos`, `GET /v1/support/push-settings?app_id=`, `PUT`/`DELETE /v1/support/push-settings/:provider`, `POST …/test` |

- `installation.id` einer Konversation ist die ID für Sperren, Entsperren und Löschen; `installation.installationId`
  ist die ID, die das SDK meldet.
- Bilder in Antworten: zuerst jedes Bild einzeln mit `POST /v1/support/attachments` hochladen (Rumpf ist das Bild
  selbst, `Content-Type: image/png` oder `image/jpeg`, höchstens 8 MB, sonst 413; anderes Format 422
  `validation_failed`). Antwort 201 `{id, contentType, size, expiresAt}`. Das Bild wird wie im Web bereinigt und gilt
  eine Stunde lang nur für die eigenen Antworten derselben Person im selben Arbeitsbereich; danach löscht es der
  Wartungsjob. `support_reply_send` nimmt bis zu fünf Kennungen in `attachmentIds`; eine fremde, abgelaufene oder
  unbekannte Kennung ergibt 422 `validation_failed`, und nichts wird gesendet. Ankündigungsbilder gibt es über die API
  nicht.
- Lesestand: Liste und Einzelansicht tragen `unread` (ungelesen für die Person des Zugangs), `GET /v1/support/counts`
  zählt die ungelesenen; der Stand ist derselbe wie im Posteingang im Web. `PUT …/read` markiert nur für diese Person.
- Suche: `q` (mindestens 2 Zeichen, sonst 422 `validation_failed`) sucht ohne Beachtung der Groß- und Kleinschreibung
  in Betreff, Nachrichten und internen Notizen der sichtbaren Konversationen; `assigned=me` zeigt die der Person
  zugewiesenen. Alle Filter lassen sich kombinieren.
- KI-Entwurf und Übersetzung folgen Datenschutz und Budget des Arbeitsbereichs, liefern nur Text (`text`) und senden
  nichts; gesendet wird erst mit `…/replies`. Ohne eingerichtete KI oder bei erschöpftem Budget: 409 `ai_unavailable`
  mit dem Grund in `detail` und `reason` (`not_configured`, `budget_exhausted`). `translate` übersetzt `text` nach
  `target` (`user` = Sprache des App-Nutzers, Standard; `de`; `en`).
- Push-Zugangsdaten: `privateKey` (APNs, `.p8`) und `serviceAccount` (FCM) sind nur schreibbar; Antworten zeigen
  Key-ID, Team-ID, Bundle-ID, Umgebung bzw. Projekt-ID, `configured`, `lastError` und `verifiedAt`.
- `appStateJson` einer Nachricht ist der maskierte App-Zustand als JSON-Text (die Schlüssel bleiben so, wie die App
  sie schrieb).
- Zu den Texten für App-Nutzer bei bekannten Problemen (`publicText`, `resolvedText`) siehe
  `intelligence_known_issue_create` und `_update`.
- Als destruktiv gekennzeichnet (MCP `destructiveHint`): Antwort senden, bekanntes Problem mit Auto-Antwort verknüpfen,
  Installation sperren, Support-Daten einer Installation löschen, Konversation, Ankündigung und Push-Zugangsdaten löschen.

## Kompakte Übersicht

`GET /api/v1/home/summary` (MCP: `home_summary_get`) liefert in einem Aufruf, was Startseite und Widgets der mobilen
Apps brauchen, wahlweise für eine App (`?app_id=…`; eine App ohne Zugriff → 404). Die Operation selbst braucht keine
Berechtigung; jeder Block erscheint nur mit seiner Berechtigung und fehlt sonst, die Antwort ist trotzdem 200. Alle
Blöcke berücksichtigen nur Apps, auf die der Benutzer Zugriff hat. Code: `MetriOwl.Public.HomeSummary`.

| Block | Inhalt | Voraussetzung |
|---|---|---|
| `reviews` | `open`, `mine` (mir zugewiesen), `overdue`, `dueToday` (Frist noch heute, nach der Zeitzone der Benachrichtigungseinstellungen); `top`: bis zu drei Reviews in der Reihenfolge der Arbeitsliste (neueste zuerst) aus „mir zugewiesen“, sonst aus „offen“ (`topScope`) | `reviews:read` |
| `approvals` | `pending` (wartende Freigaben); `top`: die drei am längsten wartenden | `reviews:publish` und Rolle Admin (wie die Freigabeseite im Web) |
| `support` | `open`, `unread` (für mich ungelesen); `top`: die drei jüngsten ungelesenen Konversationen, nie Inhalte gesperrter Installationen | `support:read` |
| `rating` | `average` und `count` der letzten 30 Tage, `previousAverage` und `change` (Sterne) gegenüber den 30 Tagen davor, `responseRate` (Anteil beantworteter Reviews der letzten 30 Tage, wie die Auswertung), `trend`: 14 Tageswerte (UTC) mit `count` und `average`, auch für Tage ohne Reviews | `reviews:read` |
| `sales` | `lastDay` (letzter Tag, den alle Stores geliefert haben), `units` (`unitsSold`, `downloads` (App Store), `installs` (Google Play), je `value`, `previous`, `change`), `trend`: 14 Tageswerte bis `lastDay`; mit Finanzzugriff zusätzlich `earnings` (in die Team-Währung umgerechnet, mit eigenem `trend`) und `goal` (Monatsziel mit `achieved`, `forecast`, `share`) | `sales:read`; Beträge nur mit Finanzzugriff, sonst `amountsWithheld: true` |

- Ein Eintrag in `top` trägt `kind` (`review`, `approval`, `support`), `id`, `appId`, `appName`, eine kurze `preview`
  (höchstens 140 Zeichen) und den Zeitpunkt `at`; Reviews und Freigaben zusätzlich `rating`, Freigaben `reviewId`,
  Reviews die Frist `dueAt`.
- `change` bei Verkäufen ist ein Verhältnis (`0.1` = +10 %) und vergleicht `lastDay` mit demselben Wochentag eine
  Woche davor (`previous`). Hat der Store den Bericht für gestern noch nicht geliefert, endet der Verlauf am letzten
  gelieferten Tag (`lastDay`).
- Einstellungen der Widgets (alle optional, ohne sie bleibt die Antwort wie beschrieben; ungültige Werte → Eingabefehler):

  | Parameter | Wirkung |
  |---|---|
  | `app_ids` | mehrere Apps, durch Kommas getrennt (höchstens 50), geht `app_id` vor; die Antwort nennt sie in `appIds`, eine App ohne Zugriff → 404 |
  | `rating_days` | 7, 30, 90 oder 365 Tage für `rating` statt 30 (`days` nennt den Zeitraum) |
  | `top_scope` | `auto` (Standard: mir zugewiesen, sonst offen), `mine` oder `open` für `reviews.top` |
  | `top_limit` | 1 bis 6 Einträge in jedem `top` statt 3 |
  | `figure_metric` | fügt den Block `figure` hinzu: `earnings`, `refunds`, `mrr`, `units_sold`, `downloads`, `installs`, `new_subscriptions`, `active_subscriptions` oder `cancellations` (Kennzahlen der Verkaufsdiagramme); Beträge ohne Finanzzugriff werden zu `units_sold` |
  | `figure_period` | Zeitraum von `figure`, endet am letzten gelieferten Tag: `last_day` (Standard), `7d`, `30d`, `90d`, `month` (laufender Monat) oder `365d` |

  `figure` enthält `metric` (die berechnete Kennzahl), `requestedMetric`, `money`, `currency` (nur bei Beträgen,
  Team-Währung), `period`, `from`, `to`, `value`, `previous` (gleich langer Zeitraum davor), `change` (Verhältnis)
  und `trend` (Tageswerte, bei `365d` Wochenwerte, bei `last_day` 14 Tage).
- `generatedAt` ist der Zeitpunkt der Erstellung. Die Antwort trägt einen `ETag` (berechnet ohne `generatedAt`);
  ein Aufruf mit `If-None-Match: <ETag>` bekommt bei unverändertem Stand `304` ohne Inhalt.

```json
{"data": {
  "generatedAt": "2026-11-04T20:00:00Z", "appId": null,
  "reviews": {"open": 8, "mine": 5, "overdue": 1, "dueToday": 1, "topScope": "mine",
              "top": [{"kind": "review", "id": "…", "appId": "…", "appName": "Alpha", "rating": 2,
                       "preview": "Stürzt beim Start ab …", "dueAt": null, "at": "2026-11-04T19:00:00Z"}]},
  "approvals": {"pending": 2, "top": [{"kind": "approval", "id": "…", "reviewId": "…", "appId": "…", "appName": "Alpha",
                                       "rating": 4, "preview": "Danke für …", "at": "2026-11-04T15:00:00Z"}]},
  "support": {"open": 4, "unread": 2, "top": [{"kind": "support", "id": "…", "appId": "…", "appName": "Alpha",
                                               "preview": "Hilfe bitte", "at": "2026-11-04T19:00:00Z"}]},
  "rating": {"days": 30, "count": 3, "average": 4.0, "previousAverage": 3.5, "change": 0.5, "responseRate": 0.67,
             "trend": [{"date": "2026-10-22", "count": 0, "average": null}, "… 14 Tage …"]},
  "sales": {"lastDay": "2026-11-03", "amountsWithheld": false,
            "units": {"unitsSold": {"value": 3, "previous": 27, "change": -0.8889},
                      "downloads": {"value": 10, "previous": 10, "change": 0.0},
                      "installs": {"value": null, "previous": null, "change": null}},
            "trend": [{"date": "2026-10-21", "unitsSold": 21, "downloads": 10, "installs": null, "complete": true}, "…"],
            "earnings": {"currency": "EUR", "value": 6.0, "previous": 54.0, "change": -0.8889,
                         "trend": [{"date": "2026-10-21", "value": 42.0}, "…"]},
            "goal": {"month": "2026-11", "currency": "EUR", "goal": 100.0, "achieved": 12.0, "forecast": null,
                     "share": 0.12}}
}}
```

## Protokoll

Jede verändernde Aktion erscheint im Aktivitätsprotokoll mit dem Token als Akteur (`api:<token-id>`, bei KI-Apps
`oauth:<verbindungs-id>`) und demselben Ereignisnamen wie im Web.

## Bereiche und Endpunkte

425 Operationen, jede als REST-Endpunkt und gleichnamiges MCP-Werkzeug; nur die drei Dateidownloads
`reviews_export_download`, `reviews_handoff_attachment_download` und `sales_export_get`, der Bild-Upload
`support_attachment_upload` und die Operationen für Geräte-Sitzungen (`devices_self_*`) gibt es nur per REST.
`support_attachment_download` liefert das Bild per REST als Datei und über MCP als Bildblock (bis 3,75 MB).
Die genauen Eingaben stehen in `/api/v1/openapi.json`; hier die Übersicht.

| Bereich | Pfade | Berechtigungen |
|---|---|---|
| Berechtigungen | `/v1/permissions/catalog`, `/me`, `/matrix` | keine bzw. `security:manage` |
| Apps und Stores | `/v1/apps…`, `/v1/stores/apple…`, `/v1/stores/google…`, `/v1/stores/poll` | `apps:read`, `apps:manage` |
| Reviews | `/v1/reviews/queue`, `/v1/reviews/:id…` (Status, Zurückstellen, Labels, Priorität, Entwürfe, Werkzeuge, Eskalation, Tickets, Support-Links), `/v1/reviews/bulk`, `/v1/reviews/export`, `/v1/inbox-zero…`, `/v1/views…` | `reviews:read`, `reviews:write`, `responses:write` |
| Freigaben, Vorlagen, Labels | `/v1/approvals…`, `/v1/templates…`, `/v1/labels…`, `/v1/reviews/:id/assign` | `reviews:publish`, `reviews:manage` |
| Intelligence und Feedback | `/v1/intelligence/…` (Incidents, bekannte Probleme, Releases, Signale, Automatisierung, Triage, Freigaberegeln, Wettbewerber, Release-Gates), `/v1/feedback/…` | `incidents:read`, `intelligence:write`, `intelligence:manage` |
| Insights und Analyst | `/v1/insights/…`, `/v1/analyst/…` | `analytics:read`, `analytics:manage` |
| Verkaufsdaten | `/v1/sales/…` (Übersicht, Apps, Länder, Produkte, Abos, Funnel, Hinweise, Berichte, Export, Auszahlungen, Finanzfreigaben, Warnregeln, Ziele, Quellen) | `sales:read`, `sales:financial`, `sales:write`, `sales:manage` |
| Kompakte Übersicht | `/v1/home/summary` (siehe oben) | keine; Blöcke je nach Berechtigung |
| Dashboards | `/v1/home/…`, `/v1/dashboards/…`, `/v1/usage/dashboard/…` | `dashboards:write`, `dashboards:manage` |
| ASO | `/v1/aso/…` | `aso:read`, `aso:write` |
| Nutzungsanalyse | `/v1/usage/*` (Lesen, wie bisher), `/v1/usage/keys…`, `/feature-definitions…`, `/flags…`, `/settings`, Löschen | `usage:read`, `usage:manage` |
| Support | `/v1/support/conversations…` (Lesen, Suchen, Lesestand, Antworten mit Bildern, KI-Entwurf, Übersetzung, interne Notizen, Status, Zuweisen, bekannte Probleme, Löschen), `/v1/support/counts`, `/v1/support/templates`, `/v1/support/attachments` (Bild hochladen und laden, nur REST), `/v1/support/installations…` (Sperren, Entsperren, gesperrte Liste, Support-Daten löschen), `/v1/support/announcements…`, `/v1/support/settings`, `/v1/support/push-settings…`, `/v1/support/ratings`, `/v1/support/github-repos`, `/v1/me/github-connection` | `support:read`, `support:write`, `support:manage` |
| Benachrichtigungen | `/v1/notifications…` (eigene) | `notifications:read`, `notifications:write` |
| Zustellung | `/v1/delivery/smtp…`, `/v1/delivery/push…`, `/v1/telegram/…` | `notifications:manage` |
| Integrationen | `/v1/webhooks…`, `/v1/channels…`, `/v1/integrations/{support,issues,telemetry,status,github}…` | `integrations:manage` |
| KI | `/v1/ai/…` (Einstellungen, Budget, Kosten, Preise, Datenschutz, Markenregeln, Stil-Lernen) | `ai:manage` |
| Benutzer | `/v1/users…` | `users:manage` |
| Sicherheit | `/v1/tokens…`, `/v1/tokens/self`, `/v1/ai-connections…`, `/v1/sso`, `/v1/devices`, `/v1/devices/:id`, `/v1/mobile-apps/settings` | `security:manage` (Selbst-Widerruf ohne) |
| Geräte (nur Geräte-Sitzungen) | `/v1/devices/self`, `/v1/devices/self/push` | keine; nur mit Geräte-Token |
| Versionsabgleich | `/v1/meta` | ohne Anmeldung |
| Aktivitätsprotokoll | `/v1/activity` | `audit:read` |
| Einrichtung und Diagnose | `/v1/onboarding…`, `/v1/config-warnings`, `/v1/diagnostics…` | `settings:manage` |
