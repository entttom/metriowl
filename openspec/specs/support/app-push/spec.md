# support/app-push Specification

## Purpose

Beschreibt den optionalen Push an App-Nutzer über Apple Push Notification service und Firebase Cloud Messaging: wie
Admins Zugangsdaten pro App hinterlegen, wie Apps Geräte-Tokens melden und wann MetriOwl Push-Nachrichten sendet.

## Requirements

### Requirement: Push ist optional

Support und Ankündigungen SHALL ohne Push vollständig funktionieren. Ohne hinterlegte Zugangsdaten oder ohne Token
einer Installation MUST das System keinen Push versuchen und keine Fehler dafür erzeugen.

#### Scenario: App ohne Push
- **WHEN** das Team antwortet und für die App keine Push-Zugangsdaten hinterlegt sind
- **THEN** speichert das System die Antwort, und die App sieht sie bei der nächsten Abfrage

### Requirement: Zugangsdaten pro App

Admins SHALL pro App APNs-Zugangsdaten (Schlüssel `.p8`, Key-ID, Team-ID, Bundle-ID, Umgebung) und FCM-Zugangsdaten
(Service-Account-JSON) hinterlegen, testen und entfernen können. Geheime Teile MUST verschlüsselt gespeichert und nie
wieder angezeigt werden.

#### Scenario: APNs-Schlüssel speichern
- **WHEN** ein Admin einen APNs-Schlüssel speichert
- **THEN** zeigt das Web danach nur Key-ID, Team-ID, Bundle-ID und Umgebung, nie den Schlüssel, und protokolliert `support.push_credentials_updated`

#### Scenario: Ungültige Zugangsdaten
- **WHEN** ein Admin Zugangsdaten testet, die der Anbieter ablehnt
- **THEN** zeigt das System eine verständliche Meldung ohne rohe Antwort des Anbieters

### Requirement: Geräte-Token melden

Eine registrierte Installation SHALL ihr Push-Token mit Anbieter (`apns` oder `fcm`) und Umgebung melden und wieder
abmelden können. Pro Installation MUST höchstens ein Token gelten; ein neues ersetzt das alte.

#### Scenario: Token erneuert
- **WHEN** eine Installation ein neues Token meldet
- **THEN** verwendet das System ab sofort nur das neue Token

### Requirement: Push bei Antwort des Teams

Antwortet das Team in einer Konversation, SHALL das System an die Installation mit gültigem Token einen Push mit kurzer
Vorschau in der Sprache des Geräts senden. Der Push MUST eine Kennung der Konversation tragen, damit die App sie direkt
öffnen kann.

#### Scenario: Antwort mit Push
- **WHEN** ein Editor antwortet und die Installation ein gültiges APNs-Token hat
- **THEN** sendet das System einen Push mit Vorschau und Konversations-ID, und der Zähler ungelesener Antworten der App ist korrekt

#### Scenario: Interne Notiz
- **WHEN** ein Editor nur eine interne Notiz anlegt
- **THEN** sendet das System keinen Push

### Requirement: Push für Ankündigungen nur auf Wunsch

Ankündigungen SHALL nur dann zusätzlich per Push verschickt werden, wenn der Admin das für die Ankündigung einschaltet.
Das System MUST dafür nur Installationen berücksichtigen, die der App Push für Ankündigungen erlaubt haben.

#### Scenario: Ankündigung ohne Push-Option
- **WHEN** eine Ankündigung ohne Push-Option veröffentlicht wird
- **THEN** sendet das System keinen Push und die Ankündigung erscheint beim nächsten App-Start

### Requirement: Fehlerbehandlung beim Versand

Der Versand SHALL im Hintergrund mit begrenzten Wiederholungen laufen. Meldet der Anbieter ein Token als ungültig,
MUST das System es entfernen; abgelehnte Zugangsdaten MUST als Warnung in den Einstellungen erscheinen.

#### Scenario: Token abgelaufen
- **WHEN** APNs für ein Token mit „Unregistered“ antwortet
- **THEN** entfernt das System das Token und versucht keinen weiteren Push an diese Installation

#### Scenario: Zugangsdaten widerrufen
- **WHEN** FCM den Service-Account ablehnt
- **THEN** zeigt die Push-Einstellung der App eine Warnung, und die Antworten bleiben über die normale Abfrage erreichbar
