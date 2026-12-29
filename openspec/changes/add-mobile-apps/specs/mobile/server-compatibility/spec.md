# Spec Delta

## ADDED Requirements

### Requirement: Fähigkeiten für die Apps 1.0

Eine Instanz SHALL in `GET /api/v1/meta` die Fähigkeiten `review-notes` (Notizen und Wiedereröffnen von Reviews),
`rating-distribution`, `usage-read`, `anomaly-acknowledge`, `sales-goal-read`, `support-message-paging`,
`support-apps`, `insights-app-filter` (Bewertungsübersicht für eine App) und `last-day` (Zahlen des letzten
Berichtstags) nennen, sobald sie die zugehörigen
Operationen anbietet. Apps blenden Funktionen aus, deren Fähigkeit fehlt.

#### Scenario: Neue Instanz
- **WHEN** eine Instanz mit dieser Version `GET /api/v1/meta` beantwortet
- **THEN** enthält die Liste alle neun neuen Fähigkeiten

#### Scenario: Ältere Instanz
- **WHEN** eine App mit einer Instanz verbunden ist, deren Liste `usage-read` nicht enthält
- **THEN** zeigt sie den Abschnitt Nutzung nicht und verweist für Nutzungszahlen ins Web

### Requirement: Grenzen für Bilder im Support

Nennt eine Instanz die Fähigkeit `support-reply-images`, SHALL `GET /api/v1/meta` zusätzlich `supportImages` mit den
erlaubten Formaten, der größten Datei in Bytes und der höchsten Zahl an Bildern je Antwort enthalten.

#### Scenario: Grenzen ablesen
- **WHEN** eine App `GET /api/v1/meta` einer Instanz mit `support-reply-images` liest
- **THEN** nennt `supportImages` die Formate `image/jpeg` und `image/png`, 8 MB und 5 Bilder je Antwort

#### Scenario: Ohne Bilder
- **WHEN** die Instanz `support-reply-images` nicht nennt
- **THEN** fehlt `supportImages`
