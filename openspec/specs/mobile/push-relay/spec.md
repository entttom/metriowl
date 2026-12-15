# mobile/push-relay Specification

## Purpose

Beschreibt das Push-Relay zwischen selbst betriebenen MetriOwl-Instanzen und den Push-Diensten von Apple und Google:
wie Geräte Adressen erhalten, wie das Relay Anfragen annimmt und weiterreicht, welche Grenzen gelten und was es
über Inhalte und Geräte weiß.

## Requirements

### Requirement: Adresse für ein Gerät

Das Relay SHALL einer App für ein Geräte-Token eine Adresse ausstellen, die an Plattform, Art (`alert` oder
`signal`), Umgebung, App-Kennung und den öffentlichen Absenderschlüssel genau eines Arbeitsbereichs gebunden ist.
Die Adresse MUST für alle außer dem Relay unlesbar sein und das Geräte-Token nicht erkennen lassen.

#### Scenario: Adresse anfordern
- **WHEN** eine App Token, Plattform, Art, App-Kennung und Absenderschlüssel sendet
- **THEN** antwortet das Relay mit einer Adresse, die nur unter dem Relay gültig ist

#### Scenario: Unbekannte App-Kennung
- **WHEN** die Anfrage eine App-Kennung nennt, die nicht auf der Erlaubnisliste des Relays steht
- **THEN** antwortet das Relay mit 400 und stellt keine Adresse aus

#### Scenario: Ungültiger Absenderschlüssel
- **WHEN** der Absenderschlüssel kein gültiger P-256-Schlüssel ist
- **THEN** antwortet das Relay mit 400

### Requirement: Annahme nur vom gebundenen Absender

Das Relay SHALL eine Anfrage an eine Adresse nur annehmen, wenn sie mit dem Absenderschlüssel signiert ist, an den
die Adresse gebunden ist, und die Signatur für das Relay ausgestellt und nicht abgelaufen ist.

#### Scenario: Richtiger Absender
- **WHEN** eine Instanz eine gültig signierte Anfrage an eine ihrer Adressen sendet
- **THEN** nimmt das Relay sie an und antwortet mit 201

#### Scenario: Fremder Absender
- **WHEN** eine Anfrage mit einem anderen Schlüssel signiert ist als dem der Adresse
- **THEN** antwortet das Relay mit 403 und reicht nichts weiter

#### Scenario: Abgelaufene Signatur
- **WHEN** die Signatur abgelaufen oder für ein anderes Ziel ausgestellt ist
- **THEN** antwortet das Relay mit 403

#### Scenario: Unlesbare Adresse
- **WHEN** die Adresse verändert wurde oder mit einem nicht mehr gültigen Schlüssel erzeugt ist
- **THEN** antwortet das Relay mit 404

### Requirement: Inhalte bleiben verschlossen

Das Relay SHALL den verschlüsselten Inhalt einer Meldung unverändert weiterreichen und MUST ihn nicht entschlüsseln
können. Sichtbar sind ihm nur Adresse, Größe, Dringlichkeit, Gültigkeitsdauer und das Merkmal zum Ersetzen.

#### Scenario: Meldung weiterreichen
- **WHEN** das Relay eine Meldung annimmt
- **THEN** erhält der Push-Dienst genau die verschlüsselten Bytes der Instanz und einen neutralen Ersatztext ohne Inhalt der Meldung

### Requirement: Zustellung an Apple

Das Relay SHALL Meldungen an Apple-Geräte so übergeben, dass die App sie vor der Anzeige entschlüsseln kann, und
die Dringlichkeit auf die Unterbrechungsstufe abbilden: hoch auf zeitkritisch, normal auf aktiv, niedrig auf passiv.
Signale MUST als Aktualisierung für Widgets ohne sichtbare Meldung übergeben werden.

#### Scenario: Dringliche Meldung
- **WHEN** eine Anfrage der Art `alert` die Dringlichkeit hoch trägt
- **THEN** übergibt das Relay sie als zeitkritische, veränderbare Meldung

#### Scenario: Bericht
- **WHEN** eine Anfrage der Art `alert` die Dringlichkeit niedrig trägt
- **THEN** übergibt das Relay sie als passive Meldung

#### Scenario: Signal
- **WHEN** eine Anfrage an eine Adresse der Art `signal` eintrifft
- **THEN** übergibt das Relay sie als Widget-Aktualisierung ohne Ton, Text und Zähler

### Requirement: Zustellung an Google

Das Relay SHALL Meldungen an Android-Geräte als Datennachricht übergeben, die die App selbst entschlüsselt und
anzeigt, mit hoher Priorität nur bei hoher Dringlichkeit. Signale MUST als Datennachricht ohne Inhalt mit normaler
Priorität übergeben werden.

#### Scenario: Hinweis
- **WHEN** eine Anfrage der Art `alert` die Dringlichkeit normal trägt
- **THEN** übergibt das Relay eine Datennachricht mit normaler Priorität

#### Scenario: Ersetzen älterer Hinweise
- **WHEN** zwei Anfragen an dieselbe Adresse dasselbe Merkmal zum Ersetzen tragen und das Gerät nicht erreichbar ist
- **THEN** hält der Push-Dienst nur die jüngere vor

### Requirement: Rückmeldung über Erfolg und Fehler

Das Relay SHALL das Ergebnis des Push-Dienstes eindeutig zurückgeben: 201 bei Annahme, 410 bei einem abgemeldeten
Geräte-Token, 429 mit `Retry-After` bei Drosselung und 502 oder 503 bei einer Störung des Push-Dienstes. Fehlertexte
MUST keine Tokens, Schlüssel oder Antworten des Push-Dienstes im Wortlaut enthalten.

#### Scenario: Token abgemeldet
- **WHEN** der Push-Dienst das Geräte-Token als nicht mehr gültig meldet
- **THEN** antwortet das Relay der Instanz mit 410

#### Scenario: Push-Dienst gestört
- **WHEN** der Push-Dienst nicht erreichbar ist oder einen Serverfehler meldet
- **THEN** antwortet das Relay mit 502 oder 503, und die Instanz darf es erneut versuchen

#### Scenario: Plattform nicht eingerichtet
- **WHEN** für die Plattform einer Adresse keine Zugangsdaten hinterlegt sind
- **THEN** antwortet das Relay mit 503

### Requirement: Grenzen

Das Relay SHALL Inhalte über 3072 Bytes mit 413 ablehnen, Anfragen der Art `signal` mit Inhalt mit 400 und Anfragen
je Adresse und je Herkunft begrenzen. Überschreitungen MUST mit 429 und `Retry-After` beantwortet werden.

#### Scenario: Zu großer Inhalt
- **WHEN** eine Meldung mit 4000 Bytes Inhalt eintrifft
- **THEN** antwortet das Relay mit 413 und reicht nichts weiter

#### Scenario: Signal mit Inhalt
- **WHEN** eine Anfrage an eine Adresse der Art `signal` einen Inhalt trägt
- **THEN** antwortet das Relay mit 400

#### Scenario: Zu viele Anfragen an eine Adresse
- **WHEN** eine Adresse mehr Anfragen erhält, als die Grenze erlaubt
- **THEN** antwortet das Relay mit 429 und `Retry-After`

### Requirement: Keine Speicherung

Das Relay SHALL ohne Datenbank arbeiten und weder Inhalte noch Geräte-Tokens, Adressen oder Absenderschlüssel
dauerhaft speichern. Protokolle MUST nur Zeitpunkt, Plattform, Art, Größe und Ergebnis enthalten.

#### Scenario: Neustart
- **WHEN** das Relay neu startet
- **THEN** sind alle zuvor ausgestellten Adressen weiter gültig, ohne dass etwas wiederhergestellt wird

#### Scenario: Blick ins Protokoll
- **WHEN** jemand die Protokolle des Relays liest
- **THEN** findet er darin weder Tokens noch Adressen, Schlüssel oder Inhalte

### Requirement: Wechsel des Adress-Schlüssels

Das Relay SHALL mehrere Schlüssel für Adressen gleichzeitig annehmen können, damit der Betreiber den Schlüssel
wechseln kann, ohne bestehende Adressen sofort ungültig zu machen.

#### Scenario: Alter und neuer Schlüssel
- **WHEN** der Betreiber einen neuen Schlüssel hinzufügt und den alten vorerst behält
- **THEN** gelten alte Adressen weiter, und neue Adressen entstehen mit dem neuen Schlüssel

#### Scenario: Alter Schlüssel entfernt
- **WHEN** der Betreiber den alten Schlüssel entfernt
- **THEN** antwortet das Relay für Adressen dieses Schlüssels mit 404, und die App fordert beim nächsten Start eine neue Adresse an

### Requirement: Erreichbarkeit

Das Relay SHALL unter einer eigenen Adresse eine Zustandsabfrage bieten, die ohne Zugang beantwortet wird und keine
Angaben über Instanzen oder Geräte macht.

#### Scenario: Zustandsabfrage
- **WHEN** eine Überwachung die Zustandsabfrage aufruft
- **THEN** antwortet das Relay mit 200 und nennt nur, ob es läuft und welche Plattformen eingerichtet sind

### Requirement: Getrennte Betriebsart

Ein Prozess in der Betriebsart Relay SHALL nur die Endpunkte des Relays anbieten und keine Datenbank benötigen. Ein
Prozess in der normalen Betriebsart MUST die Endpunkte des Relays nicht anbieten.

#### Scenario: Relay ohne Datenbank
- **WHEN** der Dienst in der Betriebsart Relay ohne Datenbankverbindung startet
- **THEN** läuft er, und Aufrufe von Weboberfläche oder REST-API einer Instanz enden mit 404

#### Scenario: Normale Instanz
- **WHEN** jemand die Endpunkte des Relays an einer normalen Instanz aufruft
- **THEN** antwortet sie mit 404
