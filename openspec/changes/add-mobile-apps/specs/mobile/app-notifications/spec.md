# Spec Delta

## Purpose

Beschreibt, wie die MetriOwl-Apps Mitteilungen der Instanz empfangen und anzeigen: die Abfrage der Berechtigung,
das Anmelden des Geräts, Anzeige und Dringlichkeit, Aktionen direkt aus der Mitteilung, den Posteingang in der App
und die persönlichen Einstellungen.

## ADDED Requirements

### Requirement: Seite vor der Systemabfrage

Bevor das System nach der Berechtigung für Mitteilungen fragt, SHALL die App auf einer eigenen Seite erklären, wofür
sie Mitteilungen nutzt. Diese Seite MUST genau eine neutrale Schaltfläche zum Fortfahren haben („Weiter“), keine
Möglichkeit zum Überspringen, Verschieben oder Schließen, und das Fortfahren MUST die Systemabfrage sofort auslösen.

#### Scenario: Fortfahren
- **WHEN** die Person auf der Seite „Weiter“ wählt
- **THEN** erscheint unmittelbar die Abfrage des Systems

#### Scenario: Keine Ausweichmöglichkeit
- **WHEN** die Seite angezeigt wird
- **THEN** gibt es weder „Später“ noch „Überspringen“ noch ein Schließen-Symbol, und die Schaltfläche heißt nicht „Erlauben“

#### Scenario: Jeder Weg führt zur Abfrage
- **WHEN** die Person die Einrichtung über einen abgekürzten Weg erreicht, etwa nach einer erneuten Anmeldung
- **THEN** löst das Fortfahren auch dort die Systemabfrage aus, sofern das System noch nicht gefragt hat

#### Scenario: Demo
- **WHEN** die Person mit der Demo-Instanz verbunden ist
- **THEN** zeigt die App diese Seite nicht und fragt nicht nach der Berechtigung

### Requirement: Nach einer Ablehnung

Hat die Person Mitteilungen abgelehnt, SHALL die App nicht erneut fragen. Sie MUST erklären, dass keine Mitteilungen
ankommen, einen Verweis in die Einstellungen des Systems bieten und im Übrigen voll benutzbar bleiben.

#### Scenario: Abgelehnt
- **WHEN** die Person die Systemabfrage ablehnt
- **THEN** läuft die Einrichtung weiter, und die App zeigt die eigene Seite nicht noch einmal

#### Scenario: Einstellungen öffnen
- **WHEN** die Person später in der App die Einstellungen für Mitteilungen öffnet
- **THEN** sieht sie den Hinweis auf die fehlende Berechtigung und einen Verweis in die Einstellungen des Systems

#### Scenario: Nachträglich erlaubt
- **WHEN** die Person Mitteilungen in den Einstellungen des Systems erlaubt und zur App zurückkehrt
- **THEN** meldet die App das Gerät ohne weitere Rückfrage für Mitteilungen an

### Requirement: Gerät für Mitteilungen anmelden

Nach erteilter Berechtigung SHALL die App das Gerät bei der Instanz für Mitteilungen anmelden und die Anmeldung
erneuern, wenn das System dem Gerät eine neue Kennung gibt. Den Schlüssel zum Lesen der Mitteilungen MUST das Gerät
selbst erzeugen und nie herausgeben.

#### Scenario: Erste Mitteilung
- **WHEN** die Berechtigung erteilt ist und einer Person ein Review zugewiesen wird
- **THEN** erhält ihr Gerät eine Mitteilung darüber

#### Scenario: Neue Kennung des Systems
- **WHEN** das System dem Gerät eine neue Kennung für Mitteilungen gibt
- **THEN** meldet die App sie beim nächsten Start an, und Mitteilungen kommen weiter an

#### Scenario: Instanz ohne Geräte-Push
- **WHEN** der Instanz die Fähigkeit `device-push` fehlt
- **THEN** fragt die App nicht nach der Berechtigung und erklärt in den Einstellungen, warum es keine Mitteilungen gibt

### Requirement: Anzeige

Die App SHALL jede Mitteilung auf dem Gerät entschlüsseln und mit Titel und Text der Instanz anzeigen. Kann sie
nicht entschlüsseln, MUST ein neutraler Text ohne Inhalt erscheinen, und die App meldet das Gerät beim nächsten
Start neu an.

#### Scenario: Gesperrtes Gerät
- **WHEN** eine Mitteilung eintrifft, während das Gerät gesperrt ist
- **THEN** zeigt sie Titel und Text nach der Vorschau-Einstellung des Systems

#### Scenario: Entschlüsselung scheitert
- **WHEN** der Schlüssel des Geräts nicht zur Mitteilung passt
- **THEN** erscheint „Neue Mitteilung von MetriOwl“ ohne weiteren Inhalt

#### Scenario: Betrag ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff eine Verkaufs-Warnung erhält
- **THEN** zeigt die Mitteilung keinen Betrag

### Requirement: Dringlichkeit und Zusammenfassen

Mitteilungen der Klasse Handeln SHALL als dringlich erscheinen, Hinweise normal und Berichte leise. Mitteilungen
zum selben Gegenstand MUST einander ersetzen, und Mitteilungen einer Konversation oder einer App erscheinen
gruppiert.

#### Scenario: Freigabe nötig
- **WHEN** eine Freigabe angefordert wird
- **THEN** erscheint die Mitteilung als dringlich und darf einen Fokus des Systems durchbrechen, wenn die Person das erlaubt hat

#### Scenario: Wochenbericht
- **WHEN** ein Bericht eintrifft
- **THEN** erscheint er ohne Ton in der Mitteilungszentrale

#### Scenario: Mehrere Nachrichten einer Konversation
- **WHEN** ein Nutzer drei Nachrichten nacheinander schreibt
- **THEN** stehen sie als eine Gruppe dieser Konversation und nicht als drei einzelne Banner

#### Scenario: Kanäle auf Android
- **WHEN** eine Person auf Android die Mitteilungseinstellungen der App im System öffnet
- **THEN** findet sie je einen Kanal für Handeln, Hinweise und Berichte, die sie getrennt einstellen kann

### Requirement: Sprung zum Gegenstand

Ein Tipp auf eine Mitteilung SHALL die App direkt beim betroffenen Gegenstand öffnen: Review, Freigabe,
Konversation oder Kennzahl. Gibt es ihn nicht mehr oder fehlt der Zugriff, MUST die App das erklären und die
passende Liste zeigen.

#### Scenario: Support-Nachricht
- **WHEN** die Person eine Mitteilung über eine neue Support-Nachricht antippt
- **THEN** öffnet sich der Chat dieser Konversation

#### Scenario: App war beendet
- **WHEN** die App nicht lief und die Person eine Mitteilung antippt
- **THEN** startet die App ohne Startanimation direkt beim Gegenstand

#### Scenario: Zugriff entzogen
- **WHEN** der Person inzwischen der Zugriff auf die App des Reviews entzogen wurde
- **THEN** erklärt die App das und zeigt die Liste der Reviews

#### Scenario: App-Sperre aktiv
- **WHEN** die App-Sperre aktiv ist und die Person eine Mitteilung antippt
- **THEN** verlangt die App erst die Entsperrung und öffnet dann den Gegenstand

### Requirement: Aktionen aus der Mitteilung

Mitteilungen SHALL passende Aktionen tragen, die ohne Öffnen der App wirken: bei Support-Nachrichten „Antworten“ mit
Texteingabe und „Als gelesen markieren“, bei zugewiesenen oder neuen Reviews „Übernehmen“, bei Freigaben
„Freigeben“. „Freigeben“ MUST ein entsperrtes Gerät verlangen, und eine Aktion erscheint nur, wenn die Person sie
ausführen darf.

#### Scenario: Antworten aus der Mitteilung
- **WHEN** ein Editor in der Mitteilung einer Support-Nachricht eine Antwort tippt und sendet
- **THEN** erhält der Nutzer die Antwort, und die Konversation ist für den Editor gelesen

#### Scenario: Freigeben bei gesperrtem Gerät
- **WHEN** ein Admin „Freigeben“ auf dem Sperrbildschirm wählt
- **THEN** verlangt das Gerät die Entsperrung, bevor die Antwort veröffentlicht wird

#### Scenario: Aktion scheitert
- **WHEN** eine Aktion wegen fehlender Verbindung oder einer Ablehnung der Instanz scheitert
- **THEN** erscheint eine Mitteilung mit dem Grund, und ein Tipp darauf öffnet den Gegenstand

#### Scenario: Viewer
- **WHEN** ein Viewer eine Mitteilung über eine Support-Nachricht erhält
- **THEN** trägt sie keine Aktion zum Antworten

### Requirement: Posteingang in der App

Die App SHALL den Posteingang der Mitteilungen wie im Web zeigen, mit gelesen und ungelesen, und einzelne oder alle
Einträge als gelesen markieren lassen. Der Stand MUST derselbe sein wie im Web.

#### Scenario: Alle gelesen
- **WHEN** die Person „Alle als gelesen markieren“ wählt
- **THEN** sind die Einträge auch im Web gelesen, und die Zahl am Symbol verschwindet

#### Scenario: Ohne Berechtigung für Mitteilungen
- **WHEN** die Person Mitteilungen im System abgelehnt hat
- **THEN** enthält der Posteingang trotzdem alle Einträge

#### Scenario: Zahl am App-Symbol
- **WHEN** im Posteingang ungelesene Einträge der Klasse Handeln liegen
- **THEN** zeigt das App-Symbol deren Anzahl nach dem zuletzt bekannten Stand, sofern die Person das in den Einstellungen nicht abgeschaltet hat

#### Scenario: Neue Mitteilung bei geschlossener App
- **WHEN** eine Mitteilung eintrifft, während die App nicht läuft
- **THEN** übernimmt das App-Symbol die Zahl, die die Meldung mitbringt, sofern die Person die Zahl nicht abgeschaltet hat

#### Scenario: Im Web gelesen
- **WHEN** die Person alle Einträge im Web gelesen hat und die App danach öffnet
- **THEN** verschwindet die Zahl am App-Symbol

### Requirement: Persönliche Einstellungen

Die App SHALL die persönlichen Einstellungen für Mitteilungen zeigen und ändern lassen: Hauptschalter für Push, die
Auswahl je Ereignis und Kanal, Ruhezeiten und stumme Apps. Änderungen MUST sofort auch im Web gelten.

#### Scenario: Ereignis abschalten
- **WHEN** die Person „Neues Review“ für Push ausschaltet
- **THEN** erhält keines ihrer Geräte dafür eine Mitteilung, und das Web zeigt dieselbe Einstellung

#### Scenario: Ruhezeit
- **WHEN** die Person eine Ruhezeit von 22 bis 7 Uhr einstellt
- **THEN** gilt sie für Push auf allen Geräten wie im Web eingestellt

### Requirement: Ende der Mitteilungen

Nach dem Abmelden SHALL das Gerät keine Mitteilungen des Kontos mehr erhalten, und bereits angezeigte Mitteilungen
des Kontos MUST aus der Mitteilungszentrale verschwinden.

#### Scenario: Abmelden
- **WHEN** die Person sich abmeldet
- **THEN** sind die Mitteilungen der App aus der Mitteilungszentrale entfernt, und neue kommen nicht mehr an
