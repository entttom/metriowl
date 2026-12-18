# Proposal

## Why

Eine App in MetriOwl hat heute genau ein GitHub-Repository (`apps.github_repo`, dazu ein optionaler PAT). Viele
Produkte bestehen aber aus mehreren Repositories: die App selbst, ein Server, eine Datenbank- oder Infrastruktur-
Schicht, eine Website. Ein Fehler, den Reviews oder Support zeigen, gehört oft in das Server-Repository und nicht in
das der App. Heute muss man dafür das eine Repository der App umstellen.

Dabei kommt ein Fehler im heutigen Modell ans Licht: Known Issues, Incidents, Feature Requests und Eskalationen
speichern nur die Issue-Nummer, nicht das Repository. Der Abgleich des Issue-Status fragt immer das aktuelle
Repository der App ab. Wer das Repository umstellt, gleicht alte Issues gegen das falsche Repository ab (falscher
Status oder 404).

## What Changes

- **Mehrere Repositories je App**: neue Mandantentabelle `app_repositories` (Repository `owner/name`, Rolle,
  optionale Bezeichnung, optionaler PAT, Reihenfolge). Genau ein Repository je App ist das Standard-Repository; es
  ist vorausgewählt, wenn ein Issue angelegt wird.
- **Rollen**: feste Auswahl `app`, `server`, `database`, `website`, `other`, beschriftet in Deutsch und Englisch,
  dazu eine freie Bezeichnung (z. B. „Admin-Backend“).
- **Übernahme**: Die Migration legt für jede App mit `github_repo` einen Eintrag als Standard mit Rolle `app` an
  und übernimmt den PAT. Die Spalten `apps.github_repo` und `apps.github_token_encrypted` entfallen in einer
  zweiten Migration, sobald nichts mehr sie liest.
- **Issue merkt sich sein Repository**: `known_issues`, `incidents`, `feature_requests` und `review_escalations`
  bekommen eine Spalte `github_repo`. Bestehende Zeilen mit Issue-Nummer werden mit dem heutigen Repository ihrer
  App befüllt. Abgleich und Links nutzen das gespeicherte Repository, nie das aktuelle der App.
- **Ziel wählen beim Anlegen**: Web (Known Issue, Incident, Feature Request, Eskalation aus der Review-Ansicht)
  zeigt eine Auswahl, sobald eine App mehr als ein Repository hat. API und MCP nehmen einen optionalen Parameter
  `repository`, der ein Repository der App sein MUST; ohne ihn gilt das Standard-Repository.
- **App-Einstellungen**: Der einzelne Repository-Picker wird zur Liste (hinzufügen, Rolle und Bezeichnung ändern,
  Standard setzen, entfernen, PAT je Eintrag). Die Auswahl aus der GitHub App bleibt.
- **API und MCP**: `apps_app_get`, `apps_app_update` und `apps_list` liefern `githubRepositories` (Liste);
  `githubRepo` bleibt als Standard-Repository erhalten (lesend und schreibend), damit bestehende Clients und die
  mobilen Apps weiterlaufen. Neue Operationen für Hinzufügen, Ändern und Entfernen eines Repositories.
- **Token**: `MetriOwl.Settings.Integrations.github_token/3` sucht den PAT im passenden Eintrag von
  `app_repositories` statt in `apps`.
- **App zusammenführen**: Die Repositories beider Apps werden vereinigt; das Standard-Repository des Ziels bleibt.

## Nicht in diesem Change

- Automatisches Anlegen von Feedback-Quellen (`github_issues`) für jedes Repository. Feedback-Quellen können
  schon heute mehrere Repositories je App haben; ein Knopf „als Feedback-Quelle hinzufügen“ ist ein späterer Schritt.
- Issue-Integrationen (`issue_integrations`, GitHub/Jira/Linear für „Issue aus Review“) bleiben unverändert; sie
  sind bereits mehrfach je App möglich.
- Verknüpfung von Commits, Releases oder Pull Requests mit App-Versionen.
- Änderungen in den mobilen Apps; die API bleibt für sie abwärtskompatibel.

## Impact

- Bereiche: `reviews` (App, App-Einstellungen, App zusammenführen, API-Operationen, Review-Werkzeuge),
  `intelligence` (`MetriOwl.Intelligence.GitHub`, Known Issues, Incidents, Feature Requests, Abgleich),
  `notifications` (Eskalationen), `settings` (`Integrations.github_token/3`), `public` (MCP `apps_list`).
- Fundament: zwei Migrationen (neue Tabelle mit Datenübernahme; später Spalten entfernen).
- API: additive Felder und drei neue Operationen; `docs/mobile/operations.txt` bleibt unverändert gültig.
