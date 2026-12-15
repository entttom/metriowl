# Spec Delta

## MODIFIED Requirements

### Requirement: Anmeldung an der REST-API

Jeder Endpunkt unter `/api/v1/` außer der maschinenlesbaren Beschreibung und der öffentlichen Auskunft
(`GET /api/v1/meta`) SHALL einen Zugang verlangen: entweder einen API-Token (`Authorization: Bearer mo_…`) zusammen
mit `X-MetriOwl-Tenant: <slug>` oder das Zugriffstoken einer Geräte-Sitzung (`Authorization: Bearer mo_app_at_…`),
das seinen Arbeitsbereich selbst festlegt. Fehlt der Zugang oder ist er ungültig, MUST das System mit 401 und
`{error: "unauthorized", detail}` antworten.

#### Scenario: Gültiger Token
- **WHEN** ein Aufruf einen gültigen Token und den passenden Mandanten-Header trägt
- **THEN** führt das System ihn mit den Rechten des Token-Benutzers und den wirksamen Berechtigungen aus

#### Scenario: Token eines anderen Mandanten
- **WHEN** ein Token von Mandant A mit dem Header von Mandant B gesendet wird
- **THEN** antwortet das System mit 401 und gibt keine Daten von B preis

#### Scenario: Gültige Geräte-Sitzung
- **WHEN** ein Aufruf das gültige Zugriffstoken einer Geräte-Sitzung ohne Mandanten-Header trägt
- **THEN** führt das System ihn im Arbeitsbereich der Sitzung mit den Rechten der angemeldeten Person aus

#### Scenario: Geräte-Sitzung mit fremdem Mandanten-Header
- **WHEN** ein Zugriffstoken einer Geräte-Sitzung von Mandant A mit dem Header von Mandant B gesendet wird
- **THEN** antwortet das System mit 401 und gibt keine Daten von B preis

#### Scenario: Abgelaufenes Zugriffstoken
- **WHEN** ein Gerät ein Zugriffstoken sendet, das älter als eine Stunde ist
- **THEN** antwortet das System mit 401, und das Gerät kann mit seinem Erneuerungstoken ein neues holen

#### Scenario: Zugriffstoken einer KI-Verbindung
- **WHEN** ein Zugriffstoken, das für den MCP-Endpunkt ausgestellt wurde, an der REST-API gesendet wird
- **THEN** antwortet das System mit 401

### Requirement: Ausgeschlossene Funktionen

Die API SHALL keine Endpunkte für Server-Verwaltung, Laufzeiteinstellungen, Ersteinrichtung, Backups,
Backup-Einstellungen und Wiederherstellung anbieten. Ebenso MUST sie keine Endpunkte für eigene Anmeldedaten
(Passwort, 2FA, Passkeys, Web-Sitzungen), OAuth-Zustimmung, die Bestätigung eines Geräts, Registrierung der GitHub
App und Demo-Modus anbieten.

#### Scenario: Backup über die API
- **WHEN** ein Token mit allen Berechtigungen ein Backup anfordert
- **THEN** gibt es keinen Endpunkt dafür und das System antwortet mit 404

#### Scenario: Gerät über die API bestätigen
- **WHEN** ein Zugang ein Gerät ohne die Bestätigungsseite im Browser anmelden will
- **THEN** gibt es keinen Endpunkt dafür und das System antwortet mit 404

## ADDED Requirements

### Requirement: Grenzwerte je Gerät

Die Grenzwerte pro Zugang SHALL für Geräte-Sitzungen je Gerät gelten, mit denselben Werten wie für einen API-Token.

#### Scenario: Zwei Geräte einer Person
- **WHEN** das Telefon einer Person die Grenze für Aufrufe erreicht
- **THEN** erhält das Telefon 429 mit `Retry-After`, und ihr Tablet kann weiter aufrufen

### Requirement: Geräte der mobilen Apps

Die API SHALL einer Geräte-Sitzung ohne weitere Berechtigung die eigenen Geräteangaben liefern, sie ändern, das
Gerät abmelden und sein Push-Ziel anmelden oder entfernen lassen (`/api/v1/devices/self`). Mit `security:manage`
MUST sie API-Tokens und KI-Verbindungen die Geräte des Arbeitsbereichs auflisten und einzelne entfernen lassen sowie
den Schalter „Mobile Apps erlauben“ lesen und ausschalten lassen.

#### Scenario: Eigene Angaben
- **WHEN** ein Gerät `GET /api/v1/devices/self` aufruft
- **THEN** enthält die Antwort Name, Plattform, Versionen, den Arbeitsbereich, die Person und den öffentlichen Absenderschlüssel für Push, aber keine Tokens

#### Scenario: API-Token ruft die Selbstauskunft auf
- **WHEN** ein API-Token `GET /api/v1/devices/self` aufruft
- **THEN** antwortet das System mit 403 `forbidden`, weil der Zugang kein Gerät ist

#### Scenario: Gerät listet fremde Geräte
- **WHEN** das Gerät eines Admins `GET /api/v1/devices` aufruft
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `security:manage`

### Requirement: Antworthilfen im Support

Die API SHALL mit `support:read` die Antwortvorlagen einer App liefern und mit `support:write` zu einer Konversation
einen KI-Entwurf erzeugen und Text in die Sprache des Nutzers oder des Teams übersetzen. KI-Entwurf und Übersetzung
MUST den Datenschutz- und Budgeteinstellungen des Arbeitsbereichs folgen und nur Text zurückgeben, ohne etwas zu
senden.

#### Scenario: Vorlagen abrufen
- **WHEN** ein Zugang mit `support:read` die Vorlagen einer App abruft, auf die die Person Zugriff hat
- **THEN** enthält die Antwort dieselben Vorlagen wie im Web

#### Scenario: KI-Entwurf
- **WHEN** ein Zugang mit `support:write` einen Entwurf zu einer Konversation anfordert und KI eingerichtet ist
- **THEN** enthält die Antwort einen Entwurf, und in der Konversation steht keine neue Nachricht

#### Scenario: KI nicht verfügbar
- **WHEN** KI im Arbeitsbereich nicht eingerichtet oder das Budget erschöpft ist
- **THEN** antwortet das System mit 409 und dem Grund in `detail`

#### Scenario: Konversation einer fremden App
- **WHEN** ein Zugang einen Entwurf zu einer Konversation einer App anfordert, auf die die Person keinen Zugriff hat
- **THEN** antwortet das System wie bei einer nicht vorhandenen Konversation mit 404

### Requirement: Bilder in Support-Antworten

Die API SHALL mit `support:write` Bilder für eine Support-Antwort entgegennehmen (`POST /api/v1/support/attachments`,
nur über REST) und eine Antwort mit den Kennungen hochgeladener Bilder senden lassen. Es MUST dieselben Regeln wie im
Web gelten: nur JPEG und PNG, dieselben Größen- und Mengengrenzen, Bereinigung vor dem Speichern.

#### Scenario: Antwort mit Bild
- **WHEN** ein Zugang ein PNG hochlädt und danach eine Antwort mit dessen Kennung sendet
- **THEN** sieht der Nutzer in seiner App die Antwort mit dem Bild, wie nach einer Antwort im Web

#### Scenario: Falsches Dateiformat
- **WHEN** eine Datei hochgeladen wird, die kein JPEG oder PNG ist
- **THEN** antwortet das System mit 422 `validation_failed` und speichert nichts

#### Scenario: Zu große Datei
- **WHEN** ein Bild die Größengrenze überschreitet
- **THEN** antwortet das System mit 413

#### Scenario: Bild einer anderen Person
- **WHEN** eine Antwort die Kennung eines Bildes nennt, das eine andere Person hochgeladen hat
- **THEN** antwortet das System mit 422 und sendet nichts

#### Scenario: Nicht verwendetes Bild
- **WHEN** ein hochgeladenes Bild eine Stunde lang in keiner Antwort verwendet wurde
- **THEN** löscht das System es

### Requirement: Lesestand im Support

Die API SHALL in Liste und Einzelansicht der Konversationen angeben, ob eine Konversation für die Person des Zugangs
ungelesen ist, die Zähler um die Zahl der ungelesenen ergänzen und eine Konversation mit `support:read` als gelesen
markieren lassen.

#### Scenario: Ungelesen in der Liste
- **WHEN** ein Nutzer eine neue Nachricht geschrieben hat und ein Zugang die Konversationen abruft
- **THEN** trägt diese Konversation `unread: true`

#### Scenario: Als gelesen markieren
- **WHEN** ein Zugang `PUT /api/v1/support/conversations/<id>/read` sendet
- **THEN** ist die Konversation für diese Person gelesen und für andere Personen unverändert

#### Scenario: Filter
- **WHEN** ein Zugang die Konversationen mit `unread=true` abruft
- **THEN** enthält die Antwort nur Konversationen, die für diese Person ungelesen sind

### Requirement: Kompakte Übersicht

Die API SHALL unter `GET /api/v1/home/summary` in einem Aufruf liefern, was Startseite und Widgets brauchen: offene
Reviews, wartende Freigaben und Support mit Anzahl und den bis zu drei dringendsten Einträgen, Bewertung und
Antwortquote der letzten 30 Tage sowie Verkäufe des letzten Tages, wahlweise für eine App. Jeder Block MUST nur mit
der passenden Lese-Berechtigung erscheinen und nur Apps berücksichtigen, auf die die Person Zugriff hat.

#### Scenario: Vollständige Übersicht
- **WHEN** ein Gerät einer Person mit Finanzzugriff die Übersicht abruft
- **THEN** enthält die Antwort alle Blöcke und den Zeitpunkt der Erstellung

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff die Übersicht abruft
- **THEN** enthält der Block für Verkäufe Stückzahlen, aber keinen Betrag, `amountsWithheld` ist `true`, und die übrigen Blöcke sind vorhanden

#### Scenario: Token ohne Support-Berechtigung
- **WHEN** ein API-Token ohne `support:read` die Übersicht abruft
- **THEN** fehlt der Support-Block, und die Antwort ist trotzdem 200

#### Scenario: Dringendste Einträge
- **WHEN** einer Person fünf Reviews zugewiesen sind
- **THEN** nennt der Block für Reviews die Zahl fünf und die ersten drei in der Reihenfolge der Arbeitsliste, jeweils mit Kennung, App, Sternen und einer kurzen Vorschau

#### Scenario: Freigaben ohne Freigaberecht
- **WHEN** eine Person, die keine Antworten freigeben darf, die Übersicht abruft
- **THEN** fehlt der Block für Freigaben

#### Scenario: Unveränderter Stand
- **WHEN** ein Aufruf mit `If-None-Match` den `ETag` der letzten Antwort sendet und sich nichts geändert hat
- **THEN** antwortet das System mit 304 ohne Inhalt

### Requirement: Verläufe in der kompakten Übersicht

Die kompakte Übersicht SHALL für Bewertung und Verkäufe je einen Verlauf der letzten 14 Tage enthalten. Der Verlauf
der Beträge MUST nur mit Finanzzugriff erscheinen; ohne ihn enthält die Antwort den Verlauf der Stückzahlen.

#### Scenario: Verlauf der Bewertung
- **WHEN** eine Person die Übersicht abruft
- **THEN** enthält der Block für die Bewertung 14 Tageswerte, auch für Tage ohne neue Reviews

#### Scenario: Verlauf ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff die Übersicht abruft
- **THEN** enthält der Block für Verkäufe 14 Tageswerte der Stückzahlen und keinen Betrag

#### Scenario: Letzter Tag noch nicht geliefert
- **WHEN** der Store den Bericht für gestern noch nicht geliefert hat
- **THEN** endet der Verlauf am letzten gelieferten Tag, und die Antwort nennt dessen Datum

### Requirement: Suche und Filter im Support-Posteingang

Die API SHALL die Liste der Konversationen zusätzlich nach Text (`q`) und nach „mir zugewiesen“ (`assigned=me`)
filtern. Die Textsuche MUST Nachrichten und interne Notizen nur der Konversationen durchsuchen, die die Person
sehen darf, und verborgene Inhalte gesperrter Installationen nie finden.

#### Scenario: Text finden
- **WHEN** ein Zugang mit `support:read` die Konversationen mit `q=rechnung` abruft
- **THEN** enthält die Antwort die Konversationen, in denen eine Nachricht oder Notiz dieses Wort enthält, ohne Beachtung der Groß- und Kleinschreibung

#### Scenario: Fremde App
- **WHEN** der Suchtext nur in einer Konversation einer App vorkommt, auf die die Person keinen Zugriff hat
- **THEN** ist die Antwort leer

#### Scenario: Gesperrte Installation
- **WHEN** der Suchtext nur in einer verborgenen Konversation einer gesperrten Installation vorkommt
- **THEN** ist die Antwort leer

#### Scenario: Mir zugewiesen
- **WHEN** ein Zugang die Konversationen mit `assigned=me` abruft
- **THEN** enthält die Antwort nur Konversationen, die der Person des Zugangs zugewiesen sind

#### Scenario: Kombination
- **WHEN** ein Aufruf `q`, `assigned=me` und `status=open` zusammen sendet
- **THEN** erfüllt jede Konversation der Antwort alle drei Bedingungen

#### Scenario: Zu kurzer Suchtext
- **WHEN** `q` weniger als zwei Zeichen hat
- **THEN** antwortet das System mit 422 `validation_failed`
