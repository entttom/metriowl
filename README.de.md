<div align="center">

<img src="website/src/favicon.svg" width="72" height="72" alt="ReviewRelay Logo">

# ReviewRelay

**App-Reviews in Antworten, Entscheidungen und Roadmap verwandeln.**

ReviewRelay bündelt App-Store- und Google-Play-Reviews sowie Kundenfeedback in einem selbst gehosteten Arbeitsbereich.
Die KI schreibt Entwürfe, Ihr Team gibt frei, und die Erkenntnisse landen direkt beim Produkt.

[Live-Demo](https://demo.reviewrelay.org/demo?utm_source=github) · [Website](https://reviewrelay.org/de/) · [English](README.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/de-dashboard-dark.jpg">
  <img src="docs/screenshots/de-dashboard-light.jpg" alt="ReviewRelay Übersicht mit offenen Reviews, Freigaben und aktiven Problemen" width="900">
</picture>

</div>

## In einem Klick ausprobieren

Ohne Installation und ohne Anmeldung: Die **Live-Demo** gibt Ihnen einen eigenen Arbeitsbereich mit Beispieldaten – drei
Apps, rund 200 Reviews, Entwürfe, Freigaben, Incidents und Auswertungen.

**[Eigene Demo starten →](https://demo.reviewrelay.org/demo?utm_source=github)**

- Nur Sie sehen, was Sie dort tun, und Sie können zwischen Admin, Editor und Viewer wechseln.
- Die KI ist simuliert: Es wird kein KI-Anbieter aufgerufen und nichts kostet Geld.
- Stores, E-Mail, Push, Telegram und Webhooks werden nie kontaktiert.
- Ihre Demo wird nach 24 Stunden (oder ein paar Stunden ohne Aktivität) gelöscht. Zurücksetzen geht jederzeit.

## Was ReviewRelay kann

| | |
|---|---|
| **Ein Posteingang für alle Stores** | Reviews aus App Store und Google Play an einem Ort, mit gespeicherten Ansichten, Sammelaktionen und Zuweisungen. |
| **KI-Entwürfe in Ihrer Markenstimme** | Antworten in der Sprache der Rezensent:innen, nach Ihren Markenregeln, lernend aus den freigegebenen Antworten. |
| **Qualitätsprüfung und Freigaben** | Regeln legen fest, was freigegeben werden muss. Jeder Entwurf wird vor dem Veröffentlichen bewertet. |
| **Feedback jenseits der Stores** | Kundenfeedback sammeln und in Feature-Wünsche und Aufgaben überführen. |
| **Erkenntnisse und Trends** | Trends, wiederkehrende Themen und ein Analyst, dem Sie Fragen zu Ihren Reviews stellen. |
| **Verkäufe und Umsatz** | Downloads, In-App-Käufe, Abos, Erlöse und Auszahlungen aus App Store Connect neben Ihren Reviews, mit automatischen Auffälligkeiten und Wochen-/Monatsberichten. [Details](docs/SALES.md) (englisch) |
| **Nutzungsanalyse** | Wie Ihre Apps wirklich genutzt werden: aktive Installationen, Sitzungen, Ereignisse, Feature Adoption und Retention, empfangen von den offiziellen Aptabase-SDKs (Swift, Kotlin) direkt durch ReviewRelay – ohne Analytics-Dienst und ohne zusätzliche Datenbank. [Kurzanleitung](docs/PRODUCT_ANALYTICS_KURZANLEITUNG.md) · [Details](docs/PRODUCT_ANALYTICS.md) (englisch) |
| **ASO-Light** | Store-Einträge analysieren, prüfbare KI-Vorschläge und Keyword-Ideen aus Reviews, Lokalisierungen und Conversion prüfen. Ohne kostenpflichtigen ASO-Dienst. |
| **Incidents** | Wiederkehrende Probleme werden gebündelt, nach Schwere bewertet und gegen Fristen verfolgt. |
| **Benachrichtigungen** | Slack, Microsoft Teams, Telegram, E-Mail und Push, dazu Übergabelinks für den Support. |
| **Offene Schnittstellen** | REST-API und MCP-Endpunkt für eigene Werkzeuge und KI-Assistenten. |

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

## Ihre Daten bleiben bei Ihnen

ReviewRelay läuft auf Ihrem eigenen Server, als ein Container plus PostgreSQL-Datenbank. Jedes Team (Mandant) hat
getrennte Daten, Zugangsdaten sind mit Ihrem eigenen Schlüssel verschlüsselt, und Sie bestimmen, was die KI sehen darf
und was sie kosten darf. Die Anmeldung funktioniert mit Passkeys, Authenticator-Apps oder Ihrem eigenen Identitätsanbieter.

## Loslegen

Sie brauchen [Docker](https://docs.docker.com/get-docker/).

```bash
docker compose up --build
```

Öffnen Sie <http://localhost:3100>. Beim ersten Aufruf legt eine kurze Einrichtung den ersten Administrator an, danach
fügen Sie Ihr Team und Ihre Apps hinzu.

Für eine öffentliche Installation setzen Sie einen Reverse-Proxy mit HTTPS davor und tragen Ihre Adresse in
`REVIEWRELAY_BASE_URL` ein.

## Mehr

- [Verkaufsdaten, Revenue Intelligence und ASO-Light](docs/SALES.md) (englisch): Apple-Verbindung, Berechtigungen, Kennzahlen, Importverhalten, Grenzen
- [Technische Referenz](docs/TECHNICAL.md) (englisch): Konfiguration, Entwicklung, Backups, Einstellungen des Demo-Modus
- [Regeln für Mitwirkende](AGENTS.md) und die [Geschichte der Portierung](PORTING.md) aus der Node-Version
- Eigene öffentliche Demo betreiben: `REVIEWRELAY_DEMO_MODE=1` auf einer separaten Instanz setzen (nie bei einer echten Installation)

## Lizenz

ReviewRelay ist unter der [Elastic License 2.0](LICENSE) (ELv2) quelloffen einsehbar (source-available).

Kurz gefasst (maßgeblich ist der [Lizenztext](LICENSE)):

- Sie dürfen ReviewRelay nutzen, kopieren, ändern und selbst betreiben, auch kommerziell im eigenen Unternehmen oder in der eigenen Organisation.
- Sie dürfen ReviewRelay Dritten **nicht** als gehosteten oder verwalteten Dienst (SaaS) bereitstellen, der ihnen Zugriff auf einen wesentlichen Teil der Funktionen gibt.
- Lizenz-, Urheberrechts- und andere Hinweise dürfen nicht entfernt oder unkenntlich gemacht werden, und geänderte Kopien müssen deutlich als geändert gekennzeichnet sein.

Für andere Lizenzvereinbarungen wenden Sie sich an den Rechteinhaber.

© 2026 ReviewRelay
