# apps/github-repositories Specification

## Purpose

Beschreibt die GitHub-Repositories einer App: mehrere Repositories je App mit Rolle, Bezeichnung und eigenem
Zugriffstoken, das Standard-Repository, das Ziel beim Anlegen von Issues und den Abgleich von Issues gegen das
Repository, in dem sie angelegt wurden.

## Requirements

### Requirement: Mehrere GitHub-Repositories je App

Eine App SHALL beliebig viele GitHub-Repositories haben können, höchstens 20. Jedes Repository MUST die Form
`owner/name` haben (eine GitHub-URL wird darauf normalisiert), eine Rolle aus `app`, `server`, `database`,
`website`, `other` tragen und darf eine freie Bezeichnung und einen eigenen Zugriffstoken haben. Dasselbe
Repository MUST je App höchstens einmal vorkommen.

#### Scenario: Server-Repository hinzufügen
- **WHEN** ein Admin zu einer App mit dem Repository `acme/app` das Repository `acme/server` mit der Rolle `server` hinzufügt
- **THEN** zeigt die App beide Repositories, `acme/app` bleibt Standard

#### Scenario: Doppeltes Repository
- **WHEN** ein Admin `acme/server` ein zweites Mal zur selben App hinzufügt
- **THEN** wird nichts gespeichert und eine Meldung in der Sprache des Nutzers nennt den Grund

#### Scenario: Viewer
- **WHEN** ein Viewer ein Repository hinzufügen, ändern oder entfernen will
- **THEN** wird die Aktion abgelehnt

#### Scenario: Anderer Mandant
- **WHEN** ein Admin von Mandant B die Repositories einer App von Mandant A liest oder ändert
- **THEN** sieht er nichts und ändert nichts

### Requirement: Standard-Repository

Jede App mit mindestens einem Repository SHALL genau ein Standard-Repository haben. Das erste Repository einer App
MUST Standard werden. Wird ein anderes Repository Standard, MUST das bisherige die Markierung verlieren. Wird das
Standard-Repository entfernt, MUST das nächste in der Reihenfolge Standard werden.

#### Scenario: Standard entfernen
- **WHEN** eine App die Repositories `acme/app` (Standard) und `acme/server` hat und `acme/app` entfernt wird
- **THEN** ist `acme/server` das Standard-Repository

### Requirement: Übernahme bestehender Einstellungen

Bestehende Apps mit einem GitHub-Repository SHALL nach dem Update dieses Repository als Standard mit der Rolle `app`
haben, mit dem bisher hinterlegten Zugriffstoken. Bestehende Known Issues, Incidents, Feature Requests und
Eskalationen mit Issue-Nummer MUST das Repository ihrer App als ihr Repository behalten.

#### Scenario: App mit PAT
- **WHEN** eine App vor dem Update `acme/app` mit einem PAT hatte
- **THEN** hat sie danach den Eintrag `acme/app` als Standard, Rolle `app`, mit gespeichertem PAT, und das Anlegen von Issues funktioniert ohne neue Eingabe

### Requirement: Ziel-Repository beim Anlegen eines Issues

Beim Anlegen eines GitHub-Issues aus einem Known Issue, Incident, Feature Request oder einer Eskalation SHALL der
Nutzer das Repository aus den Repositories der App wählen können; ohne Wahl MUST das Standard-Repository gelten.
Ein Repository, das nicht zur App gehört, MUST abgelehnt werden. Das Issue MUST sich sein Repository merken.

#### Scenario: Issue im Server-Repository
- **WHEN** ein Editor für einen Incident der App das Repository `acme/server` wählt und das Issue anlegt
- **THEN** entsteht das Issue in `acme/server` und der Incident zeigt den Link `acme/server#<Nummer>`

#### Scenario: Fremdes Repository
- **WHEN** über die API ein Issue mit `repository: "other/repo"` angelegt werden soll, das nicht zur App gehört
- **THEN** antwortet die API mit einem Validierungsfehler und legt kein Issue an

### Requirement: Abgleich gegen das gespeicherte Repository

Der Abgleich des Issue-Status SHALL immer das Repository verwenden, in dem das Issue angelegt wurde, auch wenn sich
die Repositories der App inzwischen geändert haben.

#### Scenario: Standard gewechselt
- **WHEN** ein Known Issue mit Issue in `acme/app` existiert und danach `acme/server` Standard wird
- **THEN** fragt der Abgleich weiterhin `acme/app` ab und übernimmt dessen Status

#### Scenario: Repository entfernt
- **WHEN** das Repository eines Issues aus der App entfernt wurde und kein Zugang mehr besteht
- **THEN** bleibt der Link erhalten, der Abgleich meldet keinen Fehler an den Nutzer und überspringt das Issue

### Requirement: Zugriffstoken je Repository

Der Zugang zu einem Repository SHALL zuerst über die GitHub App des Mandanten und sonst über den Zugriffstoken des
passenden Repository-Eintrags der App erfolgen. Ein Zugriffstoken MUST nur schreibbar sein und erscheint nie in
Antworten, Protokollen oder Audit-Details.

#### Scenario: Unterschiedliche PATs
- **WHEN** `acme/app` und `acme/server` einer App je einen eigenen PAT haben und keine GitHub App eingerichtet ist
- **THEN** verwendet ein Issue in `acme/server` den PAT von `acme/server`
