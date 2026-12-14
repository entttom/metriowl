# Design

## Context

Motivation und Umfang stehen in `proposal.md`. Dieser Entwurf hält fest, was in der Erkundung entschieden wurde und
wie die Apps aufgebaut werden. Er baut auf dem Change
`add-mobile-app-foundation` auf; dessen Specs (`mobile/device-sign-in`, `mobile/device-push`, `mobile/push-relay`,
`mobile/server-compatibility`) und die REST-API mit ihrer OpenAPI-Beschreibung sind der Vertrag der Apps.

Bestätigte Entscheidungen:

- Begleiter-App für Teams, Verwaltung bleibt im Web.
- Der Support-Posteingang ist vollwertig enthalten.
- Zwei native Apps: Swift mit SwiftUI, Kotlin mit Jetpack Compose.
- Gestaltung nah am System (Liquid Glass, Material 3), Marke über Blau, Eule, Ringe und Diagramme.
- Mindestversionen iOS 26 und iPadOS 26 sowie Android 13 (API 33).
- Rechte wie im Web ohne Verwalten; Push über das eigene Relay, Ende-zu-Ende verschlüsselt.
- Widgets aktualisieren sich über Signale der Instanz, höchstens eines je Gerät in 15 Minuten.
- Vier Stufen: 1 Server und Relay, 2 App 1.0 mit Widgets, 3 Apple Watch und Wear OS, 4 Release-Wache als
  Live-Aktivität. Jede Stufe ist ein eigener Change.
- Vier Bereiche (Heute, Reviews, Support, Zahlen) plus Suche; Support ist ein eigener Bereich.
- Version 1.0 kennt genau ein Konto; die Datenhaltung ist für mehrere vorbereitet.
- Android verwendet ein festes Farbschema aus dem Marken-Blau, keine dynamischen Systemfarben.
- Verbinden per QR-Code über `metriowl.com/connect`, zusätzlich durch Eintippen der Adresse.
- Der Code liegt in zwei öffentlichen Repositories (`metriowl-ios`, `metriowl-android`) unter der Lizenz des
  Servers (Elastic License 2.0). Die Specs der Apps liegen in diesem Repository unter `mobile/app-…`.
- Die Apps melden ihre Nutzung ohne personenbezogene Daten an die Instanz des Herstellers, abschaltbar in den
  Einstellungen.
- App-Kennung auf beiden Plattformen `com.metriowl.app`, Name im Store „MetriOwl“.

Rahmen aus dem allgemeinen Entwicklungsstandard: Hell, Dunkel und Automatisch, wählbar in der App; mindestens
Deutsch und Englisch; iPhone und iPad; SwiftUI; die Regeln für Seiten vor Systemabfragen (App Review 5.1.1(iv));
Simulatoren nach jedem Test herunterfahren.

## Goals / Non-Goals

**Goals:**

- Vom Eintreffen einer Mitteilung bis zur gesendeten Antwort in wenigen Sekunden, ohne erneute Anmeldung.
- Beide Apps fühlen sich wie Programme ihrer Plattform an und bieten denselben Funktionsumfang.
- Die Apps arbeiten mit jeder Instanz ab dem API-Stand 1 und sagen verständlich, wenn eine Instanz zu alt ist.
- Inhalte verlassen die Instanz nur verschlüsselt für das Gerät; auf dem Gerät liegen sie geschützt.
- Die Apps bleiben schlank: wenige fremde Bibliotheken, keine eigene Serverkomponente außer dem Relay.

**Non-Goals:**

- Kein gemeinsamer Code zwischen den Plattformen (kein Kotlin Multiplatform, kein Flutter, kein React Native).
- Keine Verwaltungsfunktionen und nichts, was eine `manage`-Berechtigung braucht.
- Kein Schreiben ohne Verbindung und kein Abgleich von Konflikten.
- Keine mehreren Konten nebeneinander in Version 1.0.
- Kein Nachbau der Web-Dashboards mit frei anordenbaren Kacheln.

## Decisions

### 1. Zwei native Codebasen ohne gemeinsamen Kern

Jede App wird in der Sprache und mit dem Oberflächen-Baukasten ihrer Plattform geschrieben. Gemeinsam sind nur der
Vertrag (OpenAPI, Push-Format, Testvektoren) und die Gestaltungsvorgaben.

- Warum: Widgets, Mitteilungs-Erweiterungen, App Intents, Glance und Kacheln für die Uhr sind ohnehin
  plattformspezifisch und machen einen großen Teil dieser App aus. Ein gemeinsamer Kern würde vor allem den
  einfachen Teil (API-Aufrufe) teilen und den schwierigen verkomplizieren.
- Verworfen: Kotlin Multiplatform für Daten und Logik (zweites Build-System in der iOS-App, Reibung in
  Erweiterungen mit knappem Speicher); Flutter und React Native (kein Liquid Glass, Widgets und Uhr trotzdem nativ).

### 2. Die OpenAPI-Beschreibung ist die Quelle der Datentypen

Beide Apps erzeugen ihren API-Client aus `openapi.json`, beschränkt auf eine gepflegte Liste der Operationen, die
die App verwendet (rund 60 von 399). Die Liste liegt in jedem App-Projekt; ein Test meldet, wenn eine verwendete
Operation in der Beschreibung fehlt oder sich unverträglich ändert.

- Warum: Die Beschreibung ist vollständig und wird mit jedem Server-Release geprüft. Von Hand gepflegte Typen in zwei
  Sprachen laufen auseinander.
- Verworfen: alle 399 Operationen erzeugen (große Binärdatei, lange Übersetzungszeit, viel ungenutzter Code).

### 3. Aufbau der iOS-App

SwiftUI mit dem Observation-Framework, Swift Concurrency, Daten im Speicher der App über SwiftData. Module als lokale
Swift-Pakete: `Core` (API-Client, Anmeldung, Schlüssel, Push-Entschlüsselung, Cache), je ein Paket pro Bereich
(Heute, Reviews, Support, Zahlen, Suche, Einstellungen) und `DesignSystem` (Farben, Ringe, Diagramme, Animation).
Ziele: App, Widget-Erweiterung, Erweiterung für Mitteilungen, App Intents. App und Erweiterungen teilen eine
App-Gruppe und eine Schlüsselbund-Gruppe.

### 4. Aufbau der Android-App

Jetpack Compose mit Material 3, Navigation 3, Coroutines und Flow, Room als Cache, WorkManager für
Hintergrundarbeit, Glance für Widgets, DataStore für Einstellungen. Module: `core` (API, Anmeldung, Schlüssel,
Push, Cache), `feature-*` pro Bereich, `designsystem`, `widgets`. Schlüssel liegen im Android Keystore, Tokens in
einem damit verschlüsselten Speicher.

### 5. Navigation

Vier Bereiche plus Suche.

```
iPhone                                     Android-Telefon
+--------------------------------------+   +--------------------------------------+
|                                      |   | [ Suche ...                    ] (o) |
|            Inhalt                    |   |            Inhalt                    |
|                                      |   |                                      |
+--------------------------------------+   +--------------------------------------+
| Heute | Reviews | Support | Zahlen |Q|   |  Heute | Reviews | Support | Zahlen  |
+--------------------------------------+   +--------------------------------------+
```

- iOS: Tab-Leiste des Systems mit der Suche als eigenem Such-Tab am Rand, wie es iOS 26 vorsieht. Glocke
  (Mitteilungen) und Konto (Einstellungen, Abmelden) in der Leiste oben auf „Heute“.
- Android: Navigationsleiste mit vier Zielen, die Suche als Suchleiste oben, Glocke und Konto daneben.
- iPad und Tablets: Seitenleiste statt Tab-Leiste, zwei- und dreispaltige Ansichten (Liste, Detail, Zusatz), siehe
  Entscheidung 13.
- Support ist ein eigener Bereich, weil er wie ein Nachrichtenprogramm benutzt wird und eigene Zähler hat.
- Verworfen: ein gemeinsamer Eingang für Reviews und Support mit Umschalter (ein Bereich weniger, aber ein Tippen
  mehr bis zum Chat und zwei Zähler auf einem Symbol).

### 6. Verbinden und Anmelden

```
App                         Instanz                          Browser des Systems
 |  GET /api/v1/meta  ------->|                                      |
 |<-- Version, Faehigkeiten --|                                      |
 |  Anmeldung starten (PKCE) ---------------------------------------->|
 |                            |<-- Anmeldung, Geraet bestaetigen ----|
 |<------------ Code ueber privates URI-Schema ----------------------|
 |  Code + Verifier  -------->|                                      |
 |<-- Zugriffs- und Erneuerungstoken                                 |
```

- Adresse der Instanz: eintippen, einfügen oder QR-Code aus dem Web scannen. Der QR-Code enthält
  `https://metriowl.com/connect#<Adresse>`; mit installierter App öffnet er die App, ohne App eine Seite mit den
  Links zu den Stores. Die Adresse steht hinter dem `#` und wird nie an metriowl.com übertragen. Dafür liefert die
  Website die Zuordnungsdateien für beide Plattformen und die Seite `/connect` aus; die Instanz zeigt den QR-Code
  auf einer Seite „Mobile App verbinden“. Ist metriowl.com nicht erreichbar, bleibt das Eintippen.
- Verworfen: QR-Code mit der Adresse der Instanz, der nur mit einem Scanner in der App lesbar ist (keine
  Abhängigkeit von der Website, aber die Kamera des Systems öffnet damit nur den Browser).
- Anmeldung über `ASWebAuthenticationSession` beziehungsweise Custom Tabs, immer mit PKCE. Die App sieht kein
  Passwort.
- Tokens: Zugriffstoken im Speicher, Erneuerungstoken im Schlüsselbund (iOS, Gruppe für App und Erweiterungen,
  verfügbar nach dem ersten Entsperren) oder im Keystore-geschützten Speicher (Android).
- Erneuern darf jeder Prozess (App, Widget, Mitteilungs-Erweiterung), aber nur unter einer gemeinsamen Sperre, und
  das neue Paar wird gespeichert, bevor es benutzt wird. Die Toleranz des Servers für doppelt eingelöste
  Erneuerungstokens fängt Abbrüche dazwischen ab.
- „Demo ausprobieren“ verbindet mit der Demo-Instanz und führt durch dieselbe Anmeldung.

### 7. Konten

Version 1.0 kennt genau ein Konto (Instanz, Arbeitsbereich, Person). Wer wechseln will, meldet sich ab und neu an;
das gilt auch für die Demo. Abmelden löscht Cache, Schlüssel und Push-Ziel.

Alle Daten auf dem Gerät tragen trotzdem die Kennung ihres Kontos (Cache, Schlüsselbund, Einstellungen), damit
mehrere Konten später ohne Umbau der Datenhaltung nachkommen können.

- Warum: Die meisten Teams haben eine Instanz und einen Arbeitsbereich. Mehrere Konten machen Mitteilungen (welcher
  Arbeitsbereich?), Widgets (welches Konto?) und Kurzbefehle aufwendiger, ohne dass 1.0 davon lebt.
- Verworfen für 1.0: mehrere Konten mit Wechsel über das Konto-Symbol.

### 8. Daten und Aktualität

- Lesen: zuerst der Cache, dann das Netz. Jede Ansicht zeigt den Stand („vor 12 Min.“), wenn sie nicht frisch ist.
- Aktualisieren: beim Öffnen, beim Zurückkehren in die App, durch Ziehen, beim Eintreffen einer Mitteilung für das
  betroffene Objekt und bei einem Signal. Keine dauerhafte Verbindung; im offenen Chat fragt die App in kurzen
  Abständen nach, solange er sichtbar ist.
- `GET /v1/home/summary` mit `ETag` ist der eine Aufruf für Startseite und Widgets. Er liefert Zahlen, Antwortquote,
  Verläufe von 14 Tagen und je Gruppe die bis zu drei dringendsten Einträge, sodass „Heute“ und jedes Widget mit
  einem Aufruf auskommen.
- Schreiben: nur mit Verbindung. Angefangene Antworten bleiben als lokaler Entwurf erhalten. Jede schreibende
  Anfrage trägt einen `Idempotency-Key`, damit ein Wiederholen nach Zeitüberschreitung nichts doppelt sendet.
- Grenzwerte: Die App bündelt Aufrufe und beachtet `Retry-After`.

### 9. Mitteilungen

```
Instanz --(verschluesselt fuer das Geraet)--> Relay --> APNs / FCM --> Geraet
                                                                         |
                                       Erweiterung bzw. Dienst der App entschluesselt
                                       mit dem privaten Schluessel des Geraets und zeigt an
```

- Schlüssel: Das Gerät erzeugt ein P-256-Schlüsselpaar und ein Geheimnis, fordert beim Relay je eine Adresse für
  Meldungen und Signale an und meldet beides an der Instanz an (`PUT /v1/devices/self/push`). Antwortet die Instanz
  mit 409 `conflict` (die Adresse gehört noch zum angemeldeten Gerät einer anderen Person), fordert die App neue
  Adressen an und meldet diese an.
- iOS: Eine Erweiterung für Mitteilungen entschlüsselt (CryptoKit) und setzt Titel, Text, Gruppe und Kategorie.
  Schlägt das fehl, bleibt der neutrale Ersatztext, und die App meldet ihr Push-Ziel beim nächsten Start neu an.
- Android: Der Messaging-Dienst entschlüsselt und baut die Mitteilung selbst. Kanäle nach Dringlichkeit (Handeln,
  Hinweise, Berichte); Support-Nachrichten im Gesprächsstil.
- Aktionen je Art: Antworten mit Texteingabe (Support), Freigeben (Freigaben, nur bei entsperrtem Gerät),
  Übernehmen (Review, Konversation), Als gelesen markieren. Jede Aktion ist ein API-Aufruf mit dem Geräte-Token;
  scheitert er, erscheint eine Mitteilung mit dem Grund. Ein Ablehnen von Freigaben kennt die API nicht; wer nicht
  freigeben will, öffnet das Review und überarbeitet oder verwirft den Entwurf.
- Dringlichkeit: Die Klasse Handeln kommt als zeitkritische Mitteilung, Berichte leise. Ruhezeiten und Matrix regelt
  die Instanz; die App zeigt und ändert dieselben persönlichen Einstellungen wie das Web.
- Seite vor der Systemabfrage: erklärt den Nutzen, hat genau eine neutrale Schaltfläche („Weiter“), keine
  Möglichkeit zum Überspringen oder Schließen, und löst die Systemabfrage sofort aus, auf jedem Weg durch die
  Einrichtung. Nach einer Ablehnung fragt die App nicht erneut, sondern erklärt die Folge und verlinkt in die
  Einstellungen des Systems. Dasselbe Muster gilt auf Android für die Berechtigung ab Version 13.

### 10. Widgets

| Widget | Größen | Inhalt | Aktion |
|---|---|---|---|
| Umsatz | klein, mittel, Sperrbildschirm | gestern, Veränderung, Verlauf 14 Tage, Ziel | öffnet Zahlen |
| Bewertung | klein, Sperrbildschirm | Schnitt 30 Tage als Ring, Trend | öffnet Zahlen |
| Offen | klein, mittel | offene Reviews, Freigaben, ungelesener Support | öffnet die Liste, „Übernehmen“ |
| Heute | groß | alles zusammen mit den drei dringendsten Einträgen | öffnet den Eintrag |

- Daten: `GET /v1/home/summary` direkt aus dem Widget, mit `ETag`. Je Widget ist einstellbar, ob es alle Apps oder
  eine bestimmte zeigt.
- Aktualisierung: Signal der Instanz (iOS: Push für Widgets, Android: Datennachricht, die Glance neu zeichnen
  lässt) und zusätzlich ein Zeitplan von etwa 30 Minuten. Die abonnierten Themen ergeben sich aus den platzierten
  Widgets; ohne Widgets abonniert das Gerät nichts.
- Beträge: nur mit Finanzzugriff. Auf dem Sperrbildschirm sind Beträge verborgen, bis das Gerät entsperrt ist; das
  lässt sich in den Einstellungen abschalten.
- Ohne Anmeldung zeigt jedes Widget einen Hinweis mit Sprung in die App, nie alte Zahlen eines entfernten Kontos.
- iOS zusätzlich: Steuerelement im Kontrollzentrum („Offene Reviews“), Kurzbefehle über App Intents.

### 11. Startanimation

```
 Startbild          Augen oeffnen         Ringe wandern            Heute
  .-----.             .-----.
 (  - -  )    -->    (  O O  )    -->      O       O      -->   [ 4,6 ]  [ 72 % ]
  '-----'             '-----'           (Koerper blendet aus)   Bewertung   Ziel
```

- Die Eule steht ruhig auf dem Startbild, öffnet die Augen, ihre zwei Augenringe lösen sich und werden zu den beiden
  Kennzahl-Ringen von „Heute“: links die Bewertung, rechts der Zielfortschritt beim Umsatz. Ohne Finanzzugriff oder
  ohne Umsatzziel zeigt der rechte Ring die Antwortquote der letzten 30 Tage.
- Dauer höchstens etwa eine Sekunde, nur beim Kaltstart. Das Laden läuft währenddessen; liegen Daten im Cache,
  füllen sich die Ringe direkt auf ihre Werte.
- Bei reduzierter Bewegung ersetzt eine Überblendung die Animation.
- iOS: statisches Startbild, erster Bildschirm deckungsgleich, Übergang mit passender Geometrie. Android:
  Startbildschirm des Systems mit animiertem Symbol und eigenem Ausgang in die Compose-Oberfläche.

### 12. Gestaltung

- Bedienelemente des Systems unverändert: Leisten, Blätter, Menüs, Listen, Wischgesten. Keine eigene Tab-Leiste,
  keine eigenen Schalter.
- Farben: Akzent ist das MetriOwl-Blau der Weboberfläche mit eigener Abstufung für Hell und Dunkel; Statusfarben
  (gut, Warnung, kritisch) wie im Web. Android verwendet ein festes Farbschema aus dem Marken-Blau statt der
  dynamischen Systemfarben, damit die App überall gleich aussieht und das Blau Erkennungszeichen bleibt. Das
  thematische Symbol auf dem Home-Bildschirm folgt weiter dem System.
- Wiedererkennung: Ringe für Verhältnisse, Kurven für Verläufe, die Eule in Leerzuständen und beim Start. Leere
  Listen sind ein Erfolg („Alles beantwortet“) und zeigen das auch.
- Schrift des Systems, Ziffern mit fester Breite in Kennzahlen, dynamische Schriftgrößen ohne abgeschnittene Texte.
- Bewegung und Haptik sparsam und mit Bedeutung: Veröffentlichen, Freigeben, Übernehmen. Übergänge vom Listeneintrag
  ins Detail mit dem Zoom des Systems.
- Diagramme: Swift Charts auf iOS, eine Compose-Bibliothek für Diagramme auf Android; beide mit Auswahl per Finger
  und vorlesbaren Werten.
- Darstellung: Hell, Dunkel, Automatisch als Einstellung in der App. Sprache: Deutsch und Englisch, auf beiden
  Plattformen über die Spracheinstellung pro App.

### 13. iPad und Tablets

Seitenleiste mit den Bereichen, darunter gespeicherte Ansichten und Apps. Reviews und Support dreispaltig: Liste,
Detail beziehungsweise Chat, Zusatz (Kontext, Diagnose). Frei skalierbare Fenster, mehrere Fenster nebeneinander,
Tastaturkürzel für die häufigen Aktionen, Menüleiste auf dem iPad, Ziehen von Bildern in eine Antwort. Android:
anpassungsfähige Layouts für Tablets und Faltgeräte mit Navigationsschiene und Listen-Detail-Ansicht.

### 14. Schutz auf dem Gerät

- App-Sperre mit Face ID, Touch ID oder Fingerabdruck als Einstellung, mit wählbarer Frist nach dem Verlassen der
  App. Im App-Umschalter ist der Inhalt verdeckt, wenn die Sperre aktiv ist.
- Cache und Schlüssel sind durch den Geräteschutz verschlüsselt und nicht Teil von Sicherungen.
- Entfernt ein Admin das Gerät oder endet die Sitzung, löscht die App beim nächsten 401 die Daten des Kontos und
  zeigt die Anmeldung.
- Die App protokolliert keine Inhalte, Tokens oder Adressen.

### 15. Umgang mit Serverversionen

Beim Verbinden und danach einmal täglich liest die App `GET /api/v1/meta`. Fehlt `device-sign-in`, erklärt sie, dass
die Instanz mobile Apps nicht unterstützt oder zu alt ist, und nennt die nötige Version. Einzelne Funktionen hängen
an Fähigkeiten: ohne `support-reply-images` kein Bild-Knopf, ohne `support-search` keine Konversationen in der Suche
und kein Filter „mir zugewiesen“, ohne `refresh-signals` nur der Zeitplan der Widgets.
Kennt die App einen höheren API-Stand nicht, arbeitet sie mit dem weiter, was sie kennt.

### 16. Demo und Prüfung durch die Stores

Die Demo-Instanz dient als Zugang für die Prüfung: Die Prüfer tippen auf „Demo ausprobieren“ und brauchen weder
Server noch Konto. Push gibt es in der Demo nicht; die Hinweise für die Prüfung beschreiben das.

### 17. Eigene SDKs in der App

Die Apps binden `metriowl-swift` und `metriowl-kotlin` ein: Nutzungsanalyse ohne personenbezogene Daten und „Hilfe
und Feedback“ als In-App-Konversation mit dem Hersteller. Ziel ist die Instanz des Herstellers, nie die Instanz des
Teams. Die Nutzungsanalyse ist standardmäßig an, hat einen Schalter in den Einstellungen und steht offen in den
Datenschutzangaben der Stores. Gemeldet werden Ereignisse wie „Antwort gesendet“ oder „Widget hinzugefügt“, nie
Inhalte, Namen von Apps oder die Adresse der Instanz.

### 18. Qualität und Auslieferung

- Gemeinsame Testvektoren für die Push-Entschlüsselung, erzeugt von den Tests des Servers, damit Instanz, iOS und
  Android nachweislich dasselbe Format sprechen.
- Unit-Tests für Anmeldung, Token-Erneuerung unter Gleichzeitigkeit, Cache und Fähigkeiten; Oberflächentests gegen
  einen Schein-Server aus den Beispielen der OpenAPI-Beschreibung; Bildvergleiche in Hell und Dunkel, Deutsch und
  Englisch, Telefon und Tablet.
- Auf echten Geräten früh prüfen: Zustellung und Entschlüsselung im gesperrten Zustand, Signale für Widgets,
  Aktionen aus Mitteilungen.
- Simulatoren und Emulatoren werden nach jedem Testlauf heruntergefahren.
- Auslieferung zuerst über TestFlight und den internen Test bei Google, dann gestaffelt in die Stores.

### 19. Repositories, Lizenz und Ort der Specs

- Zwei öffentliche Repositories: `metriowl-ios` und `metriowl-android`, unter der Elastic License 2.0 wie der
  Server. Wer eine Instanz selbst betreibt, kann nachprüfen, dass Mitteilungen nur auf dem Gerät lesbar sind, und
  die App mit eigenem Relay selbst bauen.
- Kennung auf beiden Plattformen `com.metriowl.app`; Erweiterungen hängen daran (`com.metriowl.app.widgets`,
  `com.metriowl.app.notifications`). Die Rücksprungadresse der Anmeldung aus Stufe 1 passt dazu.
- Signaturschlüssel, Zugangsdaten für die Stores und die Schlüssel des Relays liegen nie in den Repositories,
  sondern nur als Geheimnisse der CI. Commits tragen von Anfang an nur die noreply-Adresse.
- Die Specs der Apps liegen in diesem Repository unter `openspec/specs/mobile/app-…`. Eine Anforderung gilt für
  beide Apps; wo sich die Plattformen unterscheiden, steht das in eigenen Szenarien. Die App-Repositories verweisen
  darauf und führen kein eigenes OpenSpec.
- Verworfen: private Repositories mit leerem öffentlichem Zwilling (der Code bliebe verborgen, das Vertrauen in die
  Verschlüsselung beruhte auf Zusagen); Unterordner im Server-Repository (drei Build-Systeme und lange CI-Läufe an
  einem Ort); Specs in den App-Repositories (dieselbe Anforderung stünde zweimal da und liefe auseinander).

### 20. Ausblick auf Stufe 3 und 4

- **Stufe 3, Uhr**: Apple Watch mit Mitteilungen samt Aktionen, Komplikationen mit den Ringen und einem Widget im
  Smart-Stapel; Wear OS mit Kacheln und Komplikationen. Die Uhr spricht über das Telefon oder direkt mit der
  Instanz; das entscheidet der Change der Stufe 3.
- **Stufe 4, Release-Wache**: Nach einem neuen Release zeigt eine Live-Aktivität (iOS) beziehungsweise eine
  laufende Mitteilung (Android) für begrenzte Zeit, wie sich Bewertungen, Abstürze und Reviews entwickeln. Dafür
  braucht der Server eine Release-Wache und das Relay eine weitere Art von Adresse. Deshalb sind Adressen im Relay
  schon jetzt nach Art getrennt.

## Risks / Trade-offs

- [Zwei Codebasen laufen im Funktionsumfang auseinander] → gemeinsame Specs je Fähigkeit, gleiche Liste der
  API-Operationen, Abnahme jeder Funktion auf beiden Plattformen.
- [Öffentlicher Code erleichtert Nachbauten in den Stores und legt die Historie offen] → Lizenz wie beim Server,
  Name und Symbol sind nicht Teil der Lizenz; keine Geheimnisse im Repository, Commits nur mit noreply-Adresse.
- [Der QR-Code hängt an metriowl.com] → nur Bequemlichkeit: Die Adresse lässt sich immer eintippen, und die
  Anmeldung selbst läuft nie über die Website.
- [Apple stellt Signale für Widgets nicht zuverlässig zu] → Zeitplan als zweiter Weg, „Stand“ im Widget sichtbar,
  frühe Prüfung auf echten Geräten.
- [Erneuerungstoken wird von App und Erweiterungen gleichzeitig eingelöst und die Sitzung endet] → gemeinsame
  Sperre, Speichern vor Benutzen, Toleranz des Servers, Test mit parallelen Prozessen.
- [Die Erweiterung für Mitteilungen kann im gesperrten Zustand den Schlüssel nicht lesen] → Schlüssel mit
  Verfügbarkeit nach dem ersten Entsperren ablegen; Ersatztext als Rückfall.
- [Die Prüfung der Stores bemängelt eine App, die ohne eigenen Server leer ist] → Demo als erster sichtbarer Weg,
  Hinweise für die Prüfung, Seite vor der Systemabfrage nach Regel.
- [iOS 26 als Mindestversion schließt ältere Geräte aus] → bewusst gewählt: Widget-Push und Liquid Glass gibt es
  erst dort, und der Standard verlangt aktuelle Hauptversion minus eins.
- [Eigene Nutzungsanalyse in einer App für Teams wirkt aufdringlich] → keine personenbezogenen Daten, Schalter,
  offene Beschreibung; die Instanz des Teams erfährt davon nichts.
- [Selbst betriebene Instanzen mit selbst signierten Zertifikaten oder nur im Heimnetz] → klare Fehlermeldung; Push
  funktioniert trotzdem, weil die Instanz das Relay aufruft und nicht umgekehrt.

## Migration Plan

1. Voraussetzung: `add-mobile-app-foundation` ist ausgeliefert, das Relay läuft.
2. App-Kennungen festlegen, Zugangsdaten für Apple und Google im Relay hinterlegen, Zustellung auf echten Geräten
   prüfen.
3. Interne Tests (TestFlight, interner Test bei Google) gegen die eigene Instanz und die Demo.
4. Offener Test mit einigen Teams, danach gestaffelte Veröffentlichung in beiden Stores.
5. Rückweg: Eine fehlerhafte App-Version wird im Store zurückgezogen; der Server bleibt unberührt, und Admins können
   mobile Apps jederzeit pro Arbeitsbereich ausschalten.

## Open Questions

Die Punkte, die Specs und Aufgaben verändern, sind entschieden (siehe Context). Später klärbar, ohne diesen Change
zu verändern:

- Mindestversionen für die Uhr (Vorschlag watchOS 26; Wear OS offen) in Stufe 3.
- Wann mehrere Konten nachkommen; die Datenhaltung ist vorbereitet.
- Ein Ablehnen wartender Freigaben kennt die API nicht. Die App bietet deshalb nur „Freigeben“ und den Weg zum
  Review. Ob ein Ablehnen mit Begründung dazukommen soll, wäre eine Änderung am Review-Workflow im Web und in der
  API und damit ein eigener Change.
- Ob das Sperren von Installationen und Ankündigungen je in die App kommen; beides braucht `manage` und ist bewusst
  nicht Teil von 1.0.
- Ob die Apps im Store kostenlos sind (Annahme: ja).
