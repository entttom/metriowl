# Spec Delta

## MODIFIED Requirements

### Requirement: Berechtigungskatalog

Das System SHALL einen festen Katalog von API-Berechtigungen führen. Jede Berechtigung hat einen stabilen Namen, eine
Mindestrolle, eine Standardbelegung und eine Beschreibung in Deutsch und Englisch. Der Katalog MUST mindestens die
Einträge des Szenarios „Inhalt des Katalogs“ enthalten.

#### Scenario: Inhalt des Katalogs
- **WHEN** der Katalog geladen wird
- **THEN** enthält er mindestens diese Berechtigungen mit Mindestrolle und Standardbelegung:

| Berechtigung | Mindestrolle | Standard | Umfang |
|---|---|---|---|
| `analytics:read` | Viewer | alle Rollen | Product Health, Executive Briefs, Wissensgraph, Analysen, Trends, Berichte |
| `analytics:manage` | Admin | aus | Analysen und Berichte starten, Fakten, Simulationen, Freigabelinks |
| `apps:read` | Viewer | alle Rollen | Apps, Versionen, Sync-Zustand der Quellen, ohne Zugangsdaten |
| `apps:manage` | Admin | aus | App-Einstellungen, Zusammenführen, Store-Verbindungen, Verkaufsquellen, Abruf starten |
| `reviews:read` | Viewer | alle Rollen | Reviews, Entwürfe, Notizen, Verlauf, Kontext, ähnliche Reviews, gespeicherte Ansichten |
| `reviews:write` | Editor | Editor, Admin | Zuweisen an sich, Status, Zurückstellen, Labels, Priorität, Bulk, Inbox Zero, KI- und Vorlagenentwürfe, Werkzeuge, Eskalation, Tickets, Support-Links |
| `reviews:manage` | Admin | aus | Vorlagen, Labels, Zuweisen an andere und Übernehmen |
| `notes:write` | Editor | Editor, Admin | interne Notizen |
| `responses:write` | Editor | Editor, Admin | Antworten speichern und nach den Freigaberegeln veröffentlichen |
| `reviews:publish` | Admin | Admin | sofort veröffentlichen, Freigaben erteilen, Quality Gate übersteuern |
| `incidents:read` | Viewer | alle Rollen | Incidents, bekannte Probleme, Releases, Signale, Feedback |
| `intelligence:write` | Editor | Editor, Admin | Feedback erfassen, Status setzen, verknüpfen, Entscheidungen |
| `intelligence:manage` | Admin | aus | Incidents und bekannte Probleme, Automatisierung, Triage-Regeln, Freigaberegeln, Wettbewerber, Feedbackquellen, Missbrauch, Release-Gates, Statusquellen |
| `sales:read` | Viewer | alle Rollen | Verkaufs- und Abozahlen ohne Beträge, Hinweise, Berichte |
| `sales:financial` | Viewer | aus | Umsätze, Erlöse, Auszahlungen |
| `sales:write` | Editor | Editor, Admin | Hinweise bestätigen und erledigen, KI-Erklärungen |
| `sales:manage` | Admin | aus | Finanzfreigaben, Warnregeln, Ziele, Teamwährung |
| `aso:read` | Viewer | alle Rollen | Analysen, Vorschläge, Lokalisierung, Konversion |
| `aso:write` | Editor | Editor, Admin | Metadaten abgleichen, Listing speichern, Analysen, Vorschläge, Keywords, Lokalisierung |
| `usage:read` | Viewer | alle Rollen | Nutzungsanalyse |
| `usage:manage` | Admin | aus | App-Schlüssel, Funktionen, Feature-Flags, Einstellungen, Löschen von Nutzungsdaten |
| `support:read` | Viewer | alle Rollen | In-App-Konversationen, Diagnose-Kontext, Ankündigungen und deren Zählung, Bewertungen |
| `support:write` | Editor | Editor, Admin | Antworten, Status, Zuweisen, interne Notizen, Verknüpfen mit bekannten Problemen |
| `support:manage` | Admin | aus | Installationen sperren und entsperren, Ankündigungen, Push-Zugangsdaten, Support-Einstellungen, Löschen von Konversationen |
| `dashboards:write` | Viewer | alle Rollen | eigene Startseite und Dashboards, angeheftete Diagramme, eigene Währung |
| `dashboards:manage` | Admin | aus | Vorlagen veröffentlichen und löschen, Standard festlegen |
| `notifications:read` | Viewer | alle Rollen | eigener Posteingang und eigene Einstellungen |
| `notifications:write` | Viewer | alle Rollen | gelesen markieren, erneut zustellen, eigene Einstellungen und Testnachricht |
| `notifications:manage` | Admin | aus | E-Mail-Versand, Web-Push, Telegram-Bots und -Ziele |
| `integrations:manage` | Admin | aus | Webhooks, Slack und Teams, Support-, Issue-, Telemetrie- und Statusintegrationen, GitHub App prüfen und entfernen |
| `ai:manage` | Admin | aus | KI-Anbieter und Schlüssel, Budget, Datenschutz, Preise, Markenregeln, Stil-Lernen, Kosten |
| `users:manage` | Admin | aus | Benutzer anlegen und ändern, Rollen, App-Zugriff, Telegram-Verknüpfung |
| `security:manage` | Admin | aus | API-Tokens, KI-Verbindungen, SSO, Lesen der Matrix |
| `audit:read` | Admin | Admin | Aktivitätsprotokoll |
| `settings:manage` | Admin | aus | Einrichtungsschritte, Konfigurationswarnungen, Diagnosetests, Abruf und Verarbeitung starten |

#### Scenario: Katalog abrufen
- **WHEN** ein authentifizierter Aufrufer `GET /api/v1/permissions/catalog` aufruft
- **THEN** antwortet das System mit allen Berechtigungen samt Name, Mindestrolle, Stufe und Beschreibung in der Sprache des Benutzers

#### Scenario: Bisherige Scopes bleiben erhalten
- **WHEN** der Katalog geladen wird
- **THEN** enthält er `reviews:read`, `analytics:read`, `incidents:read`, `usage:read`, `notes:write`, `responses:write` und `reviews:publish` mit unveränderter Bedeutung
