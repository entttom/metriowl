# Spec Delta

## Purpose

Beschreibt, wie die MetriOwl-Apps für iOS und Android eine Instanz finden, eine Person anmelden und abmelden, mit
älteren oder eingeschränkten Instanzen umgehen und die Daten auf dem Gerät schützen. Jede Anforderung gilt für beide
Apps; Unterschiede der Plattformen stehen in eigenen Szenarien.

## ADDED Requirements

### Requirement: Instanz über ihre Adresse verbinden

Die App SHALL die Adresse einer Instanz per Eingabe oder Einfügen annehmen, vor der Anmeldung deren öffentliche
Auskunft abrufen und Name und Adresse der gefundenen Instanz anzeigen. Verbindungen MUST nur über https laufen.

#### Scenario: Gültige Adresse
- **WHEN** eine Person die Adresse einer erreichbaren MetriOwl-Instanz eingibt
- **THEN** zeigt die App die Adresse zur Bestätigung und bietet die Anmeldung an

#### Scenario: Adresse ohne Schema
- **WHEN** eine Person `metriowl.example.com` ohne `https://` eingibt
- **THEN** ergänzt die App `https://` und prüft diese Adresse

#### Scenario: Adresse mit http
- **WHEN** eine Person eine Adresse mit `http://` eingibt
- **THEN** lehnt die App sie ab und erklärt, dass die Instanz über https erreichbar sein muss

#### Scenario: Kein MetriOwl
- **WHEN** unter der Adresse ein anderer Dienst antwortet
- **THEN** meldet die App, dass dort kein MetriOwl gefunden wurde, und stellt keine weitere Anfrage an diese Adresse

#### Scenario: Nicht erreichbar oder Zertifikat ungültig
- **WHEN** die Adresse nicht erreichbar ist oder ihr Zertifikat nicht geprüft werden kann
- **THEN** nennt die App den Grund in verständlichen Worten und bietet erneutes Versuchen an

### Requirement: Verbinden per QR-Code

Die App SHALL sich über einen Link der Form `https://metriowl.com/connect#<Adresse>` öffnen lassen und die Adresse
daraus übernehmen. Sie MUST die Adresse vor der Anmeldung sichtbar anzeigen und von der Person bestätigen lassen.

#### Scenario: QR-Code mit installierter App
- **WHEN** eine Person den QR-Code der Seite „Mobile App verbinden“ mit der Kamera des Telefons scannt
- **THEN** öffnet sich die App mit der Adresse dieser Instanz und wartet auf die Bestätigung

#### Scenario: QR-Code ohne installierte App
- **WHEN** die App nicht installiert ist
- **THEN** öffnet sich eine Seite mit den Links zu beiden Stores, und die Adresse der Instanz wird dabei nicht an die Website übertragen

#### Scenario: Bereits angemeldet
- **WHEN** eine angemeldete Person einen QR-Code einer anderen Instanz scannt
- **THEN** erklärt die App, dass zuerst abgemeldet werden muss, und ändert nichts

### Requirement: Instanzen ohne Unterstützung für die App

Meldet eine Instanz die Geräte-Anmeldung nicht als Fähigkeit, SHALL die App das vor der Anmeldung erklären und die
nötige Serverversion nennen. Sie MUST dann keine Anmeldung starten.

#### Scenario: Zu alte Instanz
- **WHEN** die Instanz keine öffentliche Auskunft liefert oder `device-sign-in` fehlt
- **THEN** erklärt die App, dass die Instanz aktualisiert werden muss, und nennt die Mindestversion

#### Scenario: Arbeitsbereich erlaubt keine mobilen Apps
- **WHEN** der Admin des Arbeitsbereichs mobile Apps ausgeschaltet hat und die Person sich anmelden will
- **THEN** zeigt die Anmeldeseite den Hinweis der Instanz, und die App kehrt nach dem Schließen ohne Fehlermeldung zum Start zurück

### Requirement: Anmeldung im Browser des Systems

Die App SHALL die Anmeldung im Browser des Systems durchführen und MUST selbst kein Feld für Passwort, 2FA-Code oder
Passkey zeigen. Nach erfolgreicher Anmeldung zeigt sie den Bereich „Heute“.

#### Scenario: Erfolgreich
- **WHEN** die Person sich im Browser anmeldet und das Gerät bestätigt
- **THEN** ist die App angemeldet und zeigt „Heute“ mit dem Namen des Arbeitsbereichs

#### Scenario: Abgebrochen
- **WHEN** die Person den Browser schließt oder „Ablehnen“ wählt
- **THEN** kehrt die App zum Start zurück, ohne Fehlermeldung und ohne gespeicherte Daten

#### Scenario: Gerät im Web erkennbar
- **WHEN** die Anmeldung abgeschlossen ist
- **THEN** steht das Gerät im Web unter „Angemeldete Geräte“ mit dem Gerätenamen, der Plattform und der App-Version

### Requirement: Demo ohne eigenen Server

Die App SHALL auf dem Startbildschirm „Demo ausprobieren“ anbieten und damit die öffentliche Demo-Instanz verbinden.
In der Demo MUST die App erklären, dass es dort keine Mitteilungen gibt.

#### Scenario: Demo starten
- **WHEN** eine Person „Demo ausprobieren“ wählt und im Browser eine Demo startet
- **THEN** zeigt die App die Beispieldaten des Demo-Arbeitsbereichs

#### Scenario: Mitteilungen in der Demo
- **WHEN** eine Person in der Demo die Einstellungen für Mitteilungen öffnet
- **THEN** erklärt die App, dass die Demo keine Mitteilungen sendet, und fragt nicht nach der Berechtigung

### Requirement: Angemeldet bleiben

Die App SHALL die Sitzung im Hintergrund erneuern, sodass eine Person bei regelmäßiger Nutzung nicht erneut nach der
Anmeldung gefragt wird. Endet die Sitzung am Server, MUST die App die Daten des Kontos vom Gerät löschen und die
Anmeldung mit einer Erklärung zeigen.

#### Scenario: Wochen später öffnen
- **WHEN** eine Person die App nach drei Wochen wieder öffnet
- **THEN** sieht sie ihre Daten ohne erneute Anmeldung

#### Scenario: Gerät im Web entfernt
- **WHEN** das Gerät im Web entfernt wurde und die Person die App öffnet
- **THEN** löscht die App die lokalen Daten, zeigt die Anmeldung und erklärt, dass das Gerät abgemeldet wurde

#### Scenario: App und Widget erneuern gleichzeitig
- **WHEN** App und Widget im selben Moment eine abgelaufene Sitzung erneuern
- **THEN** bleibt die Sitzung bestehen, und beide arbeiten mit denselben neuen Zugangsdaten

### Requirement: Abmelden

Abmelden SHALL die Sitzung am Server beenden, das Push-Ziel entfernen und alle Daten des Kontos vom Gerät löschen.
Ohne Verbindung MUST die App die lokalen Daten trotzdem sofort löschen und die Abmeldung am Server nachholen.

#### Scenario: Abmelden mit Verbindung
- **WHEN** eine Person sich abmeldet
- **THEN** ist das Gerät im Web nicht mehr aufgeführt, und Widgets zeigen den Hinweis zur Anmeldung

#### Scenario: Abmelden ohne Verbindung
- **WHEN** eine Person sich ohne Verbindung abmeldet
- **THEN** sind die lokalen Daten sofort gelöscht, und die Sitzung endet am Server, sobald wieder eine Verbindung besteht

### Requirement: Genau ein Konto

Die App SHALL zu jeder Zeit höchstens ein Konto führen. Eine Verbindung zu einer anderen Instanz oder einem anderen
Arbeitsbereich MUST erst nach dem Abmelden möglich sein.

#### Scenario: Wechsel zur Demo
- **WHEN** eine angemeldete Person die Demo ansehen will
- **THEN** führt der Weg über das Abmelden, und die App weist darauf hin, dass dabei die lokalen Daten gelöscht werden

### Requirement: Fähigkeiten der Instanz beachten

Die App SHALL Funktionen, für die der Instanz eine Fähigkeit fehlt, ausblenden statt Fehler zu zeigen, und die
Auskunft der Instanz mindestens einmal täglich neu lesen. Unbekannte Fähigkeiten und ein höherer API-Stand MUST die
App nicht stören.

#### Scenario: Instanz ohne Bilder in Antworten
- **WHEN** der Instanz `support-reply-images` fehlt
- **THEN** zeigt der Chat keine Schaltfläche zum Anhängen von Bildern

#### Scenario: Instanz wird aktualisiert
- **WHEN** die Instanz nach einem Update eine weitere Fähigkeit meldet
- **THEN** steht die Funktion spätestens am nächsten Tag in der App zur Verfügung, ohne erneute Anmeldung

#### Scenario: Neuerer API-Stand
- **WHEN** die Instanz einen höheren API-Stand meldet, als die App kennt
- **THEN** arbeitet die App mit den ihr bekannten Funktionen weiter

### Requirement: App-Sperre

Die App SHALL eine Sperre mit Gesichtserkennung, Fingerabdruck oder Gerätecode anbieten, mit wählbarer Frist nach dem
Verlassen der App. Bei aktiver Sperre MUST der Inhalt in der App-Übersicht des Systems verdeckt sein.

#### Scenario: Zurück nach Ablauf der Frist
- **WHEN** die Sperre mit einer Frist von 5 Minuten aktiv ist und die Person nach 10 Minuten zurückkehrt
- **THEN** verlangt die App die Entsperrung, bevor Inhalte sichtbar sind

#### Scenario: Biometrie nicht verfügbar
- **WHEN** die Gesichtserkennung scheitert oder nicht eingerichtet ist
- **THEN** bietet die App den Gerätecode an

#### Scenario: App-Übersicht
- **WHEN** die Sperre aktiv ist und die Person die App-Übersicht des Systems öffnet
- **THEN** zeigt die Vorschau der App keine Inhalte

### Requirement: Schutz der Daten auf dem Gerät

Zugangsdaten und Schlüssel SHALL im geschützten Speicher des Systems liegen und nicht in Sicherungen des Geräts
gelangen. Die App MUST weder Inhalte noch Zugangsdaten oder die Adresse der Instanz in Protokolle schreiben.

#### Scenario: Wiederherstellung auf einem neuen Gerät
- **WHEN** eine Person ihr Telefon aus einer Sicherung auf einem neuen Gerät wiederherstellt
- **THEN** ist die App dort nicht angemeldet und verlangt eine neue Anmeldung

#### Scenario: Diagnoseprotokoll
- **WHEN** jemand die Protokolle der App ausliest
- **THEN** findet er weder Texte von Reviews oder Nachrichten noch Zugangsdaten oder die Adresse der Instanz
