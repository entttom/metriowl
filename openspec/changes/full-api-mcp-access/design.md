# Design

## Context

Gründe und Umfang stehen in `proposal.md`, das verlangte Verhalten in den Specs unter `specs/api/`. Für den Entwurf
zählt dieser Stand:

- **Anmeldung:** `MetriOwl.Auth.ApiTokens.authenticate(headers, scope)` prüft genau einen Scope und baut einen
  `%MetriOwl.Actor{kind: :api_token, scopes: …}`. KI-Verbindungen (`MetriOwl.Auth.OAuth.verify_access_token/2`)
  enden im selben Actor. Sie schneiden ihre Scopes schon heute bei jedem Aufruf mit `grantable_scopes/1` der Rolle.
- **Bestehende Endpunkte:** REST v1 besteht aus einzelnen Controllern in `lib/metriowl_web/controllers/public/` und
  `…/API.V1.UsageController`. MCP besteht aus einer festen Tool-Liste in `MetriOwl.Public.MCP`,
  `MetriOwl.Public.MCPReviews` und `MetriOwl.ProductAnalytics.Tools`.
- **Rollenprüfungen:** Ein Teil liegt nur in LiveViews, etwa `IntelligenceLive.Actions.run/3` (Admin-Gate je
  Endpunkt) und die Editor-Prüfung in `AsoLive.App`. Ein anderer Teil liegt im Domänencode, etwa
  `Reviews.Workspace`, `Insights.AnalystActions` und `Auth.Users`.
- **Step-up:** Für die meisten kritischen Aktionen läuft er in der Web-Schicht (`MetriOwlWeb.StepUpGuard`). Einige
  Domänenfunktionen rufen `MetriOwl.Auth.StepUp.verify/3` selbst auf, etwa `Auth.Users.create/update`. Für
  `:api_token` scheitert `verify/3` heute immer.
- **Finanzdaten:** `MetriOwl.Actor.financial?/1` ist für API-Tokens immer `false`.
- **Bereichsregeln aus `AGENTS.md`:** Jeder Bereich schreibt nur in seine Dateien. Router, Actor, Migrationen und
  `config` gehören dem Fundament.

## Goals / Non-Goals

**Goals:**
- REST und MCP entstehen aus einer einzigen Beschreibung jeder Operation. So können sie nicht auseinanderlaufen, und
  die OpenAPI-Beschreibung wird mitgeneriert.
- Rolle, Berechtigung und Zugriff auf Mandant und App werden zentral und für jede Operation gleich geprüft. Das gilt
  auch dort, wo die Prüfung bisher nur in einer LiveView steckt.
- Die Fachbereiche liefern ihre Operationen in eigenen Dateien und bleiben Eigentümer ihrer Logik.

**Non-Goals:**
- Kein neues Rollenmodell und keine Ausnahmen pro Benutzer. Die Matrix arbeitet mit Admin, Editor und Viewer.
- Keine Streaming-Antworten (SSE) und keine Sessions im MCP-Server.
- Keine Endpunkte, die nur Dateien hochladen: Audio-Transkription in der Diagnose, Schlüsseldatei als Upload. Die
  Google-Schlüsseldatei wird als JSON-Objekt im Inhalt übergeben.
- Keine Umstellung der bestehenden v1-Endpunkte auf das neue Format.

## Decisions

### 1. Katalog im Code, Matrix als Abweichungen in der Datenbank

`MetriOwl.Auth.Permissions` (Schnittstellenmodul von Auth) enthält den Katalog als Liste: Name, Bereich, Stufe,
Mindestrolle, Standardrollen und Texte über `dgettext("auth", …)`. In der Datenbank liegen pro Mandant nur die
Abweichungen vom Standard, in der neuen Ash-Resource `MetriOwl.Auth.ApiPermission` (Mandantentabelle
`api_permissions`: `permission`, `role`, `allowed`, `updated_by`, `updated_at`, Identität `(permission, role)`).

- *Warum Abweichungen statt der vollen Matrix:* Neue Berechtigungen späterer Versionen bekommen ohne Datenmigration
  ihren Standard, und „unverändert“ bleibt von „bewusst gesetzt“ unterscheidbar.
- *Alternative:* die ganze Matrix als JSON am Mandanten. Verworfen, weil dafür eine Policy pro Feld schwerer
  durchzusetzen ist und kein Verlauf pro Feld entsteht.
- Policies: Lesen dürfen Mitglieder des Mandanten (für die Anzeige wirksamer Rechte), Schreiben nur `TenantAdmin`.
  Die Aktion `:set_matrix` verlangt `StepUp.verify/3` im Domänencode. Damit ist die Matrix auch dann nicht über die
  API änderbar, wenn jemand später einen Endpunkt ergänzt.

### 2. Wirksame Berechtigungen im Actor

`ApiTokens.authenticate/1` (neu, ohne Scope) und `OAuth.verify_access_token/2` setzen `actor.scopes` auf die
wirksamen Berechtigungen: gewährt ∩ Matrix der aktuellen Rolle ∩ Mindestrolle. `sales:financial` bleibt nur, wenn
der Benutzer im Web Finanzzugriff hat (`Sales.Access.granted?/2`). Die `manage`-Stufe bleibt nur bei gültigem
Ablaufdatum. Der Actor bekommt die Felder `denied` (Berechtigung → Grund, für `/permissions/me`) und
`credential_confirmed?`.

- `authenticate/2` bleibt als stabile Signatur und prüft den Scope gegen die wirksamen Berechtigungen.
- `Actor.financial?/1` bekommt eine Klausel für `:api_token`: `"sales:financial" in scopes`.
- Die Matrix wird je Aufruf mit einer Abfrage auf eine kleine, indizierte Tabelle gelesen. Ein Cache kommt erst, wenn
  Messungen ihn rechtfertigen. *Alternative:* `:persistent_term` mit Invalidierung. Vorerst verworfen, weil eine
  vergessene Invalidierung eine Sicherheitslücke wäre.

### 3. Verwalten ersetzt den Step-up über ein Merkmal des Zugangs

Tokens bekommen die Spalte `created_via` (`web` | `api`, Bestand `web`). Im Web verlangt das Anlegen eines Tokens
schon heute einen Step-up. Ein im Web angelegter Token mit `manage` gilt deshalb als bestätigt
(`credential_confirmed?: true`). Bei KI-Verbindungen erzwingt die Zustimmung den Step-up, sobald `manage` gewählt ist,
und setzt `absolute_expires_at` auf höchstens 90 Tage.

`StepUp.verify/3` bekommt eine Klausel für `%Actor{kind: :api_token, credential_confirmed?: true}`: Sie gibt `:ok`
zurück und schreibt das Audit-Ereignis `security.step_up_credential`. Dass die nötige `manage`-Berechtigung vorliegt,
prüft die Operation (Entscheidung 4), bevor die Domänenfunktion läuft.

- *Alternative:* 2FA-Code pro Aufruf im Header `X-MetriOwl-Step-Up`. Verworfen, weil Automatisierungen keine Codes
  haben und ein Code im Skript den Schutz wertlos macht.

### 4. Ein Verzeichnis der Operationen

`MetriOwl.Public.Operation` ist ein Struct mit `name` (MCP-Tool), `method` und `path` (REST), `permissions`,
`min_role`, `input` (JSON Schema), `output` (optional), `annotations` (read_only, destructive, idempotent),
`idempotent_post?`, `paginated?` und `run` (`fn actor, input -> {:ok, value} | {:accepted, value} | {:error, term}`).

- Jeder Bereich liefert seine Operationen in `lib/metriowl/<bereich>/api_operations.ex`
  (`MetriOwl.<Bereich>.APIOperations.operations/0`). Die Funktionen dort rufen nur die eigenen Schnittstellenmodule
  auf. So bleibt jeder Bereich Eigentümer.
- `MetriOwl.Public.Operations` (Public) sammelt die Listen. Es prüft beim Kompilieren in einem Test, dass Namen und
  Pfade eindeutig sind, dass jede Berechtigung im Katalog steht und dass `min_role` nicht unter der Mindestrolle der
  Berechtigungen liegt.
- REST: `MetriOwlWeb.Routes.Public` erzeugt aus dem Verzeichnis die Routen unter `/api/v1/` auf einen einzigen
  `MetriOwlWeb.API.V1.OperationController`. Der Controller übernimmt Anmeldung, Prüfung der Berechtigungen und der
  Rolle, das Lesen des Inhalts, die Validierung, Idempotenz, Fehlerabbildung und das Antwortformat.
- MCP: `MetriOwl.Public.MCP` liefert `tools/list` und `tools/call` aus demselben Verzeichnis. Die Tools, die es
  vorher schon gab, bleiben mit Namen, Eingaben und Code im MCP-Modul (sie bekommen nur die Hinweise); alle neuen
  kommen aus dem Verzeichnis. Ein Paritätstest prüft, dass jede Operation mit `path` auch ein Tool ist.
- REST-Routen: statt Routen beim Kompilieren zu erzeugen, nimmt eine einzige Route `match :*, "/v1/*path"` am Ende
  von `routes/public.ex` alle Anfragen an, die keine bestehende v1-Route treffen, und der Controller sucht die
  Operation zur Laufzeit. So hängt der Router nicht von jeder Operationsdatei ab.
- OpenAPI: `MetriOwl.Public.OpenAPI` erzeugt die Beschreibung aus dem Verzeichnis. Sie wird beim ersten Abruf in
  `:persistent_term` abgelegt.
- *Alternative:* handgeschriebene Controller und Tools pro Bereich. Verworfen: Bei etwa 150 Operationen laufen
  Prüfungen und Formate sonst auseinander.
- *Alternative:* Ash JSON:API oder AshJsonApi direkt auf die Resources. Verworfen, weil die Fachlogik in
  Schnittstellenmodulen liegt (Freigaben, Quality Gate, Zuweisung, Step-up) und nicht in reinen CRUD-Aktionen.

### 5. Validierung der Eingaben ohne neue Abhängigkeit

`MetriOwl.Public.Schema` prüft die Teilmenge von JSON Schema, die wir selbst schreiben: `type`, `properties`,
`required`, `enum`, `minimum`/`maximum`, `minLength`/`maxLength`, `format: date|date-time|uuid`, `items` und
`additionalProperties: false`. Fehler werden zu `fields`.

- *Alternative:* `ex_json_schema`. Verworfen, weil die Schemata von uns stammen und die kleine Teilmenge reicht.
  Kommt später mehr dazu, lässt sich die Bibliothek austauschen, ohne die Specs zu ändern.

### 6. Rollenprüfungen aus LiveViews in den Domänencode

Wo eine Aktion bisher nur in einer LiveView auf die Rolle geprüft wird, verschiebt der Eigentümer des Bereichs die
Prüfung in die Domänenfunktion oder in eine Ash-Policy. Beispiele sind `IntelligenceLive.Actions` und `AsoLive.App`.
Zusätzlich prüft der Controller `min_role` der Operation.

- *Warum doppelt:* `min_role` fängt Fehler in einem neuen Endpunkt sofort ab. Die Prüfung im Domänencode schützt
  jeden weiteren Aufrufer, auch künftige LiveViews und Jobs.

### 7. Idempotenz

Die neue Mandantentabelle `api_idempotency_keys` hält `credential_id`, `key_hash`, `request_hash`, `status`, `body`
(bis 64 KB) und `expires_at` (24 h). Ein Advisory-Lock auf `(credential_id, key_hash)` verhindert doppelte
Ausführung bei parallelen Aufrufen. Ein Job in der Queue `maintenance` löscht abgelaufene Einträge.

### 8. Grenzwerte

`MetriOwlWeb.Plugs.MachineRateLimit` bekommt den Schlüssel `write_credential` (Standard 60 pro Minute) für Anfragen
unter `/api/v1/`, die nicht `GET` sind. Für MCP gilt dieselbe Grenze bei `tools/call` von Tools ohne `readOnlyHint`.
Diese Prüfung läuft im MCP-Controller, weil der Toolname erst nach dem Parsen bekannt ist. Die Grenzen für
Anfragegrößen setzt jede Operation (Standard 64 KB), höchstens bis zur Grenze des Endpunkts von 1 MB.

### 9. Formate, Fehler und Sprache

- Erfolg: `{data}`, bei Listen zusätzlich `nextCursor`. Der Cursor ist ein undurchsichtiges, base64url-kodiertes
  Sortiermerkmal, das an die Operation gebunden ist.
- `{:accepted, value}` (Abruf, Synchronisation, Analysen starten) wird zu 202.
- Fehlerabbildung: `UserError` → 422 mit `I18n.error_message/2` nach `Accept-Language`, `Ash.Error.Forbidden` → 403
  `forbidden`, nicht gefunden → 404, fehlende Berechtigung → 403 `missing_permission` mit `requiredPermissions`,
  gesperrt → 403 `permission_disabled`. Fehler fremder Dienste gehen immer durch
  `ExternalHTTP.upstream_error_detail/1`.
- Geheime Felder kennzeichnet das Schema mit `writeOnly: true`. Ein Test prüft für jede Operation, dass kein
  `writeOnly`-Feld in der Antwort steht.

### 10. MCP-Antworten

Jedes Tool trägt `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`), wo vorhanden `outputSchema`,
und die nötigen Berechtigungen in der Beschreibung. Ergebnisse über 256 KB werden auf ganze Einträge gekürzt und
mit `truncated: true` und `nextCursor` markiert. Die Protokollversion bleibt `2025-06-18`.

### 11. Weboberfläche

- **Matrix:** neuer Reiter `/settings/api/permissions` in `MetriOwlWeb.SettingsLive.Api`. Die Zeilen sind nach
  Bereich gruppiert, die Spalten sind die Rollen. Felder unterhalb der Mindestrolle sind deaktiviert und erklärt. Es
  gibt „Auf Standard zurücksetzen“ und Step-up-Felder (`<.step_up_fields>`). Gespeichert wird als ein Vorgang mit dem
  Audit-Ereignis `api_permissions.updated` (Detail: Liste der geänderten Felder).
- **Token-Dialog:** Berechtigungen nach Bereich gruppiert und gefiltert nach der Rolle des gewählten Benutzers und
  der Matrix. Bei `manage` ist das Ablaufdatum Pflicht und liegt höchstens 90 Tage in der Zukunft.
- **Zustimmungsseite:** dieselbe Gruppierung. Leserechte sind vorausgewählt. Bei `manage` erscheint ein Hinweis und
  der Step-up ist Pflicht.
- Komponenten aus `CoreComponents` (`check_field`, `adm_section`, `tabs`), alle Texte in Deutsch und Englisch, in
  beiden Themes geprüft.

## Risks / Trade-offs

- [Viel neue Angriffsfläche durch etwa 150 Operationen] → Ein generischer Test läuft über das ganze Verzeichnis:
  Aufruf ohne Berechtigung ergibt 403, Aufruf mit Token von Mandant B auf Daten von A ergibt keine Daten, Viewer auf
  `write` ergibt 403, keine `writeOnly`-Felder in Antworten. Dazu kommt vor dem Livegang eine Sicherheitsprüfung pro
  Bereich.
- [Rollenprüfung fehlt in einer Domänenfunktion, die bisher nur die LiveView schützte] → `min_role` im Controller und
  die Aufgabe „Prüfungen in den Domänencode ziehen“ pro Bereich, mit Tests gegen die Domänenfunktion.
- [Zu viele Tools für KI-Apps, schlechtere Toolwahl] → Die Liste ist nach wirksamen Berechtigungen gefiltert, auf
  der Zustimmungsseite sind nur Leserechte vorausgewählt, und die Beschreibungen sind kurz und eindeutig.
- [Gestohlener Token mit `manage` richtet großen Schaden an] → `manage` ist standardmäßig aus, nur für Admins, läuft
  höchstens 90 Tage, und jede Nutzung wird protokolliert (`security.step_up_credential`). Matrix und Einschalten von
  KI-Verbindungen sind über die API unerreichbar.
- [Ein Matrix-Lesevorgang pro Aufruf kostet Last] → Eine kleine indizierte Tabelle mit höchstens etwa 100 Zeilen pro
  Mandant. Messen und erst bei Bedarf einen Cache mit Invalidierung über PubSub einführen.
- [Abweichungen vom Web-Verhalten, weil Logik in LiveViews steckt, etwa Dashboard-Layouts] → Operationen rufen
  dieselben Domänenfunktionen auf wie die LiveViews. Wo die LiveView Logik enthält, wandert sie in den Domänencode.

## Migration Plan

1. Migrationen: Tabelle `api_permissions` und `api_idempotency_keys` pro Mandantenschema, Spalte
   `api_tokens.created_via` (Standard `web`). Es ist keine Datenmigration nötig, weil die Standardmatrix das heutige
   Verhalten abbildet.
2. Fundament ausliefern: Katalog, Matrix mit Seite, wirksame Berechtigungen, Verzeichnis, Operation-Controller,
   MCP-Umstellung, OpenAPI, Idempotenz und Grenzwerte. Bestehende Endpunkte und Tools laufen unverändert.
3. Bereiche einzeln nachziehen. Jeder Bereich ist ein eigener Merge mit eigenen Tests. Ohne Operationen eines
   Bereichs fehlen nur dessen Endpunkte.
4. Doku: `docs/MCP.md` erweitern, `docs/API.md` neu, mit Verweis auf `/api/v1/openapi.json`.
5. Rückweg: Neue Routen entfernen oder einzelne Bereiche im Verzeichnis abschalten. Die neuen Tabellen stören nicht.
   Admins können jeden Bereich über die Matrix sofort sperren.

## Open Questions

- Genaue Werte für `write_credential` und die Größengrenze der MCP-Antworten. Sie werden nach einer Lastmessung auf
  dem Demo-System festgelegt und sind konfigurierbar.
