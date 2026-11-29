# Proposal

## Why

Über die REST-API und den MCP-Server lassen sich heute nur Reviews, Analysen, Incidents und Nutzungsdaten lesen,
Notizen anlegen und Antworten schreiben. Alles andere geht nur über die Weboberfläche: Apps und Store-Verbindungen,
Review-Workflow, Verkaufsdaten, ASO, Intelligence, KI, Benachrichtigungen, Integrationen, Benutzer und Tokens.
Skripte, Automatisierungen und KI-Apps (Claude, ChatGPT, Codex) sollen MetriOwl vollständig bedienen können. Welche
Rolle dabei was darf, legt der Admin des Arbeitsbereichs in einer Berechtigungsmatrix fest.

## What Changes

- **Berechtigungsmatrix pro Arbeitsbereich:** Der Admin legt pro Rolle (Admin, Editor, Viewer) und Berechtigung fest,
  was über API und MCP erlaubt ist. Berechtigungen folgen dem Muster `<bereich>:read|write|manage`, dazu die
  Sonderberechtigung `sales:financial`. Eine Zeile, die für alle Rollen aus ist, sperrt den Bereich für die API.
  Änderungen gelten sofort für alle bestehenden Tokens und KI-Verbindungen. Die Matrix kann nur in der Weboberfläche
  mit Passwort- oder 2FA-Bestätigung geändert werden, nie über die API.
- **Rolle bleibt Obergrenze:** Jede Berechtigung hat eine Mindestrolle, die der Weboberfläche entspricht (`read` ab
  Viewer, `write` ab Editor, `manage` nur Admin). App-Zugriff, Zuweisungen, Freigaberegeln und Quality Gate gelten wie
  im Web. Ein Token kann nie mehr als sein Benutzer.
- **Stufe „Verwalten“ (`manage`) für Admin- und kritische Aktionen:** Sie ist standardmäßig für alle Rollen aus und
  nur der Admin-Rolle erteilbar. Tokens und KI-Verbindungen mit `manage` brauchen beim Anlegen eine 2FA- bzw.
  Passwortbestätigung und laufen spätestens nach 90 Tagen ab. Diese Bestätigung ersetzt den Step-up, den das Web für
  kritische Aktionen pro Sitzung verlangt.
- **Finanzdaten:** `sales:financial` ist standardmäßig aus und wirkt nur für Benutzer, die Finanzdaten auch im Web
  sehen dürfen. Bisher sahen API-Tokens Beträge nie.
- **Vollständige Abdeckung:** neue REST-Endpunkte unter `/api/v1/` und gleichwertige MCP-Tools für alle Bereiche:
  Apps und Store-Verbindungen, Review-Workflow (zuweisen, Status, zurückstellen, Labels, Priorität, Bulk, Inbox Zero,
  KI-/Vorlagen-Entwürfe, Eskalation, Tickets, GitHub-Issues, Support-Links, gespeicherte Ansichten), Freigaben,
  Vorlagen und Labels, Intelligence und Feedback, Insights und Analyst, Verkaufsdaten, ASO, Nutzungsanalyse inklusive
  Schlüssel, Funktionen und Flags, Dashboards, Benachrichtigungen, Zustellkanäle und Integrationen, KI-Einstellungen,
  Benutzer, API-Tokens und KI-Verbindungen, SSO, Aktivitätsprotokoll, Onboarding und Diagnosetests.
- **Eine Beschreibung für beide Wege:** REST-Endpunkte und MCP-Tools entstehen aus einem gemeinsamen Verzeichnis von
  Operationen. Dazu kommt eine maschinenlesbare Beschreibung unter `GET /api/v1/openapi.json`.
- **Kein Ausbau über die eigenen Rechte:** Über die API angelegte Tokens erhalten höchstens die Berechtigungen des
  aufrufenden Tokens und nie `manage`. Die Matrix und das Einschalten von KI-Verbindungen bleiben im Web.
- **Bestehende Scopes bleiben gültig:** `reviews:read`, `analytics:read`, `incidents:read`, `usage:read`,
  `notes:write`, `responses:write` und `reviews:publish` behalten ihre Bedeutung und werden Zeilen der Matrix. Die
  Standardmatrix bildet das heutige Verhalten nach, bestehende Tokens arbeiten unverändert weiter.
- **Nicht enthalten:** Server-Verwaltung (`/server/*`, Laufzeiteinstellungen, Ersteinrichtung), Backups (intern und
  extern) und Wiederherstellung. Ebenfalls nicht enthalten sind Abläufe, die eine Person im Browser brauchen: eigene
  Anmeldedaten (Passwort, 2FA, Passkeys, Sitzungen), OAuth-Zustimmung, Registrierung der GitHub App und der
  Demo-Modus.

## Capabilities

### New Capabilities

- `api/permission-matrix`: Berechtigungskatalog, die vom Admin gepflegte Matrix aus Rolle und Berechtigung, die
  Standardbelegung und die Berechnung der wirksamen Berechtigungen bei jedem Aufruf.
- `api/access-credentials`: API-Tokens und KI-Verbindungen (OAuth) mit Berechtigungen aus der Matrix, Regeln für die
  Stufe `manage` (Bestätigung beim Anlegen, Höchstlaufzeit), Schutz vor Rechteausweitung und Kompatibilität der
  bisherigen Scopes.
- `api/rest-v1`: Konventionen der REST-API (Authentifizierung, Fehler, Seiten, Grenzwerte, Audit, OpenAPI) und die
  Endpunkte je Bereich.
- `api/mcp-server`: MCP-Tools für alle Operationen, nach wirksamen Berechtigungen gefiltert, mit Hinweisen für
  lesende und verändernde Tools.

### Modified Capabilities

Keine. Im Projekt gibt es noch keine Spezifikationen unter `openspec/specs/`.

## Impact

- **Auth:** `MetriOwl.Auth.ApiTokens` (Katalog, Prüfung gegen die Matrix bei jedem Aufruf, Ablauf für `manage`),
  `MetriOwl.Auth.OAuth` (`grantable_scopes/1` aus der Matrix, Bestätigung und Laufzeit für `manage`),
  `MetriOwl.Auth.StepUp` (Weg für API-Actors mit `manage`), `MetriOwl.Actor` (`financial?` für API-Tokens),
  Einstellungsseite `/settings/api` (neuer Reiter „Berechtigungen“), Zustimmungsseite `/oauth/consent`.
- **Neue Ressource und Migration:** die Matrix pro Mandant, als Ash-Resource mit Migration.
- **Public:** neues Verzeichnis der Operationen; `MetriOwl.Public.MCP` und `MetriOwlWeb.MCPController` werden darauf
  umgestellt. Neue Controller unter `lib/metriowl_web/controllers/public/` und Routen in `routes/public.ex`.
- **Alle Fachbereiche:** Die Operationen rufen die bestehenden Schnittstellenmodule auf (z. B.
  `Reviews.Actions`, `Reviews.Bulk`, `Sales.Metrics`, `ASO.Analyses`, `Intelligence.ProductIntelligence`). Wo eine
  Funktion bisher nur von einer LiveView aufgerufen wird, prüft der Eigentümer, ob Rolle und Policies im Domänencode
  liegen, und verschiebt sie sonst dorthin.
- **Rate-Limits:** `MetriOwlWeb.Plugs.MachineRateLimit` bekommt eine eigene, engere Grenze für schreibende Aufrufe.
- **Doku und Texte:** `docs/MCP.md` und eine neue API-Referenz, Gettext-Texte in Deutsch und Englisch für Matrix,
  Token-Dialog und Zustimmungsseite.
- **Kompatibilität:** keine Änderung für bestehende Endpunkte, Tools und Tokens.
