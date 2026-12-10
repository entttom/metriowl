# support/announcements Specification

## Purpose

Beschreibt einmalige Ankündigungen: Nachrichten des Entwicklers an eine Zielgruppe von Installationen, die jede
passende Installation genau einmal beim App-Start sieht, mit Zeitfenster, Übersetzungen und Zählung der Wirkung.

## Requirements

### Requirement: Ankündigung anlegen

Admins SHALL Ankündigungen für eine App anlegen können, mit Titel und Text (Markdown) in mindestens Englisch,
optional weiteren Sprachen, optionalem Bild und optionaler Schaltfläche mit Beschriftung und Deep Link oder
HTTPS-Adresse. Eine Ankündigung MUST als Entwurf beginnen.

#### Scenario: Neue Ankündigung
- **WHEN** ein Admin eine Ankündigung mit englischem und deutschem Text speichert
- **THEN** liegt sie als Entwurf vor und wird an keine App ausgeliefert

#### Scenario: Unsichere Adresse
- **WHEN** die Schaltfläche auf eine `http://`- oder `javascript:`-Adresse zeigen soll
- **THEN** lehnt das System die Ankündigung mit einer Fehlermeldung ab

### Requirement: Zielgruppe

Eine Ankündigung SHALL auf Plattformen, einen Bereich von App-Versionen, Sprachen, Länder und einen Feature-Flag
eingeschränkt werden können. Ohne Einschränkung MUST sie für alle Installationen der App gelten.

#### Scenario: Nur alte Versionen
- **WHEN** eine Ankündigung auf Versionen bis einschließlich 2.3 eingeschränkt ist
- **THEN** erhalten Installationen mit Version 2.4 sie nicht

#### Scenario: Sprache des Geräts
- **WHEN** eine Installation mit Gerätesprache Französisch eine Ankündigung ohne französischen Text erhält
- **THEN** zeigt sie den englischen Text

### Requirement: Zeitfenster und Veröffentlichung

Eine Ankündigung SHALL veröffentlicht, pausiert und beendet werden können und optional einen Start- und Endzeitpunkt
haben. Ausgeliefert MUST sie nur, solange sie veröffentlicht ist und das Zeitfenster gilt.

#### Scenario: Geplanter Start
- **WHEN** eine veröffentlichte Ankündigung einen Startzeitpunkt in der Zukunft hat
- **THEN** liefert das System sie erst ab diesem Zeitpunkt aus

#### Scenario: Pausiert
- **WHEN** ein Admin eine laufende Ankündigung pausiert
- **THEN** liefert das System sie ab der nächsten Abfrage nicht mehr aus

### Requirement: Genau einmal pro Installation

Jede passende Installation SHALL eine Ankündigung höchstens einmal erhalten. Hat die App die Anzeige gemeldet, MUST das
System die Ankündigung für diese Installation nie wieder ausliefern.

#### Scenario: Anzeige gemeldet
- **WHEN** die App meldet, dass sie eine Ankündigung angezeigt hat
- **THEN** enthält kein späterer Stand dieser Installation die Ankündigung

#### Scenario: Zwei Ankündigungen fällig
- **WHEN** für eine Installation zwei Ankündigungen fällig sind
- **THEN** liefert das System beim App-Start nur die mit dem früheren Veröffentlichungszeitpunkt, die zweite beim nächsten Start

### Requirement: Zählung der Wirkung

Das System SHALL pro Ankündigung zählen, wie viele Installationen sie angezeigt, geschlossen und die Schaltfläche
angetippt haben, und die Zahlen im Web und über die API zeigen. Jede Installation MUST pro Art höchstens einmal zählen.

#### Scenario: Klick zählen
- **WHEN** ein Nutzer die Schaltfläche einer Ankündigung antippt
- **THEN** steigt die Zahl der Klicks um eins, auch wenn die App den Klick zweimal meldet

### Requirement: Shadow-Ban gilt nicht für Ankündigungen

Gesperrte Installationen SHALL Ankündigungen wie alle anderen Installationen erhalten.

#### Scenario: Gesperrte Installation
- **WHEN** eine gesperrte Installation den Stand abfragt und eine passende Ankündigung fällig ist
- **THEN** enthält der Stand die Ankündigung

### Requirement: Protokoll

Anlegen, Ändern, Veröffentlichen, Pausieren, Beenden und Löschen von Ankündigungen SHALL im Aktivitätsprotokoll unter
`support.announcement_<aktion>` erscheinen.

#### Scenario: Veröffentlichen
- **WHEN** ein Admin eine Ankündigung veröffentlicht
- **THEN** enthält das Protokoll `support.announcement_published` mit der ID der Ankündigung
