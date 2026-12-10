# Proposal

## Why

App-Nutzer können heute nur über Store-Reviews mit dem Entwickler sprechen: öffentlich, ohne Rückkanal und ohne
technischen Kontext. MetriOwl kennt über die Nutzungsanalyse bereits Installation, Version, Sitzung, Funktionen und
Fehler jeder App. Ein Support-Kanal direkt in der App, der diesen Kontext automatisch mitliefert, macht aus einer
Ein-Stern-Bewertung ein lösbares Gespräch und verbindet Bugs und Ideen mit Feedback-Hub und bekannten Problemen.

## What Changes

- Neuer Bereich `support` mit eigenen Daten, Berechtigungen und Aufbewahrung, der App-Schlüssel, Installationen,
  Sitzungen und Fehler der Nutzungsanalyse über deren Schnittstelle nutzt.
- **In-App-Konversationen**: Nutzer starten aus der App heraus beliebig viele Konversationen (Problem, Bug, Idee,
  Frage), mit Text, Fotos und auf Wunsch Diagnosedaten. Die Identität ist die Installation; nach einer Neuinstallation
  sind die Konversationen bewusst weg. Jede Installation erhält ein eigenes Geheimnis, damit niemand fremde
  Konversationen lesen kann.
- **Diagnose-Kontext**: MetriOwl ergänzt jede Nachricht serverseitig um Version, Gerät, Funktionszustand, die letzten
  Ereignisse der Sitzung und die letzten Fehler; die App kann einen begrenzten eigenen Zustand mitsenden.
- **Posteingang im Web** für das Team: antworten (mit Vorlagen, KI-Entwürfen und Übersetzung), Status, Diagnose-Panel,
  Bewertung nach Abschluss, erwartete Antwortzeit pro App, Benachrichtigung des Teams über die bestehenden Kanäle.
- **Verbindung zu Intelligence**: neue Konversationen erscheinen im Feedback-Hub; Konversationen lassen sich mit
  bekannten Problemen verknüpfen, inklusive automatischer Antwort und Nachricht an alle Betroffenen bei Erledigung.
- **Sperren als stiller Shadow-Ban** und Rate-Limits pro Installation.
- **Einmalige Ankündigungen**: Nachrichten mit Zielgruppe (App, Plattform, Version, Sprache, Land, Feature-Flag) und
  Zeitfenster, die jede Installation genau einmal beim App-Start sieht; Anzeige, Schließen und Klick werden gezählt.
- **Optionaler Push an App-Nutzer** über APNs und FCM mit Zugangsdaten pro App. Ohne Push prüft die App beim Start, beim
  Wechsel in den Vordergrund und bei offenem Chat auf neue Nachrichten.
- **MetriOwl SDK** für Swift (iOS, iPadOS, macOS) und Kotlin (Android) als Fork der MIT-lizenzierten Aptabase-SDKs,
  öffentlich als Open Source. Es bleibt mit `/api/v0/*` kompatibel und bringt Chat, Sprechblase mit animiertem
  Chatfenster, Ankündigungs-Popup, Melden per Schütteln oder Screenshot, Nachfrage nach Absturz und Push mit.
- REST-API und MCP-Tools für Konversationen, Antworten, Sperren, Ankündigungen und Push-Einstellungen mit neuen
  Berechtigungen `support:read`, `support:write`, `support:manage`.

Nicht Teil dieser Änderung: E-Mail als Antwortkanal, Konten oder geräteübergreifende Identität für App-Nutzer,
WebSocket-Verbindungen zur App, Marketing-Push außerhalb von Ankündigungen, Review-Gating („Bewerte uns“ nur für
Zufriedene), ein Web-Widget für Websites.

## Capabilities

### New Capabilities

- `support/conversations`: Konversationen aus Sicht der App: Registrierung der Installation, Anlegen, Nachrichten,
  Anhänge, Diagnose-Kontext, Abfrage neuer Nachrichten, Rate-Limits, Shadow-Ban, Aufbewahrung und Löschung.
- `support/team-inbox`: Bearbeitung durch das Team im Web: Posteingang, Antworten, Status, Diagnose-Panel, Sperren,
  Bewertung, Antwortzeit, Team-Benachrichtigungen und Verbindung zu Feedback-Hub und bekannten Problemen.
- `support/announcements`: einmalige Ankündigungen mit Zielgruppe, Zeitfenster, Auslieferung und Zählung.
- `support/app-push`: Push an App-Nutzer über APNs und FCM: Zugangsdaten, Geräte-Tokens, Versand, Fehlerbehandlung.
- `sdk/metriowl-sdk`: Verhalten der MetriOwl SDKs für Swift und Kotlin: Kompatibilität, Oberfläche, Abfragen, Push,
  Datenschutz, Lizenz und Verteilung.

### Modified Capabilities

- `api/permission-matrix`: Der Berechtigungskatalog erhält `support:read`, `support:write` und `support:manage`.
- `api/rest-v1`: Neue Endpunkte für Support (Konversationen, Antworten, Sperren, Ankündigungen, Push-Einstellungen).

## Impact

- Neuer Bereich nach AGENTS.md: `lib/metriowl/support/`, `lib/metriowl_web/live/support/`,
  `lib/metriowl_web/controllers/support/`, `lib/metriowl_web/routes/support.ex`, `support_components.ex`,
  `assets/css/areas/support.css`, `assets/js/hooks/support.js`, `priv/gettext/de/LC_MESSAGES/support.po`, Tests und
  Fixtures. Neue Mandanten-Migration für die Support-Tabellen.
- Fundament: Router, Navigation, Einstellungsnavigation, Scheduler (Aufbewahrung, Push-Versand), `ExternalHTTP`
  (Vendor-Hosts für APNs und FCM), Rate-Limits der Maschinen-Pipeline, Berechtigungskatalog, API- und MCP-Register.
- Additive Schnittstellenfunktionen in `product_analytics` (Kontext einer Installation, Löschung einer Installation
  meldet sich bei `support`), `intelligence` (Feedback aus Support, Verknüpfung mit bekannten Problemen),
  `notifications` (neuer Benachrichtigungstyp), `ai` (Antwortentwurf für Konversationen).
- Neue öffentliche Endpunkte unter `/api/v0/support/*` (Maschinen-Pipeline, App-Key und Installationsgeheimnis).
- Speicherplatz für Anhänge im Dateiverzeichnis des Mandanten.
- Externe Repositories `metriowl-swift` und `metriowl-kotlin` (öffentlich, MIT), bewusste Ausnahme vom
  GitHub-Standard mit leerem öffentlichem Repository.
- Dokumentation: `docs/inventory/support.md`, SDK-Anleitung, Datenschutzhinweise für App-Entwickler.
