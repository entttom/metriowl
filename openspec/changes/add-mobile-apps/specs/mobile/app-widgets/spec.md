# Spec Delta

## Purpose

Beschreibt die Widgets der MetriOwl-Apps für Home-Bildschirm und Sperrbildschirm: welche es gibt, was sie zeigen,
wie sie sich aktualisieren, wie sie mit Beträgen umgehen und wie sie sich ohne Anmeldung oder Verbindung verhalten.

## ADDED Requirements

### Requirement: Angebotene Widgets

Die Apps SHALL vier Widgets anbieten: „Umsatz“ (klein, mittel und groß), „Bewertung“ (klein und mittel), „Offen“
(klein, mittel und groß) und „Heute“ (mittel und groß, auf dem iPad zusätzlich extragroß). Jedes Widget MUST in Hell
und Dunkel und in den vom System angebotenen Einfärbungen lesbar sein.

#### Scenario: Widget hinzufügen
- **WHEN** eine angemeldete Person die Widget-Auswahl des Systems öffnet
- **THEN** findet sie die vier Widgets mit Vorschau und Beschreibung in ihrer Sprache

#### Scenario: Dunkler Modus
- **WHEN** das Gerät in den dunklen Modus wechselt
- **THEN** wechseln die Widgets mit und bleiben lesbar

#### Scenario: Sperrbildschirm auf iOS
- **WHEN** eine Person auf dem iPhone den Sperrbildschirm anpasst
- **THEN** stehen „Umsatz“, „Bewertung“ und eine einzeilige Fassung von „Offen“ auch dort zur Verfügung

### Requirement: Inhalte

Ohne eigene Einstellungen SHALL „Umsatz“ den Umsatz des letzten Tages mit Veränderung, ab mittlerer Größe mit
Verlauf von 14 Tagen und Zielfortschritt zeigen, „Bewertung“ den Durchschnitt von 30 Tagen als Ring, „Offen“
offene Reviews, Freigaben und ungelesenen Support, „Heute“ alles mit den dringendsten Einträgen. Jedes Widget MUST
den Zeitpunkt seines Standes zeigen, solange die Person ihn nicht ausgeblendet hat.

#### Scenario: Stand sichtbar
- **WHEN** ein Widget Daten von 9:30 Uhr zeigt
- **THEN** steht diese Uhrzeit im Widget

#### Scenario: Einträge je Größe
- **WHEN** „Heute“ mittel, groß oder auf dem iPad extragroß platziert ist
- **THEN** zeigt es einen, drei oder sechs der dringendsten Einträge

#### Scenario: Editor und Freigaben
- **WHEN** die Person keine Antworten freigeben darf
- **THEN** zeigt „Offen“ keine Zahl für Freigaben

#### Scenario: Nichts offen
- **WHEN** nichts auf die Person wartet
- **THEN** zeigt „Offen“ das als erledigt und nicht als leere Fläche

### Requirement: Eine App, mehrere oder alle

Für jedes Widget SHALL die Person einstellen können, ob es alle Apps, eine bestimmte oder mehrere ausgewählte zeigt.
Zur Wahl MUST nur stehen, worauf sie Zugriff hat.

#### Scenario: Zwei Umsatz-Widgets
- **WHEN** die Person zwei „Umsatz“-Widgets für zwei verschiedene Apps platziert
- **THEN** zeigt jedes den Umsatz seiner App

#### Scenario: Mehrere Apps
- **WHEN** die Person für „Offen“ zwei ihrer fünf Apps auswählt
- **THEN** zählt das Widget nur Reviews, Freigaben und Support dieser zwei Apps

#### Scenario: Zugriff entzogen
- **WHEN** der Person der Zugriff auf eine ausgewählte App eines Widgets entzogen wird
- **THEN** zeigt das Widget einen Hinweis, dass es neu eingestellt werden muss, und keine Zahlen dieser App

### Requirement: Einstellungen je Widget

Jedes platzierte Widget SHALL eigene Einstellungen haben, die die Person über die Widget-Bearbeitung des Systems
ändert; für alle Widgets gibt es Apps und „Stand anzeigen“. Jede Einstellung MUST einen Standardwert haben, der dem
Verhalten ohne Einstellungen entspricht. Was für Größe oder Rechte keine Wirkung hat, übergeht das Widget ohne
Fehler.

#### Scenario: Neues Widget
- **WHEN** die Person ein Widget ohne Änderung der Einstellungen platziert
- **THEN** zeigt es dasselbe wie vor Einführung der Einstellungen

#### Scenario: Stand ausgeblendet
- **WHEN** die Person „Stand anzeigen“ für ein Widget ausschaltet
- **THEN** zeigt nur dieses Widget keine Uhrzeit, alle anderen weiter

### Requirement: Einstellungen von „Umsatz“

Bei „Umsatz“ SHALL die Person Kennzahl (Erlöse, Rückerstattungen, MRR, verkaufte Einheiten, Downloads,
Installationen, neue Abos, aktive Abos, Kündigungen) und Zeitraum (letzter Tag, 7, 30, 90 Tage, laufender Monat,
365 Tage) wählen. Eine Betrags-Kennzahl MUST ohne Finanzzugriff durch eine Stückzahl ersetzt werden.

#### Scenario: Downloads der letzten 30 Tage
- **WHEN** die Person Kennzahl „Downloads“ und Zeitraum „30 Tage“ wählt
- **THEN** zeigt das Widget die Downloads der letzten 30 Tage, die Veränderung gegenüber den 30 Tagen davor und den
  Verlauf dieser 30 Tage

#### Scenario: Betrags-Kennzahl ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff „MRR“ wählt
- **THEN** zeigt das Widget eine Stückzahl mit deren Bezeichnung und keinen Betrag

### Requirement: Anzeige von „Umsatz“

Bei „Umsatz“ SHALL die Person Vergleich mit dem Zeitraum davor, Verlauf (ab mittlerer Größe) und Monatsziel (nur
bei Erlösen) je ein- und ausschalten können, Standard an. Beträge bei gesperrtem Gerät MUST sie auf „wie in der
App“, „zeigen“ oder „verbergen“ stellen können.

#### Scenario: Nur die Zahl
- **WHEN** die Person Vergleich, Verlauf und Monatsziel ausschaltet
- **THEN** zeigt das Widget nur den Wert mit Bezeichnung und Zeitraum

### Requirement: Einstellungen von „Bewertung“

„Bewertung“ SHALL zusätzlich einstellbar sein: Zeitraum 7, 30, 90 oder 365 Tage (Standard 30), Veränderung anzeigen,
Zahl der Reviews anzeigen und Antwortquote anzeigen (je Standard an; Zahl und Antwortquote ab mittlerer Größe).

#### Scenario: Bewertung über ein Jahr
- **WHEN** die Person den Zeitraum „365 Tage“ wählt
- **THEN** zeigt das Widget den Durchschnitt der letzten 365 Tage und die Veränderung gegenüber den 365 Tagen davor

### Requirement: Einstellungen von „Offen“

Bei „Offen“ SHALL die Person auswählen, welche Zahlen in welcher Reihenfolge erscheinen: offene Reviews, mir
zugewiesen, überfällig, heute fällig, wartende Freigaben, ungelesener Support, offener Support (Standard: offene
Reviews, Freigaben, ungelesener Support). Die kleine Fassung zeigt die ersten drei, die mittlere bis zu vier, die
große alle gewählten. Freigaben MUST weiter nur erscheinen, wenn die Person freigeben darf.

#### Scenario: Nur Überfälliges
- **WHEN** die Person nur „überfällig“ und „heute fällig“ auswählt
- **THEN** zeigt das Widget genau diese zwei Zahlen

### Requirement: Einstellungen von „Heute“

Bei „Heute“ SHALL die Person einstellen können: welche Einträge in der Liste stehen (Reviews, Freigaben, Support, je
Standard an), welche Reviews (automatisch, nur mir zugewiesene oder alle offenen; Standard automatisch: mir
zugewiesene, wenn es welche gibt), welche Zahlen in der Kopfzeile stehen (Auswahl wie bei „Offen“), ob „Übernehmen“
angeboten wird (Standard an) und ob Beträge bei gesperrtem Gerät erscheinen (wie bei „Umsatz“).

#### Scenario: Nur Support
- **WHEN** die Person in „Heute“ Reviews und Freigaben abwählt
- **THEN** stehen nur Support-Konversationen in der Liste

#### Scenario: Ohne Übernehmen
- **WHEN** die Person „Übernehmen“ für „Heute“ ausschaltet
- **THEN** bietet das Widget keinen Knopf zum Übernehmen an, ein Tipp öffnet weiter das Review

### Requirement: Beträge

Beträge SHALL in Widgets nur für Personen mit Finanzzugriff erscheinen. Auf dem Sperrbildschirm und bei gesperrtem
Gerät MUST ein Betrag verborgen sein, solange die Person das nicht in den Einstellungen der App oder des Widgets
anders gewählt hat; die Einstellung des Widgets geht der der App vor.

#### Scenario: Ohne Finanzzugriff
- **WHEN** eine Person ohne Finanzzugriff das Widget „Umsatz“ platziert
- **THEN** zeigt es Stückzahlen der Verkäufe und keinen Betrag

#### Scenario: Gesperrtes Gerät
- **WHEN** das Gerät gesperrt ist und „Umsatz“ auf dem Sperrbildschirm liegt
- **THEN** ist der Betrag verborgen, bis das Gerät entsperrt ist

#### Scenario: Verbergen abgeschaltet
- **WHEN** die Person das Verbergen in den Einstellungen abschaltet
- **THEN** zeigt das Widget den Betrag auch bei gesperrtem Gerät

#### Scenario: Ein Widget zeigt Beträge
- **WHEN** das Verbergen in der App an ist und die Person für ein „Umsatz“-Widget „zeigen“ wählt
- **THEN** zeigt nur dieses Widget den Betrag bei gesperrtem Gerät

### Requirement: Aktualisierung

Ein Widget SHALL sich aktualisieren, wenn die Instanz dem Gerät eine Änderung signalisiert, und zusätzlich nach
einem Zeitplan von etwa 30 Minuten, soweit das System es zulässt. Nach einer Aktion in der App MUST es den neuen
Stand zeigen, sobald die Person zum Home-Bildschirm zurückkehrt.

#### Scenario: Neuer Tagesumsatz
- **WHEN** die Instanz einen neuen Tagesumsatz importiert und dem Gerät ein Signal sendet
- **THEN** zeigt das Widget „Umsatz“ den neuen Wert, ohne dass die App geöffnet wird

#### Scenario: Signal bleibt aus
- **WHEN** kein Signal ankommt
- **THEN** aktualisiert sich das Widget über seinen Zeitplan

#### Scenario: Review in der App beantwortet
- **WHEN** die Person das letzte offene Review beantwortet und zum Home-Bildschirm wechselt
- **THEN** zeigt „Offen“ die verringerte Zahl

#### Scenario: Instanz ohne Signale
- **WHEN** der Instanz die Fähigkeit `refresh-signals` fehlt
- **THEN** aktualisieren sich die Widgets nur über den Zeitplan

### Requirement: Nur nötige Signale

Das Gerät SHALL bei der Instanz nur die Themen abonnieren, die seine platzierten Widgets brauchen. Ohne platzierte
Widgets MUST es kein Thema abonniert haben.

#### Scenario: Nur das Umsatz-Widget
- **WHEN** eine Person nur „Umsatz“ platziert hat
- **THEN** hat das Gerät nur das Thema für Verkäufe abonniert

#### Scenario: Letztes Widget entfernt
- **WHEN** die Person ihr letztes Widget entfernt
- **THEN** meldet die App die Themen ab, und die Instanz sendet dem Gerät keine Signale mehr

### Requirement: Antippen und Aktionen

Ein Tipp auf ein Widget SHALL die App an der passenden Stelle öffnen. Die mittlere Fassung von „Offen“ und das
Widget „Heute“ MUST beim dringendsten Review „Übernehmen“ anbieten, das ohne Öffnen der App wirkt, solange die
Person es für „Heute“ nicht ausgeschaltet hat.

#### Scenario: Tipp auf Umsatz
- **WHEN** die Person das Widget „Umsatz“ antippt
- **THEN** öffnet sich „Zahlen“ beim Umsatz der eingestellten App

#### Scenario: Übernehmen im Widget
- **WHEN** ein Editor im Widget bei einem Review „Übernehmen“ wählt
- **THEN** ist ihm das Review zugewiesen, und das Widget zeigt den neuen Stand

#### Scenario: Aktion scheitert
- **WHEN** das Übernehmen scheitert, weil ein Kollege schneller war
- **THEN** aktualisiert sich das Widget und zeigt das Review nicht mehr als frei

#### Scenario: Viewer
- **WHEN** ein Viewer das Widget „Offen“ platziert
- **THEN** bietet es keine Aktion an

### Requirement: Ohne Anmeldung

Ist niemand angemeldet, SHALL jedes Widget einen Hinweis mit Sprung in die App zeigen. Nach dem Abmelden MUST kein
Widget mehr Zahlen des vorigen Kontos zeigen.

#### Scenario: Nach dem Abmelden
- **WHEN** die Person sich in der App abmeldet
- **THEN** zeigen alle Widgets den Hinweis zur Anmeldung

#### Scenario: Sitzung am Server beendet
- **WHEN** das Gerät im Web entfernt wurde und ein Widget sich aktualisieren will
- **THEN** zeigt es den Hinweis zur Anmeldung und keine alten Zahlen

### Requirement: Ohne Verbindung

Ohne Verbindung SHALL ein Widget seinen letzten Stand mit Zeitangabe behalten. Es MUST nie einen Fehlercode oder
eine technische Meldung zeigen.

#### Scenario: Funkloch
- **WHEN** das Gerät beim Aktualisieren keine Verbindung hat
- **THEN** bleibt der letzte Stand mit seiner Uhrzeit stehen

### Requirement: Schnellzugriffe des Systems

Auf iOS SHALL die App ein Steuerelement für das Kontrollzentrum anbieten, das die offenen Reviews öffnet. Auf
Android MUST die App Kurzbefehle am App-Symbol für „Reviews“, „Support“ und „Zahlen“ anbieten.

#### Scenario: Kontrollzentrum
- **WHEN** eine Person das Steuerelement im Kontrollzentrum antippt
- **THEN** öffnet sich die App bei den offenen Reviews

#### Scenario: Langes Drücken auf Android
- **WHEN** eine Person das App-Symbol lange drückt
- **THEN** erscheinen die Kurzbefehle zu den drei Bereichen
