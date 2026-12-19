# Proposal

## Why

Nutzer melden Fehler und Wünsche auch als GitHub-Issue, meist im öffentlichen `<projekt>-public`-Repository einer
App. MetriOwl holt diese Issues heute nur lesend und zeitversetzt als Feedback ab (Quelle „GitHub Issues“ auf
`/feedback`). Man sieht neue Issues nicht auf einen Blick, wird nicht benachrichtigt und muss zum Antworten,
Schließen oder Wiedereröffnen auf github.com wechseln. Der Support-Posteingang (`/support`) kann all das schon für
In-App-Gespräche: Ungelesen-Stand, Benachrichtigungen, Antworthilfen, Known-Issue-Verknüpfung und die mobilen Apps.

## What Changes

- **GitHub als Kanal im Support-Posteingang**: Jedes Issue eines freigeschalteten Repositorys wird ein
  Support-Gespräch mit Kanal `github`; Issue-Text und Kommentare werden seine Nachrichten. Posteingang, Filter,
  Ungelesen-Stand, Zuweisung, interne Notizen, Benachrichtigungen, KI-Entwurf, Übersetzung, Vorlagen und
  Known-Issue-Verknüpfung gelten auch für diese Gespräche. Der Posteingang bekommt einen Filter nach Kanal.
- **Freischalten je Repository**: Admins schalten pro Repository einer App „Issues in den Posteingang“ ein. Beim
  Einschalten werden alle offenen Issues mit ihren Kommentaren übernommen. Pull Requests nie.
- **Abo per Webhook**: Die GitHub App des Mandanten liefert die Ereignisse `issues` und `issue_comment` an einen
  neuen Webhook-Endpunkt mit Signaturprüfung. Neue Issues und Kommentare erscheinen sofort. Ein seltener Abgleich per
  Polling holt verpasste Ereignisse nach.
- **Einrichtung der GitHub App**: Neue GitHub Apps bekommen Webhook, Ereignisse und Callback-Adresse über das
  Manifest. Bei bestehenden Apps setzt MetriOwl Webhook-Adresse und -Secret per API; die beiden Ereignisse und die
  Callback-Adresse trägt der Admin einmal in den App-Einstellungen bei GitHub ein, geführt durch eine Checkliste mit
  Prüfung.
- **Antworten unter dem eigenen Namen**: Jedes Teammitglied verbindet sein MetriOwl-Konto einmal über die GitHub App
  mit seinem GitHub-Konto (Benutzerautorisierung mit Refresh-Token). Antworten, Schließen und Wiedereröffnen laufen
  unter seinem Namen. Ohne Verbindung ist das Antwortfeld gesperrt und bietet die Verbindung an. Automatische
  Nachrichten (Known Issue gelöst) schreibt die GitHub App.
- **Schließen in beide Richtungen**: „Erledigt“ in MetriOwl schließt das Issue, Wiedereröffnen öffnet es wieder;
  Schließen oder Wiedereröffnen auf GitHub setzt den Status in MetriOwl.
- **Öffentlich ist sichtbar**: Das Antwortfeld eines GitHub-Gesprächs ist als „Öffentlich auf GitHub“ gekennzeichnet.
  Interne Notizen bleiben in MetriOwl. Bilder, Diagnose, Sperren, Bewertung und Push an App-Nutzer gibt es nur bei
  In-App-Gesprächen.
- **API, MCP und mobile Apps**: Gespräche tragen Kanal und GitHub-Angaben (Repository, Nummer, Link, Status). Neue
  Fähigkeit `support-github` in der Server-Auskunft. Antworten über die API laufen unter der GitHub-Verbindung des
  Benutzers hinter dem Token.
- **Feedback-Hub**: Ein GitHub-Gespräch verknüpft sich mit dem vorhandenen Feedback-Eintrag desselben Issues, wenn
  eine Feedback-Quelle das Repository schon abruft; sonst legt es einen Eintrag wie ein In-App-Gespräch an.

## Nicht in diesem Change

- Labels, Assignees und Meilensteine auf GitHub ändern (sie werden nur angezeigt).
- GitHub Discussions, Pull Requests, Issues in Repositories ohne GitHub App (nur PAT).
- Bilder in Antworten auf GitHub.
- Oberfläche der mobilen Apps (iOS, Android): eigene Changes in den App-Repositories, sobald die Server-Seite steht.

## Capabilities

### New Capabilities
- `support/github-issues`: GitHub-Issues als Gespräche im Support-Posteingang: Freischalten je Repository,
  Übernahme, Webhook und Nachholen, Antworten unter dem eigenen Namen, Status-Abgleich in beide Richtungen,
  Abgrenzung zu In-App-Funktionen, API-Angaben.
- `settings/github-app`: Einrichtung der GitHub App für Webhook und Benutzerautorisierung, Verbindung des eigenen
  GitHub-Kontos je Teammitglied.

### Modified Capabilities
- `support/team-inbox`: Der Posteingang filtert nach Kanal; Antworten sind je Kanal unterschiedlich (Bilder nur
  In-App, GitHub öffentlich unter eigenem Namen).
- `mobile/server-compatibility`: neue Fähigkeit `support-github`.

## Impact

- **Bereich `support`**: neue Spalten an `support_conversations` (`channel`, GitHub-Angaben, `installation_ref`
  darf leer sein) und `support_messages` (`external_id`, `external_author`), neue Tabelle `support_github_repos`;
  Kanal-Abfragen in `Team`, `Inbox`, `State`, `Retention`, `Privacy`, `KnownIssues`, `ReplyHelpers`; neue Module
  für Abgleich und GitHub-Aufrufe; Oban-Jobs; Posteingang, Gesprächsansicht und Einstellungen.
- **Bereich `settings`**: `GithubApp` (Manifest, Webhook-Konfiguration, Benutzer-Token), neue Tabelle für
  GitHub-Verbindungen der Benutzer, Webhook- und OAuth-Callback-Controller, Seite `/github`, Profil.
- **Fundament**: Migrationen, Routen (`/api/github-app/webhook/:hook_id`, `/api/github-app/oauth/callback`),
  `Workers.Scheduler` (Nachholen), `Public.Meta` (Fähigkeit), Body-Limit für den Webhook.
- **Bereich `intelligence`**: `FeedbackHub` liefert den passenden Eintrag zu einem Issue (neue Schnittstellenfunktion).
- **API/MCP**: zusätzliche Felder an den Support-Operationen, Operationen für Repository-Freischaltung und
  GitHub-Verbindung; `docs/API.md`, `docs/MOBILE.md`, `docs/inventory/support.md`.
- **Extern**: GitHub REST (`/app/hook/config`, `/app/hook/deliveries`, Issues, Kommentare, OAuth-Token) nur über
  `MetriOwl.ExternalHTTP.vendor_request/3`.
