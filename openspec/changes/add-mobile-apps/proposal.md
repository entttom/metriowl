# Proposal

## Why

MetriOwl lässt sich heute nur im Browser bedienen. Wer unterwegs ist, erfährt von einer schlechten Bewertung, einer
wartenden Freigabe oder einer Support-Nachricht per Web-Push oder Telegram und muss dann eine Webseite öffnen, die
nicht für das Telefon gemacht ist. Teams wollen in Sekunden antworten, freigeben und ihre Zahlen sehen, ohne sich
jedes Mal anzumelden.

Diese Änderung ist Stufe 2 von vier: native Apps für iOS und Android als Begleiter zur Weboberfläche. Sie setzt den
Change `add-mobile-app-foundation` voraus (Geräte-Anmeldung, Push über das Relay, Versionsabgleich, Support über die
API, kompakte Übersicht).

Stand dieses Changes: Vorhaben und Entwurf halten die Entscheidungen aus der Erkundung fest. Specs und Aufgaben
sind der nächste Schritt.

## What Changes

- **Zwei native Apps**: iOS und iPadOS in Swift mit SwiftUI (ab iOS 26), Android in Kotlin mit Jetpack Compose (ab
  Android 13), jeweils für Telefon und Tablet. Gestaltung nah am System: Liquid Glass auf iOS, Material 3 auf Android.
  Die Marke zeigt sich über Blau, Eule, Ringe und Diagramme, nicht über eigene Bedienelemente.
- **Begleiter, kein Ersatz**: Die Apps decken die tägliche Arbeit ab. Einrichtung und Verwaltung (Store-Verbindungen,
  Benutzer, Regeln, Integrationen, KI-Einstellungen) bleiben im Web; die App verweist dorthin.
- **Verbinden und Anmelden**: Adresse der Instanz eingeben oder QR-Code aus dem Web scannen, im Browser des Systems
  anmelden (Passkey, 2FA, SSO), Gerät bestätigen. Eine Demo lässt sich ohne eigenen Server ausprobieren.
- **Heute**: Startseite mit dem, was jetzt zu tun ist (mir zugewiesene Reviews, wartende Freigaben, ungelesene
  Support-Nachrichten), und den wichtigsten Kennzahlen als Ringe und Kurven.
- **Reviews**: Warteschlange mit Filtern und gespeicherten Ansichten, Wischgesten, Detail mit Kontext, Antwort mit
  Vorlage oder KI-Entwurf, Übersetzung, Quality Gate, Veröffentlichen, Freigaben erteilen.
- **Support**: vollwertiger Posteingang für In-App-Konversationen mit Chat, Bildern, Vorlagen, KI-Entwurf,
  Übersetzung, Status, Zuweisung an mich, internen Notizen, Diagnose und Lesestand.
- **Zahlen**: Umsatz (nur mit Finanzzugriff), Bewertungen, Nutzung und Auffälligkeiten je App, mit Diagrammen zum
  Anfassen.
- **Suche** über Reviews, Konversationen und Apps.
- **Mitteilungen**: verschlüsselter Push in den drei Dringlichkeitsklassen, mit Aktionen direkt aus der Mitteilung
  (antworten, freigeben, übernehmen, als gelesen markieren), eigenem Posteingang und den persönlichen Einstellungen.
- **Widgets**: Umsatz, Bewertung, offene Reviews, Freigaben und Support für Home-Bildschirm und Sperrbildschirm,
  teils mit Schaltflächen. Sie aktualisieren sich über die Signale der Instanz und zusätzlich nach Zeitplan.
- **Startanimation**: Die Eule öffnet die Augen, ihre Augenringe werden zu den beiden Kennzahl-Ringen der Startseite.
  Kurz, überspringbar durch die Systemeinstellung für reduzierte Bewegung, ohne das Laden zu verzögern.
- **Systemfunktionen**: Kurzbefehle und Siri (App Intents), Spotlight, Steuerelemente im Kontrollzentrum,
  App-Sperre mit Face ID oder Fingerabdruck, Teilen-Menü, Tastaturkürzel und frei skalierbare Fenster auf dem iPad;
  auf Android App-Shortcuts, Vorhersage-Geste für Zurück, thematisches Symbol, Sprache pro App.
- **Darstellung und Sprache**: Hell, Dunkel und Automatisch, wählbar in der App; Deutsch und Englisch; volle
  Unterstützung für Bedienungshilfen.
- **Eigene Werkzeuge**: Die Apps verwenden das MetriOwl SDK selbst für Nutzungsanalyse und Hilfe in der App.

Nicht Teil dieser Änderung: Apple Watch und Wear OS (Stufe 3), die Release-Wache als Live-Aktivität (Stufe 4),
Verwaltung in der App, mehrere Konten nebeneinander, Schreiben ohne Verbindung, eine dauerhafte Live-Verbindung,
ein eigenes iPad- oder Mac-Programm über die iPad-App hinaus sowie Android unter 13 und iOS unter 26.

## Capabilities

### New Capabilities

- `mobile/app-connection`: Verbinden mit einer Instanz, Anmeldung und Abmeldung aus Sicht der App, Demo,
  Umgang mit zu alten Servern und fehlenden Fähigkeiten, App-Sperre.
- `mobile/app-home`: Startseite „Heute“ mit Aufgaben und Kennzahlen, Aktualisierung, Verhalten ohne Verbindung.
- `mobile/app-reviews`: Warteschlange, Detail, Antworten mit Hilfen, Veröffentlichen und Freigaben in der App.
- `mobile/app-support`: Posteingang und Chat für In-App-Konversationen in der App.
- `mobile/app-metrics`: Umsatz, Bewertungen, Nutzung und Auffälligkeiten in der App, Regeln für Beträge.
- `mobile/app-notifications`: Empfang und Anzeige von Mitteilungen, Aktionen, Posteingang, Einstellungen und die
  Seite vor der Systemabfrage für Mitteilungen.
- `mobile/app-widgets`: Widgets, ihre Inhalte, Aktionen, Aktualisierung und Verhalten ohne Anmeldung.
- `mobile/app-experience`: Gestaltung, Startanimation, Darstellungsmodi, Sprachen, Tablet-Layouts,
  Systemfunktionen und Bedienungshilfen.

### Modified Capabilities

Keine nach heutigem Stand. Fehlt den Apps beim Ausarbeiten der Specs etwas am Server, wird es in
`add-mobile-app-foundation` oder einem eigenen Change ergänzt, nicht hier.

## Impact

- Neue Codebasen außerhalb dieses Repositories: zwei öffentliche Repositories `metriowl-ios` und
  `metriowl-android` unter der Elastic License 2.0, App-Kennung `com.metriowl.app`. Dieses Repository bekommt nur
  die Specs unter `openspec/specs/mobile/`.
- Server: über `add-mobile-app-foundation` hinaus nur eine Seite „Mobile App verbinden“ im Web mit QR-Code und Links
  zu den Stores (Bereich `settings`); der QR-Code enthält nur die Adresse der Instanz, kein Geheimnis.
- Relay: Zugangsdaten für Apple (APNs-Schlüssel) und Google (Firebase-Projekt) hinterlegen, App-Kennungen auf die
  Erlaubnisliste setzen.
- Konten und Dienste: Apple Developer Program (App-ID, Erweiterungen, App-Gruppe, Push), Google Play Console,
  Firebase nur für Cloud Messaging, TestFlight und interner Test bei Google.
- Stores: Einträge in Deutsch und Englisch, Datenschutzangaben, Zugang für die Prüfung über die Demo-Instanz.
- Website und Dokumentation: Abschnitt zu den Apps auf metriowl.com, Seite `/connect` samt den Zuordnungsdateien,
  mit denen der QR-Code die App öffnet, `docs/MOBILE.md` um die Bedienung ergänzt, Datenschutzerklärung um Relay und
  Nutzungsanalyse der Apps.
- Abhängigkeiten: `metriowl-swift` und `metriowl-kotlin` (eigene SDKs); sonst möglichst nur Bibliotheken der
  Plattformen.
