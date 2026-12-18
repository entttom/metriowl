# Tasks

Prüfbefehl (aus AGENTS.md):
`mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`

Jede Gruppe endet grün mit diesem Befehl. Texte in Deutsch und Englisch, Seiten in Hell und Dunkel geprüft.

## 1. Datenmodell und Übernahme

- [x] 1.1 Resource `MetriOwl.Reviews.AppRepository` (Felder, Rollen-Constraint, Identität `(app_id, repo)`, partieller Unique-Index für `is_default`, Höchstzahl 20, Normalisierung von URLs) mit `has_many :repositories` und `has_one :default_repository` an `App`
- [x] 1.2 Policies (AccessibleApp lesen, TenantAdmin schreiben, Field-Policy für `token_encrypted`) und Tests über Kreuz mit zwei Mandanten
- [x] 1.3 Ash-Change für die Standard-Regel (erstes wird Standard, Wechsel, Entfernen) mit Tests
- [x] 1.4 Migration A: Tabelle je Mandantenschema, Übernahme aus `apps.github_repo`/`github_token_encrypted`, Spalte `github_repo` an `known_issues`, `incidents`, `feature_requests`, `review_escalations` mit Befüllung und erweiterten Indizes; Test der Übernahme mit und ohne PAT, mehrfaches Ausführen ändert nichts

## 2. GitHub-Zugriff

- [x] 2.1 `MetriOwl.Intelligence.GitHub.request` auf ein Ziel `%{app, repo}` umstellen, Prüfung „Repository gehört zur App“
- [x] 2.2 `MetriOwl.Settings.Integrations.github_token/3` sucht den PAT in `app_repositories` der anfragenden App (Fall „zwei Apps, gleiches Repository, verschiedene PATs“ als Test)
- [x] 2.3 `MetriOwl.Reviews.Context.github_available?/2` auf die Repositories umstellen

## 3. Issues anlegen und abgleichen

- [x] 3.1 Known Issues und Incidents (`product_intelligence.ex`): Anlegen mit optionalem Repository, `github_repo` speichern, Abgleich über das gespeicherte Repository mit Rückfall auf das Standard-Repository für Altdaten
- [x] 3.2 Feature Requests (`feature_requests.ex`): dasselbe
- [x] 3.3 Eskalationen (`notifications/escalations.ex`, `reviews/tools.ex`): Repository wählbar und gespeichert; den direkten HTTP-Aufruf auf `MetriOwl.Intelligence.GitHub` oder dieselbe Token-Logik umstellen
- [x] 3.4 Tests: Issue im zweiten Repository, fremdes Repository abgelehnt, Abgleich nach Wechsel des Standards, entferntes Repository wird übersprungen (HTTP über `Req.Test.stub`)

## 4. Oberfläche

- [x] 4.1 App-Einstellungen: Liste der Repositories mit Rolle, Bezeichnung, Standard, PAT je Eintrag, Hinzufügen über `repo_picker`, Entfernen; Audit `app.repository_added/updated/removed` und Beschriftungen in `EventLabels`
- [x] 4.2 Auswahl des Ziel-Repositories beim Anlegen in Incident-Detail, Known Issues, Feature Requests und Eskalation (nur bei mehr als einem Repository)
- [x] 4.3 Issue-Links mit `owner/name#Nummer`, wenn die App mehrere Repositories hat
- [x] 4.4 App zusammenführen (`app_merge.ex`): Repositories vereinigen, Standard des Ziels bleibt; Test
- [x] 4.5 LiveView-Tests für Einstellungen und Auswahl; Sichtprüfung in Hell und Dunkel, Deutsch und Englisch

## 5. API und MCP

- [x] 5.1 `githubRepositories` in `apps_app_get`, `apps_list` und MCP `apps_list`; `githubRepo` aus dem Standard-Repository, Schreiben von `githubRepo` setzt den Standard
- [x] 5.2 Neue Operationen `apps_repository_add`, `apps_repository_update`, `apps_repository_remove` in der Berechtigungsmatrix und der OpenAPI-Beschreibung
- [x] 5.3 Parameter `repository` und Antwortfeld `githubRepository` an den Operationen zum Anlegen von Issues
- [x] 5.4 API-Tests einschließlich „bestehender Client mit nur `githubRepo`“ und „Token wird nicht ausgeliefert“; Test, dass `docs/mobile/operations.txt` weiter gültig ist

## 6. Aufräumen

- [x] 6.1 Nach Deploy von 1 bis 5: Migration B entfernt `apps.github_repo` und `apps.github_token_encrypted`; Test, dass kein Code diese Felder mehr nennt; alte Backups bleiben einspielbar (`TenantExport`)
- [x] 6.2 Dokumentation (README/Hilfe zu GitHub) und Website-Text anpassen, falls dort „ein Repository je App“ steht
