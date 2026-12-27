# MetriOwl Support-Protokoll (App-Endpunkte `/api/v0/support/*`)

Dieses Dokument beschreibt, wie ein SDK (MetriOwl SDK für Swift und für Kotlin) mit dem Server spricht: Registrierung
der Installation, Konversationen, Nachrichten mit Bildern, Abfrage des Zustands, Ankündigungen und Push-Token. Es ist die
gemeinsame Vorlage beider SDKs. Die Antworten stehen als aufgezeichnete JSON-Dateien in
`test/support/fixtures/support_protocol/`; ein Servertest (`test/metriowl_web/support/protocol_test.exs`) sendet jede
Anfrage an den echten Server und prüft, dass Status, Header und Aufbau der Antwort (Schlüssel und JSON-Typen) mit der
Datei übereinstimmen. Die SDK-Tests lesen dieselben Dateien. Ändert sich das Protokoll, ändert sich eine Datei (und
dieses Dokument): `RECORD_SUPPORT_PROTOCOL=1 mix test test/metriowl_web/support/protocol_test.exs` zeichnet neu auf.

Das Team-Postfach (Weboberfläche, REST-API und MCP unter `/api/v1/support/…`) ist nicht Teil dieses Protokolls, siehe
[API.md](API.md).

## 1. Grundlagen

- **Basis:** `https://<domain>/api/v0/support`. Nur HTTPS. Kein Cookie, kein CORS, keine Anmeldung außer den Headern unten.
- **Format:** Antworten sind JSON (`application/json; charset=utf-8`) mit Feldnamen in `snake_case`; Zeitpunkte sind
  ISO 8601 in UTC mit Mikrosekunden (`2026-12-09T10:00:00.000000Z`), IDs UUID-Strings. Unbekannte zusätzliche Felder
  muss ein SDK ignorieren; fehlende Felder gibt es nicht (ein Feld ohne Wert ist `null`).
- **Anfragen:** JSON (`Content-Type: application/json`, höchstens 64 KB) oder `multipart/form-data` (höchstens 10 MB
  insgesamt). Ein anderer Typ mit Inhalt ergibt 415 `unsupported_media_type`; ein Inhalt, der sich nicht lesen lässt,
  400 `invalid_body`. Der Inhalt wird erst nach der Prüfung von App-Key und Installationsgeheimnis gelesen.
- **Cache:** Jede Antwort trägt `Cache-Control: no-store` (Bilder: `private, max-age=3600`).
- **Sprache:** `Accept-Language: de…` liefert deutsche `detail`-Texte, Texte der Antwortzeit und den deutschen
  Abwesenheitstext; alles andere Englisch.

### Header

| Header | Pflicht | Bedeutung |
|---|---|---|
| `App-Key` | immer | Öffentlicher Schlüssel der App (derselbe wie für die Nutzungsanalyse, Format `A-SH-…`) |
| `X-Installation-Id` | außer bei `register` und Abschnitt 3.12 | ID der Installation (8 bis 64 Zeichen `A-Z a-z 0-9 _ -`, der Server schreibt sie klein) |
| `X-Installation-Secret` | außer bei `register` und Abschnitt 3.12 | Das Geheimnis aus `register` |
| `Idempotency-Key` | optional | Beim Anlegen einer Konversation und beim Senden einer Nachricht, siehe Abschnitt 5 |
| `If-None-Match` | optional | Bei `GET /api/v0/support/state` der zuletzt erhaltene `ETag` |
| `Accept-Language` | optional | Sprache der Texte (siehe oben); Ankündigungen erscheinen in dieser Sprache, sonst in der bei `register` gemeldeten, sonst Englisch |

Das Geheimnis gehört in den Keychain (iOS: `ThisDeviceOnly`) bzw. Android Keystore ohne Backup und nie in Logs. Ein
unbekannter Schlüssel, ein deaktivierter oder widerrufener, wird wie ein falscher behandelt: 401 `invalid_app_key`. Eine
unbekannte Installation und ein falsches Geheimnis geben dieselbe Antwort 401 `invalid_installation`; das SDK registriert
sich dann neu (Abschnitt 3.1).

## 2. Ablauf eines SDK

1. Beim ersten Start `POST /api/v0/support/register`, Geheimnis sichern.
2. Beim Start, beim Wechsel in den Vordergrund und bei offenem Chat `GET /api/v0/support/state` (mit `If-None-Match`).
   Die Antwort steuert Sprechblase (`unread`), Antwortzeit, Abwesenheitstext, Schalter für Schütteln, Screenshot und
   Absturz-Nachfrage sowie die fällige Ankündigung.
3. Nutzer schreibt: `POST /api/v0/support/conversations` bzw. `POST /api/v0/support/conversations/:id/messages`, mit
   `Idempotency-Key`; bei fehlender Verbindung wartet die Anfrage in einer Warteschlange und wird mit demselben Schlüssel
   wiederholt.
4. Chat geöffnet: `GET /api/v0/support/conversations/:id`, danach `POST /api/v0/support/conversations/:id/read`.
5. Nach dem Zeigen einer Ankündigung `POST /api/v0/support/announcements/:id/receipt`.
6. Push: `PUT /api/v0/support/push-token`, beim Abmelden oder Widerruf `DELETE /api/v0/support/push-token`.

## 3. Endpunkte

Alle Beispiele sind aufgezeichnete Antworten. Die Dateinamen verweisen auf `test/support/fixtures/support_protocol/`.

### 3.1 `POST /api/v0/support/register`

Meldet die Installation an und liefert das Geheimnis, **nur in dieser Antwort**. Body (JSON): `installation_id`
(auch als Header `X-Installation-Id` möglich), `platform` (frei, höchstens 32 Zeichen; empfohlen `ios`, `macos`,
`android`, `web`, `other`), `locale` (Gerätesprache, höchstens 16 Zeichen, z. B. `de`). Eine wiederholte Anmeldung
derselben ID ersetzt das Geheimnis (das alte gilt nicht mehr, Konversationen bleiben) und antwortet ebenfalls 201. Ein
gesperrter Nutzer erfährt davon nichts. Die ID muss mit der Installations-ID der Nutzungsanalyse übereinstimmen, damit
Diagnose-Kontext gefunden wird. Beispiel `01_register.json`:

```
POST /api/v0/support/register
App-Key: A-SH-…
Content-Type: application/json

{
  "installation_id": "{installation_id}",
  "locale": "de",
  "platform": "ios"
}
```

```
201 Created
{
  "installation_id": "sdk-demo-installation-01",
  "secret": "EXAMPLE-INSTALLATION-SECRET-0123456789ab"
}
```

### 3.2 `GET /api/v0/support/state`

Der Zustand für Sprechblase, Chat-Kopf und Ankündigungen. Die Antwort trägt einen `ETag`; mit `If-None-Match` gibt der
Server bei unverändertem Zustand `304` ohne Inhalt (der `ETag` steht auch dort). Der Tag ändert sich bei jeder neuen
Antwort des Teams, jeder Lesemarke, jedem Statuswechsel, jeder Änderung der Einstellungen und jeder Änderung der fälligen
Ankündigung.

| Feld | Bedeutung |
|---|---|
| `unread` | Anzahl ungelesener Antworten des Teams (interne Notizen zählen nie) |
| `conversations` | Bis zu 10 Konversationen mit ungelesenen Antworten: `id`, `subject`, `category`, `status`, `unread`, `preview` (höchstens 140 Zeichen), `last_team_message_at` |
| `expected_response` | `""`, `few_minutes`, `few_hours`, `one_day` oder `few_days` |
| `expected_response_text` | Fertiger Text in der Gerätesprache oder `null` |
| `away_text` | Abwesenheitstext in der Gerätesprache (sonst Englisch) oder `null` |
| `settings` | `shake_enabled`, `screenshot_enabled`, `crash_prompt_enabled`: Schalter des Teams für die Auslöser im SDK |
| `announcements` | Leer oder genau **eine** fällige Ankündigung (die älteste passende, die die Installation noch nicht als `shown` gemeldet hat) |

Eine Ankündigung: `id`, `language` (die Sprache des Texts: Gerätesprache, sonst `en`), `title`, `body` (Markdown),
`image_path` (Pfad zu `GET /api/v0/support/announcements/:id/image` oder `null`), `cta` (`{label, url}` oder `null`; die
Adresse ist `https://…` oder ein Deep Link der App) und `published_at`. Gesperrte Installationen bekommen Ankündigungen
wie alle anderen. Beispiele `02_state_empty.json`, `03_state_with_unread_and_announcement.json`, `04_state_not_modified.json`:

```
200 OK
ETag: "…"
{
  "announcements": [
    {
      "body": "Schalte ihn in den Einstellungen ein.",
      "cta": {
        "label": "Open settings",
        "url": "https://example.com/settings"
      },
      "id": "00000000-0000-4000-8000-000000000001",
      "image_path": "/api/v0/support/announcements/00000000-0000-4000-8000-000000000001/image",
      "language": "de",
      "published_at": "2026-12-09T10:00:00.000000Z",
      "title": "Der dunkle Modus ist da"
    }
  ],
  "away_text": "Wir sind bis Montag nicht da.",
  "conversations": [
    {
      "category": "bug",
      "id": "00000000-0000-4000-8000-000000000002",
      "last_team_message_at": "2026-12-09T10:00:00.000000Z",
      "preview": "We are looking into it.",
      "status": "waiting_for_user",
      "subject": "Subject",
      "unread": 1
    }
  ],
  "expected_response": "few_hours",
  "expected_response_text": "Wir antworten in der Regel innerhalb weniger Stunden.",
  "settings": {
    "crash_prompt_enabled": true,
    "screenshot_enabled": true,
    "shake_enabled": true
  },
  "unread": 1
}
```

```
GET /api/v0/support/state
If-None-Match: "…"

304 Not Modified
ETag: "…"
```

**Abfragehäufigkeit:** höchstens 120 Abfragen pro Stunde und Installation, auch die mit `304` zählen. Empfehlung: einmal
beim Start und beim Wechsel in den Vordergrund, bei offenem Chat alle 30 bis 60 Sekunden, bei Fehlern und 429 mit
wachsendem Abstand (Backoff) und `Retry-After` beachten.

### 3.3 `GET /api/v0/support/conversations`

Die eigenen Konversationen der Installation, neueste Aktivität zuerst, höchstens 50. Pro Eintrag: `id`, `category`
(`problem`, `bug`, `idea`, `question`), `subject` (oder `null`), `status` (`open`, `waiting_for_user`, `resolved`),
`rating` (`helpful`, `not_helpful` oder `null`), `created_at`, `last_message_at`, `unread`, `preview`. Beispiel
`07_conversation_list.json`.

### 3.4 `POST /api/v0/support/conversations`

Legt eine Konversation mit ihrer ersten Nachricht an. Antwort 201 mit der Konversation (wie 3.5); bei einem wiederholten
`Idempotency-Key` 200 mit derselben Konversation. Felder (JSON oder multipart):

| Feld | Pflicht | Grenze |
|---|---|---|
| `category` | ja | `problem`, `bug`, `idea`, `question` (sonst 422 `invalid_category`) |
| `subject` | nein | höchstens 200 Zeichen (`subject_too_long`) |
| `body` | Text oder Bild | höchstens 8000 Zeichen (`message_too_long`); ohne Text und ohne Bild 422 `message_required` |
| Bilder | nein | siehe Abschnitt 6 |
| `diagnostics_consent` | nein | `true`, wenn der Nutzer die Diagnose freigegeben hat (Abschnitt 7) |
| `session_id` | nein | ID der aktuellen Sitzung der Nutzungsanalyse, höchstens 100 Zeichen |
| `app_version` | nein | höchstens 40 Zeichen; Rückfall, falls die Nutzungsanalyse die Version nicht kennt |
| `app_state` | nein | JSON-Objekt, höchstens 16 KB, nur mit Einwilligung (Abschnitt 7) |

Beispiele `05_conversation_create.json` (JSON) und `06_conversation_create_with_image.json` (multipart mit Foto):

```
POST /api/v0/support/conversations
Idempotency-Key: 6f1d1a46-0c0b-4f55-9f43-3d8b2a7c2a11
{
  "app_state": {
    "screen": "settings",
    "signed_in": true
  },
  "app_version": "2.4.1",
  "body": "The app closes as soon as I tap Settings.",
  "category": "bug",
  "diagnostics_consent": true,
  "session_id": "1765270800123456",
  "subject": "Crash when opening the settings"
}
```

```
201 Created
{
  "category": "bug",
  "created_at": "2026-12-09T10:00:00.000000Z",
  "id": "00000000-0000-4000-8000-000000000001",
  "last_message_at": "2026-12-09T10:00:00.000000Z",
  "messages": [
    {
      "attachments": [],
      "author": "user",
      "body": "The app closes as soon as I tap Settings.",
      "created_at": "2026-12-09T10:00:00.000000Z",
      "id": "00000000-0000-4000-8000-000000000002"
    }
  ],
  "rating": null,
  "status": "open",
  "subject": "Crash when opening the settings",
  "unread": 0
}
```

### 3.5 `GET /api/v0/support/conversations/:id`

Die Konversation mit allen Nachrichten, die der Nutzer sehen darf (nie interne Notizen), älteste zuerst. 404
`not_found` für fremde Konversationen, fremde Apps und unbekannte IDs. `author` ist `user`, `team` oder `system` (z. B.
die automatische Antwort zu einem bekannten Problem). Bilder tragen ihre `url` (relativ zum Server, mit denselben Headern
abzurufen). `unread` zählt die Antworten des Teams nach der letzten Lesemarke. Beispiel `08_conversation_get.json`:

```
200 OK
{
  "category": "bug",
  "created_at": "2026-12-09T10:00:00.000000Z",
  "id": "00000000-0000-4000-8000-000000000001",
  "last_message_at": "2026-12-09T10:00:00.000000Z",
  "messages": [
    {
      "attachments": [],
      "author": "user",
      "body": "Something is broken",
      "created_at": "2026-12-09T10:00:00.000000Z",
      "id": "00000000-0000-4000-8000-000000000002"
    },
    {
      "attachments": [
        {
          "bytes": 122,
          "content_type": "image/jpeg",
          "height": 16,
          "id": "00000000-0000-4000-8000-000000000003",
          "url": "/api/v0/support/attachments/00000000-0000-4000-8000-000000000003",
          "width": 32
        }
      ],
      "author": "team",
      "body": "We are looking into it.",
      "created_at": "2026-12-09T10:00:00.000000Z",
      "id": "00000000-0000-4000-8000-000000000004"
    }
  ],
  "rating": null,
  "status": "waiting_for_user",
  "subject": "Subject",
  "unread": 1
}
```

### 3.6 `POST /api/v0/support/conversations/:id/messages`

Sendet eine Nachricht (Felder wie in 3.4 ohne `category` und `subject`). Antwort 201 mit der Nachricht plus
`conversation_id` und `conversation_status`; eine Konversation im Status `waiting_for_user` oder `resolved` wird wieder
`open`. Bei einem wiederholten `Idempotency-Key` 200 mit derselben Nachricht. Beispiel `09_message_send.json`:

```
201 Created
{
  "attachments": [],
  "author": "user",
  "body": "It still happens with version 2.4.2.",
  "conversation_id": "00000000-0000-4000-8000-000000000001",
  "conversation_status": "open",
  "created_at": "2026-12-09T10:00:00.000000Z",
  "id": "00000000-0000-4000-8000-000000000002"
}
```

### 3.7 `POST /api/v0/support/conversations/:id/read`

Die Antworten des Teams sind gelesen. Antwort 200 `{id, unread: 0}`; `10_conversation_read.json`.

### 3.8 `POST /api/v0/support/conversations/:id/rating`

Bewertung einer gelösten Konversation, einmal: Body `{"rating": "helpful"}` oder `"not_helpful"`. Antwort 200
`{id, rating}`. 409 `rating_not_allowed`, wenn die Konversation nicht `resolved` ist, 409 `already_rated` bei einer
zweiten Bewertung, 422 `invalid_rating` für andere Werte. `11_conversation_rating.json`, `22_error_rating_not_allowed.json`.

### 3.9 `GET /api/v0/support/attachments/:id`

Das (bereinigte) Bild einer eigenen Konversation: `image/jpeg` oder `image/png`, `X-Content-Type-Options: nosniff`,
`Content-Security-Policy: default-src 'none'; img-src 'self'; style-src 'none'; sandbox`. 404 `not_found` für fremde,
interne und unbekannte Bilder.

### 3.10 `POST /api/v0/support/announcements/:id/receipt`

Meldet, was der Nutzer mit einer Ankündigung getan hat: Body `{"kind": "shown"}`, `"dismissed"` oder `"clicked"`
(sonst 422 `invalid_receipt`). Jede Art zählt höchstens einmal pro Installation: `recorded` ist `true` bei der ersten
Meldung, `false` bei jeder weiteren. `dismissed` und `clicked` gelten auch als `shown`. Eine als `shown` gemeldete
Ankündigung kommt nicht mehr im Zustand. 404 `not_found` für unbekannte, nicht veröffentlichte und fremde Ankündigungen;
eine pausierte oder beendete nimmt Meldungen noch an. `12_announcement_receipt.json`.

### 3.11 `GET /api/v0/support/announcements/:id/image`

Das Bild einer Ankündigung der eigenen App (Pfad aus `image_path`), sonst wie 3.9; 404 `not_found` ohne Bild.

### 3.12 Ankündigungen ohne Kennung

Für Apps, die keine Installations-ID anlegen. Diese drei Wege prüfen **nur** den `App-Key`; `register` und
`X-Installation-*` entfallen. Die Anfrage enthält nichts, was ein Gerät wiedererkennbar macht, und der Server speichert
nichts über sie. Was der Nutzer schon gesehen hat, merkt sich die App selbst.

`GET /api/v0/support/anonymous/announcements?platform=ios&app_version=1.2.0` liefert `{"announcements": […]}`: alle
veröffentlichten Ankündigungen im Zeitfenster, die zu `platform`, `app_version` und der Sprache aus `Accept-Language`
passen, älteste zuerst, höchstens die 20 neuesten. Ein Eintrag hat dieselben Felder wie in 3.2; `image_path` zeigt auf
den Weg unten. Eine Einschränkung, zu der die Anfrage nichts sagt, passt nicht: Ankündigungen mit Land oder Feature-Flag
fehlen immer, solche mit Plattform oder Version, wenn die Angabe fehlt. Die App zeigt die erste, die sie noch nicht
gezeigt hat. `25_anonymous_announcements.json`.

`POST /api/v0/support/anonymous/announcements/:id/receipt` mit `{"kind": "shown"}`, `"dismissed"` oder `"clicked"` erhöht
eine Summe um eins und antwortet `{id, kind}`. Der Server kann Wiederholungen nicht erkennen: Die App sendet jede Art je
Ankündigung höchstens einmal und wiederholt eine Meldung nicht, deren Antwort ausblieb. Fehler wie in 3.10.
`26_anonymous_announcement_receipt.json`.

`GET /api/v0/support/anonymous/announcements/:id/image` liefert das Bild wie 3.11.

### 3.13 `PUT /api/v0/support/push-token`

Meldet das Push-Token der Installation an (ersetzt das frühere). Body: `provider` (`apns` oder `fcm`), `token`,
`environment` (`production` oder `sandbox`, nur für `apns`, Standard `production`; bei `fcm` ignoriert), optional
`announcements` (`true` = der Nutzer will auch Ankündigungen als Push; ohne das Feld bleibt der Wert, wie er war).
Ein `apns`-Token besteht aus 32 bis 200 Hexzeichen, ein `fcm`-Token aus 20 bis 4096 Zeichen `A-Z a-z 0-9 _ : - .`;
sonst 422 `invalid_push_token`. Der Server speichert das Token verschlüsselt und sendet erst, wenn das Team Zugangsdaten
für die App hinterlegt hat. Antwort 200 `{provider, environment, announcements}`: `13_push_token_put.json`,
`24_error_invalid_push_token.json`.

### 3.14 `DELETE /api/v0/support/push-token`

Entfernt das Token und die Zustimmung für Ankündigungen. Antwort 204 ohne Inhalt: `14_push_token_delete.json`.

### 3.15 `DELETE /api/v0/support/installation`

Löscht alles, was die Installation im Support hat (Registrierung, Konversationen, Nachrichten, Bilder, Push-Token,
Ankündigungsbelege). Antwort 204: `15_installation_delete.json`. Danach ist das Geheimnis ungültig.

## 4. ETag und 304

Der `ETag` ist ein starker Tag in Anführungszeichen (`"…"`, 22 Zeichen URL-sicheres Base64). Ein SDK speichert ihn zum
letzten erfolgreichen Zustand und sendet ihn mit der nächsten Abfrage in `If-None-Match`. Der Server vergleicht auch
mehrere Tags (`W/` wird ignoriert) und `*`. Bei `304` gilt der gespeicherte Zustand weiter.

## 5. Idempotenz

`Idempotency-Key` (beliebiger Text, die ersten 120 Zeichen zählen; empfohlen eine UUID) steht beim Anlegen einer
Konversation und beim Senden einer Nachricht. Der Schlüssel gilt je Installation (Konversationen) bzw. je Konversation
(Nachrichten). Wiederholt das SDK eine Anfrage mit demselben Schlüssel, etwa weil die Antwort verloren ging, legt der
Server nichts doppelt an und antwortet mit 200 und dem bereits gespeicherten Ergebnis. Die Warteschlange des SDK
erzeugt den Schlüssel einmal beim Einreihen und behält ihn bei jeder Wiederholung. Das Zählen der Grenzen aus
Abschnitt 8 geschieht nur bei neuen Einträgen.

## 6. Bilder

- Als `multipart/form-data`: Textfelder wie in JSON (`diagnostics_consent` als `true`/`false`, `app_state` als
  JSON-Text), Bilder als Dateiteile (Feldname frei, empfohlen `images[]`).
- Erlaubt sind **JPEG und PNG**. Der Server erkennt das Format an den ersten Bytes; der behauptete Typ und der
  Dateiname zählen nicht. Alles andere und beschädigte Dateien: 422 `invalid_attachment`.
- Höchstens **5 Bilder** je Nachricht (sonst 413 `too_many_attachments`), jedes höchstens **8 MB** (8 000 000 Byte, sonst
  413 `attachment_too_large`), höchstens 12 000 Pixel je Seite und 100 Megapixel.
- Der Server entfernt Metadaten (EXIF mit GPS, XMP, Kommentare, Text-Chunks, angehängte Bytes) und behält nur Ausrichtung
  und Farbprofil. Das SDK soll Bilder trotzdem vor dem Senden neu kodieren, damit auch geschwärzte Bereiche wirklich
  fehlen.

## 7. Diagnose und App-Zustand

- Ohne `diagnostics_consent` speichert der Server nur Plattform und App-Version.
- Mit Einwilligung ergänzt er aus der Nutzungsanalyse: Version, Build, Plattform, Betriebssystem, Funktionszustand, die
  Namen der letzten Ereignisse der Sitzung (`session_id`) und die letzten Fehler. Das SDK sendet nur Kennungen, nie die
  Daten selbst.
- `app_state` (nur mit Einwilligung): JSON-Objekt der App, höchstens 16 384 Byte, Tiefe 6, 50 Schlüssel je Objekt,
  Listen bis 50 Einträge, Texte bis 500 Zeichen. E-Mail-Adressen, Telefonnummern, Kartennummern, IP-Adressen und
  Token werden maskiert. Ein zu großer oder kein Objekt wird verworfen (die Nachricht geht trotzdem durch).

## 8. Grenzen und 429

Die Zähler laufen im Speicher des Servers je Installation (bzw. je App-Key). Eine abgelehnte Anfrage zählt nicht. Bei
Überschreitung antwortet der Server mit 429 `rate_limited` und `Retry-After` (Sekunden); das SDK wartet so lange und
wiederholt dann mit demselben `Idempotency-Key`. Gesperrte (stumm blockierte) Installationen unterliegen denselben
Grenzen.

| Grenze | Wert |
|---|---|
| Neue Konversationen je Installation | 5 pro Tag |
| Nachrichten je Installation | 30 pro Stunde |
| Bilder je Installation | 20 pro Tag (jedes Bild zählt) |
| Registrierungen je App-Key | 600 pro Minute |
| Abfragen von `state` je Installation | 120 pro Stunde (auch `304`) |
| Push-Token-Aufrufe je Installation | 30 pro Stunde |
| Ankündigungsbelege je Installation | 120 pro Stunde |
| Ankündigungsbelege ohne Kennung je App-Key | 1200 pro Minute |
| Bilder je Nachricht | 5 Bilder, je höchstens 8 MB |
| Text einer Nachricht / Betreff | 8000 / 200 Zeichen |
| JSON-Anfrage / multipart insgesamt | 64 KB / 10 MB |

Zusätzlich gelten für alle Pfade unter `/api/v0/` allgemeine Grenzen je IP-Adresse (600 pro Minute) und je App-Key
(6000 pro Minute, ebenfalls 429 mit `Retry-After`).

## 9. Fehler

Fehler sind `{"error": "<code>", "detail": "<Text in der Sprache des Geräts>"}` mit passendem Status. Der Text ist für
Menschen gedacht; das SDK entscheidet nach `error`. Nie steht darin etwas von einem Upstream-Dienst, einer Ausnahme oder
einem Pfad.

| Status | `error` | Bedeutung |
|---|---|---|
| 400 | `invalid_body` | Inhalt nicht lesbar oder kein JSON-Objekt |
| 401 | `missing_app_key` | Header `App-Key` fehlt |
| 401 | `invalid_app_key` | Schlüssel unbekannt, deaktiviert oder widerrufen |
| 401 | `invalid_installation` | Installation unbekannt oder Geheimnis fehlt oder falsch; das SDK registriert neu |
| 404 | `not_found` | Konversation, Bild oder Ankündigung gehört nicht zu dieser Installation oder existiert nicht |
| 409 | `rating_not_allowed` | Nur eine gelöste Konversation lässt sich bewerten |
| 409 | `already_rated` | Die Konversation wurde schon bewertet |
| 413 | `payload_too_large` | Anfrage über 64 KB (JSON) bzw. 10 MB |
| 413 | `too_many_attachments` | Mehr als 5 Bilder in einer Nachricht |
| 413 | `attachment_too_large` | Ein Bild über 8 MB |
| 415 | `unsupported_media_type` | Weder JSON noch multipart |
| 422 | `invalid_installation_id` | Die ID hat nicht 8 bis 64 Zeichen `A-Z a-z 0-9 _ -` |
| 422 | `invalid_category` | Kategorie fehlt oder ist unbekannt |
| 422 | `message_required` | Weder Text noch Bild |
| 422 | `message_too_long` | Text über 8000 Zeichen |
| 422 | `subject_too_long` | Betreff über 200 Zeichen |
| 422 | `invalid_attachment` | Kein gültiges JPEG oder PNG |
| 422 | `invalid_rating` | Weder `helpful` noch `not_helpful` |
| 422 | `invalid_push_token` | Anbieter, Token oder Umgebung ungültig |
| 422 | `invalid_receipt` | Beleg ist nicht `shown`, `dismissed` oder `clicked` |
| 429 | `rate_limited` | Grenze erreicht, `Retry-After` in Sekunden |
| 500 | `internal_error` | Unerwarteter Fehler, ohne Einzelheiten; später erneut versuchen |

Beispiele: `16_error_missing_app_key.json`, `17_error_invalid_app_key.json`, `18_error_invalid_installation.json`,
`19_error_not_found.json`, `20_error_message_required.json`, `21_error_invalid_category.json`, `23_error_rate_limited.json`.

Empfohlenes Verhalten: 401 `invalid_installation` → neu registrieren und die Anfrage einmal wiederholen; 429 und 5xx →
mit Backoff wiederholen; andere 4xx → nicht wiederholen, dem Nutzer den `detail` zeigen oder die Eingabe korrigieren.

## 10. Gesperrte Installationen (stiller Shadow-Ban)

Sperrt das Team eine Installation, bekommt sie dieselben Antworten wie vorher (201, gleiche Form, eigene Konversationen
und Bilder bleiben sichtbar), aber ihre Inhalte sind für das Team unsichtbar und lösen weder Benachrichtigung noch
Feedback aus. Das SDK darf und kann das nicht erkennen und soll es nicht versuchen.

## 11. Aufgezeichnete Beispiele

Jede Datei hat `name`, `description`, `request` (`method`, `path`, `headers`, `body` bzw. `multipart`) und `response`
(`status`, `headers`, `body`). In der Anfrage stehen Platzhalter in geschweiften Klammern (`{app_key}`,
`{installation_id}`, `{installation_secret}`, `{conversation_id}`, `{announcement_id}`, `{etag}`,
`{apns_token}`). In der Antwort sind IDs, Zeitpunkte und das Geheimnis Beispielwerte; geprüft werden nur Schlüssel und
Typen. `null` bedeutet „kann leer sein“ und passt auf jeden Wert; eine leere Liste passt auf jede Liste; bei einer Liste
mit Einträgen hat jeder Eintrag den Aufbau des ersten. Header mit dem Wert `<present>` müssen vorhanden sein
(der Wert ist beliebig).

| Datei | Zeigt |
|---|---|
| `01_register.json` | Registers an installation. The secret is returned only here; a repeated registration replaces it. |
| `02_state_empty.json` | Poll of an installation without conversations or announcements. The answer carries an ETag. |
| `03_state_with_unread_and_announcement.json` | Poll with an unread team reply and a due announcement (a conversation shows up only while it has unread replies). |
| `04_state_not_modified.json` | Poll with the ETag of the last answer: 304 without a body. |
| `05_conversation_create.json` | Creates a conversation with its first message (JSON). A repeated Idempotency-Key returns the same conversation with status 200. |
| `06_conversation_create_with_image.json` | Creates a conversation with a photo (multipart/form-data, field images[]; file parts of any field name are read). |
| `07_conversation_list.json` | Lists the installation's own conversations, newest activity first (at most 50). |
| `08_conversation_get.json` | One conversation with all messages the user may see (no internal notes). Images carry a url below /api/v0/support/attachments/. |
| `09_message_send.json` | Sends a message into a conversation (JSON). A waiting or resolved conversation becomes open again. |
| `10_conversation_read.json` | Marks the team's replies as read. |
| `11_conversation_rating.json` | Rates a resolved conversation (once). |
| `12_announcement_receipt.json` | Reports what the user did with an announcement: shown, dismissed or clicked. Each kind counts once per installation (recorded is false for a repeat). |
| `13_push_token_put.json` | Registers the push token of the installation (replaces the earlier one). announcements is the opt-in for announcement pushes. |
| `14_push_token_delete.json` | Removes the push token and the opt-in. |
| `15_installation_delete.json` | Deletes everything the installation has in the support area (conversations, messages, images, push token, receipts). |
| `16_error_missing_app_key.json` | No App-Key header. |
| `17_error_invalid_app_key.json` | Unknown, disabled or revoked app key. |
| `18_error_invalid_installation.json` | Unknown installation or wrong secret (the same answer for both). |
| `19_error_not_found.json` | A conversation of another installation or app, or an unknown id. |
| `20_error_message_required.json` | A conversation without text and without image. |
| `21_error_invalid_category.json` | A category that does not exist. |
| `22_error_rating_not_allowed.json` | Only a resolved conversation can be rated. |
| `23_error_rate_limited.json` | A limit was reached: 429 with Retry-After (seconds). Shown for the limit of messages per hour. |
| `24_error_invalid_push_token.json` | A push token that is not valid for its provider. |
| `25_anonymous_announcements.json` | Announcements for an app without an installation id: only the app key, platform, version and language. The app remembers itself which ones the user has seen. |
| `26_anonymous_announcement_receipt.json` | Reports what the user did with an announcement without an installation id. Raises a sum by one; the app sends each kind once. |

Die SDK-Tests füttern ihre Parser mit `response.body` und prüfen die Anfrage, die das SDK baut, gegen `request`.
