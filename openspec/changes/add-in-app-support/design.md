# Design

## Context

Motivation und Umfang stehen in `proposal.md`, das Verhalten in den Specs unter `specs/`. Für den Entwurf zählt der
heutige Stand:

- `product_analytics` nimmt unter `/api/v0/*` Ereignisse, Fehler und Feature-Flag-Abfragen über die
  Maschinen-Pipeline an (App-Key, CORS, `MachineRateLimit`, Größengrenzen). `Keys.resolve/1` löst einen App-Key zu
  Mandant, App und Schlüssel auf. `Installation`, `Session`, `Event` und `Error` liegen pro Mandant; `Privacy` löscht
  Installationen und Apps.
- `intelligence` führt Feedback-Quellen und -Einträge (`FeedbackHub`), Feature-Requests und bekannte Probleme.
- `notifications` stellt Team-Benachrichtigungen über Posteingang, E-Mail, Web-Push und Telegram zu
  (`Notifications.Core`). Push an App-Nutzer gibt es nicht.
- `ExternalHTTP.vendor_request/3` spricht feste Vendor-Hosts an, heute nur über HTTP/1.1. APNs verlangt HTTP/2.
- Anhänge liegen bereits im Dateiverzeichnis des Mandanten (`MetriOwl.Env.tenant_files_dir/1`, Beispiel Handoff).
- Apps nutzen heute das unveränderte Aptabase-SDK mit einem kleinen Wrapper (`docs/PRODUCT_ANALYTICS_SDK.md`).

## Goals / Non-Goals

**Goals:**
- Ein eigener Bereich `support`, der `product_analytics` nur über Schnittstellenfunktionen nutzt und dessen
  Datensparsamkeit nicht aufweicht.
- Ein Protokoll zwischen SDK und Server, das ohne dauerhafte Verbindung auskommt und bei „nichts Neues“ fast nichts
  kostet.
- Ein Sicherheitsmodell, bei dem der öffentliche App-Key allein nie Zugriff auf Inhalte gibt.

**Non-Goals:**
- Keine Echtzeitverbindung zur App (WebSocket, SSE, Long-Polling).
- Keine serverseitige Bildbearbeitung mit nativen Bibliotheken (libvips, ImageMagick).
- Kein Ersatz für Crash-Reporting; Abstürze kommen weiter über `/api/v0/error`.

## Decisions

### 1. Eigener Bereich `support` statt Erweiterung von `product_analytics`

Konversationen enthalten Freitext, Fotos und Diagnose: Das sind personenbezogene Daten mit eigener Aufbewahrung,
eigenen Berechtigungen (`support:*`) und eigenem Shadow-Ban. `product_analytics` bleibt das datensparsame Fundament und
bekommt nur additive Schnittstellen:

- `ProductAnalytics.Signals.installation_context(tenant_id, app_id, installation_id, session_id)`: Version, Build,
  Plattform, Betriebssystem, Funktionszustand, die letzten N Ereignisnamen der Sitzung (ohne Properties) und die
  letzten Fehler (Typ, Meldung, Zeitpunkt, ID).
- `ProductAnalytics.Keys.resolve/1` wird unverändert genutzt.
- `Privacy.erase_installation/3` und `erase_app/2` rufen einen Hook `MetriOwl.Support.Privacy.erase_*`, damit die
  Löschung in einem Zug geschieht.

*Alternative:* Tabellen in `product_analytics`. Verworfen, weil dessen Datenschutzversprechen („keine
personenbezogenen Daten“) und Policies dann nicht mehr stimmen.

### 2. Datenmodell (Mandantenschema, Präfix `support_`)

| Resource | Wesentliche Felder |
|---|---|
| `SupportInstallation` | `app_id`, `installation_id`, `secret_hash`, `platform`, `locale`, `blocked_at`, `blocked_by`, `announcement_push_opt_in`, `last_seen_at` |
| `Conversation` | `app_id`, `installation_ref`, `category`, `subject`, `status`, `assignee_id`, `hidden`, `last_message_at`, `last_team_message_at`, `user_read_at`, `rating`, `feedback_item_id`, `known_issue_id`, `close_message_on_resolve` |
| `Message` | `conversation_id`, `author_kind` (`user`, `team`, `system`), `author_user_id`, `body`, `internal`, `hidden`, `idempotency_key`, `diagnostics` (Map), `app_state` (Map), `created_at` |
| `Attachment` | `message_id`, `path`, `content_type`, `bytes`, `width`, `height` |
| `PushToken` | `installation_ref`, `provider`, `environment`, `token_encrypted`, `updated_at` |
| `PushCredential` | `app_id`, `provider`, öffentliche Felder, `secret_encrypted`, `last_error`, `verified_at` |
| `Announcement` | `app_id`, `status`, `translations` (Map je Sprache), `image_path`, `cta_label`, `cta_url`, `targeting` (Map), `starts_at`, `ends_at`, `published_at`, `push` |
| `AnnouncementReceipt` | `announcement_id`, `installation_ref`, `shown_at`, `dismissed_at`, `clicked_at` (eindeutig je Paar) |
| `SupportSetting` | `app_id`, `expected_response`, `away_text` (Map), `retention_days` (Arbeitsbereich), Schalter für Schütteln, Screenshot, Absturz-Nachfrage |

Policies: Lesen über `AccessibleApp` + `TenantMember`, Schreiben von Antworten `TenantEditor`, Sperren, Ankündigungen,
Push und Einstellungen `TenantAdmin`, alles von der App aus nur als System-Actor nach Prüfung von App-Key und
Installationsgeheimnis. `hidden`-Datensätze filtert eine Preparation weg, außer die Aktion verlangt sie ausdrücklich
(Ansicht gesperrter Installationen, `support:manage`).

### 3. Authentifizierung der App: App-Key plus Installationsgeheimnis

`POST /api/v0/support/register` gibt einmalig 32 zufällige Bytes (Base64url) zurück; gespeichert wird nur der
SHA-256-Hash. Alle weiteren Aufrufe senden `App-Key`, `X-Installation-Id` und `X-Installation-Secret`; der Vergleich
läuft in konstanter Zeit. Der App-Key bestimmt Mandant und App, sodass ein Geheimnis nie appübergreifend gilt.

*Alternative:* signierte Tokens (JWT) ohne Datenbankabfrage. Verworfen, weil Widerruf, Neuregistrierung und Sperre
ohnehin eine Datenbankabfrage brauchen.

*Alternative:* App Attest bzw. Play Integrity. Für später vorgesehen; Rate-Limits genügen für den Start.

### 4. Endpunkte für die App unter `/api/v0/support/*`

Maschinen-Pipeline wie die Ingestion, eigene Routen in `routes/support.ex`, eigene Controller in
`controllers/support/`:

```
POST   /api/v0/support/register
GET    /api/v0/support/state                    (ETag / 304)
GET    /api/v0/support/conversations
POST   /api/v0/support/conversations            (Idempotency-Key)
GET    /api/v0/support/conversations/:id
POST   /api/v0/support/conversations/:id/messages   (multipart: Text + Bilder)
POST   /api/v0/support/conversations/:id/read
POST   /api/v0/support/conversations/:id/rating
GET    /api/v0/support/attachments/:id
POST   /api/v0/support/announcements/:id/receipt    (shown | dismissed | clicked)
PUT    /api/v0/support/push-token
DELETE /api/v0/support/push-token
DELETE /api/v0/support/installation
```

Der `ETag` von `/state` ist ein Hash aus `max(last_team_message_at)`, `user_read_at`, Ankündigungs-Version und
Support-Einstellungen der App. Damit kostet eine Abfrage ohne Änderung eine Indexabfrage und kein JSON.

CORS: Diese Endpunkte brauchen keinen Browser-Zugriff; die Ingest-CORS-Regel wird nicht auf sie ausgedehnt.

### 5. Rate-Limits

`MachineRateLimit` bekommt Buckets mit Schlüssel `{:support, tenant, installation}` und `{:support_key, key_id}`.
Startwerte (Konstanten im Domänencode, testbar):

| Bucket | Grenze |
|---|---|
| neue Konversationen je Installation | 5 / Tag |
| Nachrichten je Installation | 30 / Stunde |
| Anhänge je Installation | 20 / Tag, 5 je Nachricht, 8 MB je Bild |
| Registrierungen je App-Key | 600 / Minute |
| `/state` je Installation | 120 / Stunde |

Gesperrte Installationen durchlaufen dieselben Grenzen, damit sie sich nicht durch abweichende Antworten verraten.

### 6. Bilder ohne native Abhängigkeit

Das SDK kodiert Bilder vor dem Hochladen neu (ohne Metadaten, längste Kante höchstens 2048 px). Der Server verlässt sich
darauf nicht: Er prüft die Magic Bytes, akzeptiert nur JPEG und PNG und entfernt mit einem kleinen eigenen Parser alle
Metadaten-Segmente (JPEG: APP1 bis APP15 und COM; PNG: `eXIf`, `tEXt`, `zTXt`, `iTXt`, `tIME`). Gespeichert wird unter
`tenant_files_dir/support/<app_id>/<uuid>.<ext>`. Auslieferung nur über den Controller nach Berechtigungsprüfung, mit
`Content-Disposition: inline`, `X-Content-Type-Options: nosniff` und einer strikten CSP.

*Alternative:* `Image`/`Vix` (libvips). Verworfen wegen nativer Abhängigkeit im Container und größerer Angriffsfläche.
HEIC unterstützt der Server nicht; das SDK wandelt es um.

### 7. Diagnose: der Server ergänzt, die App sendet nur Kennungen

Die App sendet `session_id`, `diagnostics_consent` und optional `app_state` (höchstens 16 KB JSON). Der Server baut mit
`installation_context/4` einen Schnappschuss und speichert ihn an der Nachricht, damit er auch nach dem Löschen alter
Ereignisse sichtbar bleibt. `app_state` läuft durch `ProductAnalytics.PII` (Maskierung von E-Mail, Telefon, IBAN,
Tokens) und eine Begrenzung von Tiefe und Schlüsselzahl.

### 8. Shadow-Ban als Flag an Installation und Inhalten

`blocked_at` an der Installation; jede neue Konversation und Nachricht einer gesperrten Installation bekommt
`hidden: true`. Benachrichtigungen, Feedback-Hub, KI, API-Listen und Zähler filtern `hidden`. Entsperren hebt das Flag
für künftige Inhalte auf; verborgene alte Inhalte bleiben verborgen, sind aber in der Ansicht gesperrter Installationen
sichtbar und lassen sich dort einzeln freigeben.

### 9. Verbindung zu Intelligence

- Bei der ersten Konversation einer App legt `support` über eine neue Funktion
  `Intelligence.FeedbackHub.ensure_system_source(tenant_id, app_id, "in_app")` eine Feedback-Quelle an und erzeugt pro
  Konversation einen Eintrag über `add_system_feedback/3` (neu, ohne Actor-Prüfung, nur System-Actor). `external_id` ist
  die Konversations-ID; `metadata_json` enthält Kategorie und Link.
- Bekannte Probleme: `support` liest öffentliche Texte über eine Lesefunktion von `intelligence`. Für „Problem gelöst“
  veröffentlicht `intelligence` ein PubSub-Ereignis bzw. ruft `MetriOwl.Support.KnownIssues.resolved/2`; `support`
  verschickt daraufhin die Systemnachrichten in einem Oban-Job.

### 10. Team-Benachrichtigung und Echtzeit im Web

Neuer Benachrichtigungstyp `support_message` in `notifications` (Einstellungen, Übersetzungen, Standard an). Der
LiveView-Posteingang abonniert `Phoenix.PubSub`-Themen `support:<tenant>:<app>`; Ereignisse werden erst nach dem Commit
gesendet.

### 11. Push über APNs und FCM

- `ExternalHTTP.vendor_request/3` bekommt eine Option `http2: true` (Finch-Pool mit `protocols: [:http2]`) und die
  Vendor-Hosts `api.push.apple.com`, `api.sandbox.push.apple.com`, `fcm.googleapis.com`, `oauth2.googleapis.com`.
  Das ist eine Änderung am Fundament.
- APNs: tokenbasiert, JWT (ES256) aus dem `.p8`-Schlüssel, im Speicher bis zu 50 Minuten zwischengespeichert. FCM: HTTP
  v1 mit OAuth-Zugriffstoken aus dem Service-Account (JWT RS256), ebenfalls zwischengespeichert.
- Versand als Oban-Job in Queue `delivery` mit `tenant_id`, höchstens 5 Versuche mit Backoff. `410 Unregistered` bzw.
  `UNREGISTERED` löscht das Token; 403 bzw. Authentifizierungsfehler setzen `last_error` an den Zugangsdaten.
- Payload: Titel „Neue Antwort“ bzw. Ankündigungstitel, gekürzte Vorschau, `conversation_id` bzw. `announcement_id`,
  `mutable-content` nicht nötig.

### 12. Ankündigungen

Auslieferung über `/state`: Das System wählt die älteste veröffentlichte, im Zeitfenster liegende, passende
Ankündigung ohne `shown_at`-Beleg der Installation. Die Zielgruppe wird gegen die Werte der Installation geprüft
(Plattform, Version per semantischem Vergleich, Gerätesprache, Land aus der letzten Sitzung, Feature-Flag über
`product_analytics`). Belege sind eindeutig je Paar aus Ankündigung und Installation, was das Zählen nach dem Prinzip
„höchstens einmal“ ohne zusätzliche Logik sichert.

### 13. API und MCP

`MetriOwl.Support.ApiOperations` registriert die Operationen bei der REST-API; MCP-Tools entstehen daraus automatisch
nach der bestehenden Regel. Namen nach dem Muster `support_<objekt>_<aktion>`, zum Beispiel
`support_conversations_list`, `support_conversation_get`, `support_reply_send`, `support_conversation_status_set`,
`support_installation_block`, `support_announcement_create`, `support_announcement_publish`,
`support_push_settings_get`. Der Download von Anhängen ist REST-only.

### 14. MetriOwl SDK

- Repositories `metriowl-swift` und `metriowl-kotlin` als Forks von `aptabase-swift` und `aptabase-kotlin` mit vollem
  Verlauf, MIT-Lizenz mit beiden Copyright-Zeilen, öffentlich ohne Leer-Kopie-Action.
- Modulaufteilung: `MetriOwl` (Analytics-Kern, kompatibel), `MetriOwlSupport` (Netzwerk, Speicher, Abfragen),
  `MetriOwlSupportUI` (SwiftUI bzw. Compose). Entwickler, die nur Analytics brauchen, binden keine Oberfläche ein.
- Öffentliche Oberfläche (Beispiel Swift): `MetriOwl.initialize(appKey:options:)`, `.metriowlMessenger()` als
  View-Modifier für den Hauptbildschirm (Sprechblase und Ankündigungen), `SupportView()` für die Einstellungen,
  `MetriOwl.support.registerPushToken(_:)`. Kotlin spiegelt das mit `Modifier`/Composables.
- Eine Warteschlange speichert ausgehende Nachrichten und Belege offline und sendet sie später erneut, mit
  Idempotency-Key.
- Versionen: Das SDK meldet `sdk_version` wie bisher; der Server kennt die Mindestversion für Support-Endpunkte.

## Risks / Trade-offs

- [Freitext und Fotos können sensible Daten enthalten] → Aufbewahrungsfrist, Löschung mit der Installation,
  Metadaten-Entfernung, Schwärzen im SDK, keine Inhalte im Protokoll, Dokumentation für die Datenschutzangaben im Store.
- [Missbrauch über den öffentlichen App-Key (Spam, Speicher)] → Rate-Limits pro Installation und App-Key,
  Größengrenzen, Shadow-Ban, später App Attest bzw. Play Integrity.
- [Abfragen statt Echtzeit bedeuten Verzögerung ohne Push] → Abfrage bei Start, Vordergrund und offenem Chat; die
  erwartete Antwortzeit wird angezeigt.
- [HTTP/2 im Fundament betrifft alle Bereiche] → nur per Option, Standard bleibt HTTP/1.1; Tests für beide Pfade.
- [Zwei SDKs parallel laufen auseinander] → gemeinsame Protokoll-Spec in diesem Repository, Kontrakttests gegen eine
  aufgezeichnete Serverantwort, Release-Notes nennen Abweichungen.
- [Aptabase-Updates im Fork] → Upstream als Remote behalten und regelmäßig zusammenführen; eigene Teile in eigenen
  Modulen halten.
- [Speicherplatz für Anhänge wächst] → Grenzen pro Installation, Aufbewahrung, Anzeige des belegten Platzes in den
  Support-Einstellungen.

## Migration Plan

1. Mandanten-Migration für die `support_*`-Tabellen; keine Änderung bestehender Tabellen. Rollback: Tabellen löschen,
   da keine anderen Bereiche davon abhängen.
2. Berechtigungen `support:*` im Katalog; bestehende Matrizen erhalten die Standardbelegung, bestehende Tokens bekommen
   nichts automatisch.
3. Server zuerst ausrollen; Support-Endpunkte sind ohne SDK unbenutzt. Danach SDK-Versionen veröffentlichen
   (Swift über Git-Tag, Kotlin über JitPack).
4. Dokumentation und Website: SDK-Anleitung ersetzt die Aptabase-Anleitung; die Wrapper-Variante bleibt dokumentiert.

## Open Questions

- Genaue Startwerte der Rate-Limits und Größen nach den ersten Wochen im Betrieb anpassen (Konstanten, keine
  Spec-Änderung).
- Ob Maven Central zusätzlich zu JitPack angeboten wird, kann nach dem ersten Release entschieden werden.
