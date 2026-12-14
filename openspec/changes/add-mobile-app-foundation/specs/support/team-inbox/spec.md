# Spec Delta

## ADDED Requirements

### Requirement: Lesestand je Teammitglied

Jede Konversation SHALL für jedes Teammitglied einen eigenen Lesestand haben: Sie ist ungelesen, solange die letzte
Nachricht des Nutzers neuer ist als der Zeitpunkt, zu dem das Mitglied sie zuletzt geöffnet oder als gelesen markiert
hat. Der Stand MUST im Web und über die API derselbe sein.

#### Scenario: Öffnen im Web
- **WHEN** ein Mitglied eine ungelesene Konversation im Posteingang öffnet
- **THEN** ist sie für dieses Mitglied gelesen, im Web und in der App

#### Scenario: Zwei Mitglieder
- **WHEN** Mitglied A eine Konversation gelesen hat und Mitglied B nicht
- **THEN** ist sie für B weiter ungelesen

#### Scenario: Neue Nachricht des Nutzers
- **WHEN** der Nutzer in einer gelesenen Konversation eine weitere Nachricht schreibt
- **THEN** ist sie für alle Mitglieder mit Zugriff auf die App wieder ungelesen

#### Scenario: Antwort des Teams
- **WHEN** ein Mitglied in einer Konversation antwortet
- **THEN** ist sie für dieses Mitglied gelesen, und die Antwort macht sie für andere Mitglieder nicht ungelesen

#### Scenario: In der App gelesen
- **WHEN** ein Mitglied eine Konversation in der mobilen App als gelesen markiert
- **THEN** erscheint sie im Posteingang im Web für dieses Mitglied nicht mehr als ungelesen

### Requirement: Ungelesene im Posteingang

Der Posteingang SHALL ungelesene Konversationen hervorheben, ihre Zahl anzeigen und einen Filter „Ungelesen“ bieten.
Die Hervorhebung MUST ohne Neuladen der Seite erscheinen und verschwinden.

#### Scenario: Neue Nachricht bei geöffnetem Posteingang
- **WHEN** ein Nutzer schreibt, während ein Mitglied den Posteingang geöffnet hat
- **THEN** ist die Konversation ohne Neuladen als ungelesen hervorgehoben, und die Zahl steigt

#### Scenario: Filter
- **WHEN** ein Mitglied den Filter „Ungelesen“ wählt
- **THEN** zeigt die Liste nur Konversationen, die für dieses Mitglied ungelesen sind

#### Scenario: Bestehende Konversationen nach dem Update
- **WHEN** eine Instanz auf eine Version mit Lesestand aktualisiert wird
- **THEN** gelten abgeschlossene Konversationen als gelesen, und offene Konversationen mit einer Nachricht des Nutzers als letzter Nachricht als ungelesen
