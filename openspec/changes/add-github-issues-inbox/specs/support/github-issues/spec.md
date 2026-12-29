# Spec Delta

## Purpose

Beschreibt, wie GitHub-Issues aus freigeschalteten Repositories einer App als Gespräche im Support-Posteingang
erscheinen, wie das Team dort antwortet und wie Inhalt und Status mit GitHub abgeglichen bleiben.

## ADDED Requirements

### Requirement: Freischalten je Repository

Admins SHALL für jedes GitHub-Repository einer App einzeln festlegen können, ob dessen Issues in den Posteingang
kommen. Das Einschalten MUST eine eingerichtete GitHub App mit Zugriff auf das Repository voraussetzen, und ein
Repository MUST je Mandant höchstens bei einer App eingeschaltet sein. Ein- und Ausschalten MUST im Aktivitätsprotokoll stehen (`support.github_repo_enabled`, `support.github_repo_disabled`).

#### Scenario: Einschalten
- **WHEN** ein Admin für `acme/app-public` der App A „Issues in den Posteingang“ einschaltet und die GitHub App Zugriff auf das Repository hat
- **THEN** ist der Schalter an und das Protokoll enthält `support.github_repo_enabled` mit App und Repository

#### Scenario: Ohne GitHub App
- **WHEN** der Mandant keine GitHub App eingerichtet hat oder die App keinen Zugriff auf das Repository hat
- **THEN** ist der Schalter gesperrt und eine Meldung in der Sprache des Nutzers nennt den Grund und verlinkt die Einrichtung

#### Scenario: Editor
- **WHEN** ein Editor den Schalter ändern will
- **THEN** verweigert das System die Aktion

#### Scenario: Repository schon bei einer anderen App
- **WHEN** `acme/shared` bei App A eingeschaltet ist und ein Admin es auch bei App B einschalten will
- **THEN** wird nichts gespeichert und eine Meldung nennt App A

### Requirement: Übernahme beim Einschalten

Nach dem Einschalten SHALL das System alle offenen Issues des Repositorys mit ihren Kommentaren als Gespräche
übernehmen. Geschlossene Issues und Pull Requests MUST nicht übernommen werden. Ein Issue MUST höchstens ein Gespräch
ergeben, auch nach erneutem Ein- und Ausschalten.

#### Scenario: Offene Issues
- **WHEN** ein Repository mit 3 offenen und 5 geschlossenen Issues und 2 offenen Pull Requests eingeschaltet wird
- **THEN** erscheinen genau 3 Gespräche mit Kanal GitHub im Posteingang, jedes mit Issue-Text und allen Kommentaren in zeitlicher Reihenfolge

#### Scenario: Erneut einschalten
- **WHEN** ein Repository aus- und wieder eingeschaltet wird
- **THEN** entstehen für bereits übernommene Issues keine weiteren Gespräche

### Requirement: Gespräch aus einem Issue

Ein Gespräch mit Kanal GitHub SHALL Titel, Repository, Issue-Nummer, Link zum Issue, Labels und den Verfasser zeigen.
Der Issue-Text MUST die erste Nachricht sein, jeder Kommentar eine weitere. Die Kategorie MUST aus den Labels folgen
(`bug` → Fehler, `enhancement`/`feature` → Idee, `question` → Frage, sonst Problem).

#### Scenario: Issue mit Label
- **WHEN** ein Nutzer in einem freigeschalteten Repository ein Issue mit Label `bug` anlegt
- **THEN** zeigt das Gespräch Titel, `owner/repo#Nummer` als Link, das Label, den GitHub-Namen des Verfassers und die Kategorie Fehler

#### Scenario: Kommentar eines Teammitglieds auf GitHub
- **WHEN** ein Teammitglied, das sein GitHub-Konto verbunden hat, direkt auf github.com kommentiert
- **THEN** erscheint der Kommentar im Gespräch als Nachricht des Teams und macht das Gespräch für andere nicht ungelesen

#### Scenario: GitHub-Konto erst nach der Übernahme verbunden
- **WHEN** ein Mitglied sein GitHub-Konto verbindet, nachdem seine Kommentare schon übernommen wurden
- **THEN** werden diese Kommentare zu Nachrichten des Teams, ohne eine Benachrichtigung auszulösen

### Requirement: Sofortige Übernahme per Webhook

Neue Issues, neue, geänderte und gelöschte Kommentare sowie Änderungen an Titel, Text, Labels und Status SHALL kurz nach
dem Ereignis auf GitHub im Posteingang erscheinen, ohne dass die Seite neu geladen wird. Ereignisse aus nicht
freigeschalteten Repositories MUST ignoriert werden.

#### Scenario: Neues Issue bei geöffnetem Posteingang
- **WHEN** ein Nutzer in einem freigeschalteten Repository ein Issue anlegt, während ein Mitglied den Posteingang geöffnet hat
- **THEN** erscheint das Gespräch ohne Neuladen oben in der Liste und ist ungelesen hervorgehoben

#### Scenario: Kommentar bearbeitet
- **WHEN** ein Nutzer seinen Kommentar auf GitHub bearbeitet
- **THEN** zeigt das Gespräch den neuen Text an derselben Stelle

#### Scenario: Kommentar gelöscht
- **WHEN** ein Kommentar auf GitHub gelöscht wird
- **THEN** verschwindet die Nachricht aus dem Gespräch

#### Scenario: Nicht freigeschaltetes Repository
- **WHEN** ein Ereignis für ein Repository ohne Freischaltung eintrifft
- **THEN** entsteht kein Gespräch und keine Benachrichtigung

### Requirement: Echtheit der Webhook-Ereignisse

Der Webhook-Endpunkt SHALL nur Ereignisse mit gültiger Signatur des Mandanten-Secrets annehmen. Ereignisse mit
fehlender oder falscher Signatur MUST abgelehnt werden, ohne Daten zu ändern. Dieselbe Zustellung MUST höchstens einmal
verarbeitet werden.

#### Scenario: Falsche Signatur
- **WHEN** ein Ereignis mit falscher oder fehlender Signatur eintrifft
- **THEN** antwortet der Endpunkt mit einem Fehler und ändert nichts

#### Scenario: Doppelte Zustellung
- **WHEN** GitHub dieselbe Zustellung zweimal sendet
- **THEN** entsteht nur eine Nachricht

### Requirement: Nachholen verpasster Ereignisse

Das System SHALL freigeschaltete Repositories regelmäßig, mindestens stündlich, mit GitHub abgleichen und dabei Issues
und Kommentare nachholen, deren Ereignis nicht ankam. Das Nachholen MUST dieselben Ergebnisse liefern wie die
Ereignisse selbst und keine doppelten Nachrichten erzeugen.

#### Scenario: Webhook nicht eingerichtet
- **WHEN** die Ereignisse bei GitHub noch nicht abonniert sind und ein Nutzer kommentiert
- **THEN** erscheint der Kommentar spätestens nach dem nächsten Abgleich im Gespräch

### Requirement: Antworten unter dem eigenen Namen

Editoren und Admins SHALL in einem GitHub-Gespräch antworten können. Die Antwort MUST als Kommentar unter dem
verbundenen GitHub-Konto des antwortenden Mitglieds erscheinen. Ohne verbundenes Konto MUST das Antworten gesperrt
sein und die Verbindung anbieten. Bilder MUST in GitHub-Antworten nicht möglich sein.

#### Scenario: Antwort mit verbundenem Konto
- **WHEN** ein Editor mit verbundenem GitHub-Konto `tom` in einem GitHub-Gespräch antwortet
- **THEN** steht die Antwort auf GitHub als Kommentar von `tom` und im Gespräch als Nachricht des Teams, und der Status wechselt auf `waiting_for_user`

#### Scenario: Ohne verbundenes Konto
- **WHEN** ein Editor ohne verbundenes GitHub-Konto ein GitHub-Gespräch öffnet
- **THEN** ist das Antwortfeld gesperrt und zeigt „Mit GitHub verbinden“

#### Scenario: GitHub lehnt ab
- **WHEN** GitHub den Kommentar ablehnt, etwa weil das Issue gesperrt ist
- **THEN** bleibt der Text im Antwortfeld, im Gespräch entsteht keine Nachricht und eine Meldung in der Sprache des Nutzers nennt den Grund ohne Wortlaut von GitHub

### Requirement: Kennzeichnung als öffentlich

Das Antwortfeld eines GitHub-Gesprächs SHALL deutlich als „Öffentlich auf GitHub“ gekennzeichnet sein. Interne
Notizen MUST in MetriOwl bleiben und nie auf GitHub erscheinen.

#### Scenario: Interne Notiz
- **WHEN** ein Editor in einem GitHub-Gespräch eine interne Notiz anlegt
- **THEN** sieht das Team sie im Verlauf, auf GitHub entsteht kein Kommentar

### Requirement: Status in beide Richtungen

Der Status eines GitHub-Gesprächs SHALL dem Issue folgen und umgekehrt: `resolved` in MetriOwl MUST das Issue
schließen, ein Wechsel von `resolved` zurück MUST es wieder öffnen; Schließen oder Wiedereröffnen auf GitHub MUST den
Status auf `resolved` bzw. `open` setzen. Ein Kommentar auf ein geschlossenes Issue MUST den Status nicht ändern.

#### Scenario: In MetriOwl erledigt
- **WHEN** ein Editor mit verbundenem Konto ein GitHub-Gespräch auf „erledigt“ setzt
- **THEN** ist das Issue auf GitHub unter seinem Namen geschlossen

#### Scenario: Auf GitHub wieder geöffnet
- **WHEN** ein erledigtes Issue auf GitHub wieder geöffnet wird
- **THEN** hat das Gespräch den Status `open` und ist ungelesen

#### Scenario: Kommentar auf geschlossenes Issue
- **WHEN** ein Nutzer ein geschlossenes Issue kommentiert
- **THEN** bleibt das Gespräch `resolved`, ist aber ungelesen und löst eine Benachrichtigung aus

#### Scenario: Schließen scheitert
- **WHEN** GitHub das Schließen ablehnt
- **THEN** bleibt der bisherige Status erhalten und eine Meldung nennt den Grund

### Requirement: Automatische Nachrichten

Nachrichten, die das System selbst sendet (Antwort aus einem bekannten Problem, Abschlussnachricht bei gelöstem
Problem), SHALL in GitHub-Gesprächen als Kommentar der GitHub App des Mandanten erscheinen.

#### Scenario: Bekanntes Problem gelöst
- **WHEN** ein bekanntes Problem mit verknüpften GitHub-Gesprächen auf „gelöst“ gesetzt wird und die Abschlussnachricht gewählt war
- **THEN** erhält jedes verknüpfte Issue genau einen Kommentar der GitHub App mit dem Abschlusstext

### Requirement: Nur In-App-Funktionen

Diagnose-Panel, Sperren der Installation, Bewertung nach Abschluss, erwartete Antwortzeit und Push an App-Nutzer
SHALL nur für In-App-Gespräche gelten. In GitHub-Gesprächen MUST das Web sie nicht anbieten und die API sie ablehnen.

#### Scenario: Sperren im GitHub-Gespräch
- **WHEN** ein Admin ein GitHub-Gespräch öffnet
- **THEN** gibt es weder Diagnose-Panel noch „Installation sperren“, und ein Aufruf zum Sperren über die API wird abgelehnt

### Requirement: Ausgeschaltetes Repository

Wird ein Repository ausgeschaltet, aus der App entfernt oder verliert die GitHub App den Zugriff, SHALL seine
Gespräche im Posteingang bleiben, aber keine Ereignisse mehr erhalten. Antworten und Statuswechsel MUST dann gesperrt
sein, mit einem Hinweis auf den Grund.

#### Scenario: Ausgeschaltet
- **WHEN** ein Admin ein Repository mit offenen GitHub-Gesprächen ausschaltet
- **THEN** bleiben die Gespräche lesbar, neue Kommentare auf GitHub erscheinen nicht mehr, und das Antwortfeld erklärt, dass das Repository nicht mehr verbunden ist

### Requirement: Benachrichtigungen und Lesestand

Neue Issues und neue Kommentare von Nutzern SHALL dieselben Benachrichtigungen auslösen und denselben Lesestand je
Teammitglied haben wie Nachrichten in In-App-Gesprächen. Die Übernahme beim Einschalten MUST keine Benachrichtigungen
auslösen.

#### Scenario: Neues Issue
- **WHEN** ein Nutzer in einem freigeschalteten Repository ein Issue anlegt
- **THEN** erhalten die Mitglieder mit Zugriff auf die App und eingeschaltetem Support-Typ eine Benachrichtigung mit Link zum Gespräch

#### Scenario: Übernahme
- **WHEN** beim Einschalten 40 offene Issues übernommen werden
- **THEN** entsteht keine Benachrichtigung, die Gespräche sind ungelesen

### Requirement: Feedback-Hub für GitHub-Gespräche

Ein GitHub-Gespräch SHALL mit dem Feedback-Eintrag desselben Issues verknüpft sein, wenn eine Feedback-Quelle das
Repository bereits abruft; sonst MUST es einen eigenen Eintrag mit Quelle GitHub anlegen. Dasselbe Issue MUST im
Feedback-Hub nur einmal erscheinen.

#### Scenario: Quelle ruft das Repository schon ab
- **WHEN** die Feedback-Quelle „GitHub Issues“ `acme/app-public` abruft und das Repository für den Posteingang eingeschaltet wird
- **THEN** verweist jedes Gespräch auf den vorhandenen Feedback-Eintrag, und es entsteht kein zweiter

### Requirement: GitHub-Angaben über die API

Die API SHALL für jedes Gespräch den Kanal liefern und für GitHub-Gespräche Repository, Issue-Nummer, Link, Labels
und den Status auf GitHub. Antworten und Statuswechsel über die API MUST unter der GitHub-Verbindung des Benutzers
hinter dem Zugang laufen; fehlt sie, MUST die API mit einem verständlichen Fehler antworten.

#### Scenario: Antwort aus der mobilen App
- **WHEN** ein Mitglied über die mobile App in einem GitHub-Gespräch antwortet und sein GitHub-Konto verbunden hat
- **THEN** erscheint der Kommentar auf GitHub unter seinem Namen

#### Scenario: Antwort ohne Verbindung über die API
- **WHEN** ein API-Token eines Benutzers ohne GitHub-Verbindung in einem GitHub-Gespräch antwortet
- **THEN** antwortet die API mit einem Validierungsfehler, der auf die fehlende Verbindung hinweist, und auf GitHub entsteht nichts

### Requirement: Mandanten- und App-Trennung für GitHub-Gespräche

GitHub-Gespräche SHALL denselben Zugriffsregeln folgen wie In-App-Gespräche: nur Mitglieder mit Zugriff auf die App
sehen sie, und kein Mandant MUST Gespräche, Ereignisse oder Einstellungen eines anderen sehen oder ändern.

#### Scenario: Anderer Mandant
- **WHEN** ein Mitglied von Mandant B die ID eines GitHub-Gesprächs von Mandant A aufruft
- **THEN** sieht es nichts und kann nichts ändern
