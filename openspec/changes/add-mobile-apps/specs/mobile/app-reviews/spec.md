# Spec Delta

## Purpose

Beschreibt den Bereich „Reviews“ der MetriOwl-Apps: Warteschlange, Detailansicht, Antworten mit Hilfen,
Veröffentlichen nach den Regeln des Arbeitsbereichs und das Erteilen von Freigaben. Es gelten dieselben Regeln wie in
der Weboberfläche; die App fügt keine eigenen hinzu.

## ADDED Requirements

### Requirement: Warteschlange

Die App SHALL die Reviews in derselben Reihenfolge wie die Arbeitsliste im Web zeigen, mit Sternen, App, Version,
Land, Alter, Status, Priorität und Bearbeiter, und beim Blättern weitere laden. Sie MUST nur Reviews von Apps
zeigen, auf die die Person Zugriff hat.

#### Scenario: Liste öffnen
- **WHEN** eine Person den Bereich „Reviews“ öffnet
- **THEN** sieht sie die offenen Reviews in der Reihenfolge der Arbeitsliste

#### Scenario: Weiter blättern
- **WHEN** die Person das Ende der Liste erreicht
- **THEN** lädt die App die nächsten Einträge ohne Doppelungen

#### Scenario: Alles beantwortet
- **WHEN** keine offenen Reviews vorhanden sind
- **THEN** zeigt die Liste einen Leerzustand, der das als Erfolg darstellt

### Requirement: Filter und gespeicherte Ansichten

Die Person SHALL die Liste nach App, Sternen, Status, Sprache, Priorität und „mir zugewiesen“ filtern und ihre im
Web gespeicherten Ansichten auswählen können. Der zuletzt gewählte Filter MUST beim nächsten Öffnen erhalten
bleiben.

#### Scenario: Nur mir zugewiesene
- **WHEN** die Person „mir zugewiesen“ wählt
- **THEN** zeigt die Liste nur Reviews, die ihr zugewiesen sind

#### Scenario: Gespeicherte Ansicht
- **WHEN** die Person eine im Web angelegte Ansicht wählt
- **THEN** zeigt die Liste dieselben Reviews wie diese Ansicht im Web

### Requirement: Schnellaktionen in der Liste

Editoren und Admins SHALL ein Review direkt in der Liste übernehmen, zurückstellen und als erledigt markieren
können, ohne es zu öffnen. Jede Schnellaktion MUST sich unmittelbar danach rückgängig machen lassen.

#### Scenario: Übernehmen
- **WHEN** ein Editor ein nicht zugewiesenes Review per Wischgeste übernimmt
- **THEN** ist es ihm zugewiesen, im Web wie in der App

#### Scenario: Zurückstellen
- **WHEN** ein Editor ein Review bis morgen zurückstellt
- **THEN** verschwindet es aus der Liste und erscheint am nächsten Tag wieder

#### Scenario: Rückgängig
- **WHEN** die Person direkt nach einer Schnellaktion „Rückgängig“ wählt
- **THEN** hat das Review wieder den vorigen Zustand

#### Scenario: Viewer
- **WHEN** ein Viewer die Liste öffnet
- **THEN** stehen keine Schnellaktionen zur Verfügung

### Requirement: Detailansicht

Die Detailansicht SHALL den vollen Text, Sterne, App, Version, Land, Gerät und Datum zeigen, dazu frühere Antworten,
den Verlauf, interne Notizen, Labels und ähnliche Reviews. Texte in einer anderen Sprache als der des Teams MUST
sich übersetzen lassen, wobei das Original sichtbar bleibt.

#### Scenario: Fremdsprachiges Review
- **WHEN** die Person bei einem japanischen Review „Übersetzen“ wählt
- **THEN** erscheint die Übersetzung in der Sprache des Teams unter dem Original

#### Scenario: Ähnliche Reviews
- **WHEN** es zu einem Review ähnliche Reviews gibt
- **THEN** zeigt die Detailansicht sie mit ihren Antworten zum Nachschlagen

#### Scenario: Review nicht mehr vorhanden
- **WHEN** die Person ein Review öffnet, das der Nutzer im Store gelöscht hat
- **THEN** erklärt die App das und führt zurück zur Liste

### Requirement: Bearbeiten nach den Regeln des Webs

Die App SHALL Status, Priorität und Labels eines Reviews ändern und interne Notizen anlegen lassen, soweit die
Person das im Web darf. Ein Review, das einer anderen Person zugewiesen ist, MUST ein Editor in der App nur lesen
können.

#### Scenario: Notiz anlegen
- **WHEN** ein Editor eine interne Notiz schreibt
- **THEN** steht sie im Verlauf des Reviews, im Web wie in der App

#### Scenario: Fremd zugewiesenes Review
- **WHEN** ein Editor ein Review öffnet, das einem Kollegen zugewiesen ist
- **THEN** sieht er, wem es zugewiesen ist, und kann es nicht bearbeiten

#### Scenario: Anderen zuweisen
- **WHEN** ein Admin ein Review einem anderen Mitglied zuweisen will
- **THEN** bietet die App dafür keinen Schalter, sondern den Verweis ins Web

### Requirement: Antwort schreiben

Editoren und Admins SHALL eine Antwort frei schreiben, aus einer Vorlage einsetzen oder als KI-Entwurf anfordern und
vor dem Senden bearbeiten können. Angefangener Text MUST auf dem Gerät erhalten bleiben, bis die Antwort gesendet
oder verworfen ist.

#### Scenario: Vorlage einsetzen
- **WHEN** ein Editor eine Vorlage wählt
- **THEN** steht ihr Text mit ausgefüllten Variablen im Eingabefeld und lässt sich ändern

#### Scenario: KI-Entwurf
- **WHEN** ein Editor einen KI-Entwurf anfordert
- **THEN** erscheint der Entwurf im Eingabefeld, und nichts wird gesendet, bevor der Editor es auslöst

#### Scenario: KI nicht verfügbar
- **WHEN** KI nicht eingerichtet oder das Budget erschöpft ist
- **THEN** zeigt die App die Meldung der Instanz, und freies Schreiben bleibt möglich

#### Scenario: App wird beendet
- **WHEN** die Person eine Antwort beginnt und die App beendet wird
- **THEN** steht der Text beim nächsten Öffnen dieses Reviews wieder im Eingabefeld

#### Scenario: Rückübersetzung
- **WHEN** ein Editor eine Antwort in einer fremden Sprache prüfen will
- **THEN** zeigt die App auf Wunsch die Rückübersetzung in die Sprache des Teams

### Requirement: Quality Gate vor dem Veröffentlichen

Vor dem Veröffentlichen SHALL die App das Ergebnis des Quality Gate zeigen. Blockiert es die Antwort, MUST ein
Editor sie nicht veröffentlichen können; ein Admin darf es nach ausdrücklicher Bestätigung übersteuern.

#### Scenario: Warnung
- **WHEN** das Quality Gate eine Warnung meldet
- **THEN** zeigt die App sie vor dem Veröffentlichen, und die Person kann den Text anpassen oder fortfahren

#### Scenario: Blockiert für Editor
- **WHEN** das Quality Gate die Antwort eines Editors blockiert
- **THEN** ist das Veröffentlichen gesperrt, und die App nennt die Gründe

#### Scenario: Admin übersteuert
- **WHEN** ein Admin eine blockierte Antwort trotzdem veröffentlichen will
- **THEN** verlangt die App eine eigene Bestätigung, bevor sie sendet

### Requirement: Veröffentlichen nach den Freigaberegeln

Die App SHALL eine Antwort veröffentlichen oder, wenn eine Freigaberegel greift, zur Freigabe einreichen, und der
Person deutlich sagen, welches von beiden geschehen ist. Lehnt die Instanz ab, MUST die App den Grund zeigen und den
Text behalten.

#### Scenario: Direkt veröffentlicht
- **WHEN** ein Editor eine Antwort sendet und keine Freigaberegel greift
- **THEN** meldet die App die Veröffentlichung, und das Review gilt als beantwortet

#### Scenario: Freigabe nötig
- **WHEN** eine Freigaberegel greift
- **THEN** meldet die App, dass die Antwort auf Freigabe wartet, und das Review zeigt diesen Zustand

#### Scenario: Store lehnt ab
- **WHEN** der Store die Antwort ablehnt oder nicht erreichbar ist
- **THEN** zeigt die App den Fehler am Review, behält den Text und bietet erneutes Senden an

#### Scenario: Doppeltes Tippen
- **WHEN** die Person wegen einer langsamen Verbindung zweimal auf „Senden“ tippt
- **THEN** wird die Antwort genau einmal veröffentlicht

### Requirement: Freigaben erteilen

Personen, die Antworten freigeben dürfen, SHALL eine Liste der wartenden Antworten mit Review, Entwurf, Verfasser
und Ergebnis des Quality Gate sehen und einzelne freigeben können. Wer nicht freigeben will, MUST von dort das
Review öffnen können, um den Entwurf zu überarbeiten oder zu verwerfen.

#### Scenario: Freigeben
- **WHEN** ein Admin eine wartende Antwort freigibt
- **THEN** wird sie veröffentlicht und verschwindet aus der Liste, im Web wie in der App

#### Scenario: Schon freigegeben
- **WHEN** ein Admin eine Antwort freigeben will, die ein anderer Admin inzwischen freigegeben hat
- **THEN** meldet die App das und aktualisiert die Liste, ohne ein zweites Mal zu veröffentlichen

#### Scenario: Editor
- **WHEN** ein Editor die App benutzt
- **THEN** gibt es für ihn keine Liste der Freigaben

### Requirement: Ohne Verbindung

Ohne Verbindung SHALL die App die zuletzt geladenen Reviews zum Lesen zeigen. Aktionen, die etwas ändern, MUST sie
sperren und den Grund nennen; angefangene Antworten bleiben erhalten.

#### Scenario: Lesen im Flugmodus
- **WHEN** die Person ohne Verbindung ein zuvor geladenes Review öffnet
- **THEN** sieht sie Text und Verlauf mit der Zeitangabe des letzten Ladens

#### Scenario: Senden im Flugmodus
- **WHEN** die Person ohne Verbindung eine Antwort senden will
- **THEN** sendet die App nichts, erklärt warum und behält den Text
