## ADDED Requirements

### Requirement: Ankündigungen ohne Installations-ID

Das System SHALL Apps ohne Installations-ID die veröffentlichten Ankündigungen im Zeitfenster liefern, die zu Plattform,
Version und Sprache der Anfrage passen, und dafür nur den App-Key verlangen. Über die Anfrage MUST das System nichts
speichern, was ein Gerät betrifft.

#### Scenario: Passende Version
- **WHEN** eine App ohne Installations-ID mit Version 1.2.0 fragt und eine Ankündigung auf 1.2 eingeschränkt ist
- **THEN** enthält die Antwort die Ankündigung, und es entsteht keine Installation

#### Scenario: Land oder Feature-Flag
- **WHEN** eine Ankündigung auf ein Land oder einen Feature-Flag eingeschränkt ist
- **THEN** fehlt sie in der Antwort an Apps ohne Installations-ID

#### Scenario: Unbekannter Schlüssel
- **WHEN** der App-Key fehlt oder unbekannt ist
- **THEN** antwortet das System mit 401

### Requirement: Zählung ohne Installations-ID

Meldungen von Apps ohne Installations-ID SHALL je Ankündigung nur Summen für angezeigt, geschlossen und angetippt erhöhen.
Web und API MUST diese Summen zusammen mit den Zahlen der Installationen zeigen.

#### Scenario: Beide Wege
- **WHEN** eine Installation und eine App ohne Installations-ID dieselbe Ankündigung als angezeigt melden
- **THEN** zeigt die Ankündigung zwei Anzeigen, und nur zur Installation gibt es einen Beleg
