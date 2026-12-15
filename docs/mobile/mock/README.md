# Beispielantworten für die Apps

Aufgabe 2.5 des Changes `add-mobile-apps`. `recorded/` enthält echte Antworten der Demo-Instanz
(`demo.metriowl.com`, Beispieldaten, Person mit Admin-Rolle und Finanzzugriff), aufgezeichnet am 15.12.2026 mit einer
Geräte-Sitzung der App (`metriowl-ios`). Je Datei: `operation` (operationId aus `operations.txt`), `request` (Methode,
Pfad, Query, Inhalt), `status` und `response`. Varianten haben einen Zusatz im Namen
(`reviews_queue_list.empty.json`, `home_summary_get.en.json`, `devices_self_get.after_sign_out.json` = 401).

Die Apps nutzen die Dateien als Schein-Server in ihren Unit- und Oberflächentests (iOS: `Contract/mock/` im Repository
`metriowl-ios`). Fälle, die die Demo nicht liefert, bauen die Apps daraus ab: ohne Finanzzugriff
(`HomeSummary.withoutAmounts`), 429 mit `Retry-After`, Zeitüberschreitung.

Noch offen: Die Operationen der API-Stufe 2 (`reviews_review_note_add`, `reviews_review_reopen`,
`insights_rating_distribution_get`, `usage_app_*`, `intelligence_anomaly_acknowledge`, `sales_goal_progress_get`,
`support_conversation_messages_list`, `support_apps_list`) antworten auf der Demo erst nach dem nächsten Deployment;
ihre Dateien zeigen bis dahin 404. Die Demo hat keine Support-Konversationen, die Support-Beispiele fehlen deshalb.
Keine Datei enthält Tokens; neu aufzeichnen nur mit einer frischen Demo-Sitzung.
