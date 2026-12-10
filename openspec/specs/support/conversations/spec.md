# support/conversations Specification

## Purpose

Beschreibt, wie App-Nutzer aus einer App mit MetriOwl SDK Konversationen mit dem Entwickler führen: Registrierung der
Installation, Nachrichten mit Fotos und Diagnose-Kontext, Abfrage neuer Antworten sowie Schutz vor Missbrauch und
Regeln für Aufbewahrung und Löschung.

## Requirements

### Requirement: Registrierung der Installation

Eine App SHALL sich mit gültigem App-Key und ihrer Installations-ID unter `POST /api/v0/support/register` für Support
registrieren können. Das System MUST dabei genau einmal ein zufälliges Installationsgeheimnis zurückgeben und nur
dessen Hash speichern.

#### Scenario: Erste Registrierung
- **WHEN** eine App mit gültigem App-Key und neuer Installations-ID die Registrierung aufruft
- **THEN** antwortet das System mit 201 und einem Installationsgeheimnis, das in keiner späteren Antwort wieder vorkommt

#### Scenario: Ungültiger App-Key
- **WHEN** die Registrierung mit einem unbekannten, deaktivierten oder widerrufenen App-Key aufgerufen wird
- **THEN** antwortet das System mit 401 und legt nichts an

#### Scenario: Erneute Registrierung derselben Installation
- **WHEN** eine bereits registrierte Installations-ID sich erneut registriert
- **THEN** erhält sie ein neues Geheimnis, das alte wird ungültig und ihre bestehenden Konversationen bleiben ihr zugeordnet

### Requirement: Zugriff nur mit Installationsgeheimnis

Alle Support-Endpunkte außer der Registrierung SHALL App-Key und Installationsgeheimnis verlangen. Eine Installation
MUST nur ihre eigenen Konversationen, Nachrichten und Anhänge sehen und ändern können.

#### Scenario: Fremde Konversation
- **WHEN** eine Installation die ID einer Konversation einer anderen Installation abruft
- **THEN** antwortet das System mit 404, ohne zu verraten, dass die Konversation existiert

#### Scenario: Falsches Geheimnis
- **WHEN** ein Aufruf eine gültige Installations-ID mit falschem Geheimnis sendet
- **THEN** antwortet das System mit 401

### Requirement: Identität ist die Installation

Konversationen SHALL ausschließlich an die Installation gebunden sein. Das System MUST keine Konten,
E-Mail-Adressen oder geräteübergreifende Kennungen von App-Nutzern verlangen.

#### Scenario: Neuinstallation
- **WHEN** ein Nutzer die App löscht, neu installiert und eine neue Installations-ID erhält
- **THEN** sieht er keine früheren Konversationen; diese bleiben im Posteingang des Teams bis zum Ende der Aufbewahrung erhalten

### Requirement: Konversation anlegen

Eine Installation SHALL beliebig viele Konversationen anlegen können, jede mit einer Kategorie (`problem`, `bug`,
`idea`, `question`), optionalem Betreff und einer ersten Nachricht. Wiederholte Anfragen mit demselben
`Idempotency-Key` MUST keine zweite Konversation erzeugen.

#### Scenario: Bug melden
- **WHEN** eine Installation eine Konversation mit Kategorie `bug` und Text anlegt
- **THEN** antwortet das System mit 201, die Konversation hat den Status `open` und erscheint im Posteingang des Teams

#### Scenario: Unbekannte Kategorie
- **WHEN** eine Konversation mit der Kategorie `rant` angelegt wird
- **THEN** antwortet das System mit 422 und nennt die erlaubten Kategorien

#### Scenario: Doppelte Anfrage nach Verbindungsabbruch
- **WHEN** die App dieselbe Anlage mit identischem `Idempotency-Key` zweimal sendet
- **THEN** gibt es genau eine Konversation, und beide Antworten nennen dieselbe ID

### Requirement: Nachrichten in einer Konversation

Eine Installation SHALL in eigenen Konversationen Nachrichten senden und den vollständigen Verlauf mit Antworten des
Teams abrufen können. Nachrichten MUST eine Längengrenze haben und dürfen nach dem Senden nicht geändert werden.

#### Scenario: Antwort des Nutzers
- **WHEN** eine Installation in einer Konversation mit Status `waiting_for_user` eine Nachricht sendet
- **THEN** speichert das System sie und setzt den Status auf `open`

#### Scenario: Zu lange Nachricht
- **WHEN** eine Nachricht die Längengrenze überschreitet
- **THEN** antwortet das System mit 422 und speichert nichts

#### Scenario: Erledigte Konversation wieder aufnehmen
- **WHEN** eine Installation in einer Konversation mit Status `resolved` schreibt
- **THEN** öffnet das System sie wieder mit Status `open`

### Requirement: Fotos als Anhang

Nachrichten von App-Nutzern SHALL bis zu einer festen Zahl von Bildern im Format JPEG oder PNG mit begrenzter Größe
enthalten können. Das System MUST eingebettete Metadaten wie EXIF, GPS und XMP vor dem Speichern entfernen.

#### Scenario: Foto mit Standortdaten
- **WHEN** ein Nutzer ein JPEG mit GPS-Koordinaten in den EXIF-Daten anhängt
- **THEN** enthält die gespeicherte Datei keine EXIF- und GPS-Daten mehr

#### Scenario: Falsches Format
- **WHEN** ein Anhang kein gültiges JPEG oder PNG ist, auch wenn der angegebene Inhaltstyp das behauptet
- **THEN** antwortet das System mit 422 und speichert den Anhang nicht

#### Scenario: Zu viele oder zu große Anhänge
- **WHEN** eine Nachricht mehr Bilder als erlaubt oder ein zu großes Bild enthält
- **THEN** antwortet das System mit 413 bzw. 422 und speichert die Nachricht nicht

### Requirement: Diagnose-Kontext

Hat der Nutzer dem Anhängen von Diagnosedaten zugestimmt, SHALL das System zur Nachricht einen Kontext festhalten:
Version, Build, Plattform, Betriebssystem, Funktionszustand, die letzten Ereignisse der Sitzung und die letzten Fehler
der Installation. Ohne Zustimmung MUST nur Plattform und App-Version gespeichert werden.

#### Scenario: Bug mit Diagnose
- **WHEN** eine Nachricht mit Zustimmung zur Diagnose und der aktuellen Sitzungs-ID gesendet wird
- **THEN** zeigt das Team zur Nachricht Version, Gerät, Funktionszustand, die letzten Ereignisse dieser Sitzung und die letzten Fehler

#### Scenario: Ohne Zustimmung
- **WHEN** der Nutzer die Diagnose abgewählt hat
- **THEN** speichert das System zur Nachricht nur Plattform und App-Version

### Requirement: Eigener App-Zustand

Mit Zustimmung zur Diagnose SHALL die App einen eigenen Zustand als JSON-Objekt mit begrenzter Größe mitsenden
können. Das System MUST darin erkannte personenbezogene Werte wie E-Mail-Adressen und Telefonnummern vor dem
Speichern maskieren.

#### Scenario: Zustand mit E-Mail-Adresse
- **WHEN** der mitgesendete Zustand den Wert `max@example.com` enthält
- **THEN** speichert das System den Wert maskiert

#### Scenario: Zu großer Zustand
- **WHEN** der Zustand die Größengrenze überschreitet
- **THEN** speichert das System die Nachricht ohne den Zustand und vermerkt, dass er verworfen wurde

### Requirement: Neue Nachrichten abfragen

Unter `GET /api/v0/support/state` SHALL eine Installation die Zahl ungelesener Antworten, die Konversationen mit
neuen Antworten und fällige Ankündigungen abrufen können. Das System MUST einen `ETag` liefern und bei unverändertem
Stand mit 304 ohne Inhalt antworten.

#### Scenario: Nichts Neues
- **WHEN** die App den Stand mit dem `ETag` der letzten Antwort abfragt und sich nichts geändert hat
- **THEN** antwortet das System mit 304

#### Scenario: Neue Antwort des Teams
- **WHEN** das Team seit der letzten Abfrage geantwortet hat
- **THEN** enthält die Antwort die Zahl ungelesener Antworten und die betroffene Konversation mit einer kurzen Vorschau

#### Scenario: Antwort gelesen
- **WHEN** die App eine Konversation als gelesen meldet
- **THEN** zählt der nächste Stand deren Antworten nicht mehr als ungelesen

### Requirement: Rate-Limits pro Installation

Das System SHALL pro Installation feste Grenzen für neue Konversationen, Nachrichten und Anhänge je Zeitraum
durchsetzen und zusätzlich eine Grenze pro App-Key. Bei Überschreitung MUST es mit 429 und `Retry-After` antworten.

#### Scenario: Zu viele Nachrichten
- **WHEN** eine Installation innerhalb einer Stunde mehr Nachrichten sendet als erlaubt
- **THEN** antwortet das System mit 429 und `Retry-After` und speichert die überzähligen Nachrichten nicht

### Requirement: Stiller Shadow-Ban

Für eine gesperrte Installation SHALL das System neue Konversationen und Nachrichten wie gewohnt bestätigen, sie aber
verborgen speichern. Verborgene Inhalte MUST weder im Posteingang noch in Benachrichtigungen, Feedback-Hub, API oder
MCP erscheinen, außer in der ausdrücklichen Ansicht gesperrter Installationen.

#### Scenario: Gesperrter Nutzer schreibt
- **WHEN** eine gesperrte Installation eine Nachricht sendet
- **THEN** antwortet das System mit 201 wie bei jeder Nachricht, das Team wird nicht benachrichtigt und die Nachricht fehlt im Posteingang

#### Scenario: Gesperrter Nutzer sieht seinen Verlauf
- **WHEN** eine gesperrte Installation ihre Konversation abruft
- **THEN** sieht sie ihre eigenen Nachrichten, aber keinen Hinweis auf die Sperre

### Requirement: Aufbewahrung

Das System SHALL Konversationen, die erledigt oder seit einer pro Arbeitsbereich einstellbaren Zahl von Tagen inaktiv
sind, samt Nachrichten, Anhängen und Diagnose-Kontext automatisch löschen. Der Standard MUST 365 Tage sein.

#### Scenario: Frist abgelaufen
- **WHEN** die letzte Nachricht einer Konversation länger zurückliegt als die eingestellte Frist
- **THEN** löscht die Wartung die Konversation mit allen Nachrichten und Anhängen

### Requirement: Löschung mit der Installation

Werden die Nutzungsdaten einer Installation oder einer App gelöscht, SHALL das System auch deren Support-Daten löschen:
Registrierung, Konversationen, Nachrichten, Anhänge, Push-Tokens und Ankündigungs-Zustand.

#### Scenario: Installation löschen
- **WHEN** ein Admin die Daten einer Installation über die Nutzungsanalyse löscht
- **THEN** gibt es danach für diese Installation keine Konversationen, Anhänge und Push-Tokens mehr

#### Scenario: Löschung aus der App
- **WHEN** die App `DELETE /api/v0/support/installation` mit gültigem Geheimnis aufruft
- **THEN** löscht das System alle Support-Daten dieser Installation und antwortet mit 204

### Requirement: Mandanten- und App-Trennung

Support-Daten SHALL im Schema des Mandanten liegen und nur über den App-Key der zugehörigen App erreichbar sein. Ein
App-Key einer App MUST keine Konversationen einer anderen App desselben oder eines anderen Mandanten erreichen.

#### Scenario: App-Key einer anderen App
- **WHEN** eine Installation mit dem App-Key von App B eine Konversation aufruft, die unter App A angelegt wurde
- **THEN** antwortet das System mit 404
