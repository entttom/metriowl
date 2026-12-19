# Spec Delta

## MODIFIED Requirements

### Requirement: Fähigkeiten

Die Liste der Fähigkeiten SHALL nur Namen enthalten, die auf dieser Instanz tatsächlich nutzbar sind. Ist eine
Fähigkeit serverweit abgeschaltet oder im Demo-Modus gesperrt, MUST ihr Name fehlen.

#### Scenario: Geräte-Anmeldung serverweit abgeschaltet
- **WHEN** der Betreiber die Geräte-Anmeldung für die ganze Instanz abgeschaltet hat
- **THEN** fehlt `device-sign-in` in der Liste

#### Scenario: Demo-Modus
- **WHEN** die Instanz im Demo-Modus läuft
- **THEN** fehlen `device-push`, `refresh-signals` und `support-github`, und `device-sign-in` ist vorhanden

#### Scenario: GitHub-Gespräche
- **WHEN** eine Instanz GitHub-Gespräche im Support-Posteingang unterstützt und nicht im Demo-Modus läuft
- **THEN** enthält die Liste `support-github`, und die Support-Operationen liefern Kanal und GitHub-Angaben
