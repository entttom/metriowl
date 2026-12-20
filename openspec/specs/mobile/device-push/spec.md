# mobile/device-push Specification

## Purpose

Beschreibt, wie eine Instanz angemeldete Geräte über ein Push-Relay erreicht: wie ein Gerät sein Push-Ziel anmeldet,
wann und wie Meldungen verschlüsselt zugestellt werden und wie stille Aktualisierungssignale Widgets auf dem
neuesten Stand halten.

## Requirements

### Requirement: Push-Ziel eines Geräts

Eine Geräte-Sitzung SHALL für ihr Gerät genau ein Push-Ziel anmelden, ersetzen und entfernen können: eine Adresse
beim Relay samt öffentlichem Schlüssel und Geheimnis des Geräts. Die Adresse MUST unter der für die Instanz
eingestellten Relay-Adresse liegen.

#### Scenario: Anmelden
- **WHEN** ein Gerät ein gültiges Push-Ziel anmeldet
- **THEN** speichert das System es für dieses Gerät, und der persönliche Hauptschalter für Push ist an

#### Scenario: Ziel außerhalb des Relays
- **WHEN** ein Gerät eine Adresse anmeldet, die nicht unter der eingestellten Relay-Adresse liegt
- **THEN** antwortet das System mit 422 `validation_failed` und speichert nichts

#### Scenario: Neues Ziel ersetzt das alte
- **WHEN** ein Gerät ein zweites Push-Ziel anmeldet
- **THEN** gilt nur noch das neue

#### Scenario: Adresse eines fremden Geräts
- **WHEN** ein Gerät eine Adresse anmeldet, die das angemeldete Gerät einer anderen Person als Push-Ziel nutzt
- **THEN** antwortet das System mit 409 `conflict`, und das Push-Ziel der anderen Person bleibt bestehen

### Requirement: Absenderschlüssel des Arbeitsbereichs

Das System SHALL jedem Arbeitsbereich ohne Zutun des Admins einen eigenen Absenderschlüssel für Geräte-Push geben
und dem Gerät dessen öffentlichen Teil nennen. Der private Teil MUST verschlüsselt gespeichert und nie ausgegeben
werden.

#### Scenario: Erstes Gerät
- **WHEN** das erste Gerät eines Arbeitsbereichs den Absenderschlüssel abruft
- **THEN** erhält es einen öffentlichen Schlüssel, den danach alle Geräte dieses Arbeitsbereichs erhalten

#### Scenario: Unabhängig vom Web-Push
- **WHEN** ein Admin die Schlüssel des Web-Push neu erzeugt
- **THEN** bleiben die Push-Ziele der Geräte bestehen

### Requirement: Meldungen nach den persönlichen Einstellungen

Meldungen SHALL an Geräte nach denselben Regeln gehen wie an Browser: Hauptschalter für Push, Matrix pro Ereignis,
stumme Apps, Ruhezeiten, Stundenbudget und Dringlichkeitsklassen. Eine Meldung MUST als per Push zugestellt gelten,
sobald ein Ziel der Person sie angenommen hat.

#### Scenario: Ereignis für Push ausgeschaltet
- **WHEN** eine Person ein Ereignis in ihrer Matrix für Push ausgeschaltet hat
- **THEN** erhält keines ihrer Geräte dafür eine Meldung, und der Eintrag steht im Posteingang

#### Scenario: Ruhezeit
- **WHEN** eine Meldung der Klasse Hinweis in die Ruhezeit der Person fällt
- **THEN** hält das System sie bis zum Ende der Ruhezeit zurück

#### Scenario: Stundenbudget erreicht
- **WHEN** eine Person in einer Stunde mehr Hinweise erhält, als das Budget erlaubt
- **THEN** erhalten ihre Geräte einmal eine Sammelmeldung, und die übrigen Hinweise stehen nur im Posteingang

### Requirement: Inhalt nur für das Gerät lesbar

Jede Meldung SHALL so für den Schlüssel des Geräts verschlüsselt sein, dass weder das Relay noch die Push-Dienste
sie lesen können. Sie MUST Titel, Text, Art, Dringlichkeitsklasse und die Kennungen des betroffenen Objekts
enthalten, damit die App es direkt öffnen kann. Sie MUST außerdem die Zahl der ungelesenen Einträge der Klasse
Handeln enthalten, die der Posteingang der Person beim Versand zeigt, damit die App die Zahl am App-Symbol auch dann
aktualisieren kann, wenn sie nicht läuft.

#### Scenario: Zuweisung eines Reviews
- **WHEN** einer Person ein Review zugewiesen wird
- **THEN** enthält die Meldung für ihr Gerät die Kennung des Reviews und der App

#### Scenario: Zahl für das App-Symbol
- **WHEN** eine Person zwei ungelesene Erwähnungen, eine gelesene Erwähnung und ein ungelesenes neues Review im
  Posteingang hat und ihr ein Review zugewiesen wird
- **THEN** nennt die Meldung für ihr Gerät die Zahl 3, und bei abgeschaltetem Posteingang die Zahl 0

#### Scenario: Langer Text
- **WHEN** der Text einer Meldung die Größengrenze überschreitet
- **THEN** kürzt das System den Text, und die Meldung bleibt vollständig lesbar

### Requirement: Dringlichkeit als einziger offener Hinweis

Das System SHALL dem Relay unverschlüsselt nur die Dringlichkeit der Meldung nennen: hoch für die Klasse Handeln,
normal für Hinweis, niedrig für Bericht. Ein Merkmal zum Ersetzen älterer Hinweise gleicher Art MUST keinen
Rückschluss auf den Inhalt erlauben.

#### Scenario: Freigabe nötig
- **WHEN** eine Meldung der Klasse Handeln versendet wird
- **THEN** trägt die Anfrage an das Relay die Dringlichkeit hoch

#### Scenario: Wochenbericht
- **WHEN** ein Bericht versendet wird
- **THEN** trägt die Anfrage die Dringlichkeit niedrig

### Requirement: Beträge nur mit Finanzzugriff

Meldungen mit Beträgen SHALL auf Geräten denselben Regeln folgen wie im Posteingang. Ohne Finanzzugriff MUST ein
Gerät keinen Text mit Beträgen erhalten.

#### Scenario: Verkaufs-Warnung ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff eine Verkaufs-Warnung erhält
- **THEN** enthält die Meldung auf ihrem Gerät keine Beträge

### Requirement: Aktualisierungssignale

Das System SHALL inhaltslose Signale an Geräte senden, die Themen abonniert haben (`sales`, `reviews`, `approvals`,
`support`, `rating`), sobald sich Daten eines Themas für eine App ändern, auf die die Person Zugriff hat. Das Thema
`sales` MUST nur Personen mit Finanzzugriff erreichen.

#### Scenario: Neuer Tagesumsatz
- **WHEN** der Import einen neuen oder korrigierten Tagesumsatz speichert
- **THEN** erhält das Gerät einer Person mit Finanzzugriff, das `sales` abonniert hat, ein Signal

#### Scenario: Thema nicht abonniert
- **WHEN** ein Gerät nur `sales` abonniert hat und eine neue Support-Nachricht eintrifft
- **THEN** erhält es dafür kein Signal

#### Scenario: App ohne Zugriff
- **WHEN** sich Daten einer App ändern, auf die die Person keinen Zugriff hat
- **THEN** erhält ihr Gerät kein Signal

### Requirement: Bündelung der Signale

Ein Gerät SHALL höchstens ein Signal in 15 Minuten erhalten. Änderungen in dieser Zeit MUST zu genau einem weiteren
Signal nach Ablauf der 15 Minuten führen.

#### Scenario: Viele Änderungen kurz hintereinander
- **WHEN** in 5 Minuten 20 neue Reviews eintreffen
- **THEN** erhält das Gerät ein Signal und nicht 20

#### Scenario: Änderung kurz nach einem Signal
- **WHEN** 10 Minuten nach einem Signal eine weitere Änderung eintrifft
- **THEN** erhält das Gerät das nächste Signal frühestens 15 Minuten nach dem vorigen

### Requirement: Signale sind keine Meldungen

Ein Signal SHALL keine Daten tragen und keinen Eintrag im Posteingang erzeugen. Es MUST unabhängig von
Hauptschalter, Matrix, Ruhezeiten und Stundenbudget versendet werden.

#### Scenario: Ruhezeit und ausgeschöpftes Budget
- **WHEN** eine Änderung während der Ruhezeit eintrifft und das Stundenbudget der Person verbraucht ist
- **THEN** erhält das Gerät trotzdem ein Signal, und der Posteingang bleibt unverändert

### Requirement: Fehlerbehandlung

Meldet das Relay ein Ziel als ungültig, SHALL das System dieses Ziel entfernen. Bei vorübergehenden Fehlern MUST es
mit begrenzten Wiederholungen erneut versuchen, und die Meldung bleibt in jedem Fall im Posteingang.

#### Scenario: Abgemeldetes Gerät
- **WHEN** das Relay für ein Ziel mit 410 antwortet
- **THEN** entfernt das System das Ziel und versucht es nicht erneut

#### Scenario: Relay nicht erreichbar
- **WHEN** das Relay nicht antwortet
- **THEN** versucht das System es später erneut und zeigt nach den Wiederholungen den Fehler an der Meldung, die weiter im Posteingang steht

### Requirement: Ende der Sitzung entfernt das Ziel

Endet eine Geräte-Sitzung, gleich aus welchem Grund, SHALL das System das Push-Ziel dieses Geräts entfernen. Danach
MUST das Gerät weder Meldungen noch Signale erhalten.

#### Scenario: Admin entfernt ein Gerät
- **WHEN** ein Admin ein Gerät entfernt und danach eine Meldung für dessen Person entsteht
- **THEN** geht an dieses Gerät nichts mehr

### Requirement: Trennung der Arbeitsbereiche

Ein Push-Ziel SHALL nur Meldungen und Signale für seine Person in seinem Arbeitsbereich erhalten.

#### Scenario: Zwei Arbeitsbereiche
- **WHEN** in Arbeitsbereich B ein Ereignis eintritt
- **THEN** erhält kein Gerät aus Arbeitsbereich A dafür eine Meldung oder ein Signal

### Requirement: Kein Versand im Demo-Modus

Im Demo-Modus SHALL das System weder Meldungen noch Signale an Geräte senden.

#### Scenario: Demo-Arbeitsbereich
- **WHEN** in einem Demo-Arbeitsbereich ein Ereignis eintritt
- **THEN** stellt das System keine Anfrage an das Relay
