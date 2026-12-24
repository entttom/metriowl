# Spec Delta

## Purpose

Beschreibt, was alle Bereiche der MetriOwl-Apps gemeinsam haben: Navigation und Suche, Gestaltung nahe am System,
Startanimation, Darstellungsmodi, Sprachen, große Bildschirme, Bedienungshilfen, Verweise ins Web sowie die eigene
Nutzungsanalyse und Hilfe.

## ADDED Requirements

### Requirement: Navigation

Die Apps SHALL vier Bereiche in dieser Reihenfolge bieten: Heute, Reviews, Support, Zahlen. Jeder Bereich MUST
seinen Zustand behalten, wenn die Person in einen anderen wechselt und zurückkehrt.

#### Scenario: Bereich wechseln
- **WHEN** die Person in „Reviews“ ein Review geöffnet hat, zu „Support“ wechselt und zurückkehrt
- **THEN** ist in „Reviews“ dasselbe Review noch geöffnet

#### Scenario: Zähler
- **WHEN** der Person Reviews zugewiesen sind und Konversationen ungelesen sind
- **THEN** tragen „Reviews“ und „Support“ in der Navigation die jeweilige Zahl

#### Scenario: Telefon
- **WHEN** die App auf einem Telefon läuft
- **THEN** liegen die Bereiche in der Leiste am unteren Rand

#### Scenario: Zurück auf Android
- **WHEN** eine Person auf Android die Zurück-Geste beginnt
- **THEN** zeigt das System die Vorschau des Ziels, und die Geste führt eine Ebene zurück

### Requirement: Suche

Die Apps SHALL eine Suche über Reviews, Support-Konversationen und Apps bieten: Reviews und Konversationen nach
Text, Apps nach Name, die Treffer nach Art gruppiert. Treffer MUST nur aus Apps stammen, auf die die Person Zugriff
hat, und ein Tipp öffnet den Treffer in seinem Bereich.

#### Scenario: Review finden
- **WHEN** die Person „Absturz beim Start“ sucht
- **THEN** zeigt die Suche Reviews mit diesem Text, mit App, Sternen und Datum

#### Scenario: Konversation finden
- **WHEN** die Person „Rechnung“ sucht und eine Support-Konversation dieses Wort enthält
- **THEN** erscheint die Konversation unter den Treffern, und ein Tipp öffnet ihren Chat

#### Scenario: Instanz ohne Support-Suche
- **WHEN** der Instanz die Fähigkeit `support-search` fehlt
- **THEN** durchsucht die App Reviews und Apps und zeigt keine leere Gruppe für Konversationen

#### Scenario: App finden
- **WHEN** die Person den Anfang eines App-Namens tippt
- **THEN** erscheint die App als Treffer, und ein Tipp stellt „Heute“ auf diese App ein

#### Scenario: Nichts gefunden
- **WHEN** die Suche keinen Treffer hat
- **THEN** sagt die App das in einem Satz und schlägt vor, den Suchtext zu kürzen

#### Scenario: Ort der Suche
- **WHEN** die App auf einem iPhone läuft
- **THEN** ist die Suche ein eigener Eintrag in der Leiste am unteren Rand; auf Android liegt sie als Suchleiste am oberen Rand

### Requirement: Gestaltung nahe am System

Die Apps SHALL die Bedienelemente ihrer Plattform unverändert verwenden. Die Marke MUST sich über das MetriOwl-Blau
als Akzentfarbe, die Eule, Ringe und Diagramme zeigen; Android verwendet dafür ein festes Farbschema und nicht die
Farben des Hintergrundbilds.

#### Scenario: Vertraute Bedienung
- **WHEN** eine Person Listen, Menüs, Blätter und Wischgesten benutzt
- **THEN** verhalten sie sich wie in den Programmen des Systems

#### Scenario: Android mit anderem Hintergrundbild
- **WHEN** eine Person auf Android das Hintergrundbild wechselt
- **THEN** behält die App ihr Blau, und nur das thematische Symbol auf dem Home-Bildschirm folgt dem System

#### Scenario: Statusfarben
- **WHEN** eine Kennzahl gut, auffällig oder kritisch ist
- **THEN** trägt sie dieselbe Bedeutung der Farbe wie im Web und zusätzlich ein Symbol oder Wort

### Requirement: Startanimation

Beim Kaltstart SHALL die App eine Animation von höchstens etwa einer Sekunde zeigen, in der die Eule die Augen
öffnet und ihre Augenringe zu den beiden Ringen von „Heute“ werden. Sie MUST das Laden nicht verzögern und bei
reduzierter Bewegung durch eine Überblendung ersetzt werden. Die Einstellungen der App MUST einen Schalter zum
Abschalten enthalten; Voreinstellung ist an.

#### Scenario: Abgeschaltet
- **WHEN** die Person „Startanimation“ in den Einstellungen ausschaltet und die App neu startet
- **THEN** erscheint „Heute“ ohne Animation, auch nach weiteren Neustarts

#### Scenario: Kaltstart mit bekannten Daten
- **WHEN** die App gestartet wird und Daten vom letzten Mal vorliegen
- **THEN** enden die Ringe der Animation an den Positionen der Ringe von „Heute“ und zeigen deren Werte

#### Scenario: Reduzierte Bewegung
- **WHEN** im System reduzierte Bewegung eingeschaltet ist
- **THEN** blendet die App ohne Bewegung zu „Heute“ über

#### Scenario: Rückkehr aus dem Hintergrund
- **WHEN** die App aus dem Hintergrund zurückgeholt wird
- **THEN** erscheint keine Animation

#### Scenario: Start über eine Mitteilung
- **WHEN** die App durch den Tipp auf eine Mitteilung oder ein Widget startet
- **THEN** öffnet sie ohne Animation direkt das Ziel

#### Scenario: Nicht angemeldet
- **WHEN** niemand angemeldet ist
- **THEN** öffnet die Eule die Augen, und die App zeigt danach den Startbildschirm zum Verbinden

### Requirement: Darstellungsmodi

Die Person SHALL in der App zwischen Hell, Dunkel und Automatisch wählen können; Automatisch folgt dem System und
ist die Voreinstellung. Alle Bildschirme, Diagramme und Widgets MUST in beiden Modi gut lesbar sein.

#### Scenario: Dunkel erzwingen
- **WHEN** die Person in der App „Dunkel“ wählt, während das System hell ist
- **THEN** ist die App dunkel und bleibt es nach einem Neustart

#### Scenario: Automatisch
- **WHEN** „Automatisch“ gewählt ist und das System am Abend auf dunkel wechselt
- **THEN** wechselt die App mit, ohne neu zu starten

### Requirement: Sprachen

Die Apps SHALL vollständig in Deutsch und Englisch vorliegen und der Sprache folgen, die im System für die App
eingestellt ist. Texte, die von der Instanz kommen, MUST die App in derselben Sprache anfordern.

#### Scenario: Sprache pro App
- **WHEN** das System auf Deutsch steht und die Person für die App Englisch einstellt
- **THEN** ist die ganze App englisch, einschließlich Widgets und Mitteilungsaktionen

#### Scenario: Meldungen der Instanz
- **WHEN** die Instanz eine Antwort ablehnt und die App auf Englisch läuft
- **THEN** zeigt die App den Grund auf Englisch

#### Scenario: Andere Systemsprache
- **WHEN** das System auf Französisch steht
- **THEN** erscheint die App auf Englisch

#### Scenario: Zahlen und Daten
- **WHEN** die App Beträge, Prozentwerte und Daten zeigt
- **THEN** folgen sie dem Format der Region des Geräts

### Requirement: Große Bildschirme

Auf iPad und Android-Tablets SHALL die App mehrspaltig arbeiten: Bereiche in einer Seitenleiste, Liste und Detail
nebeneinander, bei Reviews und Support zusätzlich eine Spalte für Kontext oder Diagnose. Beim Drehen, Falten und
Ändern der Fenstergröße MUST der Zustand erhalten bleiben.

#### Scenario: Liste und Chat nebeneinander
- **WHEN** eine Person auf dem iPad eine Konversation wählt
- **THEN** bleibt die Liste sichtbar, und der Chat öffnet sich daneben

#### Scenario: Fenster verkleinern
- **WHEN** die Person das Fenster auf Telefonbreite verkleinert
- **THEN** wechselt die App zur einspaltigen Ansicht und zeigt weiter denselben Chat

#### Scenario: Faltgerät aufklappen
- **WHEN** eine Person ein Faltgerät aufklappt, während sie eine Antwort schreibt
- **THEN** bleibt der Text erhalten, und die Ansicht nutzt die größere Fläche

#### Scenario: Zwei Fenster
- **WHEN** eine Person auf dem iPad ein zweites Fenster der App öffnet
- **THEN** kann sie in einem Fenster ein Review lesen und im anderen die Zahlen ansehen

### Requirement: Tastatur

Mit angeschlossener Tastatur SHALL die App die häufigen Aktionen über Tastenkürzel anbieten: Bereich wechseln,
suchen, antworten, senden, nächster und voriger Eintrag. Auf dem iPad MUST sie diese Befehle auch in der Menüleiste
führen.

#### Scenario: Senden per Tastatur
- **WHEN** die Person im Eingabefeld das Kürzel zum Senden drückt
- **THEN** wird die Antwort gesendet

#### Scenario: Kürzel finden
- **WHEN** die Person auf dem iPad die Befehlstaste gedrückt hält oder die Menüleiste öffnet
- **THEN** sieht sie die verfügbaren Kürzel

### Requirement: Bedienungshilfen

Die Apps SHALL mit Bildschirmleser, großer Schrift, erhöhtem Kontrast und reduzierter Bewegung vollständig bedienbar
sein. Kein Text MUST bei der größten Schriftstufe abgeschnitten sein, und keine Angabe darf allein über Farbe
vermittelt werden.

#### Scenario: Bildschirmleser
- **WHEN** eine Person mit Bildschirmleser die Liste der Reviews durchgeht
- **THEN** hört sie je Eintrag Sterne, App, Alter und Status und findet die Schnellaktionen als benannte Aktionen

#### Scenario: Größte Schrift
- **WHEN** die größte Schriftstufe des Systems eingestellt ist
- **THEN** brechen Texte um oder Elemente ordnen sich untereinander an, und alles bleibt erreichbar

#### Scenario: Ringe
- **WHEN** ein Ring eine Kennzahl zeigt
- **THEN** steht der Wert zusätzlich als Zahl daneben oder darin

### Requirement: Fehler und Leerzustände

Fehler SHALL in verständlichen Sätzen mit einer Handlungsmöglichkeit erscheinen. Technische Meldungen, Statuscodes
und Rohantworten MUST die App nie anzeigen.

#### Scenario: Instanz nicht erreichbar
- **WHEN** die Instanz nicht antwortet
- **THEN** sagt die App, dass die Instanz gerade nicht erreichbar ist, und bietet erneutes Versuchen an

#### Scenario: Zu viele Anfragen
- **WHEN** die Instanz die App wegen zu vieler Anfragen bremst
- **THEN** wartet die App die genannte Zeit ab und wiederholt die Anfrage, ohne die Person mit einer Fehlermeldung zu stören

#### Scenario: Leere Liste
- **WHEN** eine Liste nichts enthält
- **THEN** erklärt ein Leerzustand mit der Eule, warum, und was die Person tun kann

### Requirement: Verweis ins Web

Für alles, was die App nicht selbst bietet, SHALL sie an der passenden Stelle einen Verweis zeigen, der die
zugehörige Seite der Instanz im Browser öffnet. Die App MUST dabei erklären, dass diese Funktion im Web liegt, statt
einen Fehler der Instanz anzuzeigen.

#### Scenario: Einrichtung
- **WHEN** ein Admin in den Einstellungen der App „Arbeitsbereich verwalten“ wählt
- **THEN** öffnet sich die Verwaltung der Instanz im Browser

#### Scenario: Aktion nur im Web
- **WHEN** eine Person eine Aktion sucht, die ein Verwalten-Recht braucht
- **THEN** findet sie statt eines Schalters den Verweis „Im Web öffnen“

### Requirement: Kurzbefehle und Systemsuche auf iOS

Auf iOS SHALL die App Kurzbefehle für „Offene Reviews zeigen“, „Support öffnen“ und „Umsatz gestern“ bereitstellen,
die auch per Sprache nutzbar sind. Betragsangaben MUST ein Kurzbefehl nur Personen mit Finanzzugriff und nur bei
entsperrtem Gerät nennen.

#### Scenario: Kurzbefehl per Sprache
- **WHEN** eine Person mit Finanzzugriff bei entsperrtem Gerät nach dem Umsatz von gestern fragt
- **THEN** nennt das System den Betrag und das Datum des Standes

#### Scenario: Gesperrtes Gerät
- **WHEN** dieselbe Frage bei gesperrtem Gerät gestellt wird
- **THEN** verlangt das System die Entsperrung, bevor ein Betrag genannt wird

#### Scenario: Nicht angemeldet
- **WHEN** ein Kurzbefehl ausgeführt wird und niemand angemeldet ist
- **THEN** erklärt er, dass zuerst eine Anmeldung in der App nötig ist

### Requirement: Nutzungsanalyse der App

Die Apps SHALL ihre eigene Nutzung ohne personenbezogene Daten an den Hersteller melden und dafür in den
Einstellungen einen Schalter bieten, der standardmäßig an ist. Gemeldet werden MUST nie Inhalte, Namen von Apps,
Personen oder Arbeitsbereichen und nie die Adresse der Instanz.

#### Scenario: Abschalten
- **WHEN** die Person den Schalter ausschaltet
- **THEN** meldet die App ab sofort nichts mehr

#### Scenario: Was gemeldet wird
- **WHEN** eine Person eine Antwort sendet
- **THEN** meldet die App höchstens, dass eine Antwort gesendet wurde, ohne Text, App oder Instanz

#### Scenario: Instanz des Teams
- **WHEN** die App Nutzung meldet
- **THEN** erfährt die Instanz des Teams davon nichts, und die Meldung geht nicht über sie

### Requirement: Hilfe und Feedback

Die Apps SHALL unter „Hilfe und Feedback“ eine Konversation mit dem Hersteller anbieten und dabei klar sagen, dass
sie an den Hersteller geht und nicht an das eigene Team.

#### Scenario: Frage an den Hersteller
- **WHEN** eine Person unter „Hilfe und Feedback“ eine Nachricht schreibt
- **THEN** geht sie an den Hersteller, und die Antwort erscheint dort wieder

#### Scenario: Diagnose
- **WHEN** die Person der Diagnose zustimmt
- **THEN** enthält sie App-Version und System, aber keine Inhalte des Arbeitsbereichs und keine Zugangsdaten
