# Proposal

## Why

Teams bedienen MetriOwl heute nur im Browser. Für unterwegs sind native Apps für iOS und Android geplant
(Change `add-mobile-apps`): Reviews und Freigaben bearbeiten, Support-Chats beantworten, Zahlen sehen. Dem Server
fehlt dafür das Fundament. Die REST-API nimmt nur API-Tokens, die ein Admin im Web anlegt; die OAuth-Anmeldung gilt nur
für den MCP-Endpunkt. Push an Geräte des Teams gibt es nicht, und die Schlüssel für Apple und Google gehören zur App im
Store und dürfen nicht in selbst betriebenen Instanzen liegen. Eine App aus dem Store trifft außerdem auf Instanzen
jeden Alters, und dem Support fehlen über die API Antworthilfen, Bilder und ein Lesestand.

Diese Änderung ist Stufe 1 von vier: Sie liefert alles, was der Server können muss, bevor die erste Zeile App-Code
entsteht.

## What Changes

- **Geräte-Anmeldung**: Die App öffnet die gewohnte Anmeldeseite der Instanz im Systembrowser (Passkey, 2FA und SSO
  funktionieren unverändert), die Person bestätigt das Gerät, und die App erhält eine Geräte-Sitzung. Sie baut auf dem
  vorhandenen OAuth-Server auf (Autorisierungscode mit PKCE, kurzlebiges Zugriffstoken, rotierendes Erneuerungstoken).
- **Rechte wie im Web**: Eine Geräte-Sitzung handelt als die angemeldete Person mit Rolle, App-Zugriff und
  Finanzzugriff. Verwalten-Aktionen (`manage`) gibt es über eine Geräte-Sitzung nie. Die Berechtigungsmatrix für
  API-Tokens und KI-Apps gilt für Geräte-Sitzungen nicht.
- **Schalter „Mobile Apps erlauben“** pro Arbeitsbereich, standardmäßig an. Ausschalten meldet alle Geräte sofort ab.
- **Angemeldete Geräte** unter Sicherheit: eigene Geräte sehen und entfernen, Admins sehen und entfernen alle.
- **Anmeldedauer**: Eine Geräte-Sitzung endet nach 90 Tagen ohne Nutzung, sofort bei Passwort-, 2FA- oder
  Rollenwechsel, beim Deaktivieren des Kontos und beim Entfernen des Geräts.
- **Versionsabgleich**: Ein öffentlicher Endpunkt nennt Serverversion, API-Stand und Fähigkeiten, damit die App
  „Server zu alt“ verständlich melden kann.
- **Push an Geräte**: Ein Gerät ist ein weiteres Push-Abo neben dem Browser. Die Instanz verschlüsselt jede Meldung
  für das Gerät und schickt sie an ein Relay. Einstellungen, Ruhezeiten, Drosselung und die drei Dringlichkeitsklassen
  gelten unverändert.
- **Aktualisierungssignale**: Stille, inhaltslose Signale lassen Widgets ihre Daten neu laden, wenn sich Umsatz,
  offene Reviews, Freigaben, Support oder Bewertung ändern. Höchstens ein Signal je Gerät in 15 Minuten.
- **Push-Relay** als eigene Betriebsart des MetriOwl-Images, betrieben unter `push.metriowl.com`: Es reicht
  verschlüsselte Pakete und Signale an Apple und Google weiter, sieht keine Inhalte und speichert nichts.
- **Support über die API vervollständigt**: Vorlagen, KI-Entwurf und Übersetzung, Bilder in Antworten, ein
  Lesestand je Teammitglied, der im Web und über die API gleich ist, sowie Textsuche und der Filter „mir
  zugewiesen“ für Konversationen.
- **Kompakte Übersicht**: Ein Endpunkt liefert in einem Aufruf, was Startseite und Widgets brauchen: Kennzahlen,
  Antwortquote, kurze Verläufe und die dringendsten Einträge.

Nicht Teil dieser Änderung: die Apps selbst (`add-mobile-apps`), Apple Watch und Wear OS, Live-Aktivitäten, eine
dauerhafte Live-Verbindung (WebSocket) für API-Clients, Verwalten-Aktionen über Geräte-Sitzungen, eine Anmeldung in der
App ohne Browser und eine andere Dringlichkeitsklasse für Support-Nachrichten.

## Capabilities

### New Capabilities

- `mobile/device-sign-in`: Anmeldung von Geräten der MetriOwl-Apps: Ablauf über den Browser, Bestätigung, Rechte einer
  Geräte-Sitzung, Lebensdauer und Ende, Schalter pro Arbeitsbereich, Liste der angemeldeten Geräte, Protokoll.
- `mobile/device-push`: Push der Instanz an angemeldete Geräte: Geräte-Abo, verschlüsselte Meldungen nach den
  persönlichen Einstellungen, Aktualisierungssignale für Widgets, Fehlerbehandlung.
- `mobile/push-relay`: Verhalten des Relays zwischen Instanzen und den Push-Diensten von Apple und Google: Adressen,
  Annahme, Weitergabe, Grenzen und Datenschutz.
- `mobile/server-compatibility`: Auskunft über Version, API-Stand und Fähigkeiten einer Instanz und die Zusagen, auf
  die sich Apps aus dem Store verlassen.

### Modified Capabilities

- `api/rest-v1`: Die Anmeldung akzeptiert zusätzlich Geräte-Sitzungen; neue Endpunkte für Support-Antworthilfen,
  Bilder in Support-Antworten, den Lesestand und die kompakte Übersicht; Suche und Filter in der Liste der
  Konversationen.
- `support/team-inbox`: Konversationen erhalten einen Lesestand je Teammitglied.

## Impact

- Bereich `auth`: OAuth-Server um Geräte-Sitzungen erweitert (Client-Art, Rücksprung an die App, eigene Token-Art),
  neue Tabellen für Geräte und den Schalter, Seite „Sicherheit“ mit Geräteliste, Audit-Ereignisse.
- Bereich `notifications`: Geräte-Abos, Versand über das Relay, Signale mit Bündelung; die Verschlüsselung des
  Web-Push wird wiederverwendet.
- Bereich `support`: neue API-Operationen für Vorlagen, KI-Entwurf, Übersetzung und Bild-Upload, neue Tabelle für den
  Lesestand, Markierung im Posteingang.
- Bereich `public`: Meta-Endpunkt, kompakte Übersicht, Anmeldung der REST-API, OpenAPI.
- Bereiche `sales` und `reviews`: melden Änderungen über eine neue Schnittstelle von `notifications`, damit Signale
  entstehen (additiv).
- Fundament: `application.ex` (Betriebsart Relay), Router, `config/runtime.exs`, `ExternalHTTP` (Relay als Ziel),
  Scheduler (Signalversand, Aufräumen), Layout der Sicherheitsseite.
- Betrieb: neuer Dienst `push.metriowl.com` auf dem eigenen Server (Coolify) mit den Zugangsdaten für Apple und
  Google als Geheimnisse, DNS-Eintrag, Überwachung. Voraussetzung sind ein APNs-Schlüssel und ein Firebase-Projekt
  für die Apps.
- Dokumentation: `docs/API.md`, `docs/TECHNICAL.md`, neue `docs/MOBILE.md` (Anmeldung, Push, Relay, Datenschutz),
  `docs/inventory/auth.md`, `notifications.md`, `support.md`.
