# Spec Delta

## ADDED Requirements

### Requirement: Support

Die API SHALL In-App-Konversationen, Nachrichten, Diagnose-Kontext, Ankündigungen und deren Zählung mit
`support:read` liefern, mit `support:write` antworten, Status setzen, zuweisen, Notizen anlegen und mit bekannten
Problemen verknüpfen und mit `support:manage` Installationen sperren, Ankündigungen und Push-Zugangsdaten verwalten,
Einstellungen ändern und Konversationen löschen.

#### Scenario: Konversationen einer App lesen
- **WHEN** ein Token mit `support:read` `GET /api/v1/support/conversations?app_id=<id>` aufruft
- **THEN** antwortet das System mit den nicht verborgenen Konversationen dieser App, seitenweise und nur für Apps, auf die der Benutzer Zugriff hat

#### Scenario: Antwort über die API
- **WHEN** ein Editor-Token mit `support:write` eine Antwort an eine Konversation sendet
- **THEN** verhält sich das System wie bei einer Antwort im Web, inklusive Push und Protokoll mit dem Token als Akteur

#### Scenario: Sperren ohne Verwalten
- **WHEN** ein Token ohne `support:manage` eine Installation sperren will
- **THEN** antwortet das System mit 403 `missing_permission` und nennt `support:manage`

#### Scenario: Push-Zugangsdaten lesen
- **WHEN** ein Token mit `support:manage` die Push-Einstellungen einer App abruft
- **THEN** enthält die Antwort Key-ID, Team-ID, Bundle-ID, Umgebung und ob FCM eingerichtet ist, aber keine geheimen Werte

#### Scenario: Gesperrte Installationen
- **WHEN** ein Token mit `support:manage` die Liste gesperrter Installationen abruft
- **THEN** enthält die Antwort diese Installationen mit ihren verborgenen Konversationen; ohne `support:manage` gibt es diese Liste nicht

#### Scenario: Anhang herunterladen
- **WHEN** ein Token mit `support:read` einen Anhang einer Konversation abruft
- **THEN** liefert das System die Bilddatei; ein MCP-Tool dafür gibt es nicht, weil die Operation nur eine Datei überträgt
