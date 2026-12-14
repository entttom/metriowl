# Spec Delta

## Purpose

Beschreibt den Bereich „Support“ der MetriOwl-Apps: den Posteingang für In-App-Konversationen und den Chat mit
Antworten, Bildern, Antworthilfen, Status, Notizen, Diagnose und Lesestand. Was das Team im Web tut und in der App
tut, führt zum selben Stand.

## ADDED Requirements

### Requirement: Posteingang

Die App SHALL die Konversationen der Apps, auf die die Person Zugriff hat, nach letzter Aktivität sortiert zeigen,
mit App, Kategorie, Plattform, Status, Bearbeiter, Vorschau der letzten Nachricht und Zeitpunkt. Die Liste MUST
nach App, Status, Kategorie, Plattform, „ungelesen“ und „mir zugewiesen“ filterbar sein und die Zahl je Status
nennen.

#### Scenario: Liste öffnen
- **WHEN** eine Person den Bereich „Support“ öffnet
- **THEN** steht die Konversation mit der jüngsten Aktivität oben

#### Scenario: Nur mir zugewiesene
- **WHEN** die Person den Filter „mir zugewiesen“ wählt
- **THEN** zeigt die Liste nur Konversationen, die ihr zugewiesen sind, auch solche, die noch nicht geladen waren

#### Scenario: Instanz ohne Support-Suche
- **WHEN** der Instanz die Fähigkeit `support-search` fehlt
- **THEN** bietet die App den Filter „mir zugewiesen“ nicht an

#### Scenario: Nur ungelesene
- **WHEN** die Person den Filter „ungelesen“ wählt
- **THEN** zeigt die Liste nur Konversationen, die für sie ungelesen sind

#### Scenario: App ohne Zugriff
- **WHEN** eine Person keinen Zugriff auf App A hat
- **THEN** erscheint keine Konversation von App A, auch nicht über Filter oder eine Mitteilung

#### Scenario: Kein Support eingerichtet
- **WHEN** in keiner App Support eingerichtet ist
- **THEN** erklärt der Bereich, was In-App-Support ist, und verweist für die Einrichtung ins Web

### Requirement: Ungelesen erkennen

Ungelesene Konversationen SHALL in der Liste hervorgehoben sein, und der Bereich „Support“ MUST ihre Zahl an seinem
Symbol in der Navigation zeigen. Der Stand ist derselbe wie im Web.

#### Scenario: Neue Nachricht
- **WHEN** ein Nutzer eine Nachricht schreibt
- **THEN** ist die Konversation hervorgehoben, und die Zahl am Symbol steigt beim nächsten Aktualisieren

#### Scenario: Im Web gelesen
- **WHEN** die Person die Konversation im Web öffnet
- **THEN** ist sie nach dem nächsten Aktualisieren auch in der App gelesen

#### Scenario: Instanz ohne Lesestand
- **WHEN** der Instanz die Fähigkeit `support-read-state` fehlt
- **THEN** zeigt die App weder Hervorhebung noch Zahl noch den Filter „ungelesen“

### Requirement: Chat

Der Chat SHALL den Verlauf einer Konversation zeigen: Nachrichten des Nutzers und des Teams, Bilder, interne
Notizen und automatische Nachrichten, jeweils klar unterscheidbar und mit Zeitpunkt. Beim Öffnen MUST die
Konversation für die Person als gelesen gelten.

#### Scenario: Verlauf lesen
- **WHEN** die Person eine Konversation öffnet
- **THEN** sieht sie den Verlauf ab der neuesten Nachricht und kann zu älteren zurückblättern

#### Scenario: Interne Notiz
- **WHEN** der Verlauf eine interne Notiz enthält
- **THEN** ist sie deutlich als intern gekennzeichnet und von Nachrichten an den Nutzer zu unterscheiden

#### Scenario: Bild ansehen
- **WHEN** die Person ein Bild im Verlauf antippt
- **THEN** öffnet es sich groß und lässt sich vergrößern

### Requirement: Neue Nachrichten im offenen Chat

Solange ein Chat geöffnet ist, SHALL eine neue Nachricht des Nutzers ohne Zutun der Person erscheinen. Eine
Mitteilung für genau diesen Chat MUST dann nicht zusätzlich als Banner stören.

#### Scenario: Nutzer antwortet
- **WHEN** der Nutzer schreibt, während das Teammitglied den Chat geöffnet hat
- **THEN** erscheint die Nachricht innerhalb weniger Sekunden im Verlauf

#### Scenario: Mitteilung zum offenen Chat
- **WHEN** die Mitteilung zu dieser Nachricht eintrifft, während der Chat sichtbar ist
- **THEN** zeigt die App kein Banner dafür

### Requirement: Antworten

Editoren und Admins SHALL mit Text und Bildern antworten können. Nach dem Senden hat die Konversation den Status
„wartet auf Nutzer“, außer die Person wählt ausdrücklich „gelöst“. Scheitert das Senden, MUST der Text erhalten
bleiben.

#### Scenario: Antwort senden
- **WHEN** ein Editor eine Antwort sendet
- **THEN** steht sie im Verlauf, der Nutzer erhält sie in seiner App, und der Status ist „wartet auf Nutzer“

#### Scenario: Antworten und lösen
- **WHEN** ein Editor beim Senden „gelöst“ wählt
- **THEN** ist die Konversation nach dem Senden gelöst

#### Scenario: Bild anhängen
- **WHEN** ein Editor ein Foto aus der Mediathek oder der Kamera anhängt und sendet
- **THEN** sieht der Nutzer die Antwort mit dem Bild

#### Scenario: Senden scheitert
- **WHEN** die Verbindung beim Senden abbricht
- **THEN** bleibt der Text im Eingabefeld, die App meldet den Fehler, und ein erneutes Senden erzeugt keine doppelte Nachricht

#### Scenario: Viewer
- **WHEN** ein Viewer einen Chat öffnet
- **THEN** kann er lesen, aber es gibt kein Eingabefeld

### Requirement: Bilder nach den Regeln der Instanz

Die App SHALL nur Bilder anbieten, die die Instanz annimmt, und sie vor dem Hochladen so verkleinern, dass sie die
Größengrenze einhalten. Fehlt der Instanz die Fähigkeit `support-reply-images`, MUST die App das Anhängen nicht
anbieten.

#### Scenario: Sehr großes Foto
- **WHEN** ein Editor ein Foto anhängt, das größer ist als die Grenze der Instanz
- **THEN** verkleinert die App es vor dem Hochladen, und die Antwort geht durch

#### Scenario: Anderes Dateiformat
- **WHEN** ein Editor eine Datei wählt, die kein Bild im erlaubten Format ist
- **THEN** wandelt die App sie in ein erlaubtes Format um oder erklärt, warum sie nicht angehängt werden kann

### Requirement: Antworthilfen

Beim Antworten SHALL die App Vorlagen der App, einen KI-Entwurf und Übersetzungen anbieten: Nachrichten des Nutzers
in die Sprache des Teams, die eigene Antwort in die Sprache des Nutzers. Nichts davon MUST gesendet werden, bevor
die Person es auslöst.

#### Scenario: Vorlage
- **WHEN** ein Editor eine Vorlage wählt
- **THEN** steht ihr Text im Eingabefeld und lässt sich ändern

#### Scenario: KI-Entwurf
- **WHEN** ein Editor einen KI-Entwurf anfordert
- **THEN** erscheint ein Entwurf, der den Verlauf berücksichtigt, im Eingabefeld

#### Scenario: Antwort in der Sprache des Nutzers
- **WHEN** ein Editor seine deutsche Antwort für einen spanisch schreibenden Nutzer übersetzen lässt
- **THEN** steht die spanische Fassung im Eingabefeld, und die deutsche bleibt einsehbar

#### Scenario: KI nicht verfügbar
- **WHEN** KI nicht eingerichtet oder das Budget erschöpft ist
- **THEN** sind KI-Entwurf und Übersetzung ausgegraut und nennen den Grund

#### Scenario: Instanz ohne Antworthilfen
- **WHEN** der Instanz die Fähigkeit `support-reply-aids` fehlt
- **THEN** zeigt die App keine Antworthilfen, und freies Antworten bleibt möglich

### Requirement: Status, Zuweisung und Notizen

Editoren und Admins SHALL den Status einer Konversation ändern, sie sich selbst zuweisen oder die Zuweisung aufheben
und interne Notizen anlegen können. Interne Notizen MUST in der Eingabe deutlich von Antworten an den Nutzer
getrennt sein.

#### Scenario: Übernehmen
- **WHEN** ein Editor eine Konversation übernimmt
- **THEN** ist sie ihm zugewiesen, im Web wie in der App

#### Scenario: Wieder öffnen
- **WHEN** ein Editor eine gelöste Konversation wieder öffnet
- **THEN** hat sie den Status „offen“

#### Scenario: Notiz statt Antwort
- **WHEN** ein Editor in den Notizmodus wechselt und Text sendet
- **THEN** entsteht eine interne Notiz, und der Nutzer erhält nichts

### Requirement: Diagnose

Zu einer Konversation SHALL die App den Diagnose-Kontext zeigen, den der Nutzer mitgeschickt hat: App-Version,
Plattform, Betriebssystem, letzte Ereignisse und Fehler. Für die Nutzungsanalyse der Installation MUST sie ins Web
verweisen.

#### Scenario: Diagnose vorhanden
- **WHEN** der Nutzer der Diagnose zugestimmt hat
- **THEN** zeigt die App Version, System, letzte Ereignisse und Fehler dieser Sitzung

#### Scenario: Ohne Zustimmung
- **WHEN** der Nutzer der Diagnose nicht zugestimmt hat
- **THEN** zeigt die App nur Plattform und Version und erklärt, dass weitere Angaben fehlen

### Requirement: Verwaltung nur im Web

Die App SHALL Installationen nicht sperren, Konversationen nicht löschen und Ankündigungen nicht verwalten. An den
Stellen, an denen das Web diese Aktionen bietet, MUST sie stattdessen ins Web verweisen.

#### Scenario: Missbrauch melden
- **WHEN** ein Admin in einem Chat eine Installation sperren möchte
- **THEN** findet er einen Verweis, der die Konversation im Web öffnet

### Requirement: Ohne Verbindung

Ohne Verbindung SHALL die App zuletzt geladene Konversationen zum Lesen zeigen und angefangene Antworten behalten.
Senden und Statusänderungen MUST sie sperren und den Grund nennen.

#### Scenario: Lesen im Flugmodus
- **WHEN** die Person ohne Verbindung eine zuvor geöffnete Konversation aufruft
- **THEN** sieht sie den Verlauf mit der Zeitangabe des letzten Ladens

#### Scenario: Antwort im Flugmodus
- **WHEN** die Person ohne Verbindung eine Antwort senden will
- **THEN** sendet die App nichts und behält den Text
