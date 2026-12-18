# Spec Delta

## ADDED Requirements

### Requirement: GitHub-Repositories einer App über die API

Die API SHALL die Repositories einer App in `apps_app_get` und `apps_list` als `githubRepositories` liefern
(`id`, `repo`, `role`, `label`, `isDefault`, `tokenStored`) und mit `apps_repository_add`, `apps_repository_update`
und `apps_repository_remove` verwalten lassen, mit demselben Recht wie `apps_app_update`. Der MCP-Server MUST dieselben
Felder in `apps_list` liefern.

#### Scenario: Repository über die API hinzufügen
- **WHEN** ein Token mit dem Recht für `apps_app_update` `apps_repository_add` mit `repo: "acme/server"` und `role: "server"` aufruft
- **THEN** liefert `apps_app_get` danach beide Repositories in `githubRepositories`

#### Scenario: Token wird nicht ausgeliefert
- **WHEN** ein Repository mit Zugriffstoken über die API gelesen wird
- **THEN** enthält die Antwort `tokenStored: true` und nicht den Token

### Requirement: Abwärtskompatibles Feld githubRepo

Das Feld `githubRepo` SHALL erhalten bleiben und das Standard-Repository bedeuten. Schreiben von `githubRepo` MUST
das Standard-Repository setzen.

#### Scenario: Bestehender Client
- **WHEN** ein Client wie bisher nur `githubRepo` liest und schreibt
- **THEN** funktioniert er unverändert und arbeitet mit dem Standard-Repository

### Requirement: Ziel-Repository bei Issue-Operationen

Die Operationen zum Anlegen eines GitHub-Issues SHALL einen optionalen Parameter `repository` annehmen und in der
Antwort `githubRepository` nennen.

#### Scenario: Issue über die API im Server-Repository
- **WHEN** `intelligence_incident_github_create` mit `repository: "acme/server"` für eine App mit diesem Repository aufgerufen wird
- **THEN** entsteht das Issue in `acme/server` und die Antwort nennt `githubRepository: "acme/server"`
