# Spec Delta

## MODIFIED Requirements

### Requirement: Posteingang

Mitglieder mit Zugriff auf eine App SHALL deren Konversationen in einem Posteingang sehen, filterbar nach App, Kanal
(In-App, GitHub), Status, Kategorie und Plattform und sortiert nach letzter Aktivität. Jede Konversation MUST ihren
Kanal erkennbar zeigen. Neue Nachrichten MUST ohne Neuladen der Seite erscheinen.

#### Scenario: Neue Konversation während die Seite offen ist
- **WHEN** ein Nutzer eine Konversation anlegt, während ein Teammitglied den Posteingang geöffnet hat
- **THEN** erscheint sie oben in der Liste, ohne dass die Seite neu geladen wird

#### Scenario: App ohne Zugriff
- **WHEN** ein Mitglied ohne Zugriff auf App A den Posteingang öffnet
- **THEN** enthält er keine Konversationen von App A, auch nicht über Filter oder direkte Links

#### Scenario: Filter nach Kanal
- **WHEN** ein Mitglied den Kanal GitHub wählt
- **THEN** zeigt die Liste nur Konversationen aus GitHub-Issues, jede mit GitHub-Kennzeichen und `owner/repo#Nummer`

### Requirement: Antworten

Mitglieder mit Rolle Editor oder Admin SHALL auf Konversationen antworten können, in In-App-Konversationen mit Text
und Bildern, in GitHub-Konversationen mit Text unter ihrem verbundenen GitHub-Konto. Beim Antworten MUST der Status
auf `waiting_for_user` wechseln, außer das Teammitglied wählt ausdrücklich `resolved`.

#### Scenario: Antwort senden
- **WHEN** ein Editor eine Antwort sendet
- **THEN** sieht die App sie beim nächsten Abfragen als ungelesen, und die Konversation hat den Status `waiting_for_user`

#### Scenario: Viewer versucht zu antworten
- **WHEN** ein Viewer eine Antwort senden will
- **THEN** verweigert das System die Aktion

#### Scenario: Antwort mit Abschluss in einer GitHub-Konversation
- **WHEN** ein Editor mit verbundenem GitHub-Konto in einer GitHub-Konversation antwortet und `resolved` wählt
- **THEN** steht seine Antwort als Kommentar auf GitHub, danach ist das Issue geschlossen und die Konversation `resolved`
