# Spec Delta

## Purpose

Beschreibt die GitHub App eines Mandanten als Zugang für Webhook-Ereignisse und für die Verbindung der GitHub-Konten
der Teammitglieder, damit sie unter eigenem Namen auf GitHub handeln.

## ADDED Requirements

### Requirement: Webhook und Ereignisse bei neuen GitHub Apps

Eine neu über das Manifest angelegte GitHub App SHALL von Anfang an einen aktiven Webhook mit eigener Adresse des
Mandanten und eigenem Secret haben, die Ereignisse `issues` und `issue_comment` abonnieren und die Callback-Adresse für
die Benutzerautorisierung tragen. Die Berechtigung MUST weiterhin nur „Issues: Read & Write“ sein.

#### Scenario: Neue App
- **WHEN** ein Admin die GitHub App über MetriOwl neu anlegt
- **THEN** hat die App bei GitHub einen aktiven Webhook auf die Adresse des Mandanten, die beiden Ereignisse und die Callback-Adresse, ohne weitere Eingabe

### Requirement: Nachrüsten bestehender GitHub Apps

Für eine bestehende GitHub App ohne Webhook SHALL ein Admin Webhook-Adresse und Secret mit einem Klick setzen und das
Client-Secret der App eintragen können. Die Seite MUST die Schritte zeigen, die nur bei GitHub möglich sind
(Ereignisse abonnieren, Callback-Adresse eintragen, Webhook aktiv, Client-Secret erzeugen), und ihren Stand prüfen.

#### Scenario: Webhook nachrüsten
- **WHEN** ein Admin bei einer bestehenden App „Webhook einrichten“ wählt
- **THEN** setzt MetriOwl Adresse und Secret bei GitHub, protokolliert `settings.github_webhook_configured` ohne Secret und zeigt die offenen Schritte bei GitHub mit Link

#### Scenario: Prüfung ohne Ereignisse
- **WHEN** die Prüfung läuft, aber bei GitHub die Ereignisse noch nicht abonniert sind
- **THEN** zeigt die Seite in der Sprache des Nutzers, welcher Schritt fehlt

#### Scenario: Editor
- **WHEN** ein Editor den Webhook einrichten will
- **THEN** verweigert das System die Aktion

### Requirement: Eigenes GitHub-Konto verbinden

Jedes Mitglied SHALL sein MetriOwl-Konto über die GitHub App mit genau einem GitHub-Konto verbinden und die Verbindung
wieder trennen können. MetriOwl MUST den Zugang selbst erneuern, solange GitHub es erlaubt. Verbinden und Trennen MUST
im Aktivitätsprotokoll stehen (`settings.github_account_connected`, `settings.github_account_disconnected`).

#### Scenario: Verbinden
- **WHEN** ein Mitglied „Mit GitHub verbinden“ wählt und bei GitHub zustimmt
- **THEN** zeigt sein Profil den GitHub-Namen, und es kann in GitHub-Gesprächen antworten

#### Scenario: Zustimmung abgebrochen
- **WHEN** das Mitglied bei GitHub ablehnt oder der Rückruf ungültig ist
- **THEN** wird nichts gespeichert und eine Meldung in seiner Sprache erklärt das

#### Scenario: Zugang abgelaufen
- **WHEN** der Zugang abgelaufen ist und GitHub die Erneuerung ablehnt
- **THEN** gilt das Konto als getrennt, das Mitglied sieht beim nächsten Antworten „Erneut mit GitHub verbinden“ und der Text der Antwort bleibt erhalten

### Requirement: Schutz der GitHub-Zugänge

Webhook-Secret und Zugänge der verbundenen Konten SHALL nur verschlüsselt gespeichert werden und MUST nie in
Antworten, Protokollen, Fehlermeldungen oder Audit-Details erscheinen. Der Zugang eines Mitglieds MUST nur für dessen
eigene Aktionen verwendet werden.

#### Scenario: Zugang eines anderen
- **WHEN** Mitglied A antwortet und nur Mitglied B ein verbundenes Konto hat
- **THEN** wird nicht unter dem Konto von B kommentiert, sondern das Antworten für A ist gesperrt

#### Scenario: Rückruf mit fremdem Zustand
- **WHEN** ein OAuth-Rückruf mit einem Zustand eintrifft, der nicht zum angemeldeten Mitglied und Mandanten passt
- **THEN** wird er abgelehnt und nichts gespeichert

### Requirement: Entfernen der GitHub App

Wird die GitHub App des Mandanten entfernt, SHALL das System Webhook-Secret und alle verbundenen Konten des Mandanten
löschen und den Abgleich der GitHub-Gespräche beenden.

#### Scenario: App entfernt
- **WHEN** ein Admin die GitHub App entfernt
- **THEN** zeigen die Profile keine GitHub-Verbindung mehr, und GitHub-Gespräche sind nur noch lesbar
