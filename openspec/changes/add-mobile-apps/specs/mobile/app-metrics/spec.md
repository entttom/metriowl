# Spec Delta

## Purpose

Beschreibt den Bereich „Zahlen“ der MetriOwl-Apps: Umsatz, Bewertungen, Nutzung und Auffälligkeiten für alle Apps
oder eine einzelne, mit Diagrammen zum Anfassen. Beträge erscheinen nach denselben Regeln wie in der
Weboberfläche.

## ADDED Requirements

### Requirement: Überblick

„Zahlen“ SHALL für alle Apps oder eine gewählte App die Abschnitte Umsatz, Bewertungen, Nutzung und Auffälligkeiten
zeigen, jeweils mit der wichtigsten Kennzahl, ihrer Veränderung zum Vorzeitraum und einem Verlauf. Der Zeitraum
MUST zwischen dem letzten Tag, 7, 30 und 90 Tagen wählbar sein.

#### Scenario: Zeitraum wechseln
- **WHEN** die Person von 30 auf 90 Tage wechselt
- **THEN** zeigen alle Abschnitte Werte und Veränderung für 90 Tage

#### Scenario: Eine App wählen
- **WHEN** die Person eine App auswählt
- **THEN** beziehen sich alle Abschnitte nur auf diese App

#### Scenario: Abschnitt ohne Daten
- **WHEN** für eine App keine Nutzungsanalyse eingerichtet ist
- **THEN** erklärt der Abschnitt Nutzung das in einem Satz, statt leere Diagramme zu zeigen

### Requirement: Letzter Tag
„Letzter Tag“ SHALL der letzte Tag sein, für den alle Stores ihre Verkaufsberichte geliefert haben. Alle Abschnitte MUST
denselben Tag zeigen und mit dem Tag davor vergleichen, die App MUST sein Datum nennen. Verlaufsdiagramme MUST die 14
Tage bis dahin zeigen. Ein gelieferter Tag ohne Verkauf MUST als null erscheinen, nicht als fehlend.

#### Scenario: Tag vor zwei Tagen
- **WHEN** die Person „Letzter Tag“ wählt und der Store zuletzt den 27. Dezember geliefert hat
- **THEN** zeigen Umsatz, Bewertungen und Nutzung die Werte vom 27. Dezember, die Veränderung zum 26. Dezember und das
  Datum

#### Scenario: Ältere Instanz ohne letzten Tag
- **WHEN** die Instanz die Fähigkeit `last-day` nicht nennt
- **THEN** stehen nur 7, 30 und 90 Tage zur Wahl

### Requirement: Umsatz nur mit Finanzzugriff

Beträge SHALL nur Personen mit Finanzzugriff sehen: Umsatz und Erlös je Tag, nach App, Land und Produkt, Abos und
Zielfortschritt, in der Währung, die die Person im Web gewählt hat. Ohne Finanzzugriff MUST die App Stückzahlen und
Abos ohne Beträge zeigen und erklären, warum Beträge fehlen.

#### Scenario: Mit Finanzzugriff
- **WHEN** eine Person mit Finanzzugriff den Abschnitt Umsatz öffnet
- **THEN** sieht sie Beträge in ihrer gewählten Währung

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff den Abschnitt Umsatz öffnet
- **THEN** sieht sie Verkäufe und Abos als Stückzahlen, keinen Betrag und einen Hinweis auf den fehlenden Finanzzugriff

#### Scenario: Finanzzugriff entzogen
- **WHEN** ein Admin der Person den Finanzzugriff entzieht
- **THEN** zeigt die App nach dem nächsten Laden keine Beträge mehr, auch nicht aus zuvor geladenen Daten

### Requirement: Stand der Verkaufsdaten

Die App SHALL beim Umsatz nennen, bis zu welchem Tag Daten vorliegen. Liegt der letzte Tag weiter zurück als
üblich, MUST sie das hervorheben, statt den fehlenden Tag als Null zu zeigen.

#### Scenario: Gestern noch nicht geliefert
- **WHEN** der Store den Bericht für gestern noch nicht geliefert hat
- **THEN** endet der Verlauf am letzten gelieferten Tag, und die App nennt dieses Datum

#### Scenario: Keine Quelle verbunden
- **WHEN** keine Verkaufsquelle verbunden ist
- **THEN** erklärt der Abschnitt das und verweist für die Einrichtung ins Web

### Requirement: Bewertungen

Der Abschnitt Bewertungen SHALL den Durchschnitt, seine Entwicklung, die Verteilung der Sterne, die Zahl neuer
Reviews und die Antwortquote zeigen, auf Wunsch nach App-Version.

#### Scenario: Schlechtere Version
- **WHEN** eine neue Version deutlich schlechter bewertet wird als die vorige
- **THEN** ist das im Vergleich der Versionen erkennbar

#### Scenario: Von der Kennzahl zu den Reviews
- **WHEN** die Person die Ein-Stern-Reviews in der Verteilung antippt
- **THEN** öffnet sich der Bereich „Reviews“ mit dem passenden Filter

### Requirement: Nutzung

Der Abschnitt Nutzung SHALL aktive Installationen, Sitzungen, die Verteilung der App-Versionen und die häufigsten
Fehler zeigen, wenn für die App Nutzungsanalyse eingerichtet ist.

#### Scenario: Verteilung der Versionen
- **WHEN** die Person den Abschnitt Nutzung einer App öffnet
- **THEN** sieht sie, welcher Anteil der aktiven Installationen auf welcher Version läuft

### Requirement: Auffälligkeiten

Die App SHALL offene Auffälligkeiten bei Bewertungen und Verkäufen mit Beschreibung, betroffener App und Zeitpunkt
auflisten. Editoren und Admins MUST sie als zur Kenntnis genommen markieren können; der Stand ist derselbe wie im
Web.

#### Scenario: Zur Kenntnis nehmen
- **WHEN** ein Editor eine Auffälligkeit als zur Kenntnis genommen markiert
- **THEN** gilt sie auch im Web als zur Kenntnis genommen

#### Scenario: Verkaufshinweis ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff einen Hinweis zu Verkäufen öffnet
- **THEN** enthält die Beschreibung keine Beträge

#### Scenario: Viewer
- **WHEN** ein Viewer die Auffälligkeiten öffnet
- **THEN** kann er sie lesen, aber nicht markieren

### Requirement: Diagramme zum Anfassen

In jedem Verlaufsdiagramm SHALL die Person einen Punkt auswählen können und dessen Datum und Wert sehen. Jedes
Diagramm MUST seine Werte auch für Bildschirmleser zugänglich machen.

#### Scenario: Wert ablesen
- **WHEN** die Person mit dem Finger über ein Verlaufsdiagramm fährt
- **THEN** zeigt die App Datum und Wert des jeweiligen Punktes

#### Scenario: Bildschirmleser
- **WHEN** eine Person mit Bildschirmleser ein Diagramm ansteuert
- **THEN** hört sie eine Zusammenfassung und kann die einzelnen Werte durchgehen

### Requirement: Aktualität und fehlende Verbindung

„Zahlen“ SHALL beim Öffnen und beim Ziehen nach unten neu laden und ohne Verbindung den letzten Stand mit
Zeitangabe zeigen.

#### Scenario: Ohne Verbindung
- **WHEN** die Person „Zahlen“ ohne Verbindung öffnet
- **THEN** sieht sie die zuletzt geladenen Werte mit „Stand: …“

#### Scenario: Zeitraum ohne geladene Daten
- **WHEN** die Person ohne Verbindung einen Zeitraum wählt, der nie geladen wurde
- **THEN** erklärt die App, dass dafür eine Verbindung nötig ist

### Requirement: Einrichtung nur im Web

Ziele, Warnregeln, Währung des Teams, Verkaufsquellen und Dashboards SHALL sich in der App nicht ändern lassen. Wo
eine Person das erwartet, MUST die App ins Web verweisen.

#### Scenario: Ziel ändern
- **WHEN** ein Admin beim Zielfortschritt das Ziel ändern möchte
- **THEN** führt ein Verweis zur passenden Seite im Web
