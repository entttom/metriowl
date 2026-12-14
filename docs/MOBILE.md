# Mobile Apps – Server-Seite

Dieses Dokument beschreibt, was der Server für die mobilen Apps von MetriOwl bereitstellt (Change
`add-mobile-app-foundation`). Die Abschnitte zur Anmeldung der Geräte und zum Push der Instanz folgen; dieser Stand
beschreibt das Push-Relay.

## Push-Relay

Selbst betriebene MetriOwl-Instanzen können Apple und Google nicht direkt erreichen: Push an eine App im App Store
bzw. bei Google Play geht nur mit den Zugangsdaten des App-Herausgebers. Das Push-Relay sitzt dazwischen. Es nimmt von
jeder Instanz verschlüsselte Meldungen an und reicht sie mit den Zugangsdaten des Betreibers an Apple (APNs) und
Google (FCM) weiter. Es hat keine Datenbank und kann die Inhalte nicht lesen.

### Ablauf

1. Die App holt sich beim Relay für ihr Geräte-Token eine **Adresse** (`POST /v1/addresses`) und bindet sie an den
   öffentlichen Absenderschlüssel ihrer Instanz (`GET /v1/devices/self` der Instanz). Pro Gerät gibt es zwei Adressen:
   `alert` für Meldungen und `signal` für Aktualisierungen der Widgets.
2. Die App meldet die Adressen (`url`) bei ihrer Instanz als Push-Ziel an (`PUT /v1/devices/self/push`).
3. Die Instanz sendet an die Adresse eine Web-Push-Anfrage (RFC 8030): Inhalt verschlüsselt für das Gerät (RFC 8291,
   `aes128gcm`), signiert mit ihrem Absenderschlüssel (VAPID, RFC 8292).
4. Das Relay entschlüsselt die Adresse, prüft die Signatur gegen den gebundenen Absenderschlüssel, prüft Grenzen und
   reicht die Meldung an Apple oder Google weiter. Die App entschlüsselt den Inhalt auf dem Gerät.

### Protokoll

#### `POST /v1/addresses`

JSON-Objekt:

| Feld | Inhalt |
|---|---|
| `platform` | `ios` oder `android` |
| `kind` | `alert` (Meldungen) oder `signal` (Widget-Aktualisierung ohne Inhalt) |
| `token` | Geräte-Token (APNs: Hex, 64–200 Zeichen; FCM: Registrierungs-Token) |
| `environment` | `production` oder `sandbox` (nur iOS, Standard `production`) |
| `app` | App-Kennung (Bundle-ID bzw. Paketname); muss auf der Liste des Relays stehen |
| `senderKey` | öffentlicher P-256-Schlüssel der Instanz, unkomprimiert (65 Bytes), base64url |

Antwort `201`:

```json
{"address": "v1.k2.…", "url": "https://push.metriowl.com/v1/push/v1.k2.…"}
```

Fehler: `400` mit `{"error": code}` (`invalid_request`, `invalid_platform`, `invalid_kind`, `invalid_token`,
`invalid_environment`, `unknown_app`, `invalid_sender_key`), `413` (Anfrage über 8 KB), `429` mit `Retry-After`
(Grenze je Herkunft), `503 not_configured` (kein Adress-Schlüssel).

Die Adresse ist `v1.<Schlüsselkennung>.<base64url(IV ‖ Chiffrat ‖ Tag)>`: AES-256-GCM über Plattform, Art, Token,
Umgebung, App-Kennung und Absenderschlüssel, mit `v1.<Schlüsselkennung>` als zusätzlichen Daten. Nur das Relay kann sie
lesen; jede Änderung macht sie ungültig. Jede Anforderung liefert eine neue Adresse (zufälliger IV), alle bleiben
gültig, solange ihr Schlüssel konfiguriert ist.

#### `POST /v1/push/<address>`

Eine Web-Push-Anfrage, wie sie `MetriOwl.Notifications.WebPush` an Browser sendet:

| Kopf | Inhalt |
|---|---|
| `Authorization` | `vapid t=<JWT ES256>, k=<Absenderschlüssel base64url>`; `aud` = Origin des Relays (z. B. `https://push.metriowl.com`), `exp` höchstens 24 Stunden in der Zukunft, `sub` beliebig |
| `TTL` | Pflicht, Sekunden (höchstens 28 Tage, mehr wird gekürzt) |
| `Urgency` | `high`, `normal` (Standard) oder `low` (`very-low` gilt als `low`) |
| `Topic` | optional, höchstens 64 Zeichen aus `A-Z a-z 0-9 - _`; ersetzt ältere Meldungen mit gleichem Merkmal |
| `Content-Encoding` | `aes128gcm` bei `alert` |

Inhalt: bei `alert` der verschlüsselte Inhalt, höchstens 3072 Bytes; bei `signal` leer. Apple und Google nehmen
höchstens 4096 Bytes Nutzdaten an; nach der base64url-Kodierung passen Inhalte bis etwa 2950 Bytes. Die Instanz kürzt
ihren Klartext daher auf 2800 Bytes.

Geprüft wird in dieser Reihenfolge: Grenze je Herkunft, Adresse, Signatur, Grenze je Adresse, Anfrage, Weitergabe.

| Status | `error` | Bedeutung |
|---|---|---|
| `201` | – | angenommen (leerer Inhalt, Kopf `TTL` mit der verwendeten Dauer) |
| `400` | `missing_content`, `content_not_allowed`, `invalid_encoding`, `invalid_ttl`, `invalid_urgency`, `invalid_topic` | fehlerhafte Anfrage |
| `403` | `forbidden` | keine gültige Signatur des gebundenen Absenders, falsches `aud` oder abgelaufen |
| `404` | `not_found` | Adresse unlesbar (verändert oder ihr Schlüssel wurde entfernt) |
| `410` | `gone` | Apple oder Google kennen das Geräte-Token nicht mehr: Abo löschen |
| `413` | `too_large` | Inhalt über 3072 Bytes oder Nutzdaten über 4096 Bytes |
| `429` | `rate_limited`, `provider_throttled` | eigene Grenze oder Drosselung durch den Anbieter, mit `Retry-After` |
| `502` | `provider_error` | der Anbieter antwortet mit Fehler (5xx, abgelehnte Zugangsdaten, Unerwartetes) |
| `503` | `provider_unreachable`, `not_configured` | Anbieter nicht erreichbar oder Plattform ohne Zugangsdaten |

Fehlertexte enthalten nie Tokens, Schlüssel oder den Wortlaut der Antworten von Apple und Google. Eine Instanz darf
`429`, `502` und `503` später wiederholen; `404` und `410` beenden das Abo.

#### Weitergabe an Apple und Google

Der verschlüsselte Inhalt geht unverändert als base64url (ohne Füllzeichen) im Feld `e` weiter.

| | Apple | Google |
|---|---|---|
| `alert` | `apns-push-type: alert`, `aps.alert.loc-key: "METRIOWL_NEW_NOTIFICATION"` (neutraler Ersatztext, falls die App nicht entschlüsseln kann), `mutable-content: 1`, `interruption-level` aus `Urgency` (`high` → `time-sensitive`, `normal` → `active`, `low` → `passive`), Ton außer bei `low`, `apns-priority` 10 (bei `low` 5) | Datennachricht `{"k": "alert", "e": …}`, `android.priority` `HIGH` nur bei `Urgency: high`, sonst `NORMAL` |
| `signal` | `apns-push-type: widgets`, Thema `<Bundle-ID>.push-type.widgets`, `aps: {"content-changed": true}`, `apns-priority` 5 (10 bei `high`) | Datennachricht `{"k": "signal"}` mit normaler Priorität |
| `Topic` | `apns-collapse-id` | `android.collapse_key` |
| `TTL` | `apns-expiration` (jetzt + TTL; `0` bleibt `0`) | `android.ttl` |

Der Transport ist das Fundament-Modul `MetriOwl.PushGateway` (auch vom Bereich `support` genutzt).

#### `GET /health`

`200 {"status":"ok","platforms":{"ios":true,"android":false}}`: läuft, und welche Plattformen Zugangsdaten haben.
Keine Angaben über Instanzen oder Geräte. Der Docker-Health-Check fragt in dieser Betriebsart `/health` statt
`/api/health` ab.

### Was das Relay sieht

* **Nicht lesbar:** den Inhalt der Meldungen. Er ist für den Schlüssel des Geräts verschlüsselt (RFC 8291); das Relay
  hat diesen Schlüssel nie.
* **Sichtbar, nur im Speicher während einer Anfrage:** Geräte-Token, Plattform, App-Kennung, Umgebung und
  Absenderschlüssel (aus der Adresse), Größe, Dringlichkeit, Gültigkeitsdauer, Merkmal zum Ersetzen und die
  IP-Adresse der Instanz bzw. der App.
* **Gespeichert:** nichts. Es gibt keine Datenbank; Zähler für Grenzwerte liegen im Speicher und verfallen.
* **Protokolliert:** je Anfrage eine Zeile mit Zeitpunkt, Plattform, Art, Größe und Ergebnis, z. B.
  `[push_relay] push platform=ios kind=alert bytes=812 status=201 result=ok`. Nie Tokens, Adressen, Schlüssel,
  IP-Adressen oder Inhalte. Die Phoenix-Anfrageprotokolle sind im Relay abgeschaltet.

### Grenzwerte

Je Minute und Knoten (ETS-Zähler, Hammer): 60 Anfragen je Adresse, 1200 Anfragen je Herkunft an `/v1/push`, 60 neue
Adressen je Herkunft. Überschreitungen: `429` mit `Retry-After`. Die Herkunft ist die Client-IP nach
`MetriOwl.Auth.ClientIP` (hinter einem Reverse Proxy `METRIOWL_TRUSTED_PROXY_HOPS` bzw. `METRIOWL_CLIENT_IP_HEADER`
beachten).

### Eigenes Relay betreiben

Wer eigene App-Builds verteilt (eigene Bundle-ID, eigener APNs-Schlüssel, eigenes Firebase-Projekt), betreibt ein
eigenes Relay mit demselben Image:

1. Adress-Schlüssel erzeugen: `printf 'k1:%s\n' "$(openssl rand -base64 32)"`.
2. Dienst mit `METRIOWL_ROLE=push_relay` und den Variablen unten starten; keine Datenbank, kein Volume nötig. Das
   Startskript überspringt in dieser Betriebsart die Migration.
3. Hinter einem Reverse Proxy mit TLS unter der Adresse aus `METRIOWL_RELAY_PUBLIC_URL` veröffentlichen.
4. `GET /health` prüfen: `platforms` zeigt, für welche Plattform Zugangsdaten hinterlegt sind. Ohne Zugangsdaten
   einer Plattform antwortet das Relay für deren Adressen mit `503`.
5. Instanzen auf das Relay zeigen lassen (`METRIOWL_PUSH_RELAY_URL`) und die App mit derselben Relay-Adresse bauen.

In der Betriebsart Relay startet nur der Endpoint des Relays (`MetriOwlWeb.PushRelayEndpoint`); Weboberfläche,
REST-API und alle anderen Pfade antworten mit `404`. Umgekehrt bietet eine normale Instanz die Pfade des Relays nicht
an.

### Schlüsselwechsel

`METRIOWL_RELAY_ADDRESS_KEYS` nimmt mehrere Schlüssel auf; der erste erzeugt neue Adressen, alle werden gelesen.

1. Neuen Schlüssel **vorne** anfügen: `k2:<neu>,k1:<alt>` und neu starten. Neue Adressen entstehen mit `k2`, alte
   gelten weiter.
2. Abwarten, bis die Apps ihre Adressen erneuert haben (sie fordern beim Start eine Adresse an).
3. Alten Schlüssel entfernen: `k2:<neu>`. Adressen mit `k1` ergeben `404`; die Instanz löscht dann das Abo, und die
   App meldet sich beim nächsten Start mit einer neuen Adresse an.

Die Schlüsselkennung (1–16 Zeichen `A-Z a-z 0-9 _ -`) darf nicht wiederverwendet werden.

### Variablen

| Variable | Pflicht | Bedeutung |
|---|---|---|
| `METRIOWL_ROLE` | ja | `push_relay` |
| `METRIOWL_RELAY_ADDRESS_KEYS` | ja | `kid:base64key[,kid:base64key…]`, 32-Byte-Schlüssel; der erste ist der aktuelle. Ohne startet der Dienst nicht. |
| `METRIOWL_RELAY_PUBLIC_URL` | ja | öffentliche Origin des Relays (`https://push.metriowl.com`, ohne Pfad); `aud` der Signaturen und Basis der Adress-URLs |
| `METRIOWL_RELAY_APP_IDS` | nein | erlaubte App-Kennungen, durch Kommas getrennt (Standard `com.metriowl.app`) |
| `METRIOWL_RELAY_APNS_KEY` | für iOS | APNs-Schlüssel (`.p8`): PEM, mit `\n`-Escapes oder base64-kodiert |
| `METRIOWL_RELAY_APNS_KEY_ID` | für iOS | Key-ID (10 Zeichen) |
| `METRIOWL_RELAY_APNS_TEAM_ID` | für iOS | Team-ID (10 Zeichen) |
| `METRIOWL_RELAY_FCM_SERVICE_ACCOUNT` | für Android | Service-Account-JSON des Firebase-Projekts (oder base64 davon) |
| `METRIOWL_RELAY_RATE_LIMIT_ADDRESS` | nein | Anfragen je Adresse und Minute (Standard 60) |
| `METRIOWL_RELAY_RATE_LIMIT_IP` | nein | Push-Anfragen je Herkunft und Minute (Standard 1200) |
| `METRIOWL_RELAY_RATE_LIMIT_ISSUE_IP` | nein | neue Adressen je Herkunft und Minute (Standard 60) |
| `PORT` | nein | HTTP-Port (Standard 3100) |

Unvollständige oder fehlerhafte Werte beenden den Start mit einer Meldung, die die Variable nennt, nie ihren Wert.
`DATABASE_URL`, `METRIOWL_DATA_DIR` und die übrigen Variablen der Instanz werden in dieser Betriebsart nicht gelesen.

### Code und Tests

| Teil | Ort |
|---|---|
| Schnittstelle (`issue_address/2`, `accept/4`, `health/0`) | `lib/metriowl/push_relay.ex` |
| Adressen, VAPID-Prüfung, Weitergabe, Konfiguration, Zähler | `lib/metriowl/push_relay/` (`Address`, `Vapid`, `Forward`, `Config`, `RateLimit`) |
| Endpoint, Router, Controller | `lib/metriowl_web/controllers/push_relay/` |
| Transport zu Apple und Google | `lib/metriowl/push_gateway.ex`, `lib/metriowl/push_gateway/` (Fundament) |
| Betriebsart | `MetriOwl.Application.children/1`, `config/runtime.exs`, `rel/overlays/bin/server`, `Dockerfile` (Health-Check) |
| Tests | `test/metriowl/push_relay/`, `test/metriowl_web/push_relay/`, `test/metriowl/push_gateway_test.exs` |

Tests einer normalen Instanz können das Relay direkt aufrufen: Konfiguration mit
`Application.put_env(:metriowl, MetriOwl.PushRelay, …)` setzen, `MetriOwl.PushRelay.RateLimit` starten
(`MetriOwl.PushRelayFixtures.use_relay_config/1` erledigt beides) und `MetriOwl.PushRelay.accept/4` mit Adresse,
Köpfen und Inhalt aufrufen.
