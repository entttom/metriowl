# Mobile Apps – Bedienung und Server

Die Apps für iPhone und iPad ab iOS/iPadOS 26 sowie Android ab Version 13 sind in Vorbereitung.
Diese Anleitung beschreibt die Bedienung der Testversionen und die Voraussetzungen für die Freigabe.
Die Hinweise zur Anmeldung, zu den Rechten und zum Push-Relay gelten auch für selbst betriebene Instanzen.

## Einrichten und bedienen

1. **Verbinden.** Im Web unter **Mein Konto → Mobile App verbinden** (`/settings/mobile`) den QR-Code
   mit der Kamera des Telefons scannen. Alternativ die dort angezeigte HTTPS-Adresse in die App kopieren.
   Der QR-Code enthält keine Anmeldedaten. Die Adresse folgt im Link auf `#` und wird beim Aufruf von
   `metriowl.com/connect` nicht an die Website übertragen. Die Adresse kann im lokalen Browserverlauf
   stehen. Den Link deshalb nicht öffentlich teilen.
2. **Anmelden.** In der App die angezeigte Adresse prüfen. Nur fortfahren, wenn es die richtige Instanz
   ist. Im Systembrowser anmelden und das Gerät bestätigen. Die App braucht kein API-Token.
   Ohne eigene Instanz „Demo ausprobieren“ wählen. Die Demo liefert Beispieldaten, aber keine Push-Meldungen.
3. **Heute** zeigt eigene offene Reviews, ausstehende Freigaben und Support-Nachrichten, soweit die
   angemeldete Person darauf Zugriff hat. Auf eine Gruppe oder einen Eintrag tippen, um weiterzuarbeiten.
   Widgets nutzen dieselbe Zusammenfassung. Ohne Finanzzugriff bleiben Geldbeträge verborgen.
4. **Reviews und Support.** In der Liste suchen, einen Eintrag übernehmen und antworten. Vor dem Senden
   kontrollieren, ob die Eingabe eine öffentliche Antwort oder eine interne Notiz ist. Bei Freigabepflicht
   geht der Entwurf zuerst zur Prüfung. Ohne Verbindung den Zeitstand beachten und erst wieder online senden.
5. **Kennzahlen und Mitteilungen.** In den Kennzahlen App und Zeitraum wählen. Die Glocke öffnet den
   Posteingang. Push ist optional. Bei ausgeschalteten Systemmitteilungen oder einem Ausfall des Relays
   bleibt der Posteingang erreichbar. Geräte können keine Verwalten-Rechte erhalten.
6. **Konto wechseln.** Zuerst abmelden, auch vor einem Wechsel zur Demo. Bei einem verlorenen Gerät im
   Web unter **Mein Konto → Sicherheit** die Gerätesitzung beenden. Die Workspace-Administration kann
   dort alle Geräte abmelden und im Abschnitt „Mobile Apps“ auf „Ausschalten“ klicken.

**Datenschutz.** Die standardmäßig aktive Nutzungsanalyse lässt sich in den Einstellungen abschalten.
Sie meldet direkt an den Hersteller z. B. das Senden einer Antwort, nicht ihren Text, die Namen der Apps,
Personen oder Arbeitsbereiche oder die Adresse der Instanz. „Hilfe und Feedback“ ist ein Kontakt zum
Hersteller, nicht zum eigenen Team. Keine vertraulichen Inhalte oder unbereinigten Bildschirmfotos anhängen.
Siehe auch [Was das Relay sieht](#was-das-relay-sieht).

## QR-Code und Store-Links betreiben

* `METRIOWL_BASE_URL` muss die vertrauenswürdige HTTPS-Adresse der Instanz enthalten, ohne Benutzerinfo,
  Query oder Fragment. Die Seite errät diese Adresse nicht aus HTTP-Headern. Bei fehlender gültiger Adresse
  erscheint statt des Codes ein Hinweis. Bei ausgeschalteten Apps zeigt die Seite den Sperrgrund.
* Die Website und das Verbindungsfenster verlinken nur veröffentlichte Apps. Erst bei Verfügbarkeit für
  die Instanz und beim Website-Build `METRIOWL_IOS_APP_ID` (numerische App-Store-ID) bzw.
  `METRIOWL_GOOGLE_PLAY_LIVE=1` setzen. Sonst steht am jeweiligen Store „Demnächst“.
* Für die Website `METRIOWL_ANDROID_SHA256` mit dem SHA-256-Fingerabdruck des **App-Signaturschlüssels**
  aus Play Console konfigurieren, nicht dem Upload-Schlüssel. Doppelpunktgetrennte Hex-Bytes; mehrere
  Fingerabdrücke mit Komma trennen. Keine privaten Schlüssel einchecken. Ohne Fingerabdruck wird keine
  `assetlinks.json` erzeugt; eine als live markierte Android-Veröffentlichung bricht den Build dann ab.
* Lokal mit `node website/build.mjs` bauen und mit `node --test website/mobile.test.mjs` prüfen.
  Beim Ausliefern müssen `/.well-known/apple-app-site-association` und `/.well-known/assetlinks.json`
  per HTTPS ohne Umleitung als JSON erreichbar sein. Die Apple-Team-ID und beide App-Kennungen stehen in
  `website/src/content.mjs`. Den HTTPS-Link mit der Kamera auf einem Gerät mit und ohne installierter App
  prüfen. Für die Abnahme ausschließlich synthetische Instanzadressen verwenden und kontrollieren,
  dass sie weder im Request noch im Referrer oder in Zugriffsprotokollen auftauchen.

## Pairing and use (English)

Open **My account → Connect mobile app** on the web. Scan the QR code or enter the instance’s HTTPS address.
Check the address in the app before signing in through your system browser. The QR code is not a credential.
Its fragment stays on your device, but may be in browser history. **Try demo** works without a personal
instance and does not send push notifications.

Start in **Today**. Choose a review or support conversation, claim it and write a reply. Check whether you
are sending a public reply or an internal note. A reply may need approval. Offline results can be stale;
reconnect before sending. Metrics and widgets follow workspace access. The bell opens the inbox even when
push is disabled. To change accounts, sign out first. Revoke a lost device under **My account → Security**
on the web.

Usage analytics are on by default and can be turned off in settings. The developer receives usage events,
not message content, names or the address of your instance. **Help and feedback** sends your chosen messages
and attachments to the developer, not your workspace. Avoid sharing confidential data.

## Versionsabgleich

`GET /api/v1/meta` (ohne Anmeldung) nennt `version`, `apiLevel` (derzeit 2), `capabilities`, `demo` und `push.relay`. Die App
prüft damit vor der Anmeldung, ob sie mit dem Server arbeiten kann; ein zu niedriges `apiLevel` meldet sie als
„Server zu alt“. Fähigkeiten:

| Name | Bedeutung | fehlt, wenn |
|---|---|---|
| `device-sign-in` | Anmeldung mit der App | `METRIOWL_MOBILE_APPS=off` |
| `device-push` | Push an Geräte | Demo-Modus, kein Relay (`METRIOWL_PUSH_RELAY_URL` leer), Apps aus |
| `refresh-signals` | Aktualisierungssignale | wie `device-push` |
| `support-reply-aids`, `support-reply-images`, `support-read-state`, `support-search` | Support über die API | – |
| `home-summary` | `GET /v1/home/summary` | – |
| `review-notes` | interne Notizen und Wiedereröffnen von Reviews (`reviews_review_note_add`, `reviews_review_reopen`) | – |
| `rating-distribution` | Sternverteilung einer App (`insights_rating_distribution_get`) | – |
| `usage-read` | Nutzungszahlen einer App (`usage_app_overview_get`, `usage_app_versions_get`, `usage_app_errors_list`) | – |
| `anomaly-acknowledge` | Auffälligkeit zur Kenntnis nehmen (`intelligence_anomaly_acknowledge`) | – |
| `sales-goal-read` | Zielfortschritt ohne Verwaltungsrecht (`sales_goal_progress_get`) | – |
| `support-message-paging` | Nachrichten seitenweise, neueste zuerst (`support_conversation_messages_list`) | – |
| `support-apps` | Apps mit eingerichtetem Support (`support_apps_list`) | – |

Mit `support-reply-images` enthält die Antwort `supportImages`: `formats` (`image/jpeg`, `image/png`), `maxBytes`
(8 000 000) und `maxImagesPerReply` (5). Die Operationen, aus denen die Apps ihren Client erzeugen, stehen in
`docs/mobile/operations.txt`.

## Anmeldung der Geräte

Die App öffnet im Browser die OAuth-Autorisierung des Servers (Client `metriowl-ios` bzw. `metriowl-android`,
PKCE `S256`, Rücksprung `com.metriowl.app:/oauth/callback`, Ressource `<issuer>/api/v1`, Geräteangaben als
Parameter). Die Person meldet sich wie im Web an und bestätigt das Gerät; bei mehr als 10 Geräten oder
ausgeschaltetem Schalter erklärt die Seite den Grund. Der Code (60 Sekunden, einmalig) wird gegen ein
Zugriffstoken `mo_app_at_…` (1 Stunde) und ein Erneuerungstoken `mo_app_rt_…` getauscht, das bei jeder Nutzung um
90 Tage weitergleitet. Ein Gerät handelt wie seine Person im Web, ohne Verwalten-Berechtigungen; die
Berechtigungsmatrix der API gilt nicht. Die Sitzung endet bei Abmeldung in der App, Entfernen unter Einstellungen →
Sicherheit, neuem Passwort, Rollenwechsel, Entfernen der Person, Ausschalten des Schalters „Mobile Apps“ des
Arbeitsbereichs oder `METRIOWL_MOBILE_APPS=off`. Einzelheiten der Endpunkte: [API.md](API.md#geräte-sitzungen-der-metriowl-apps).

## Push an Geräte

1. Die App holt beim Relay eine Adresse (`POST /v1/addresses`, mit dem Absenderschlüssel aus
   `GET /v1/devices/self` → `push.senderKey`) und meldet sie mit ihrem P-256-Schlüssel und Auth-Geheimnis an
   (`PUT /v1/devices/self/push`). Die Adresse muss unter `METRIOWL_PUSH_RELAY_URL` liegen. Das erste Ziel schaltet
   den persönlichen Push ein. Nutzt das angemeldete Gerät einer anderen Person die Adresse bereits, antwortet die
   Instanz mit `409 conflict`; die App holt dann beim Relay eine neue Adresse.
2. Die Zustellung (alle 15 Sekunden) behandelt Geräte wie Browser: Matrix, Ruhezeiten, Stundenbudget und
   Sammelmeldung gelten gleich. Der Inhalt (JSON mit `v`, `id`, `type`, `class`, `title`, `body`, `url`, `tag`,
   `appId`, `reviewId`, `draftId`, `conversationId`, `sentAt`, höchstens 2800 Bytes) wird nach RFC 8291 für das
   Gerät verschlüsselt und mit VAPID (RFC 8292, Absenderschlüssel des Arbeitsbereichs) an das Relay geschickt.
3. Offen sieht das Relay nur `Urgency` (Handeln `high`, Berichte `low`, sonst `normal`), `TTL` (Handeln 1 Tag, sonst
   1 Stunde) und `Topic` (HMAC des Meldungs-Tags, ohne Rückschluss auf den Typ).
4. 404/410 löscht das Ziel. 429, 5xx und Netzfehler werden bis zu dreimal versucht (nach 1 und 2 Minuten), danach
   steht der Fehler an der Meldung; der Posteingang bleibt vollständig. Beträge aus Verkaufs-Warnungen erhalten nur
   Personen mit Finanzzugriff.

## Aktualisierungssignale

Damit Widgets und die Übersicht der App frisch bleiben, schickt der Server inhaltslose Signale an eine zweite
Adresse des Geräts (`signalEndpoint`) für die abonnierten Themen (`signalTopics`):

| Thema | ausgelöst durch |
|---|---|
| `reviews` | neue oder geänderte Store-Reviews (je App und Abruf), Statuswechsel |
| `rating` | neue Store-Reviews (die Bewertung des Tages ändert sich) |
| `approvals` | ein Entwurf beginnt oder beendet das Warten auf Freigabe |
| `support` | Nachricht einer App-Nutzerin oder eines App-Nutzers, Statuswechsel |
| `sales` | Verkaufsimport mit neuen oder korrigierten Berichten; nur Personen mit Finanzzugriff |

Signale erreichen nur Personen mit Zugriff auf die App. Ein Gerät erhält höchstens ein Signal in 15 Minuten;
Änderungen in dieser Zeit führen zu genau einem weiteren Signal danach. Signale sind keine Meldungen: kein
Posteingang, kein Budget, unabhängig von Ruhezeiten und Hauptschalter. Im Demo-Modus und ohne Relay gibt es keine
Signale (`refresh-signals` fehlt dann in `meta`).

Grenzen bei Apple: Hintergrund- und Widget-Pushes (`apns-push-type` `background` bzw. `widgets`) stellt iOS nach
eigenem Ermessen zu, gedrosselt bei wenig Akku, im Stromsparmodus oder wenn die App lange nicht geöffnet wurde. Ein
Signal ist deshalb ein Hinweis, kein Versprechen; die App lädt beim Öffnen ohnehin neu. Code:
`MetriOwl.Notifications.Signals`, `MetriOwl.Notifications.DevicePush`, `MetriOwl.Reviews.SignalNotifier`.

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
(Grenze je Herkunft), `503 not_configured` (kein Adress-Schlüssel). `invalid_token` gilt auch für ein Token, das so
lang ist, dass die Adresse (`url`) über 2048 Bytes käme: längere Push-Ziele speichert keine Instanz.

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

### Betrieb von push.metriowl.com

Das Relay der offiziellen Apps läuft als eigener Coolify-Dienst `metriowl-push` neben `metriowl-app` und
`metriowl-demo`: dasselbe Repository und Dockerfile (`main`), Port 3100, Health-Check `/health`, kein Volume, keine
Datenbank. `push.metriowl.com` ist ein A-Eintrag ohne Cloudflare-Proxy; das Zertifikat holt der Reverse Proxy von
Coolify (Let's Encrypt). Gesetzt sind `METRIOWL_ROLE`, `METRIOWL_RELAY_ADDRESS_KEYS` und `METRIOWL_RELAY_PUBLIC_URL`,
alle nur zur Laufzeit (in Coolify nicht als Build-Variable, sonst landen Schlüssel in Build-Logs). Seit dem
15.12.2026 sind auch die Zugangsdaten für Apple (APNs-Schlüssel, Key-ID, Team-ID) und Google (Service-Konto des
Firebase-Projekts `metriowl-push`) gesetzt; `/health` meldet beide Plattformen mit `true`. Geprüft wurde das mit
signierten Meldungen an erfundene Geräte-Tokens: Apple (Produktion und Sandbox) und Google nahmen den Absender an und
wiesen nur das Gerät ab (`410 gone`); mit falschen Zugangsdaten käme `502 provider_error`. Beim Wechsel der
Zugangsdaten die Variablen aus der Tabelle unten (ebenfalls nur zur Laufzeit) ersetzen, den Dienst neu starten, das
Ende des Neustarts in Coolify abwarten (bis dahin antwortet der alte Container) und prüfen, dass `/health` die
Plattform mit `true` meldet. Ausgerollt wird
wie bei den Instanzen von Hand; das Relay muss nicht im Gleichschritt mit den Instanzen aktualisiert werden.

**Überwachung.** Der Workflow `.github/workflows/push-relay-health.yml` ruft alle 10 Minuten
`https://push.metriowl.com/health` ab (drei Versuche) und schlägt fehl, wenn die Antwort nicht `status: ok` enthält;
GitHub meldet fehlgeschlagene geplante Läufe per E-Mail. Testalarm: den Workflow von Hand mit `simulate_failure`
starten (`gh workflow run push-relay-health.yml -f simulate_failure=true`), der Lauf schlägt dann absichtlich fehl.
GitHub setzt geplante Läufe in öffentlichen Repositories nach 60 Tagen ohne Aktivität aus; dann den Workflow in
„Actions“ wieder aktivieren.

**Ausfall.** Ohne Relay bleiben Meldungen im Posteingang und im Web vollständig; nur der Push an Geräte fällt aus. Die
Instanzen wiederholen 429 und 5xx begrenzt und geben die Meldung danach auf, Abos werden dabei nicht gelöscht (das
geschieht nur bei 404/410). Vorgehen: Status und Logs von `metriowl-push` in Coolify ansehen (eine Zeile je Anfrage,
ohne Inhalte und Tokens), Dienst neu starten, bei einem kaputten Build die letzte funktionierende Version neu
ausrollen. Meldet `/health` eine Plattform plötzlich mit `false`, fehlen deren Variablen; antwortet das Relay mit
`502 provider_error`, haben Apple oder Google die Zugangsdaten abgelehnt (abgelaufen, widerrufen).

**Umzug.** Auf einen neuen Host ziehen der Dienst und **dieselben** Werte von `METRIOWL_RELAY_ADDRESS_KEYS` und
`METRIOWL_RELAY_PUBLIC_URL` mit; dann bleiben alle ausgestellten Adressen gültig. Erst den neuen Dienst starten und
mit `curl --resolve push.metriowl.com:443:<neue IP> https://push.metriowl.com/health` prüfen, dann den DNS-Eintrag
umstellen und den alten Dienst stoppen, wenn keine Anfragen mehr ankommen. Gehen die Adress-Schlüssel verloren,
antworten alle alten Adressen mit `404`; die Instanzen löschen die Abos und die Apps holen beim nächsten Start neue
Adressen. Das ist verlustfrei, aber bis dahin bekommen die Geräte keinen Push. Ein anderer Hostname
(`METRIOWL_RELAY_PUBLIC_URL`) macht ebenfalls alle Adressen ungültig und braucht zusätzlich neue App-Builds sowie
`METRIOWL_PUSH_RELAY_URL` in den Instanzen.

**Schlüsselwechsel.** Wie oben beschrieben; die Schlüssel stehen nur in Coolify und werden nie in Repository, Tickets
oder Logs kopiert. Ein neuer Schlüssel entsteht mit `printf 'k2:%s\n' "$(openssl rand -base64 32)"`. Der APNs-Schlüssel
und das Service-Konto von Firebase werden bei Apple bzw. Google erneuert und dann in den Variablen ersetzt; ein
Neustart genügt.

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
