# support/team-inbox Specification

## Purpose

Beschreibt, wie das Team eines Arbeitsbereichs In-App-Konversationen im Web bearbeitet: Posteingang, Antworten mit
Hilfen, Status, Diagnose, Sperren, Bewertung, Antwortzeit, Benachrichtigungen und die Verbindung zu Feedback-Hub und
bekannten Problemen.

## Requirements

### Requirement: Posteingang

Mitglieder mit Zugriff auf eine App SHALL deren Konversationen in einem Posteingang sehen, filterbar nach App, Status,
Kategorie und Plattform und sortiert nach letzter Aktivität. Neue Nachrichten MUST ohne Neuladen der Seite erscheinen.

#### Scenario: Neue Konversation während die Seite offen ist
- **WHEN** ein Nutzer eine Konversation anlegt, während ein Teammitglied den Posteingang geöffnet hat
- **THEN** erscheint sie oben in der Liste, ohne dass die Seite neu geladen wird

#### Scenario: App ohne Zugriff
- **WHEN** ein Mitglied ohne Zugriff auf App A den Posteingang öffnet
- **THEN** enthält er keine Konversationen von App A, auch nicht über Filter oder direkte Links

### Requirement: Suche und gemerkte Ansicht

Der Posteingang SHALL eine Freitextsuche über Betreff, Nachrichten, interne Notizen, GitHub-Autor und Issue-Nummer
bieten; ein Klick irgendwo auf eine Zeile MUST die Konversation öffnen. Tab, Filter und Suche SHALL je Browser-Tab
gemerkt werden: Wer den Posteingang ohne Parameter öffnet (Navigation, Zurück aus einer Konversation), MUST in der
zuletzt genutzten Ansicht landen.

#### Scenario: Suche
- **WHEN** ein Mitglied „Absturz“ in die Suche eingibt
- **THEN** zeigt die Liste nur Konversationen, in deren Betreff, Nachrichten oder Notizen „Absturz“ vorkommt, und die
  Suche steht in der Adresse

#### Scenario: Zurück aus einer Konversation
- **WHEN** ein Mitglied im Tab „Ungelesen“ mit einer Suche eine Konversation öffnet und über „Support“ zurückgeht
- **THEN** zeigt der Posteingang wieder den Tab „Ungelesen“ mit derselben Suche

### Requirement: Antworten

Mitglieder mit Rolle Editor oder Admin SHALL auf Konversationen antworten können, mit Text und Bildern. Beim Antworten
MUST der Status auf `waiting_for_user` wechseln, außer das Teammitglied wählt ausdrücklich `resolved`.

#### Scenario: Antwort senden
- **WHEN** ein Editor eine Antwort sendet
- **THEN** sieht die App sie beim nächsten Abfragen als ungelesen, und die Konversation hat den Status `waiting_for_user`

#### Scenario: Viewer versucht zu antworten
- **WHEN** ein Viewer eine Antwort senden will
- **THEN** verweigert das System die Aktion

### Requirement: Antworthilfen

Beim Antworten SHALL das Team Vorlagen einsetzen, einen KI-Entwurf anfordern und Nachrichten in die Sprache des Teams
bzw. die Sprache des Nutzers übersetzen lassen können. KI-Funktionen MUST den Datenschutz- und Budgeteinstellungen
des Arbeitsbereichs folgen.

#### Scenario: KI-Entwurf
- **WHEN** ein Editor in einer Konversation einen KI-Entwurf anfordert und KI eingerichtet ist
- **THEN** erhält er einen Entwurf, der den Verlauf berücksichtigt und erst nach seiner Bestätigung gesendet wird

#### Scenario: KI ist ausgeschaltet
- **WHEN** KI im Arbeitsbereich nicht eingerichtet oder das Budget erschöpft ist
- **THEN** ist die Schaltfläche für den Entwurf deaktiviert und erklärt den Grund

### Requirement: Status und interne Notizen

Konversationen SHALL die Status `open`, `waiting_for_user` und `resolved` haben, zuweisbar an ein Teammitglied sein und
interne Notizen tragen können. Interne Notizen MUST nie an die App ausgeliefert werden.

#### Scenario: Interne Notiz
- **WHEN** ein Editor eine interne Notiz anlegt
- **THEN** sieht das Team sie im Verlauf, die App erhält sie in keiner Antwort

### Requirement: Diagnose-Panel

Zu jeder Konversation SHALL das Web den Diagnose-Kontext der Nachrichten zeigen und auf die Installation in der
Nutzungsanalyse sowie auf zugehörige Fehler verlinken.

#### Scenario: Fehler aus der Sitzung
- **WHEN** zum Diagnose-Kontext einer Nachricht ein Fehler gehört
- **THEN** zeigt das Panel Fehlertyp und Meldung und verlinkt auf die Fehleransicht der Nutzungsanalyse

### Requirement: Installation sperren

Admins SHALL eine Installation sperren und entsperren können. Beides MUST im Aktivitätsprotokoll stehen
(`support.installation_blocked`, `support.installation_unblocked`), und gesperrte Installationen MUST in einer eigenen
Ansicht sichtbar bleiben.

#### Scenario: Sperren
- **WHEN** ein Admin eine Installation aus einer Konversation heraus sperrt
- **THEN** verschwinden ihre Konversationen aus dem Posteingang, erscheinen in der Ansicht gesperrter Installationen und das Ereignis wird protokolliert

#### Scenario: Editor will sperren
- **WHEN** ein Editor eine Installation sperren will
- **THEN** verweigert das System die Aktion

### Requirement: Bewertung nach Abschluss

Nach dem Wechsel auf `resolved` SHALL die App den Nutzer einmal pro Konversation um eine Bewertung (hilfreich oder
nicht hilfreich) bitten können. Das Web MUST die Bewertung an der Konversation und als Anteil pro App zeigen.

#### Scenario: Positive Bewertung
- **WHEN** ein Nutzer eine erledigte Konversation als hilfreich bewertet
- **THEN** zeigt die Konversation die Bewertung und der Anteil hilfreicher Bewertungen der App wird aktualisiert

### Requirement: Erwartete Antwortzeit

Admins SHALL pro App eine erwartete Antwortzeit und optional einen Abwesenheitstext in Deutsch und Englisch festlegen.
Die App MUST beides beim Öffnen des Chats erhalten.

#### Scenario: Abwesenheit eingetragen
- **WHEN** ein Admin einen Abwesenheitstext setzt
- **THEN** liefert der Stand der App diesen Text in der Sprache des Geräts, ersatzweise Englisch

### Requirement: Benachrichtigung des Teams

Bei einer neuen Konversation oder einer neuen Nachricht eines Nutzers SHALL das System die Mitglieder mit Zugriff auf
die App über die bestehenden Kanäle benachrichtigen, nach ihren persönlichen Einstellungen. Verborgene Inhalte
gesperrter Installationen MUST keine Benachrichtigung auslösen.

#### Scenario: Neue Nachricht
- **WHEN** ein Nutzer in einer offenen Konversation schreibt
- **THEN** erhalten die Mitglieder mit Zugriff und eingeschaltetem Support-Typ eine Benachrichtigung mit Link zur Konversation

### Requirement: Feedback-Hub

Jede neue, nicht verborgene Konversation SHALL als Feedback im Feedback-Hub der App erscheinen, mit Kategorie, Text der
ersten Nachricht und Link zurück zur Konversation. Das Löschen der Konversation MUST auch dieses Feedback entfernen.

#### Scenario: Idee aus der App
- **WHEN** ein Nutzer eine Konversation mit Kategorie `idea` anlegt
- **THEN** erscheint im Feedback-Hub ein Eintrag mit Quelle „In-App“, der sich wie anderes Feedback mit Feature-Requests verknüpfen lässt

### Requirement: Bekannte Probleme

Das Team SHALL eine Konversation mit einem bekannten Problem verknüpfen können, optional mit einer automatischen Antwort
aus dessen Text. Wird das bekannte Problem erledigt, MUST das System den verknüpften Konversationen eine Nachricht des
Teams senden, sofern das Team das beim Verknüpfen gewählt hat.

#### Scenario: Verknüpfen mit automatischer Antwort
- **WHEN** ein Editor eine Konversation mit einem bekannten Problem verknüpft und die automatische Antwort wählt
- **THEN** erhält der Nutzer eine Nachricht mit dem öffentlichen Text des bekannten Problems

#### Scenario: Problem gelöst
- **WHEN** ein bekanntes Problem mit verknüpften Konversationen auf „gelöst“ gesetzt wird
- **THEN** erhalten diese Konversationen die hinterlegte Abschlussnachricht und die Nutzer sehen sie beim nächsten Abfragen

### Requirement: Nachvollziehbarkeit

Antworten, Statuswechsel, Zuweisungen, Sperren und Löschungen SHALL im Aktivitätsprotokoll unter Ereignisnamen nach dem
Muster `support.<aktion>` erscheinen. Nachrichtentexte und Anhänge MUST nicht in den Details des Protokolls stehen.

#### Scenario: Antwort protokolliert
- **WHEN** ein Editor antwortet
- **THEN** enthält das Protokoll `support.reply_sent` mit Konversations-ID, aber ohne Nachrichtentext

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
