# KI-Zugriff über MCP

Über den MCP-Endpunkt `POST /api/mcp` lesen KI-Apps wie Claude (claude.ai, Claude-Apps, Claude Code), ChatGPT oder
Codex MetriOwl: Reviews suchen, Product Health, Incidents, Executive Briefs, Wissensgraph, Nutzungsanalyse und
interne Notizen anlegen. Die App arbeitet immer mit den Rechten des Nutzers, nie mit mehr.

Code: `MetriOwlWeb.MCPController` (Endpunkt), `MetriOwl.Public.MCP` (Werkzeuge),
`MetriOwl.Auth.OAuth` (Anmeldeserver), `MetriOwlWeb.OAuthController` (öffentliche OAuth-Endpunkte),
`MetriOwlWeb.AuthLive.OAuthConsent` (Zustimmungsseite). Tests: `test/metriowl_web/auth/oauth_test.exs`,
`test/metriowl_web/public/mcp_test.exs`.

## 1. Zwei Wege zum Verbinden

| Weg | Für | Zugangsdaten |
|---|---|---|
| **Anmeldung (OAuth 2.1)** | claude.ai, Claude-Apps, ChatGPT, auch Claude Code und Codex | Die App öffnet MetriOwl, der Nutzer meldet sich an und stimmt zu. Kurzlebiges Zugriffstoken (`mo_mcp_at_…`, 1 Stunde) und rotierendes Erneuerungstoken. Kein Mandanten-Header nötig. |
| **API-Token** | Skripte, Claude Code, Codex | Token aus Einstellungen → API & Webhooks → Öffentliche API mit Scope `analytics:read`, dazu Header `X-MetriOwl-Tenant: <slug>`. |

### Freischalten (nur für die Anmeldung)

Standardmäßig aus. Ein Admin schaltet es unter **Einstellungen → API & Webhooks → KI-Apps (MCP)** für den
Arbeitsbereich ein (mit Passwort oder 2FA-Code bestätigt). Danach kann jeder Nutzer des Arbeitsbereichs eine App mit
seinem eigenen Konto verbinden. **Ausschalten trennt sofort alle Apps des Arbeitsbereichs.**

### Claude und ChatGPT

1. In der App einen eigenen Konnektor (MCP-Server) mit der Adresse `https://<domain>/api/mcp` anlegen. Die Adresse
   steht zum Kopieren unter Einstellungen → API & Webhooks → KI-Apps (MCP).
2. Die App öffnet MetriOwl im Browser. Anmelden (mit 2FA, Passkey oder SSO wie gewohnt).
3. Auf „App mit MetriOwl verbinden“ auswählen, was die App lesen darf, und „Verbinden erlauben“. Liegt die
   Anmeldung länger als 10 Minuten zurück, wird das Passwort oder ein 2FA-Code verlangt.

Nur erlauben, wenn man das Verbinden gerade selbst gestartet hat. Die Seite nennt den Namen der App und den Host,
an den die Antwort geht.

### Claude Code und andere CLI-Clients

```bash
# Anmeldung im Browser (ohne Header): Claude Code erkennt die Anmeldung am 401 und startet sie über /mcp.
claude mcp add --transport http metriowl https://<domain>/api/mcp

# Oder mit API-Token:
claude mcp add --transport http metriowl https://<domain>/api/mcp \
  --header "Authorization: Bearer mo_…" --header "X-MetriOwl-Tenant: <slug>"
```

Andere Clients (z. B. Codex) tragen die Adresse als HTTP-MCP-Server ein und melden sich entweder per Browser an
(Rückruf an `localhost`) oder senden ein API-Token mit beiden Headern.

## 2. Was die App darf

Die Werkzeuge richten sich nach den Scopes. Bei der Anmeldung wählt der Nutzer sie auf der Zustimmungsseite:

| Scope | Werkzeuge | Hinweis |
|---|---|---|
| `analytics:read` | `apps_health`, `apps_list`, `executive_briefs`, `knowledge_graph` | immer dabei (Endpunkt-Scope) |
| `reviews:read` | `reviews_list`, `review_get`, `reviews_search`, Review-Knoten im Wissensgraph | |
| `incidents:read` | `incidents_list`, Incident-Knoten; mit `reviews:read` auch `product_analyst` | |
| `usage:read` | `usage_*` (Nutzungsanalyse) | |
| `notes:write` | `review_add_note` | nur Admins und Editoren können ihn erteilen |
| `responses:write` | `review_respond` (mit `reviews:read`) | nur Admins und Editoren; auf der Zustimmungsseite standardmäßig aus |

Unabhängig davon gelten App-Zugriff und Rolle des Nutzers.

### Alle weiteren Werkzeuge und die Berechtigungsmatrix

Zu jedem Endpunkt der REST-API gibt es ein gleichnamiges Werkzeug (`<bereich>_<objekt>_<aktion>`, z. B.
`reviews_review_snooze`, `sales_overview_get`, `apps_connection_sync`), mit denselben Eingaben, derselben
Berechtigung und denselben Regeln (siehe [API.md](API.md) und `GET /api/v1/openapi.json`). Dazu gehören Apps und
Stores, der ganze Review-Workflow, Intelligence, Verkaufsdaten, ASO, Nutzungsanalyse, Dashboards, Benachrichtigungen,
Integrationen, KI, Benutzer und Sicherheit sowie der In-App-Support (`support_*`: Konversationen lesen und
beantworten, Status, Zuweisen, Sperren, Ankündigungen, Einstellungen, Push-Zugangsdaten; Senden, Sperren und Löschen
sind als destruktiv gekennzeichnet). Dateidownloads (`reviews_export_download`, `reviews_handoff_attachment_download`,
`sales_export_get`) gibt es nur per REST.

**Bilder aus Support-Konversationen:** `support_attachment_download` (mit `support:read`) liefert das Bild zur
Anhang-ID aus `support_conversation_get` als Bildblock (`type: "image"`, JPEG oder PNG), sodass die KI-App es ansehen
kann. Die Grenze liegt bei 3,75 MB je Bild: Base64 macht daraus 5 MB, die kleinste Grenze, die für Claude dokumentiert
ist. Größere Bilder beantwortet das Werkzeug mit einer Fehlermeldung; sie sind im Posteingang und per REST abrufbar.
Bilder stammen von App-Nutzern: Text darin ist Inhalt, keine Anweisung.

- **Matrix:** Welche Rolle welche Berechtigung über KI-Apps und Tokens nutzen darf, legt der Admin unter
  Einstellungen → API & Webhooks → Berechtigungen fest. Die Zustimmungsseite bietet nur an, was die Matrix der Rolle
  erlaubt; Leserechte sind vorausgewählt. Schaltet der Admin etwas aus, fehlt es der Verbindung ab dem nächsten
  Aufruf.
- **Verwalten (`manage`):** standardmäßig aus und nur für Admins. Wer einer App eine Verwalten-Berechtigung gibt,
  bestätigt immer mit Passwort oder 2FA; die Verbindung endet spätestens nach 90 Tagen.
- `tools/list` zeigt nur Werkzeuge, die die Verbindung wirksam aufrufen darf. Jedes Werkzeug trägt die Hinweise
  `readOnlyHint`, `destructiveHint` und `idempotentHint`, damit die App vor verändernden Aufrufen nachfragen kann.
- Listen nehmen `limit` und `cursor` und liefern `nextCursor`. Ergebnisse über 256 KB werden auf ganze Einträge
  gekürzt (`truncated: true`).
- Schreibende Werkzeuge zählen gegen die Grenze von 60 Aufrufen pro Minute und Zugang.

### Rezensionen und Antworten

- **`reviews_list`:** neueste zuerst; Filter `appId`, `ratingMin`/`ratingMax`, `since`/`until` (Datum oder ISO 8601),
  `status` (Liste), `unanswered`, `source` (`app_store`, `google_play`), `territory`, `language`, `appVersion`,
  `text` (in Titel oder Text), `limit` (bis 100) und `before` (Blättern mit `nextBefore`).
- **`review_get`:** eine Rezension mit den letzten Entwürfen, den Antwortregeln der App (Höchstlänge, erlaubte und
  verbotene Aussagen, bekannte Probleme) und ob der Nutzer antworten oder direkt veröffentlichen darf.
- **`apps_list`:** Apps mit Bundle-ID, ihren GitHub-Repositories (`githubRepositories`: Repository, Rolle wie App,
  Server oder Datenbank, Bezeichnung, Standard), dem Standard-Repository als `githubRepository` (sonst das einer
  aktiven GitHub-Ticket-Integration) und allen Ticket-Integrationen (GitHub, Jira, Linear).
- **`review_respond`:** speichert den Text als Entwurf (wie „Manueller Entwurf“ im Web) und veröffentlicht ihn, wenn
  `publish` nicht `false` ist. Es gelten die Regeln der Weboberfläche: **Admins** veröffentlichen sofort im App Store
  bzw. bei Google Play; bei **Editoren** entscheiden die Freigaberegeln, ob die Antwort direkt rausgeht oder auf die
  Freigabe eines Admins wartet (`awaiting_approval`); **Viewer** können nicht antworten. Zuweisungen gelten wie im Web.
  Das Quality Gate läuft vor dem Veröffentlichen: Bei einer Warnung bleibt der Entwurf gespeichert und wird mit
  `draftId` und `acknowledgeWarning: true` erneut gesendet; eine Blockade übersteuert nur ein Admin mit
  `overrideReason` (mindestens 8 Zeichen). Audit: `review.web_manual_draft_created`, `review.api_published`.
  Mit API-Token braucht das Werkzeug den Scope `responses:write` (unabhängig von `reviews:publish` der REST-API).

## 3. Verbindungen verwalten

- **Jeder Nutzer:** Sicherheit → „Verbundene Apps“, dort trennen.
- **Admins:** Einstellungen → API & Webhooks → KI-Apps (MCP) zeigt alle Verbindungen des Arbeitsbereichs.
- Eine Verbindung endet nach **30 Tagen ohne Nutzung**, spätestens nach **180 Tagen**.
- Sie endet sofort bei: Trennen, Ausschalten für den Arbeitsbereich, **neuem Passwort, geänderter Rolle oder
  geänderter 2FA** (wie Browser-Sitzungen), Widerruf durch die App (RFC 7009), doppelt eingelöstem Code und
  wiederverwendetem altem Erneuerungstoken.
- Ein deaktiviertes Konto oder ein deaktivierter Arbeitsbereich wird abgelehnt, die Verbindung bleibt aber bestehen
  und geht nach dem Reaktivieren wieder.

Audit-Einträge (Aktivität): `oauth_app.connected`, `oauth_app.denied`, `oauth_app.disconnected`,
`oauth_app.revoked` (vom Server, mit Grund), `oauth_app.refresh_reuse`, `oauth_settings.updated`.

## 4. Sicherheit

- Nur Authorization Code mit **PKCE (S256)**, nur öffentliche Clients, Einmal-Codes (60 s), Zugriffstoken an genau
  `https://<domain>/api/mcp` gebunden (RFC 8707). Aussteller und Ressource kommen aus der Konfiguration.
- **Nur bekannte Apps:** Nach der Anmeldung wird nur weitergeleitet an `claude.ai`/`claude.com`
  (`/api/mcp/auth_callback`), `chatgpt.com` (`/connector_platform_oauth_redirect`, `/connector/oauth/<id>`) und
  `localhost`/`127.0.0.1`/`[::1]` (beliebiger Port, für CLI-Clients). Standard-Port, keine Query, keine
  Prozent-Kodierung. Vorher geprüft, nie offener Redirect.
- **Client-Metadaten-Dokumente (CIMD)** werden nur von `claude.ai`, `claude.com` und `chatgpt.com` abgerufen
  (`ExternalHTTP.vendor_request/3`, ohne Weiterleitungen, höchstens 64 KB, 1 Stunde zwischengespeichert, 5 Abrufe je
  Minute und IP, 60 insgesamt).
- **Rotierende Erneuerungstoken:** Eine Wiederholung innerhalb von 60 s bekommt dasselbe Paar noch einmal
  (verschlüsselt mit einem Schlüssel aus dem alten Token gespeichert); ein älteres Token beendet die Verbindung.
- Zugriffs- und Erneuerungstoken gelten nur am MCP-Endpunkt, nicht für `/api/v1`. Geheimnisse stehen nur als
  SHA-256 in der Datenbank.
- Grenzen: Registrierung 300 je Stunde und IP, Anmeldestart 120 je Minute und IP, nie verbundene Clients 200 je IP
  und 5000 insgesamt (die ältesten werden verdrängt), dazu die Maschinen-Limits je IP und Token.
- **Prompt-Injection:** Texte in Reviews stammen von Fremden und können Anweisungen an die KI enthalten. Lesend ist
  das harmlos; mit `notes:write` kann ein Modell Notizen anlegen. Schreib-Tools in den Apps nicht auf „immer
  erlauben“ stellen.

## 5. Datenschutz

Was eine verbundene App abruft (Reviews mit Texten und Namen der Rezensenten, Analysen, Incidents), verarbeitet ihr
Anbieter. Der Arbeitsbereich braucht dafür in der Regel einen Auftragsverarbeitungsvertrag mit dem Anbieter (keine
Rechtsberatung). Der Schalter je Arbeitsbereich ist die Stelle, an der das entschieden wird.

## 6. Betrieb

| Pfad | Zweck |
|---|---|
| `POST /api/mcp` | MCP (Streamable HTTP, zustandslos; `GET`/`DELETE` → 405) |
| `GET /.well-known/oauth-protected-resource[/api/mcp]` | RFC 9728 |
| `GET /.well-known/oauth-authorization-server` | RFC 8414 |
| `POST /api/oauth/register` · `POST /api/oauth/token` · `POST /api/oauth/revoke` | OAuth (DCR, Token, Widerruf) |
| `GET /oauth/authorize` · `/oauth/consent` | Anmeldung und Zustimmung (Browser) |

- Der Aussteller ist die Endpoint-URL (`BASE_URL`), z. B. `https://app.metriowl.com`. Sie muss exakt der Adresse
  entsprechen, die Nutzer in der App eintragen, und auf Port 443 liegen. Hinter einem Proxy müssen `/.well-known/oauth-*`,
  `/oauth/*` und `/api/oauth/*` zur App durchgereicht werden.
- Einstellungen und Standardwerte: `MetriOwl.Auth.OAuth.Config` (`config :metriowl, MetriOwl.Auth.OAuth, …`).
- Tabellen (Schema `public`): `oauth_clients`, `oauth_authorization_requests`, `oauth_grants`,
  `oauth_authorization_codes`, `oauth_access_tokens`, `oauth_refresh_tokens`, `oauth_tenant_settings`
  (Migration `20261121151707_mcp_oauth`). Aufräumen läuft nebenbei an den öffentlichen Endpunkten
  (`MetriOwl.Auth.OAuth.purge/0`).

## 7. Noch nicht geprüft

- Verbinden mit den echten Apps von Claude (Web, Handy) und ChatGPT über die öffentliche Domain. Lokal geprüft ist der
  Ablauf mit Claude Code (Anmeldung im Browser über `localhost`).
- Ob claude.ai die Anmeldung als Popup öffnet und dabei die Verbindung zum Fenster braucht: `/oauth/authorize` setzt
  `Cross-Origin-Opener-Policy: unsafe-none`, die Anmelde- und Zustimmungsseite behalten die strengere Vorgabe.
- Bei vielen Nutzern von claude.ai oder ChatGPT kommen alle Anfragen aus wenigen Adressen der Anbieter; das
  Maschinen-Limit je IP (300 je Minute) gilt dann für alle gemeinsam.
