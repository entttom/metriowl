# Design

## Datenmodell

Neue Ash-Resource `MetriOwl.Reviews.AppRepository` (Bereich `reviews`, Tabelle `app_repositories`,
`multitenancy strategy: :context`):

| Feld | Typ | Regel |
|---|---|---|
| `id` | string (UUID) | Primärschlüssel |
| `app_id` | string | `belongs_to :app`, Pflicht |
| `repo` | string | `owner/name`, Muster wie heute (`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`), normalisiert aus URL |
| `role` | string | `app`, `server`, `database`, `website`, `other` (Check-Constraint) |
| `label` | string, optional | höchstens 60 Zeichen |
| `token_encrypted` | string, optional | PAT, `Crypto.encrypt_secret/2`, `sensitive?`, Field-Policy wie heute an `apps` |
| `is_default` | boolean | genau einer je App |
| `position` | integer | Reihenfolge in Listen |
| `created_at`, `updated_at` | Zeitstempel | |

Identitäten: `unique (app_id, repo)`; partieller Unique-Index `(app_id) WHERE is_default`. Höchstens 20 Einträge je
App (Validierung). `App` bekommt `has_many :repositories` und `has_one :default_repository` (Filter `is_default`).

Policies: lesen mit `{AccessibleApp, attribute: :app_id}`, schreiben `TenantAdmin` (wie die App-Einstellungen
heute), System-Actor alles. Tests mit `TestTenants.a/0` und `b/0` über Kreuz.

Standard-Regel im Schnittstellenmodul `MetriOwl.Reviews.Repositories` (nicht als Ash-Change, weil sie mehrere Zeilen
einer App betrifft): Alle Schreibvorgänge einer App laufen unter einer Advisory-Sperre (`MetriOwl.KeyLock`) in einer
Transaktion. Der erste Eintrag einer App wird Standard; wird ein anderer Standard, verliert der bisherige zuerst die
Markierung; wird der Standard entfernt, wird der nächste nach `position` Standard. Der partielle Unique-Index ist die
letzte Absicherung.

## Issues mit Repository

`known_issues`, `incidents`, `feature_requests`, `review_escalations` bekommen `github_repo` (string, optional).
Die Migration setzt es für alle Zeilen mit `github_issue_number` auf das `github_repo` der App zum Zeitpunkt der
Migration. Die bestehenden Indizes bleiben; der Abgleich sucht nicht nach Repository.

`MetriOwl.Intelligence.GitHub.request/7` nimmt neben der App das Repository (`target/3` für neue Issues,
`stored_target/3` für bestehende):

- Anlegen: `repo` kommt aus dem Parameter oder vom Standard-Repository; es MUST ein Eintrag der App sein.
- Abgleich und Lesen: `repo` kommt aus der Zeile. Fehlt es (Altdaten ohne Repository), fällt der Abgleich auf das
  Standard-Repository zurück und schreibt es beim ersten Erfolg in die Zeile.

Token-Reihenfolge bleibt: Installations-Token der GitHub App, dann PAT des passenden `app_repositories`-Eintrags.

## App zusammenführen

`mo_merge_app_rows` verschiebt `app_repositories` wie alle Tabellen mit `app_id`; doppelte Repositories werden dabei
verworfen (der Eintrag des Ziels gewinnt). Damit der partielle Unique-Index das Standard-Repository der Quelle nicht
verwirft, nimmt `Repositories.prepare_merge/3` ihm vorher die Standard-Markierung, wenn das Ziel schon eines hat.

## Übergang

1. Migration A: Tabelle anlegen, Daten aus `apps` übernehmen, Spalten an den Issue-Tabellen anlegen und befüllen.
   `apps.github_repo` bleibt vorerst stehen und wird nicht mehr geschrieben.
2. Code liest nur noch `app_repositories`. `githubRepo` in API und MCP wird aus dem Standard-Repository berechnet;
   Schreiben von `githubRepo` setzt oder ersetzt das Standard-Repository.
3. Migration B (eigener Commit nach erfolgreichem Deploy): `apps.github_repo` und `apps.github_token_encrypted`
   entfernen (`RemoveAppGithubColumns`; `down` legt sie wieder an und füllt sie aus dem Standard-Repository). Ein
   Test stellt sicher, dass kein Code mehr diese Felder nennt.

Backups (`MOBK1`) von vor Migration B enthalten die alten Spalten noch. Die Wiederherstellung lehnt unbekannte Spalten
sonst ab; `MetriOwl.Settings.TenantExport` nimmt sie deshalb vor der Prüfung aus `apps` heraus und legt, wenn das
Backup noch keine Tabelle `app_repositories` hat, aus jedem gültigen Repository den Standard-Eintrag an (wie
Migration A). Hat das Backup die Tabelle schon (Stand zwischen A und B), gilt sie, und die alten Spalten werden
verworfen.

Migration A ist idempotent (`ON CONFLICT DO NOTHING`, nur Zeilen ohne `github_repo`) und läuft je Mandantenschema.
Ihr Datenschritt steht als `copy_statements/1` in der Migration, damit ein Test ihn ausführen kann.

Formular und API schreiben `apps.github_repo` nicht mehr. Die Test-Fixture `app_fixture/2` legt aus `github_repo`
einen Standard-Eintrag an, so wie die Migration.

## Oberfläche

- App-Einstellungen (`apps_live.ex`): Abschnitt „GitHub-Repositories“ als Liste mit Zeilen (Repository, Rolle,
  Bezeichnung, Standard-Markierung, PAT-Status, Entfernen) und darunter `repo_picker` zum Hinzufügen. Leerzustand
  über `empty_state`. Texte in `reviews.po`.
- Anlegen eines Issues: bei mehr als einem Repository zeigen die Menüs von Incidents und Feature Requests je
  Repository einen Eintrag „GitHub-Issue in owner/name“; das Bearbeiten-Formular eines Known Issue und die Eskalation
  in den Review-Werkzeugen bekommen ein Auswahlfeld (Eskalation: „Rolle · owner/name“), vorausgewählt das
  Standard-Repository. Bei höchstens einem Repository bleibt alles wie bisher.
- Angezeigte Issue-Links nennen das Repository (`owner/name#123`), wenn die App mehr als eines hat.

## API und MCP

- `apps_app_get`, `apps_app_list`: zusätzlich `githubRepo` (Standard-Repository oder `null`) und
  `githubRepositories: [{id, repo, role, label, isDefault, tokenStored}]`; MCP `apps_list`: `githubRepositories:
  [{repository, role, label, default}]`.
- Neu: `apps_repository_add`, `apps_repository_update`, `apps_repository_remove` (Recht wie `apps_app_update`).
- `intelligence_known_issue_github_create`, `intelligence_incident_github_create`,
  `feedback_feature_request_github_create`: optional `repository`, Antwort mit `githubRepository`;
  `reviews_escalation_create`: optional `githubRepository` (neben `createGithubIssue`).
- `githubToken`/`clearGithubToken` in `apps_app_update` wirken auf das Standard-Repository; ohne Repository antwortet
  die API mit 422.

## Audit

Neue Ereignisse `app.repository_added`, `app.repository_updated`, `app.repository_removed` (Detail: Repository,
Rolle, ob PAT gesetzt; nie der PAT selbst), Beschriftung in `MetriOwl.Auth.EventLabels`.

## Risiken

- Altdaten mit Issue-Nummer, deren App kein Repository mehr hat: bleiben ohne `github_repo`, werden nicht mehr
  abgeglichen, der Link bleibt über `github_issue_url` erhalten.
- Mehrere Apps mit demselben Repository und unterschiedlichem PAT: `github_token/3` nimmt den Eintrag der App, für
  die angefragt wird, statt den ersten passenden im Mandanten.
