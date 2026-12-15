# mobile/device-sign-in Specification

## Purpose

Beschreibt, wie sich Geräte mit den MetriOwl-Apps an einer Instanz anmelden, welche Rechte eine Geräte-Sitzung hat,
wie lange sie gilt, wodurch sie endet und wie Personen und Admins angemeldete Geräte sehen und entfernen.

## Requirements

### Requirement: Anmeldung über den Browser

Die Anmeldung eines Geräts SHALL über die Anmeldeseite der Instanz im Browser laufen (Autorisierungscode mit PKCE,
Verfahren S256). Die App MUST nie Passwort, 2FA-Code oder Passkey der Person erhalten.

#### Scenario: Erfolgreiche Anmeldung
- **WHEN** eine Person sich im Browser anmeldet, das Gerät bestätigt und die App den erhaltenen Code mit ihrem Verifier einlöst
- **THEN** erhält die App ein Zugriffstoken und ein Erneuerungstoken, und das Gerät erscheint in der Liste der angemeldeten Geräte

#### Scenario: Anfrage ohne PKCE
- **WHEN** eine Anmeldeanfrage ohne `code_challenge` mit dem Verfahren S256 eintrifft
- **THEN** lehnt das System sie ab und stellt keinen Code aus

#### Scenario: Code zweimal eingelöst
- **WHEN** ein Code ein zweites Mal oder später als 60 Sekunden nach dem Ausstellen eingelöst wird
- **THEN** scheitert der Tausch, und es entsteht keine weitere Sitzung

### Requirement: Nur hinterlegte Apps

Eine Geräte-Sitzung SHALL nur für die in der Instanz hinterlegten MetriOwl-Apps entstehen, und der Code MUST nur an
deren hinterlegte Rücksprungadresse gehen. Dynamisch registrierte Clients und KI-Apps MUST keine Geräte-Sitzung
erhalten.

#### Scenario: KI-App fordert eine Geräte-Sitzung
- **WHEN** ein dynamisch registrierter Client eine Anmeldung für die REST-API anfordert
- **THEN** lehnt das System die Anfrage ab, ohne die Person weiterzuleiten

#### Scenario: Fremde Rücksprungadresse
- **WHEN** eine Anfrage die Kennung einer hinterlegten App mit einer anderen Rücksprungadresse sendet
- **THEN** zeigt das System eine Fehlerseite und leitet nirgendwohin weiter

### Requirement: Bestätigung des Geräts

Vor dem Ausstellen SHALL die Person auf einer Seite der Instanz das Gerät bestätigen, die Gerätename, Plattform und
App-Version zeigt. Die Bestätigung MUST eine höchstens 10 Minuten alte Anmeldung verlangen; Ablehnen MUST die Anfrage
beenden, ohne dass ein Gerät entsteht.

#### Scenario: Bestätigen
- **WHEN** eine frisch angemeldete Person auf der Bestätigungsseite „Anmelden“ wählt
- **THEN** stellt das System den Code aus und leitet zur App zurück

#### Scenario: Ablehnen
- **WHEN** die Person „Ablehnen“ wählt
- **THEN** erhält die App den Fehler `access_denied`, und in der Geräteliste erscheint nichts

#### Scenario: Ältere Anmeldung
- **WHEN** die Anmeldung der Person älter als 10 Minuten ist
- **THEN** verlangt die Seite vor der Bestätigung das Passwort oder einen 2FA-Code

### Requirement: Rechte einer Geräte-Sitzung

Eine Geräte-Sitzung SHALL als die angemeldete Person handeln: mit ihrer aktuellen Rolle, ihrem App-Zugriff und ihrem
Finanzzugriff wie in der Weboberfläche. Die Berechtigungsmatrix für API-Tokens und KI-Apps MUST für Geräte-Sitzungen
nicht gelten.

#### Scenario: Matrix schränkt die App nicht ein
- **WHEN** der Admin `support:write` in der Matrix für Editoren ausgeschaltet hat und ein Editor in der App auf eine Konversation antwortet
- **THEN** nimmt das System die Antwort an, wie es sie im Web annehmen würde

#### Scenario: App ohne Zugriff
- **WHEN** eine Person in der App Reviews einer App abruft, auf die sie keinen Zugriff hat
- **THEN** liefert das System diese Reviews nicht

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff in der App Umsatzdaten abruft
- **THEN** erhält sie keine Beträge, genau wie im Web

### Requirement: Kein Verwalten über Geräte

Über eine Geräte-Sitzung SHALL keine Aktion mit einer `manage`-Berechtigung und keine Aktion ausführbar sein, die im
Web eine Bestätigung mit Passwort oder 2FA verlangt. Das System MUST solche Aufrufe mit 403 ablehnen und die
Geräte-Sitzung als Grund nennen.

#### Scenario: Admin will in der App eine Installation sperren
- **WHEN** das Gerät eines Admins eine Installation sperren will
- **THEN** antwortet das System mit 403 `missing_permission`, und die Installation bleibt unverändert

#### Scenario: Auskunft über die eigenen Berechtigungen
- **WHEN** ein Gerät `GET /api/v1/permissions/me` aufruft
- **THEN** fehlen alle `manage`-Berechtigungen mit dem Grund `device_session`

### Requirement: Bindung an die REST-API

Die Tokens einer Geräte-Sitzung SHALL nur an der REST-API gelten. Der MCP-Endpunkt MUST sie ablehnen, und
Geräte-Sitzungen MUST in der Liste der verbundenen KI-Apps nicht erscheinen.

#### Scenario: Geräte-Token am MCP-Endpunkt
- **WHEN** das Zugriffstoken einer Geräte-Sitzung an `/api/mcp` gesendet wird
- **THEN** antwortet das System mit 401

#### Scenario: Liste der KI-Verbindungen
- **WHEN** ein Admin die verbundenen KI-Apps öffnet
- **THEN** stehen dort keine Geräte, und in der Geräteliste stehen keine KI-Apps

### Requirement: Lebensdauer

Ein Zugriffstoken SHALL höchstens eine Stunde gelten und sich mit einem Erneuerungstoken ersetzen lassen, das bei
jeder Verwendung wechselt. Eine Geräte-Sitzung MUST enden, wenn sie 90 Tage lang nicht verwendet wurde; eine feste
Höchstdauer hat sie nicht.

#### Scenario: Regelmäßige Nutzung
- **WHEN** ein Gerät über ein Jahr hinweg mindestens alle 90 Tage verwendet wird
- **THEN** bleibt es ohne erneute Anmeldung angemeldet

#### Scenario: Lange nicht verwendet
- **WHEN** ein Gerät 91 Tage lang nicht verwendet wurde und sein Erneuerungstoken einlöst
- **THEN** lehnt das System ab, und das Gerät steht nicht mehr in der Geräteliste

#### Scenario: Altes Erneuerungstoken wiederverwendet
- **WHEN** ein bereits ersetztes Erneuerungstoken nach Ablauf der kurzen Toleranz erneut eingelöst wird
- **THEN** beendet das System die ganze Geräte-Sitzung

### Requirement: Sofortiges Ende

Eine Geräte-Sitzung SHALL sofort enden, wenn die Person ihr Passwort ändert, ihre 2FA neu einrichtet oder entfernt,
eine andere Rolle erhält oder deaktiviert wird, wenn das Gerät entfernt wird oder der Arbeitsbereich deaktiviert
wird. Der nächste Aufruf des Geräts MUST mit 401 scheitern.

#### Scenario: Passwort geändert
- **WHEN** eine Person im Web ihr Passwort ändert
- **THEN** scheitert der nächste Aufruf jedes ihrer Geräte mit 401, und die Geräte sind aus der Liste verschwunden

#### Scenario: Rolle geändert
- **WHEN** ein Admin einer Person eine andere Rolle gibt
- **THEN** muss sich die Person auf ihren Geräten neu anmelden

### Requirement: Schalter pro Arbeitsbereich

Jeder Arbeitsbereich SHALL einen Schalter „Mobile Apps erlauben“ haben, der standardmäßig an ist und den nur Admins
ändern. Ausschalten MUST alle Geräte-Sitzungen des Arbeitsbereichs sofort beenden und neue Anmeldungen ablehnen;
Einschalten MUST im Web mit Passwort oder 2FA-Code bestätigt werden.

#### Scenario: Bestehender Arbeitsbereich nach dem Update
- **WHEN** eine Instanz auf eine Version mit Geräte-Anmeldung aktualisiert wird
- **THEN** können sich Personen bestehender Arbeitsbereiche anmelden, ohne dass ein Admin etwas einstellt

#### Scenario: Ausschalten
- **WHEN** ein Admin den Schalter ausschaltet
- **THEN** scheitert der nächste Aufruf jedes Geräts des Arbeitsbereichs mit 401, und die Bestätigungsseite zeigt statt der Bestätigung einen Hinweis an den Admin

#### Scenario: Einschalten ohne Bestätigung
- **WHEN** ein Admin den Schalter einschalten will, ohne Passwort oder 2FA-Code zu bestätigen
- **THEN** bleibt der Schalter aus

### Requirement: Angemeldete Geräte

Jede Person SHALL unter Sicherheit ihre angemeldeten Geräte mit Name, Plattform, App-Version, Anmeldezeit und letzter
Verwendung sehen und einzeln entfernen können. Admins SHALL die Geräte aller Personen ihres Arbeitsbereichs sehen
und entfernen können.

#### Scenario: Eigenes Gerät entfernen
- **WHEN** eine Person eines ihrer Geräte entfernt
- **THEN** ist dieses Gerät abgemeldet, ihre anderen Geräte bleiben angemeldet

#### Scenario: Admin entfernt ein Gerät
- **WHEN** ein Admin das Gerät eines Mitglieds entfernt
- **THEN** ist das Gerät abgemeldet, und das Aktivitätsprotokoll nennt den Admin

#### Scenario: Fremde Geräte bleiben verborgen
- **WHEN** ein Mitglied ohne Admin-Rolle oder ein Admin eines anderen Arbeitsbereichs die Geräteliste öffnet
- **THEN** sieht es nur die eigenen Geräte beziehungsweise keine Geräte des fremden Arbeitsbereichs

### Requirement: Mehrere Geräte

Eine Person SHALL bis zu 10 Geräte gleichzeitig angemeldet haben können, jedes mit eigener Sitzung. Eine weitere
Anmeldung MUST abgelehnt werden, mit dem Hinweis, zuerst ein Gerät zu entfernen.

#### Scenario: Telefon und Tablet
- **WHEN** eine Person sich auf einem zweiten Gerät anmeldet
- **THEN** bleiben beide Geräte angemeldet und erscheinen getrennt in der Liste

#### Scenario: Elftes Gerät
- **WHEN** eine Person mit 10 angemeldeten Geräten ein weiteres bestätigen will
- **THEN** stellt das System keinen Code aus und nennt den Grund auf der Bestätigungsseite

### Requirement: Auskunft und Abmelden für das Gerät

Eine Geräte-Sitzung SHALL ihre eigenen Angaben lesen, Name, App-Version, Betriebssystemversion und Sprache
aktualisieren und sich abmelden können. Abmelden MUST die Sitzung beenden und das Push-Ziel des Geräts entfernen.

#### Scenario: Abmelden in der App
- **WHEN** ein Gerät sich abmeldet
- **THEN** sind seine Tokens ungültig, es steht nicht mehr in der Liste und erhält keine Meldungen mehr

#### Scenario: Neue App-Version
- **WHEN** ein Gerät nach einem App-Update seine neue Version meldet
- **THEN** zeigt die Geräteliste die neue Version

### Requirement: Geräte über API-Zugänge verwalten

Mit wirksamer Berechtigung `security:manage` SHALL ein API-Token oder eine KI-Verbindung die Geräte des
Arbeitsbereichs auflisten, einzelne entfernen und den Schalter ausschalten können. Das Einschalten MUST der
Weboberfläche vorbehalten bleiben.

#### Scenario: Token listet Geräte
- **WHEN** ein Token mit `security:manage` die Geräte abruft
- **THEN** enthält die Antwort alle Geräte des Arbeitsbereichs ohne Tokens oder andere Geheimnisse

#### Scenario: Einschalten über die API
- **WHEN** ein Token mit `security:manage` den Schalter einschalten will
- **THEN** antwortet das System mit 403 `confirmation_required`

### Requirement: Nachvollziehbarkeit

Anmeldung, Abmeldung, Entfernen eines Geräts und Änderungen am Schalter SHALL im Aktivitätsprotokoll stehen. Jede
verändernde Aktion einer Geräte-Sitzung MUST dort mit dem Gerät als Akteur (`app:<Geräte-ID>`) und demselben
Ereignisnamen wie im Web erscheinen.

#### Scenario: Anmeldung im Protokoll
- **WHEN** eine Person ein Gerät anmeldet
- **THEN** steht im Protokoll ein Ereignis mit Gerätename und Plattform, aber ohne Tokens

#### Scenario: Antwort aus der App
- **WHEN** ein Gerät eine Antwort auf ein Review veröffentlicht
- **THEN** trägt der Protokolleintrag denselben Ereignisnamen wie im Web und nennt das Gerät als Akteur

### Requirement: Schutz der Anmeldung

Anmeldeversuche für ein Gerät SHALL denselben Drosselungen unterliegen wie die Anmeldung im Web. Tokens und Codes
MUST nur als Hash gespeichert und nie protokolliert werden.

#### Scenario: Zu viele Fehlversuche
- **WHEN** die Anmeldung im Browser der App die Grenze für Fehlversuche erreicht
- **THEN** sperrt das System weitere Versuche wie im Web, und es entsteht kein Gerät

### Requirement: Demo-Modus

Auf einer Instanz im Demo-Modus SHALL die Geräte-Anmeldung mit einem Demo-Arbeitsbereich funktionieren, damit die
App ohne eigenen Server ausprobiert werden kann.

#### Scenario: Demo aus der App starten
- **WHEN** jemand in der App die Demo-Instanz wählt, im Browser eine Demo startet und das Gerät bestätigt
- **THEN** ist die App in diesem Demo-Arbeitsbereich angemeldet und zeigt dessen Beispieldaten
