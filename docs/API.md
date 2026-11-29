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

## Protokoll

Jede verändernde Aktion erscheint im Aktivitätsprotokoll mit dem Token als Akteur (`api:<token-id>`, bei KI-Apps
`oauth:<verbindungs-id>`) und demselben Ereignisnamen wie im Web.

## Bereiche und Endpunkte

370 Operationen, jede als REST-Endpunkt und gleichnamiges MCP-Werkzeug. Die genauen Eingaben stehen in
`/api/v1/openapi.json`; hier die Übersicht.

| Bereich | Pfade | Berechtigungen |
|---|---|---|
| Berechtigungen | `/v1/permissions/catalog`, `/me`, `/matrix` | keine bzw. `security:manage` |
| Apps und Stores | `/v1/apps…`, `/v1/stores/apple…`, `/v1/stores/google…`, `/v1/stores/poll` | `apps:read`, `apps:manage` |
| Reviews | `/v1/reviews/queue`, `/v1/reviews/:id…` (Status, Zurückstellen, Labels, Priorität, Entwürfe, Werkzeuge, Eskalation, Tickets, Support-Links), `/v1/reviews/bulk`, `/v1/reviews/export`, `/v1/inbox-zero…`, `/v1/views…` | `reviews:read`, `reviews:write`, `responses:write` |
| Freigaben, Vorlagen, Labels | `/v1/approvals…`, `/v1/templates…`, `/v1/labels…`, `/v1/reviews/:id/assign` | `reviews:publish`, `reviews:manage` |
| Intelligence und Feedback | `/v1/intelligence/…` (Incidents, bekannte Probleme, Releases, Signale, Automatisierung, Triage, Freigaberegeln, Wettbewerber, Release-Gates), `/v1/feedback/…` | `incidents:read`, `intelligence:write`, `intelligence:manage` |
| Insights und Analyst | `/v1/insights/…`, `/v1/analyst/…` | `analytics:read`, `analytics:manage` |
| Verkaufsdaten | `/v1/sales/…` (Übersicht, Apps, Länder, Produkte, Abos, Funnel, Hinweise, Berichte, Export, Auszahlungen, Finanzfreigaben, Warnregeln, Ziele, Quellen) | `sales:read`, `sales:financial`, `sales:write`, `sales:manage` |
| Dashboards | `/v1/home/…`, `/v1/dashboards/…`, `/v1/usage/dashboard/…` | `dashboards:write`, `dashboards:manage` |
| ASO | `/v1/aso/…` | `aso:read`, `aso:write` |
| Nutzungsanalyse | `/v1/usage/*` (Lesen, wie bisher), `/v1/usage/keys…`, `/feature-definitions…`, `/flags…`, `/settings`, Löschen | `usage:read`, `usage:manage` |
| Benachrichtigungen | `/v1/notifications…` (eigene) | `notifications:read`, `notifications:write` |
| Zustellung | `/v1/delivery/smtp…`, `/v1/delivery/push…`, `/v1/telegram/…` | `notifications:manage` |
| Integrationen | `/v1/webhooks…`, `/v1/channels…`, `/v1/integrations/{support,issues,telemetry,status,github}…` | `integrations:manage` |
| KI | `/v1/ai/…` (Einstellungen, Budget, Kosten, Preise, Datenschutz, Markenregeln, Stil-Lernen) | `ai:manage` |
| Benutzer | `/v1/users…` | `users:manage` |
| Sicherheit | `/v1/tokens…`, `/v1/tokens/self`, `/v1/ai-connections…`, `/v1/sso` | `security:manage` (Selbst-Widerruf ohne) |
| Aktivitätsprotokoll | `/v1/activity` | `audit:read` |
| Einrichtung und Diagnose | `/v1/onboarding…`, `/v1/config-warnings`, `/v1/diagnostics…` | `settings:manage` |
