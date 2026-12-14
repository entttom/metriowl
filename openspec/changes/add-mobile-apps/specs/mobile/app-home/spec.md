# Spec Delta

## Purpose

Beschreibt den Bereich „Heute“ der MetriOwl-Apps: was eine Person nach dem Öffnen sieht, wie Aufgaben und
Kennzahlen dargestellt werden, wie aktuell die Angaben sind und wie sich die Seite ohne Verbindung verhält.

## ADDED Requirements

### Requirement: Aufgaben zuerst

„Heute“ SHALL oben zeigen, was auf die Person wartet: ihr zugewiesene offene Reviews, wartende Freigaben und für sie
ungelesene Support-Konversationen, jeweils mit Anzahl und den dringendsten Einträgen. Ein Tipp MUST direkt zum
Eintrag oder zur passenden Liste führen.

#### Scenario: Offene Aufgaben
- **WHEN** einer Person drei Reviews zugewiesen sind und zwei Konversationen ungelesen sind
- **THEN** zeigt „Heute“ beide Gruppen mit ihrer Anzahl und den dringendsten Einträgen

#### Scenario: Tipp auf einen Eintrag
- **WHEN** die Person einen der gezeigten Reviews antippt
- **THEN** öffnet sich dieses Review im Detail

#### Scenario: Nichts zu tun
- **WHEN** nichts auf die Person wartet
- **THEN** zeigt „Heute“ statt leerer Listen einen freundlichen Hinweis, dass alles erledigt ist

### Requirement: Nur was die Person tun darf

„Heute“ SHALL nur Gruppen zeigen, mit denen die Person arbeiten kann. Freigaben MUST nur erscheinen, wenn die Person
Antworten freigeben darf.

#### Scenario: Editor
- **WHEN** ein Editor „Heute“ öffnet und Freigaben warten
- **THEN** sieht er keine Gruppe „Freigaben“

#### Scenario: Viewer
- **WHEN** ein Viewer „Heute“ öffnet
- **THEN** sieht er Kennzahlen und offene Einträge zum Lesen, aber keine Schaltflächen zum Bearbeiten

#### Scenario: Arbeitsbereich ohne Support
- **WHEN** in keiner App des Arbeitsbereichs Support eingerichtet ist
- **THEN** fehlt die Gruppe für Support, statt eine leere Gruppe zu zeigen

### Requirement: Kennzahlen als Ringe

„Heute“ SHALL zwei Ringe zeigen: links die durchschnittliche Bewertung der letzten 30 Tage mit ihrer Veränderung,
rechts den Fortschritt zum Umsatzziel mit dem Umsatz des letzten Tages. Ohne Finanzzugriff MUST der rechte Ring die
Antwortquote der letzten 30 Tage zeigen und keinen Betrag.

#### Scenario: Mit Finanzzugriff
- **WHEN** eine Person mit Finanzzugriff „Heute“ öffnet
- **THEN** zeigt der rechte Ring den Zielfortschritt und darunter den Umsatz des letzten Tages mit Veränderung

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff „Heute“ öffnet
- **THEN** zeigt der rechte Ring die Antwortquote, und die Seite zeigt an keiner Stelle einen Betrag

#### Scenario: Kein Ziel gesetzt
- **WHEN** eine Person mit Finanzzugriff „Heute“ öffnet und der Arbeitsbereich kein Umsatzziel hat
- **THEN** zeigt der rechte Ring die Antwortquote, und der Umsatz des letzten Tages steht mit seiner Veränderung darunter

#### Scenario: Tipp auf einen Ring
- **WHEN** die Person einen Ring antippt
- **THEN** öffnet sich die passende Ansicht im Bereich „Zahlen“

### Requirement: Auswahl der App

Die Person SHALL „Heute“ auf alle Apps oder eine einzelne App einstellen können. Die Auswahl MUST nur Apps anbieten,
auf die die Person Zugriff hat, und beim nächsten Öffnen erhalten bleiben.

#### Scenario: Eine App wählen
- **WHEN** die Person eine App auswählt
- **THEN** beziehen sich Aufgaben und Kennzahlen nur auf diese App

#### Scenario: Zugriff entzogen
- **WHEN** der Person der Zugriff auf die gewählte App entzogen wird
- **THEN** stellt „Heute“ beim nächsten Laden auf alle Apps zurück

### Requirement: Aktualität

„Heute“ SHALL beim Öffnen der App, bei der Rückkehr in die App, beim Ziehen nach unten und beim Eintreffen einer
Mitteilung neu laden. Sind die Angaben älter als eine Minute, MUST die Seite zeigen, von wann sie stammen.

#### Scenario: Rückkehr in die App
- **WHEN** die Person nach einer Stunde in die App zurückkehrt
- **THEN** lädt „Heute“ neu, ohne dass sie etwas tun muss

#### Scenario: Mitteilung trifft ein
- **WHEN** eine Mitteilung über eine neue Zuweisung eintrifft, während „Heute“ offen ist
- **THEN** erscheint das Review in der Liste, ohne dass die Person neu laden muss

#### Scenario: Schneller Start
- **WHEN** die App gestartet wird und schon einmal Daten geladen hat
- **THEN** zeigt „Heute“ sofort den letzten bekannten Stand und ersetzt ihn, sobald die neuen Daten da sind

### Requirement: Ohne Verbindung

Ohne Verbindung SHALL „Heute“ den letzten bekannten Stand mit Zeitangabe und einem Hinweis zeigen. Die App MUST
dabei keine Fehlermeldung über den ganzen Bildschirm legen.

#### Scenario: Flugmodus
- **WHEN** die Person die App im Flugmodus öffnet
- **THEN** sieht sie den letzten Stand mit „Stand: …“ und dem Hinweis, dass keine Verbindung besteht

#### Scenario: Erster Start ohne Verbindung
- **WHEN** nach der Anmeldung noch nie Daten geladen wurden und keine Verbindung besteht
- **THEN** zeigt die Seite einen Leerzustand mit der Möglichkeit, es erneut zu versuchen

### Requirement: Zugang zu Mitteilungen und Konto

„Heute“ SHALL den Posteingang der Mitteilungen mit der Zahl der ungelesenen Einträge und die Einstellungen des Kontos
erreichbar machen.

#### Scenario: Ungelesene Mitteilungen
- **WHEN** im Posteingang vier Einträge ungelesen sind
- **THEN** zeigt das Symbol für Mitteilungen die Zahl vier

#### Scenario: Konto
- **WHEN** die Person das Konto-Symbol antippt
- **THEN** sieht sie Namen, Arbeitsbereich, Adresse der Instanz, die Einstellungen und „Abmelden“
