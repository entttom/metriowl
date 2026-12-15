# mobile/server-compatibility Specification

## Purpose

Beschreibt die öffentliche Auskunft einer Instanz über Version, API-Stand und Fähigkeiten, mit der Apps aus dem Store
vor der Anmeldung erkennen, ob und wie weit sie mit dieser Instanz arbeiten können.

## Requirements

### Requirement: Öffentliche Auskunft

Das System SHALL unter `GET /api/v1/meta` ohne Zugang den Namen des Dienstes, die Serverversion, den API-Stand als
ganze Zahl, die Liste der Fähigkeiten, die Adresse des Push-Relays und die Angabe liefern, ob die Instanz im
Demo-Modus läuft. Die Antwort MUST nichts über Arbeitsbereiche, Personen oder deren Einstellungen enthalten.

#### Scenario: Abruf ohne Zugang
- **WHEN** eine App `GET /api/v1/meta` ohne Token aufruft
- **THEN** antwortet das System mit 200 und den genannten Angaben

#### Scenario: Einstellungen eines Arbeitsbereichs bleiben verborgen
- **WHEN** ein Arbeitsbereich den Schalter „Mobile Apps erlauben“ ausgeschaltet hat
- **THEN** ist die Antwort dieselbe wie zuvor und verrät weder den Arbeitsbereich noch seinen Schalter

### Requirement: Fähigkeiten

Die Liste der Fähigkeiten SHALL nur Namen enthalten, die auf dieser Instanz tatsächlich nutzbar sind. Ist eine
Fähigkeit serverweit abgeschaltet oder im Demo-Modus gesperrt, MUST ihr Name fehlen.

#### Scenario: Geräte-Anmeldung serverweit abgeschaltet
- **WHEN** der Betreiber die Geräte-Anmeldung für die ganze Instanz abgeschaltet hat
- **THEN** fehlt `device-sign-in` in der Liste

#### Scenario: Demo-Modus
- **WHEN** die Instanz im Demo-Modus läuft
- **THEN** fehlen `device-push` und `refresh-signals`, und `device-sign-in` ist vorhanden

### Requirement: Verlässlichkeit über Versionen hinweg

Der API-Stand SHALL mit neuen Versionen nur steigen, und ein einmal veröffentlichter Name einer Fähigkeit MUST sein
Verhalten behalten. Ändert sich ein Verhalten unverträglich, MUST es einen neuen Namen erhalten.

#### Scenario: Neue Fähigkeit
- **WHEN** eine neue Serverversion eine Fähigkeit ergänzt
- **THEN** steigt der API-Stand, und alle bisherigen Namen bleiben mit unverändertem Verhalten in der Liste

### Requirement: Schonender Abruf

Die Auskunft SHALL für kurze Zeit zwischenspeicherbar sein und denselben Grenzwerten je Herkunft unterliegen wie die
übrigen Maschinen-Endpunkte.

#### Scenario: Wiederholter Abruf
- **WHEN** eine App die Auskunft innerhalb von 5 Minuten erneut abruft
- **THEN** erlaubt die Antwort, die zwischengespeicherte Fassung zu verwenden

#### Scenario: Zu viele Abrufe
- **WHEN** eine Herkunft die Grenze für Aufrufe überschreitet
- **THEN** antwortet das System mit 429 und `Retry-After`
