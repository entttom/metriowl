# api/access-credentials Specification

## Purpose

Regelt, wie API-Tokens und KI-Verbindungen (OAuth) ihre Berechtigungen aus der Matrix erhalten, welche zusätzlichen
Bedingungen für die Stufe `manage` gelten und wie das System verhindert, dass ein Zugang sich selbst mehr Rechte
verschafft.

## Requirements

### Requirement: Berechtigungen beim Anlegen eines Tokens

Beim Anlegen eines API-Tokens SHALL nur aus den Berechtigungen gewählt werden können, die die Matrix der aktuellen
Rolle des Token-Benutzers freigibt. Mindestens eine Berechtigung MUST gewählt sein.

#### Scenario: Auswahl im Token-Dialog
- **WHEN** ein Admin in den API-Einstellungen einen Token für einen Editor anlegt
- **THEN** zeigt der Dialog nur die Berechtigungen, die die Matrix für Editoren freigibt, gruppiert nach Bereich

#### Scenario: Nicht freigegebene Berechtigung
- **WHEN** beim Anlegen eine Berechtigung angefordert wird, die die Matrix der Rolle des Benutzers nicht freigibt
- **THEN** lehnt das System das Anlegen mit einer Fehlermeldung in der Sprache des Benutzers ab

### Requirement: Bestätigung für Tokens mit Verwalten

Ein Token mit mindestens einer `manage`-Berechtigung SHALL nur in der Weboberfläche nach Bestätigung mit Passwort oder
2FA-Code angelegt werden können, nur für Benutzer mit Rolle Admin, und MUST ein Ablaufdatum von höchstens 90 Tagen
haben.

#### Scenario: Token mit Verwalten ohne Ablaufdatum
- **WHEN** ein Admin einen Token mit `apps:manage` ohne Ablaufdatum anlegen will
- **THEN** setzt der Dialog das Ablaufdatum auf 90 Tage und erlaubt kein späteres Datum

#### Scenario: Token mit Verwalten für einen Editor
- **WHEN** ein Admin einen Token mit `users:manage` für einen Editor anlegen will
- **THEN** lehnt das System ab, weil `manage` nur der Admin-Rolle erteilbar ist

#### Scenario: Ablauf erreicht
- **WHEN** das Ablaufdatum eines Tokens mit `manage` erreicht ist
- **THEN** wird der Token bei jedem Aufruf mit 401 abgewiesen

### Requirement: Verwalten ersetzt den Step-up der Sitzung

Aktionen, die im Web einen Step-up pro Sitzung verlangen, SHALL über die API ohne weitere Bestätigung ausführbar sein,
wenn der Zugang die zugehörige `manage`-Berechtigung wirksam hat. Ohne sie MUST das System sie ablehnen.

#### Scenario: Store-Zugangsdaten über die API
- **WHEN** ein Token mit wirksamer Berechtigung `apps:manage` neue App-Store-Connect-Zugangsdaten anlegt
- **THEN** führt das System die Aktion aus, ohne Passwort oder 2FA-Code zu verlangen, und protokolliert sie mit dem Zugang als Akteur

#### Scenario: Kritische Aktion ohne Verwalten
- **WHEN** ein Token ohne `integrations:manage` einen Webhook anlegt
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `integrations:manage`

### Requirement: Keine Rechteausweitung über die API

Über REST oder MCP angelegte Tokens SHALL höchstens die wirksamen Berechtigungen des aufrufenden Zugangs erhalten, nie
eine `manage`-Berechtigung, und MUST ein Ablaufdatum von höchstens 90 Tagen haben. Ein Zugang MUST weder seine eigenen
Berechtigungen noch die Matrix ändern können.

#### Scenario: Token anlegen über die API
- **WHEN** ein Token mit `security:manage`, `reviews:read` und `reviews:write` über `POST /api/v1/tokens` einen Token mit `reviews:read` anlegt
- **THEN** legt das System den Token an, gibt den geheimen Wert genau einmal zurück und protokolliert `api_token.created`

#### Scenario: Mehr Rechte als der Aufrufer
- **WHEN** derselbe Aufrufer einen Token mit `sales:read` anfordert, das er selbst nicht wirksam hat
- **THEN** lehnt das System mit 403 `permission_escalation` ab

#### Scenario: Verwalten über die API anfordern
- **WHEN** ein Aufrufer über die API einen Token mit einer `manage`-Berechtigung anfordert
- **THEN** lehnt das System mit 403 `confirmation_required` ab und verweist auf die Weboberfläche

#### Scenario: Eigenen Token widerrufen
- **WHEN** ein beliebiger Token `DELETE /api/v1/tokens/self` aufruft
- **THEN** widerruft das System genau diesen Token, auch ohne `security:manage`

### Requirement: Admins entstehen nur im Web

Über REST und MCP SHALL kein Zugang einen Admin anlegen, einen Benutzer zum Admin machen, das Passwort eines Admins
setzen oder SSO so einrichten, dass neue Benutzer als Admin angelegt werden. Das System MUST solche Aufrufe mit 403
`confirmation_required` ablehnen, damit kein Zugang zu einer interaktiven Admin-Sitzung außerhalb der Matrix wird.

#### Scenario: Admin über die API anlegen
- **WHEN** ein Token mit wirksamer Berechtigung `users:manage` einen Benutzer mit Rolle Admin anlegen will
- **THEN** antwortet das System mit 403 `confirmation_required` und legt niemanden an

#### Scenario: Passwort eines Admins setzen
- **WHEN** ein Token mit `users:manage` das Passwort eines anderen Admins setzen will
- **THEN** antwortet das System mit 403 `confirmation_required` und das Passwort bleibt unverändert

#### Scenario: SSO mit Admin-Anlage
- **WHEN** ein Token mit `security:manage` SSO mit automatischer Anlage und Standardrolle Admin speichern will
- **THEN** antwortet das System mit 403 `confirmation_required`

### Requirement: Berechtigungen bei KI-Verbindungen

Auf der Zustimmungsseite SHALL ein Benutzer einer KI-App nur Berechtigungen geben können, die die Matrix seiner Rolle
freigibt. Lesende Berechtigungen sind vorausgewählt, schreibende und `manage`-Berechtigungen nicht.

#### Scenario: Zustimmung durch einen Viewer
- **WHEN** ein Viewer Claude mit MetriOwl verbindet
- **THEN** zeigt die Zustimmungsseite nur die Berechtigungen, die die Matrix für Viewer freigibt, mit vorausgewählten Leserechten

#### Scenario: Verwalten bei der Zustimmung
- **WHEN** ein Admin einer KI-App eine `manage`-Berechtigung gibt
- **THEN** verlangt die Seite in jedem Fall Passwort oder 2FA-Code, und die Verbindung endet spätestens nach 90 Tagen

#### Scenario: Matrix wird nach der Zustimmung enger
- **WHEN** der Admin eine Berechtigung ausschaltet, die eine bestehende KI-Verbindung hat
- **THEN** fehlt sie der Verbindung ab dem nächsten Aufruf, ohne dass die Verbindung getrennt wird

### Requirement: KI-Verbindungen für den Arbeitsbereich ausschalten

Mit wirksamer Berechtigung `security:manage` SHALL ein Zugang KI-Verbindungen für den Arbeitsbereich ausschalten und
einzelne Verbindungen trennen können. Das Einschalten MUST der Weboberfläche vorbehalten bleiben.

#### Scenario: Ausschalten über die API
- **WHEN** ein Token mit `security:manage` die KI-Verbindungen ausschaltet
- **THEN** trennt das System alle KI-Verbindungen des Arbeitsbereichs sofort und protokolliert dasselbe Ereignis wie beim Ausschalten im Web

#### Scenario: Einschalten über die API
- **WHEN** ein Zugang versucht, die KI-Verbindungen über die API einzuschalten
- **THEN** lehnt das System mit 403 `confirmation_required` ab

### Requirement: Bestehende Zugänge bleiben gültig

Tokens und KI-Verbindungen, die vor dieser Änderung angelegt wurden, SHALL mit ihren bisherigen Scopes weiterarbeiten.
`reviews:publish` MUST weiterhin nur für Admin-Benutzer erteilbar sein.

#### Scenario: Alter Token mit Notizrecht
- **WHEN** ein vor dem Update angelegter Token mit `notes:write` eine Notiz anlegt
- **THEN** gelingt das wie bisher, solange die Matrix `notes:write` für die Rolle des Benutzers freigibt

#### Scenario: Alter Token ohne Ablaufdatum
- **WHEN** ein vor dem Update angelegter Token ohne Ablaufdatum aufgerufen wird
- **THEN** bleibt er gültig, weil er keine `manage`-Berechtigung hat

### Requirement: Nachvollziehbarkeit

Jede verändernde Aktion über REST oder MCP SHALL im Aktivitätsprotokoll mit dem Zugang als Akteur (`api:<token-id>`
bzw. `oauth:<verbindungs-id>`) erscheinen, unter denselben Ereignisnamen wie die Aktion im Web.

#### Scenario: Review über die API ignorieren
- **WHEN** ein Token ein Review auf „ignoriert“ setzt
- **THEN** zeigt das Aktivitätsprotokoll dasselbe Ereignis wie bei der Aktion im Web, mit dem Token als Akteur
