# Konzept: Benachrichtigungsflut eindämmen

Stand 13.11.2026. Anlass: Um 14:06 kamen innerhalb von 40 Sekunden 67 Benachrichtigungen, alle per Push.

**Umgesetzt** (Abschnitt 11 listet die Abweichungen vom ursprünglichen Konzept).

## 1. Befund

| Meldungen | Inhalt | Quelle | Typ |
|---|---|---|---|
| 33 | „Wochenbericht: <App>“, alle mit „0 Reviews · Ø 0.00★ · 0 priorisierte Feature-Wünsche“ | `Insights.InsightEngine.weekly_report/5` → `Recipients.notify_app_users/6` | `trend_alert` |
| 33 | „<App> · Board Pack 2026-10“: „Der neue monatliche Board Pack ist verfügbar“ (ohne Link) | `Insights.Governance.deliver_board_pack_notifications/1` | `trend_alert` |
| 1 | „Verkaufsdaten-Abruf gestört: Alle Apps“ | `Sales.Alerts` (Insight `sync_failure`) | `sales_alert` |

Nur die letzte Meldung verlangt etwas vom Nutzer. Die anderen 66 sind Routineberichte, 33 davon ohne jeden Inhalt.

**Ursachen im Code**

1. **Berichte haben keinen eigenen Typ.** Wochenbericht, Board Pack und Daily Executive Brief laufen als
   `trend_alert`. Deshalb tragen sie das Etikett „Trendwarnung“ mit Warnfarbe, und man kann sie nicht abschalten,
   ohne auch die echten Trendwarnungen (`Notifications.TrendAlerts`) zu verlieren.
2. **Eine Meldung pro App und Nutzer.** `notify_app_users` verschickt pro App eine eigene Meldung. Der Daily
   Executive Brief (`notify_brief_recipients`) bündelt schon richtig: eine Meldung pro Nutzer mit einer Zeile pro App.
   Wochenbericht und Board Pack tun das nicht.
3. **Keine Relevanzschwelle.** Auch ein Wochenbericht mit 0 Reviews erzeugt eine Meldung.
4. **Kein Zeitplan für Berichte.** Der stündliche Insight-Lauf erzeugt fehlende Berichte, sobald er sie bemerkt
   (hier Freitag 14:06), statt sie zu einer festen Zeit auszuliefern.
5. **Alles ist standardmäßig an.** In der Matrix gilt eine fehlende Zelle als „an“ (`Preferences.matrix/2`). Wer
   Push einschaltet, bekommt Push für alle 11 Typen.
6. **Keine Drosselung außer bei Sales.** `Sales.Alerts` hat ein `flood_cap` (5 pro Stunde, Rest als
   Sammelmeldung). Für alle anderen Quellen und für Push gibt es keine Obergrenze.
7. **Push stapelt sich.** `WebPush` setzt `tag: "metriowl-<id>"`, also bekommt jede Meldung ihren eigenen
   Push-Eintrag. Der Browser fasst nichts zusammen.
8. **Unpassender Text bei der Sync-Störung.** Die Störung nutzt die Insight-Vorlage („Aussagekraft: hoch. Das ist
   ein zeitliches Zusammentreffen, keine bewiesene Ursache.“). Das passt nicht zu einem fehlgeschlagenen Abruf, und
   die eigentliche Fehlerursache fehlt.

## 2. Leitprinzipien

1. **Push nur, wenn jemand handeln muss.** Alles andere landet im Posteingang oder im Digest.
2. **Eine Meldung pro Ereignis und Nutzer, nicht pro App.** Was im selben Lauf entsteht, wird zu einer Meldung.
3. **Nichts melden, was nichts aussagt.** Leere Berichte werden erzeugt und sind in Product Intelligence
   sichtbar, aber sie lösen keine Meldung aus.
4. **Gute Standardwerte, feine Einstellungen.** Ohne Konfiguration soll es ruhig sein. Wer mehr will, schaltet es
   gezielt ein.

## 3. Drei Dringlichkeitsklassen

Jeder Typ gehört zu genau einer Klasse. Die Klasse legt das Etikett, die Farbe und die Standardkanäle fest.

| Klasse | Typen | Bedeutung |
|---|---|---|
| **Handeln** | `assigned`, `mention`, `approval_required`, `publish_error`, `sla_breach`, `escalation`, **neu** `source_error` | Jemand muss etwas tun, und zwar bald |
| **Hinweis** | `new_review`, `draft_ready`, `sla_warning`, `trend_alert`, `sales_alert` | Gut zu wissen, kann gebündelt werden |
| **Bericht** | **neu** `report` (Wochenbericht, Board Pack, Daily Executive Brief, Sales-Berichte aus `Sales.ReportDelivery`) | Geplante Zusammenfassung, nie dringend |

Neue Typen:

* `report`: alle geplanten Berichte. Etikett „Bericht“ / „Report“, neutrale Farbe statt `warn`.
* `source_error`: ein Datenabruf ist dauerhaft gestört (Sales-Sync, später auch Store-Poll und Google-Play-Import).
  Geht nur an Admins. Text: Quelle, seit wann, letzte Fehlermeldung (bereinigt), Link zur Einstellungsseite.

Weil die beiden Typen neu sind, gibt es für sie noch keine gespeicherten Matrixzellen. Die neuen Standardwerte
greifen also auch bei Nutzern, die ihre Matrix schon einmal gespeichert haben.

## 4. Standardkanäle pro Klasse

Bisher gilt jede fehlende Matrixzelle als „an“. Neu kommt der Standard aus der Klasse:

| Klasse | Web (Posteingang) | Push | E-Mail | Telegram |
|---|---|---|---|---|
| Handeln | an | an | an | an |
| Hinweis | an | aus, außer `new_review` ≤ 2★ | an (Digest, wenn eingeschaltet) | aus |
| Bericht | an | **aus** | an (Digest, wenn eingeschaltet) | aus |

Die Kanal-Hauptschalter bleiben, wie sie sind. Gespeicherte Zellen gehen weiter vor. Für `new_review` kommt eine
eigene Push-Schwelle dazu (`push_max_rating`, Standard 2), getrennt von der bestehenden `new_review_max_rating`.

## 5. Bündeln an der Quelle

Für Sammelmeldungen gibt es einen Helfer in `Insights.Recipients`, der dem Muster des Executive Brief folgt:

```elixir
Recipients.notify_bundled(tenant_id, items, type,
  audience: fn item -> users end,        # wer pro Eintrag berechtigt ist
  title: fn count, locale -> … end,      # z. B. "Wochenbericht KW 45 · 4 Apps"
  line: fn item, locale -> … end,        # eine Zeile pro App
  limit: 8                               # danach "… und 25 weitere Apps"
)
```

* **Wochenbericht:** eine Meldung pro Nutzer, z. B. „Wochenbericht KW 45 · 4 Apps mit Aktivität“. Darin nur Apps mit
  mindestens einem Review, einer Bewertungsänderung oder einem Incident in der Woche, sortiert nach Auffälligkeit
  (Ø-Abfall, 1–2★-Anteil, neue Incidents). Gibt es keine solche App, wird **keine** Meldung verschickt. Link zu
  `/analytics?tab=reports`.
* **Board Pack:** keine Meldung mehr (siehe Abschnitt 11).
* **Daily Executive Brief:** bündelt schon. Er bekommt nur den Typ `report`.
* **Sales-Berichte:** pro Nutzer und Lauf bündeln, wie oben.

Der Wochenbericht wird nicht mehr gemeldet, wann immer der stündliche Lauf ihn bemerkt: Die Meldung kommt ab
`digest_hour` in der Zeitzone des Nutzers (`InsightEngine.announce_weekly_reports/2`). Der Bericht selbst darf früher
entstehen. Executive Brief und Sales-Berichte kommen wie bisher aus ihren eigenen Tagesläufen.

## 6. Zentrale Drosselung als Sicherheitsnetz

Auch mit Bündelung kann eine Quelle sich falsch verhalten. Deshalb gibt es zentral in der Zustellung, also für alle
Typen:

* **Push- und Telegram-Budget pro Nutzer:** höchstens 6 pro Stunde (rollierend). Klasse „Handeln“ zählt mit, wird
  aber nie zurückgehalten. Was über das Budget geht, bleibt im Posteingang (`push_status: "skipped"` mit Hinweis
  „Push-Limit erreicht“). Beim ersten Überschreiten in der Stunde kommt sofort ein einziger Sammel-Push: „3 weitere
  Benachrichtigungen warten im Posteingang.“ Weitere Überschreitungen in derselben Stunde bleiben still.
* **Push-Tag pro Typ statt pro Meldung** (`metriowl-<type>`): Neue Meldungen ersetzen ältere Meldungen desselben
  Typs in der Mitteilungszentrale, statt sich zu stapeln. Ausnahme: Klasse „Handeln“ behält eigene Tags.
* **Duplikate unterdrücken:** Ein `group_key` (z. B. `report:weekly:2026-11-02`) existiert pro Nutzer höchstens
  einmal. Zusätzlich gilt mit `dedupe: true` die 24-Stunden-Sperre für gleiche `type`, `app_id`, `title` und `body`;
  sie ist eine Option für Erzeuger ohne eigene Entprellung (Intelligence-Jobs über `Recipients.notify_app_users/6`).

Das `flood_cap` von Sales bleibt bestehen, weil es fachlich gewichtet (schwerste Hinweise zuerst).

## 7. Einstellungen für den Nutzer

Seite „Meine Benachrichtigungen“:

1. **Voreinstellung oben** (setzt die Matrix, danach frei anpassbar):
   * *Nur Wichtiges*: Klasse „Handeln“ auf allen aktiven Kanälen, alles andere nur im Posteingang.
   * *Ausgewogen* (Standard): wie in Abschnitt 4.
   * *Alles*: jede Klasse auf jedem aktiven Kanal (das bisherige Verhalten).
2. **Matrix nach Klassen gruppiert**, mit einem Schalter pro Klasse und Kanal. Darunter die einzelnen Typen zum
   Aufklappen.
3. **Berichte:** pro Bericht (Wochenbericht, Board Pack, Executive Brief, Sales-Berichte) ein/aus. Dazu „Apps ohne
   Aktivität weglassen“, standardmäßig an.
4. **Apps stummschalten:** eine Auswahl, für welche Apps man Hinweise und Berichte bekommt. Klasse „Handeln“ bleibt
   für Apps, für die man zuständig ist, immer an (Zuweisung, Erwähnung, Freigabe). Das braucht eine neue Spalte
   `muted_app_ids` in `notification_preferences` oder eine eigene Tabelle `notification_app_mutes`.
   `Core.create/4` prüft das, wenn `app_id` gesetzt ist.
5. Ruhezeiten und „Kritische trotzdem zustellen“ bleiben. „Kritisch“ heißt künftig Klasse „Handeln“, nicht mehr nur
   `publish_error`, `sla_breach` und `escalation`.

## 8. Posteingang

* „Alle als gelesen markieren“ gab es schon; neu ist „Diese als gelesen markieren“ für den gewählten Filter.
* Filterchips nach Klasse: Handeln / Hinweise / Berichte.
* Etikett und Farbe aus der Klasse: Berichte neutral, Hinweise `info`, Handeln `warn` bzw. `bad`.
* Alte Meldungen aufräumen: Gelesene Berichte nach 30 Tagen entfernen.

## 9. Wirkung am Beispiel vom 13.11.

| | heute | mit Konzept |
|---|---|---|
| Meldungen im Posteingang | 67 | 1 (die Sync-Störung; der Wochenbericht entfällt, weil keine App Aktivität hatte, Board Packs werden nicht gemeldet) |
| Push | 67 | 1 (Sync-Störung) |

## 10. Umsetzung in drei Schritten

**Phase 1: Quelle beheben** (größter Effekt, wenig Risiko)
* Typen `report` und `source_error` einführen: `Preferences.@types`, die Check-Constraint von
  `notification_channel_preference` (Migration), Labels in `NotificationsLive.Index` und `Settings`, `.po`-Dateien.
* `Recipients.notify_bundled/4`. Wochenbericht und Board Pack darauf umstellen. Leere Wochenberichte melden nichts.
* Executive Brief und Sales-Berichte auf `report` umstellen. Sync-Störung auf `source_error` mit eigenem Text.
* Standardkanäle pro Klasse (Abschnitt 4) in `Preferences.matrix/2` und `channel_enabled?/4`.
* Tests: Bündelung (eine Meldung pro Nutzer, App-Rechte je Nutzer), keine Meldung bei leerer Woche, Standardwerte
  für neue Typen trotz gespeicherter Matrix, Zugriffe über Kreuz mit zwei Mandanten.

**Phase 2: Zustellung absichern**
* Push- und Telegram-Budget pro Nutzer, Sammel-Push, Tag pro Typ, Duplikatsperre.
* Feste Auslieferungszeit für Berichtsmeldungen.

**Phase 3: Einstellbarkeit**
* Voreinstellungen, Matrix nach Klassen, Berichtsschalter, Apps stummschalten (Schemaänderung samt
  `SQLiteImport`), Posteingang mit „Alle gelesen“ und Klassenfiltern.

## 11. Umsetzung und Abweichungen

Alle drei Phasen sind umgesetzt. Wo es Abweichungen gibt:

* **Board Packs werden nicht mehr gemeldet.** Es gibt keine Seite, auf der man sie ansehen kann; die alte Meldung
  verwies ins Leere. Die Board Packs werden weiter erzeugt. Kommt eine Ansicht dazu, kann die Meldung als Bündel über
  `Notifications.Bundle` zurückkehren.
* **Die 24-Stunden-Duplikatsperre ist eine Option** (`dedupe: true`). Umsatz-Hinweise (Eskalation, Cooldown) und
  Trendwarnungen (flankengesteuert) haben eine eigene Entprellung, die bewusst wiederholt melden darf.
* **Sales-Berichte:** Ein einzelner Bericht wird wie bisher vollständig angekündigt (mit Erlöszeile für
  Finanzberechtigte). Mehrere Berichte eines Laufs werden zu einer Liste ohne Zahlen zusammengefasst. Wird die
  Finanzberechtigung entzogen, werden auch diese Meldungen (`group_key` `report:sales:…`) entfernt.
* **Apps stummschalten** speichert die App-IDs als JSON in `notification_preferences.muted_app_ids_json`; nur Apps,
  auf die der Nutzer zugreifen darf, werden übernommen.
* **Voreinstellung** wird beim Klick sofort gespeichert (die Matrix ist ein JS-Hook mit `phx-update="ignore"`).

Wichtige Stellen: `Notifications.Preferences` (Klassen, Standards, Voreinstellungen), `Notifications.Core`
(Stummschaltung, Berichtsschalter, `group_key`, `dedupe`), `Notifications.Bundle`, `Notifications.Throttle`,
`Notifications.Delivery.prune/2`, Migration `20261113155601_notification_noise`.

### Geräte der MetriOwl-Apps (Dezember 2026)

Push erreicht neben Browsern auch Geräte mit der MetriOwl-App. Es gelten dieselben Regeln: Matrix, Ruhezeiten und
Stundenbudget, dieselbe Sammelmeldung. Die Dringlichkeitsklasse wird zum Header `Urgency` (Handeln hoch, Berichte
niedrig); sonst sieht das Push-Relay nichts, denn die Meldung ist für das Gerät verschlüsselt. Beträge aus Verkaufs-Warnungen
erreichen nur Personen mit Finanzzugriff. Zusätzlich gibt es inhaltslose Aktualisierungssignale (höchstens eines in
15 Minuten je Gerät), damit Widgets und die Übersicht der App frisch bleiben; sie sind keine Meldungen, erscheinen
nicht im Posteingang und zählen nicht zum Budget. Die Seite „Benachrichtigungen“ nennt die Geräte mit App neben dem
Browser-Push.

