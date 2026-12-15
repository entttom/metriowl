<div align="center">

<img src="website/src/favicon.svg" width="72" height="72" alt="MetriOwl Logo">

# MetriOwl

**App-Reviews in Antworten, Entscheidungen und Roadmap verwandeln.**

MetriOwl bündelt App-Store- und Google-Play-Reviews sowie Kundenfeedback in einem selbst gehosteten Arbeitsbereich.
Die KI schreibt Entwürfe, Ihr Team gibt frei, und die Erkenntnisse landen direkt beim Produkt.

[Live-Demo](https://demo.metriowl.com/demo?utm_source=github) · [Website](https://metriowl.com/de/) · [GitHub](https://github.com/entttom/metriowl) · [Docker Hub](https://hub.docker.com/r/entttom/metriowl) · [English](README.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-dashboard-dark.jpg">
  <img src="docs/screenshots/de-dashboard-light.jpg" alt="MetriOwl Übersicht mit offenen Reviews, Freigaben und aktiven Problemen" width="900">
</picture>

</div>

## In einem Klick ausprobieren

Ohne Installation und ohne Anmeldung: Die **Live-Demo** gibt Ihnen einen eigenen Arbeitsbereich mit Beispieldaten – drei
Apps, rund 200 Reviews, Entwürfe, Freigaben, Incidents und Auswertungen, dazu Verkäufe für App Store und Google Play, Nutzungsanalyse und Store-Einträge.

**[Eigene Demo starten →](https://demo.metriowl.com/demo?utm_source=github)**

- Nur Sie sehen, was Sie dort tun, und Sie können zwischen Admin, Editor und Viewer wechseln.
- Die KI ist simuliert: Es wird kein KI-Anbieter aufgerufen und nichts kostet Geld.
- Stores, E-Mail, Push, Telegram und Webhooks werden nie kontaktiert.
- Ihre Demo wird nach 24 Stunden (oder ein paar Stunden ohne Aktivität) gelöscht. Zurücksetzen geht jederzeit.

## Was MetriOwl kann

| | |
|---|---|
| **Ein Posteingang für alle Stores** | Reviews aus App Store und Google Play an einem Ort, mit gespeicherten Ansichten, Sammelaktionen und Zuweisungen. Alle Apps lassen sich direkt aus App Store Connect und der Google Play Console laden, eine Android-App lässt sich mit ihrem iOS-Gegenstück zu einem Produkt zusammenführen. Alle Store-Verbindungen stehen auf einer Seite **Store-Konten**, die je Konto zeigt, was schon funktioniert: Reviews, Verkäufe und Statistik. |
| **KI-Entwürfe in Ihrer Markenstimme** | Antworten in der Sprache der Rezensent:innen, nach Ihren Markenregeln, lernend aus den freigegebenen Antworten. |
| **Qualitätsprüfung und Freigaben** | Regeln legen fest, was freigegeben werden muss. Jeder Entwurf wird vor dem Veröffentlichen bewertet. |
| **Feedback jenseits der Stores** | Kundenfeedback sammeln und in Feature-Wünsche und Aufgaben überführen. |
| **Erkenntnisse und Trends** | Trends, wiederkehrende Themen und ein Analyst, dem Sie Fragen zu Ihren Reviews stellen. |
| **Verkäufe und Umsatz** | Downloads, Installationen, In-App-Käufe, Abos, Erlöse und Auszahlungen aus App Store Connect **und Google Play** nebeneinander und neben Ihren Reviews. Persönliche Dashboards, die Sie selbst anordnen, geräteübergreifend gemerkte Filter, automatische Auffälligkeiten und Wochen-/Monatsberichte. [Details](docs/SALES.md) (englisch) |
| **Nutzungsanalyse** | Wie Ihre Apps wirklich genutzt werden: aktive Installationen, Sitzungen, Ereignisse, Feature Adoption und Retention, empfangen von den offiziellen Aptabase-SDKs (Swift, Kotlin) direkt durch MetriOwl – ohne Analytics-Dienst und ohne zusätzliche Datenbank. [Kurzanleitung](docs/PRODUCT_ANALYTICS_KURZANLEITUNG.md) · [Details](docs/PRODUCT_ANALYTICS.md) (englisch) |
| **ASO-Light** | Store-Einträge analysieren, prüfbare KI-Vorschläge und Keyword-Ideen aus Reviews, Lokalisierungen und Conversion prüfen. Ohne kostenpflichtigen ASO-Dienst. |
| **In-App-Support** | Ein Chat „Hilfe & Feedback“ direkt in Ihren iOS-, iPadOS-, macOS- und Android-Apps mit dem quelloffenen MetriOwl SDK (Swift, Kotlin): Nutzer melden Probleme, Fehler, Ideen und Fragen mit Fotos und, wenn sie zustimmen, Diagnosedaten. Ihr Team antwortet aus einem gemeinsamen Postfach mit Vorlagen, KI-Entwürfen, Übersetzung und Verknüpfung mit bekannten Problemen. Einmalige Ankündigungen und optionale Push-Nachrichten erreichen die Nutzer Ihrer App ebenfalls. Ohne Nutzerkonten. [Details](docs/SUPPORT_SDK.md) (englisch) |
| **Incidents** | Wiederkehrende Probleme werden gebündelt, nach Schwere bewertet und gegen Fristen verfolgt. |
| **Benachrichtigungen** | Slack, Microsoft Teams, Telegram, E-Mail und Push, dazu Übergabelinks für den Support. Drei Dringlichkeitsklassen halten den Lärm klein: Berichte kommen als eine Sammelmeldung, Push und Telegram senden höchstens sechs Hinweise pro Stunde und fassen danach zusammen, einzelne Apps lassen sich stummschalten. |
| **Offene Schnittstellen** | REST-API und MCP-Endpunkt. KI-Apps wie Claude, ChatGPT oder Codex verbinden sich mit einer normalen Anmeldung (OAuth 2.1) und arbeiten immer mit den Rechten der angemeldeten Person: Reviews suchen und lesen, Product Health, Incidents und Nutzungszahlen abfragen, interne Notizen anlegen. [Details](docs/MCP.md) (deutsch) |

## Ein Blick hinein

Hell und dunkel, Deutsch und Englisch.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-review-detail-dark.jpg">
  <img src="docs/screenshots/de-review-detail-light.jpg" alt="Ein Review mit Übersetzung, Einordnung und KI-Entwurf" width="900">
</picture>

*Ein Review mit Übersetzung, Einordnung und KI-Entwurf.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-approvals-dark.jpg">
  <img src="docs/screenshots/de-approvals-light.jpg" alt="Freigaben, die auf eine Entscheidung warten" width="900">
</picture>

*Entwürfe, die auf Freigabe warten.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-analytics-dark.jpg">
  <img src="docs/screenshots/de-analytics-light.jpg" alt="Bewertungstrend, Antwortquote und Themen" width="900">
</picture>

*Bewertungstrend, Antwortquote und Themen.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-sales-dark.jpg">
  <img src="docs/screenshots/de-sales-light.jpg" alt="Verkäufe und Umsatz mit App Store und Google Play nebeneinander" width="900">
</picture>

*Verkäufe und Umsatz: App Store und Google Play nebeneinander, mit persönlichen Dashboards.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-usage-dark.jpg">
  <img src="docs/screenshots/de-usage-light.jpg" alt="Nutzungsanalyse mit aktiven Installationen und Sitzungen" width="900">
</picture>

*Nutzungsanalyse: aktive Installationen, Sitzungen und Feature Adoption aus Ihren eigenen Apps.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-aso-dark.jpg">
  <img src="docs/screenshots/de-aso-light.jpg" alt="ASO-Light mit einem prüfbaren Vorschlag für einen Store-Eintrag" width="900">
</picture>

*ASO-Light: Vorschläge für Ihren Store-Eintrag, die Sie prüfen und selbst umsetzen.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-support-dark.jpg">
  <img src="docs/screenshots/de-support-light.jpg" alt="Eine Support-Unterhaltung mit Antwort, interner Notiz, KI-Entwurf und Diagnosedaten" width="900">
</picture>

*In-App-Support: Nutzern aus MetriOwl antworten, mit internen Notizen, Vorlagen, KI-Entwurf, Übersetzung und Diagnosedaten.*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-support-sdk-dark.jpg">
  <img src="docs/screenshots/de-support-sdk-light.jpg" alt="Die Ansicht „Neue Unterhaltung“ des MetriOwl SDK in einer iPhone-App" width="900">
</picture>

*In Ihrer App: fertige SwiftUI- und Compose-Ansichten aus dem MetriOwl SDK.*

## Ihre Daten bleiben bei Ihnen

MetriOwl läuft auf Ihrem eigenen Server, als ein Container plus PostgreSQL-Datenbank. Jedes Team (Mandant) hat
getrennte Daten, Zugangsdaten sind mit Ihrem eigenen Schlüssel verschlüsselt, und Sie bestimmen, was die KI sehen darf
und was sie kosten darf. Die Anmeldung funktioniert mit Passkeys, Authenticator-Apps oder Ihrem eigenen Identitätsanbieter.

## Loslegen

Sie brauchen [Docker](https://docs.docker.com/get-docker/). Ein fertiges Image für `linux/amd64` und `linux/arm64`
erscheint mit jeder Änderung in der [GitHub Container Registry](https://github.com/entttom/metriowl/pkgs/container/metriowl) (`ghcr.io/entttom/metriowl`) und auf
[Docker Hub](https://hub.docker.com/r/entttom/metriowl) (`entttom/metriowl`). Laden Sie [`docker-compose.yaml`](docker-compose.yaml)
herunter und starten Sie es:

```bash
curl -fsSLO https://raw.githubusercontent.com/entttom/metriowl/main/docker-compose.yaml
docker compose up -d
```

Später aktualisieren Sie mit `docker compose pull && docker compose up -d`. Eine feste Version wählen Sie mit
`METRIOWL_VERSION` (zum Beispiel `METRIOWL_VERSION=1.0.0`).

Öffnen Sie <http://localhost:3100>. Beim ersten Aufruf legt eine kurze Einrichtung den ersten Administrator an, danach
fügen Sie Ihr Team und Ihre Apps hinzu.

Für eine öffentliche Installation setzen Sie einen Reverse-Proxy mit HTTPS davor und tragen Ihre Adresse in
`METRIOWL_BASE_URL` ein.

## Mehr

- [Verkaufsdaten, Revenue Intelligence und ASO-Light](docs/SALES.md) (englisch): Verbindung zu App Store und Google Play, Berechtigungen, Kennzahlen, Importverhalten, Grenzen
- [Nutzungsanalyse](docs/PRODUCT_ANALYTICS.md) (englisch): Aptabase-kompatibler Empfang, SDK-Anleitungen, Datenschutz
- [In-App-Support, Ankündigungen und Push](docs/SUPPORT_SDK.md) (englisch): SDK-Anleitung für App-Entwickler (MetriOwl SDK für Swift und Kotlin), Datenschutzangaben für App Store und Google Play
- [KI-Zugriff über MCP](docs/MCP.md): Claude, ChatGPT und Codex verbinden, Berechtigungen, Werkzeuge
- [Technische Referenz](docs/TECHNICAL.md) (englisch): Konfiguration, Entwicklung, Backups, Einstellungen des Demo-Modus
- [Regeln für Mitwirkende](AGENTS.md) und die [Geschichte der Portierung](PORTING.md) aus der Node-Version
- Eigene öffentliche Demo betreiben: `METRIOWL_DEMO_MODE=1` auf einer separaten Instanz setzen (nie bei einer echten Installation)

## Mobile Apps (in Vorbereitung)

Die Apps für iPhone, iPad und Android bringen fällige Reviews, Freigaben und Support-Nachrichten in eine
Tagesübersicht. Unter **Mein Konto → Mobile App verbinden** den QR-Code scannen oder die HTTPS-Adresse
der Instanz eingeben. Adresse prüfen und im Browser anmelden. Die App übernimmt die Rechte der angemeldeten
Person, aber keine Verwalten-Rechte. [Verbindung, Datenschutz und Betrieb](docs/MOBILE.md)

<img src="website/src/mobile-de.svg" width="560" alt="Illustration mit Beispieldaten: Heute und Support auf zwei Telefonen">

## Lizenz

MetriOwl ist unter der [Elastic License 2.0](LICENSE) (ELv2) quelloffen einsehbar (source-available).

Kurz gefasst (maßgeblich ist der [Lizenztext](LICENSE)):

- Sie dürfen MetriOwl nutzen, kopieren, ändern und selbst betreiben, auch kommerziell im eigenen Unternehmen oder in der eigenen Organisation.
- Sie dürfen MetriOwl Dritten **nicht** als gehosteten oder verwalteten Dienst (SaaS) bereitstellen, der ihnen Zugriff auf einen wesentlichen Teil der Funktionen gibt.
- Lizenz-, Urheberrechts- und andere Hinweise dürfen nicht entfernt oder unkenntlich gemacht werden, und geänderte Kopien müssen deutlich als geändert gekennzeichnet sein.

Für andere Lizenzvereinbarungen wenden Sie sich an den Rechteinhaber.

© 2026 MetriOwl
