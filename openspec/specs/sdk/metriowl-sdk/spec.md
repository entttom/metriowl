# sdk/metriowl-sdk Specification

## Purpose

Beschreibt das Verhalten der MetriOwl SDKs für Swift und Kotlin, mit denen App-Entwickler Nutzungsanalyse,
Support-Chat, Ankündigungen und Push einbinden: Kompatibilität, Oberfläche, Abfragen, Datenschutz, Lizenz und
Verteilung.

## Requirements

### Requirement: Zwei SDKs mit gleichem Funktionsumfang

Es SHALL ein SDK für Swift (iOS und iPadOS ab 26, macOS ab 26) und eines für Kotlin (Android ab API 26) geben, die
denselben Funktionsumfang mit plattformüblichen Oberflächen (SwiftUI bzw. Jetpack Compose) bieten.

#### Scenario: Funktion in nur einem SDK
- **WHEN** eine Support-Funktion im Swift-SDK erscheint
- **THEN** erscheint sie in derselben Version des Kotlin-SDK, oder die Release-Notes nennen die Abweichung ausdrücklich

### Requirement: Kompatibel zur Nutzungsanalyse

Die SDKs SHALL Ereignisse, Fehler und Feature-Flags im bestehenden Format unter `/api/v0/*` senden. Apps mit dem
bisherigen Aptabase-SDK MUST unverändert weiter funktionieren.

#### Scenario: Wechsel vom Aptabase-SDK
- **WHEN** eine App vom Aptabase-SDK auf das MetriOwl SDK wechselt und denselben App-Key verwendet
- **THEN** zählt die Nutzungsanalyse dieselbe Installation weiter, ohne Lücke und ohne doppelte Nutzer

### Requirement: Lizenz und Verteilung

Die SDKs SHALL als Open Source unter der MIT-Lizenz in öffentlichen Repositories erscheinen und den ursprünglichen
Copyright-Hinweis der Aptabase-SDKs behalten. Der Name „Aptabase“ MUST nicht als Produktname verwendet werden.

#### Scenario: Einbinden
- **WHEN** ein Entwickler das Swift-SDK über Swift Package Manager oder das Kotlin-SDK über Gradle einbindet
- **THEN** genügt dafür die öffentliche Adresse des Repositories ohne Zugangsdaten

### Requirement: Einstieg in den Support

Die SDKs SHALL eine fertige Ansicht „Hilfe & Feedback“ zum Einbau in die Einstellungen der App liefern, mit der Liste
eigener Konversationen und dem Anlegen einer neuen Konversation mit Kategorie, Text, Fotos und einem standardmäßig
eingeschalteten, sichtbaren Schalter für Diagnosedaten.

#### Scenario: Neue Konversation
- **WHEN** ein Nutzer in „Hilfe & Feedback“ eine Konversation mit Foto anlegt
- **THEN** zeigt die Ansicht sie sofort in der Liste, auch wenn das Senden wegen fehlender Verbindung später nachgeholt wird

### Requirement: Fotos schwärzen

Vor dem Senden SHALL der Nutzer Bereiche eines Fotos oder Screenshots schwärzen können. Die SDKs MUST Bilder vor dem
Hochladen ohne Metadaten neu kodieren.

#### Scenario: Screenshot mit Namen
- **WHEN** ein Nutzer auf einem Screenshot einen Bereich schwärzt und sendet
- **THEN** enthält das hochgeladene Bild den Bereich geschwärzt und keine Metadaten

### Requirement: Sprechblase bei neuer Antwort

Ist eine Antwort ungelesen, SHALL die App über ein vom SDK geliefertes Overlay eine Sprechblase auf dem Hauptbildschirm
der App zeigen. Antippen MUST das Chatfenster mit einer Animation öffnen, die Systemeinstellungen zu reduzierter
Bewegung beachtet.

#### Scenario: Neue Antwort beim App-Start
- **WHEN** die App startet und der Stand eine ungelesene Antwort enthält
- **THEN** erscheint die Sprechblase mit Zähler, und Antippen öffnet animiert die betroffene Konversation

#### Scenario: Reduzierte Bewegung
- **WHEN** das Gerät „Bewegung reduzieren“ eingeschaltet hat
- **THEN** öffnet sich das Chatfenster mit einer einfachen Überblendung statt der Animation

### Requirement: Wann das SDK abfragt

Die SDKs SHALL den Stand beim App-Start, beim Wechsel in den Vordergrund und bei offenem Chatfenster in Abständen mit
Backoff abfragen und dabei den `ETag` senden. Im Hintergrund MUST das SDK nicht abfragen, außer ausgelöst durch Push.

#### Scenario: App kommt zurück
- **WHEN** der Nutzer die App aus dem Hintergrund wieder öffnet
- **THEN** fragt das SDK den Stand einmal ab und zeigt eine neue Antwort sofort als Sprechblase

### Requirement: Ankündigung beim App-Start

Enthält der Stand eine Ankündigung, SHALL das SDK sie beim App-Start einmal als Popup zeigen und Anzeige, Schließen und
Klick melden. Das SDK MUST sich angezeigte Ankündigungen auch lokal merken, damit sie bei fehlender Verbindung nicht
erneut erscheinen.

#### Scenario: Offline nach Anzeige
- **WHEN** eine Ankündigung angezeigt wurde, die Meldung wegen fehlender Verbindung scheitert und die App neu startet
- **THEN** zeigt das SDK die Ankündigung nicht erneut und holt die Meldung nach

### Requirement: Melden per Schütteln oder Screenshot

Die SDKs SHALL optional, vom Entwickler einschaltbar, nach Schütteln des Geräts oder nach einem Screenshot anbieten,
ein Problem zu melden, mit dem Screenshot als vorbereitetem Anhang.

#### Scenario: Screenshot
- **WHEN** die Funktion eingeschaltet ist und der Nutzer einen Screenshot macht
- **THEN** fragt das SDK, ob er ein Problem melden möchte, und bietet den Screenshot als Anhang an

#### Scenario: Nutzer schaltet das Schütteln ab
- **WHEN** die App das Melden per Schütteln eingeschaltet hat und der Nutzer den Schalter in „Hilfe & Feedback“ ausschaltet
- **THEN** bietet das SDK nach dem Schütteln nichts mehr an, auch nach einem Neustart der App

### Requirement: Nachfrage nach Absturz

Hat das SDK beim letzten Lauf einen Absturz oder schweren Fehler erfasst, SHALL es beim nächsten Start optional
anbieten, das Geschehene zu beschreiben. Die neue Konversation MUST mit dem Fehler verknüpft sein.

#### Scenario: Nach Absturz
- **WHEN** die App nach einem erfassten Absturz neu startet und die Funktion eingeschaltet ist
- **THEN** fragt das SDK nach einer Beschreibung, und die Konversation zeigt im Web den zugehörigen Fehler

### Requirement: Push-Hinweis nach den Vorgaben von Apple

Zeigt das SDK vor der Systemabfrage für Push einen eigenen Hinweis, SHALL dessen einzige Schaltfläche neutral
„Weiter“ bzw. „Continue“ heißen und unmittelbar die Systemabfrage auslösen. Der Hinweis MUST keine Möglichkeit zum
Überspringen oder Verschieben bieten.

#### Scenario: Hinweis vor der Abfrage
- **WHEN** der Nutzer im Hinweis „Weiter“ antippt
- **THEN** erscheint sofort die Systemabfrage für Mitteilungen, und es gab vorher keine Schaltfläche „Später“ oder „Erlauben“

#### Scenario: Push abgelehnt
- **WHEN** der Nutzer Push abgelehnt hat und später eine Funktion nutzt, die Push braucht
- **THEN** erklärt das SDK das und bietet einen Link zu den Systemeinstellungen statt einer erneuten Abfrage

### Requirement: Sprachen und Darstellung

Die Oberflächen der SDKs SHALL mindestens Deutsch und Englisch enthalten, um weitere Sprachen ergänzbar sein und hellen,
dunklen und automatischen Modus nach der Einstellung der App unterstützen. Das Swift-SDK MUST auf iPhone und iPad
angepasste Layouts haben.

#### Scenario: Dunkler Modus
- **WHEN** die App den dunklen Modus verwendet
- **THEN** erscheinen Chat, Sprechblase und Ankündigungen im dunklen Erscheinungsbild

### Requirement: Installationsgeheimnis sicher ablegen

Die SDKs SHALL das Installationsgeheimnis im Keychain bzw. im Android Keystore ablegen und MUST es weder loggen noch in
Backups übernehmen.

#### Scenario: Gerätewechsel per Backup
- **WHEN** ein Nutzer ein Backup auf ein neues Gerät überträgt
- **THEN** registriert sich die App dort als neue Installation, ohne Zugriff auf die Konversationen des alten Geräts
