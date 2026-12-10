# api/permission-matrix Specification

## Purpose

Legt fest, welche Berechtigungen es für den Zugriff über REST-API und MCP gibt, wie der Admin eines Arbeitsbereichs
sie pro Rolle in einer Matrix freigibt und wie daraus bei jedem Aufruf die wirksamen Berechtigungen entstehen.

## Requirements

### Requirement: Berechtigungskatalog

Das System SHALL einen festen Katalog von API-Berechtigungen führen. Jede Berechtigung hat einen stabilen Namen, eine
Mindestrolle, eine Standardbelegung und eine Beschreibung in Deutsch und Englisch. Der Katalog MUST mindestens die
Einträge des Szenarios „Inhalt des Katalogs“ enthalten.

#### Scenario: Inhalt des Katalogs
- **WHEN** der Katalog geladen wird
- **THEN** enthält er mindestens diese Berechtigungen mit Mindestrolle und Standardbelegung:

| Berechtigung | Mindestrolle | Standard | Umfang |
|---|---|---|---|
| `analytics:read` | Viewer | alle Rollen | Product Health, Executive Briefs, Wissensgraph, Analysen, Trends, Berichte |
| `analytics:manage` | Admin | aus | Analysen und Berichte starten, Fakten, Simulationen, Freigabelinks |
| `apps:read` | Viewer | alle Rollen | Apps, Versionen, Sync-Zustand der Quellen, ohne Zugangsdaten |
| `apps:manage` | Admin | aus | App-Einstellungen, Zusammenführen, Store-Verbindungen, Verkaufsquellen, Abruf starten |
| `reviews:read` | Viewer | alle Rollen | Reviews, Entwürfe, Notizen, Verlauf, Kontext, ähnliche Reviews, gespeicherte Ansichten |
| `reviews:write` | Editor | Editor, Admin | Zuweisen an sich, Status, Zurückstellen, Labels, Priorität, Bulk, Inbox Zero, KI- und Vorlagenentwürfe, Werkzeuge, Eskalation, Tickets, Support-Links |
| `reviews:manage` | Admin | aus | Vorlagen, Labels, Zuweisen an andere und Übernehmen |
| `notes:write` | Editor | Editor, Admin | interne Notizen |
| `responses:write` | Editor | Editor, Admin | Antworten speichern und nach den Freigaberegeln veröffentlichen |
| `reviews:publish` | Admin | Admin | sofort veröffentlichen, Freigaben erteilen, Quality Gate übersteuern |
| `incidents:read` | Viewer | alle Rollen | Incidents, bekannte Probleme, Releases, Signale, Feedback |
| `intelligence:write` | Editor | Editor, Admin | Feedback erfassen, Status setzen, verknüpfen, Entscheidungen |
| `intelligence:manage` | Admin | aus | Incidents und bekannte Probleme, Automatisierung, Triage-Regeln, Freigaberegeln, Wettbewerber, Feedbackquellen, Missbrauch, Release-Gates, Statusquellen |
| `sales:read` | Viewer | alle Rollen | Verkaufs- und Abozahlen ohne Beträge, Hinweise, Berichte |
| `sales:financial` | Viewer | aus | Umsätze, Erlöse, Auszahlungen |
| `sales:write` | Editor | Editor, Admin | Hinweise bestätigen und erledigen, KI-Erklärungen |
| `sales:manage` | Admin | aus | Finanzfreigaben, Warnregeln, Ziele, Teamwährung |
| `aso:read` | Viewer | alle Rollen | Analysen, Vorschläge, Lokalisierung, Konversion |
| `aso:write` | Editor | Editor, Admin | Metadaten abgleichen, Listing speichern, Analysen, Vorschläge, Keywords, Lokalisierung |
| `usage:read` | Viewer | alle Rollen | Nutzungsanalyse |
| `usage:manage` | Admin | aus | App-Schlüssel, Funktionen, Feature-Flags, Einstellungen, Löschen von Nutzungsdaten |
| `support:read` | Viewer | alle Rollen | In-App-Konversationen, Diagnose-Kontext, Ankündigungen und deren Zählung, Bewertungen |
| `support:write` | Editor | Editor, Admin | Antworten, Status, Zuweisen, interne Notizen, Verknüpfen mit bekannten Problemen |
| `support:manage` | Admin | aus | Installationen sperren und entsperren, Ankündigungen, Push-Zugangsdaten, Support-Einstellungen, Löschen von Konversationen |
| `dashboards:write` | Viewer | alle Rollen | eigene Startseite und Dashboards, angeheftete Diagramme, eigene Währung |
| `dashboards:manage` | Admin | aus | Vorlagen veröffentlichen und löschen, Standard festlegen |
| `notifications:read` | Viewer | alle Rollen | eigener Posteingang und eigene Einstellungen |
| `notifications:write` | Viewer | alle Rollen | gelesen markieren, erneut zustellen, eigene Einstellungen und Testnachricht |
| `notifications:manage` | Admin | aus | E-Mail-Versand, Web-Push, Telegram-Bots und -Ziele |
| `integrations:manage` | Admin | aus | Webhooks, Slack und Teams, Support-, Issue-, Telemetrie- und Statusintegrationen, GitHub App prüfen und entfernen |
| `ai:manage` | Admin | aus | KI-Anbieter und Schlüssel, Budget, Datenschutz, Preise, Markenregeln, Stil-Lernen, Kosten |
| `users:manage` | Admin | aus | Benutzer anlegen und ändern, Rollen, App-Zugriff, Telegram-Verknüpfung |
| `security:manage` | Admin | aus | API-Tokens, KI-Verbindungen, SSO, Lesen der Matrix |
| `audit:read` | Admin | Admin | Aktivitätsprotokoll |
| `settings:manage` | Admin | aus | Einrichtungsschritte, Konfigurationswarnungen, Diagnosetests, Abruf und Verarbeitung starten |

#### Scenario: Katalog abrufen
- **WHEN** ein authentifizierter Aufrufer `GET /api/v1/permissions/catalog` aufruft
- **THEN** antwortet das System mit allen Berechtigungen samt Name, Mindestrolle, Stufe und Beschreibung in der Sprache des Benutzers

#### Scenario: Bisherige Scopes bleiben erhalten
- **WHEN** der Katalog geladen wird
- **THEN** enthält er `reviews:read`, `analytics:read`, `incidents:read`, `usage:read`, `notes:write`, `responses:write` und `reviews:publish` mit unveränderter Bedeutung

### Requirement: Matrix pro Arbeitsbereich

Jeder Arbeitsbereich SHALL eine Berechtigungsmatrix haben, die für jede Kombination aus Berechtigung und Rolle
(Admin, Editor, Viewer) festhält, ob die Berechtigung über API und MCP genutzt werden darf. Ein Arbeitsbereich ohne
gespeicherte Matrix MUST die Standardbelegung des Katalogs verwenden.

#### Scenario: Neuer Arbeitsbereich
- **WHEN** ein Arbeitsbereich angelegt wird und noch niemand die Matrix geändert hat
- **THEN** gilt die Standardbelegung: `read` und `write` sind für alle berechtigten Rollen an, `manage` und `sales:financial` sind aus, die bisherigen Scopes verhalten sich wie vor dieser Änderung

#### Scenario: Bestehender Arbeitsbereich nach dem Update
- **WHEN** ein Arbeitsbereich, der vor dieser Änderung API-Tokens hatte, nach dem Update aufgerufen wird
- **THEN** funktionieren alle bestehenden Tokens und KI-Verbindungen mit denselben Rechten wie vorher

### Requirement: Mindestrolle begrenzt die Matrix

Eine Berechtigung SHALL in der Matrix nur für Rollen freigegeben werden können, die mindestens ihre Mindestrolle
haben. Das System MUST Versuche ablehnen, eine Berechtigung einer niedrigeren Rolle zu geben.

#### Scenario: Verwalten für Editoren
- **WHEN** ein Admin versucht, `users:manage` für die Rolle Editor freizugeben
- **THEN** lehnt das System die Änderung mit einer Fehlermeldung ab und die Matrix bleibt unverändert

#### Scenario: Anzeige nicht erlaubter Felder
- **WHEN** ein Admin die Matrix in den Einstellungen öffnet
- **THEN** sind Felder unterhalb der Mindestrolle sichtbar deaktiviert und erklären, warum

### Requirement: Nur der Admin ändert die Matrix, nur im Web

Die Matrix SHALL nur von einem Admin des Arbeitsbereichs in der Weboberfläche geändert werden können, nach Bestätigung
mit Passwort oder 2FA-Code (Step-up). Über REST-API und MCP MUST die Matrix nicht änderbar sein.

#### Scenario: Änderung im Web
- **WHEN** ein Admin in „Einstellungen → API & Webhooks → Berechtigungen“ Felder ändert und mit Passwort oder 2FA-Code bestätigt
- **THEN** speichert das System die Matrix und schreibt das Audit-Ereignis `api_permissions.updated` mit den geänderten Feldern

#### Scenario: Änderung ohne Step-up
- **WHEN** ein Admin ohne gültige Bestätigung speichert
- **THEN** speichert das System nichts und fordert die Bestätigung an

#### Scenario: Änderungsversuch über die API
- **WHEN** ein Token mit `security:manage` versucht, die Matrix über REST oder MCP zu ändern
- **THEN** gibt es dafür keinen Endpunkt und kein Tool; das System antwortet mit 404 bzw. „Unknown tool“

#### Scenario: Editor öffnet die Matrix
- **WHEN** ein Editor oder Viewer die Seite der Matrix aufruft
- **THEN** verweigert das System den Zugriff wie bei allen Admin-Einstellungen

### Requirement: Sperren eines Bereichs

Ist eine Berechtigung in der Matrix für alle Rollen aus, SHALL sie für den Arbeitsbereich über API und MCP gesperrt
sein, auch für Tokens, die sie beim Anlegen erhalten haben.

#### Scenario: Bereich gesperrt
- **WHEN** der Admin `sales:read` für alle Rollen ausschaltet
- **THEN** antworten alle Endpunkte, die `sales:read` brauchen, mit 403 `permission_disabled`, und die zugehörigen MCP-Tools fehlen in `tools/list`

### Requirement: Wirksame Berechtigungen

Bei jedem Aufruf SHALL das System die wirksamen Berechtigungen neu berechnen: Berechtigungen des Tokens bzw. der
KI-Verbindung, geschnitten mit der aktuellen Matrix für die aktuelle Rolle des Benutzers. `sales:financial` wirkt
nur bei Finanzzugriff im Web. `manage` wirkt nur bei bestätigtem, nicht abgelaufenem Zugang.

#### Scenario: Matrix wird enger
- **WHEN** ein Token `reviews:write` hat und der Admin `reviews:write` für Editoren ausschaltet
- **THEN** scheitert der nächste schreibende Aufruf des Tokens eines Editors mit 403 `permission_disabled`, ohne dass der Token neu angelegt werden muss

#### Scenario: Matrix wird weiter
- **WHEN** der Admin eine Berechtigung für eine Rolle einschaltet
- **THEN** erhalten bestehende Tokens sie nicht automatisch; nur neu angelegte Tokens und neu verbundene KI-Apps können sie bekommen

#### Scenario: Rolle des Benutzers wird herabgestuft
- **WHEN** der Benutzer eines Tokens von Editor zu Viewer wird
- **THEN** wirken ab dem nächsten Aufruf nur noch die Berechtigungen, die die Matrix für Viewer freigibt

#### Scenario: Finanzdaten ohne Finanzzugriff
- **WHEN** ein Token `sales:financial` hat und die Matrix es erlaubt, der Benutzer aber im Web keinen Finanzzugriff hat
- **THEN** liefert das System Verkaufsdaten ohne Beträge, genau wie im Web

#### Scenario: Eigene Berechtigungen abfragen
- **WHEN** ein Aufrufer `GET /api/v1/permissions/me` aufruft
- **THEN** antwortet das System mit seinen wirksamen Berechtigungen und für jede fehlende mit dem Grund (`not_granted`, `permission_disabled`, `role`, `financial_access`, `confirmation_expired`)

### Requirement: Matrix lesen über die API

Die Matrix SHALL über `GET /api/v1/permissions/matrix` nur mit wirksamer Berechtigung `security:manage` lesbar sein.

#### Scenario: Lesen mit Berechtigung
- **WHEN** ein Token mit wirksamer Berechtigung `security:manage` die Matrix abruft
- **THEN** antwortet das System mit allen Feldern der Matrix samt Mindestrolle und Standardwert

#### Scenario: Lesen ohne Berechtigung
- **WHEN** ein Token ohne `security:manage` die Matrix abruft
- **THEN** antwortet das System mit 403 `missing_permission`
