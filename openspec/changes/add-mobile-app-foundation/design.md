# Design

## Context

Motivation und Umfang stehen in `proposal.md`. Für den Entwurf zählt, was heute im Code vorhanden ist:

- **OAuth-Server** (`MetriOwl.Auth.OAuth`, serverweite Tabellen `oauth_*` in der Domäne `MetriOwl.Control`):
  Autorisierungscode mit PKCE (S256), nur öffentliche Clients, Zugriffstoken 1 Stunde, rotierendes Erneuerungstoken
  (30 Tage ohne Nutzung, höchstens 180 Tage). Tokens sind an `/api/mcp` gebunden, Rücksprünge nur auf https-Hosts der
  Erlaubnisliste oder auf localhost. Jede Verwendung prüft Mandant, Schalter, Benutzer und Kontoversion (neues
  Passwort, neue Rolle oder neue 2FA beenden die Verbindung). Die Zustimmungsseite verlangt eine Anmeldung, die
  höchstens 10 Minuten alt ist.
- **REST-API** (`MetriOwl.Public.Executor`): authentifiziert über `MetriOwl.Public.Contracts.api_authenticator/0` nur
  API-Tokens (`mo_…` plus `X-MetriOwl-Tenant`). Der Actor ist `%Actor{kind: :api_token}`; `Actor.permitted?/2` prüft
  die wirksamen Berechtigungen, `credential_confirmed?` gibt `manage` frei.
- **Web-Push** (`MetriOwl.Notifications.WebPush`): verschlüsselt nach RFC 8291 (`aes128gcm`), signiert nach RFC 8292
  (VAPID-Schlüssel pro Mandant), Abos in `push_subscriptions` (Mandantenschema). Der Kanal `push` hat Matrix,
  Ruhezeiten, Stundenbudget (6) und drei Dringlichkeitsklassen (`Preferences.class/1`).
- **Versand an Apple und Google** gibt es bereits im Bereich `support` (`Support.Push.APNs`, `Support.Push.FCM`,
  HTTP/2 über `ExternalHTTP`), dort mit Zugangsdaten des Kunden pro App.
- **Support-Antworthilfen** existieren als Schnittstelle (`Support.ReplyHelpers.templates/2`, `draft/3`,
  `translate/4`, `Support.Team.reply/4` mit Uploads), sind aber nicht als API-Operationen registriert. Einen
  Lesestand je Teammitglied gibt es nicht (`user_read_at` ist der Lesestand des App-Nutzers).
- **Umsatz** kommt tageweise: `Sales.Sync.run_tenant/2` läuft alle 30 Minuten und zählt importierte und korrigierte
  Berichte.

Feststehende Entscheidungen aus der Erkundung: Geräte handeln wie die Person im Web ohne Verwalten; eigener Schalter
pro Arbeitsbereich, standardmäßig an; Ende nach 90 Tagen ohne Nutzung; Push über ein eigenes Relay, das als eigener
Dienst auf dem Server des Betreibers läuft und den vorhandenen Elixir-Versand wiederverwendet; Signale für alle
Widgets, höchstens eines je Gerät in 15 Minuten.

## Goals / Non-Goals

**Goals:**

- Die Geräte-Anmeldung verwendet den geprüften OAuth-Code wieder, statt einen zweiten Anmeldeweg zu bauen.
- Bestehende API-Tokens, KI-Verbindungen und Browser-Abos verhalten sich unverändert.
- Das Relay kommt ohne Datenbank aus und kann Inhalte technisch nicht lesen.
- Jede neue Fähigkeit ist über den Versionsabgleich erkennbar, damit ältere Instanzen sauber abgelehnt werden.
- Alle Migrationen sind additiv; ein Rückbau braucht keine Datenänderung.

**Non-Goals:**

- Keine dauerhafte Live-Verbindung für API-Clients. Die App aktualisiert bei Push, beim Öffnen und auf Wunsch.
- Keine Prüfung, ob eine Anfrage von einer unveränderten Store-App stammt (App Attest, Play Integrity).
- Kein zweiter Relay-Standort und keine Lastverteilung.
- Keine Geräte-Sperre pro Benutzer; der Schalter gilt für den ganzen Arbeitsbereich.

## Decisions

### 1. Geräte-Sitzung als eigene Art von OAuth-Grant

`oauth_grants` erhält eine Spalte `kind` (`mcp`, Standard, oder `device`). Ein Geräte-Grant ist an die Ressource
`<issuer>/api/v1` gebunden, seine Tokens tragen eigene Präfixe (`mo_app_at_…`, `mo_app_rt_…`). Autorisierung,
Code-Tausch, Erneuerung mit Rotation und Widerruf laufen über die vorhandenen Endpunkte (`/oauth/authorize`,
`/api/oauth/token`, `/api/oauth/revoke`).

- Warum: PKCE, Einmal-Codes, Rotation mit Erkennung wiederverwendeter Tokens, Kontoversion und Drosselung sind
  vorhanden und getestet. Passkey, 2FA und SSO funktionieren, weil die Anmeldung im Browser stattfindet.
- Verworfen: Passwort-Anmeldung per API in der App (kein Passkey, kein SSO, eigene 2FA-Logik, Passwort in der App);
  API-Token von Hand eintragen (nur Admins können Tokens anlegen, schlechte Bedienung); Web-Sitzungscookie in der App
  (an Browser und CSRF-Regeln gebunden).

### 2. Nur fest hinterlegte App-Clients, Rücksprung über ein privates URI-Schema

Geräte-Grants gibt es nur für Clients aus einer festen Liste in `MetriOwl.Auth.OAuth.Config` (`metriowl-ios`,
`metriowl-android`, jeweils mit genau einer Rücksprungadresse). Dynamisch registrierte Clients und Clients mit
Metadaten-Dokument können die Ressource `/api/v1` nie anfordern. Die Rücksprungadresse ist ein privates Schema in
umgekehrter Domain-Schreibweise (`com.metriowl.app:/oauth/callback`, RFC 8252 Abschnitt 7.1). Die Liste ist über die
Laufzeitkonfiguration erweiterbar, damit jemand mit selbst gebauter App und eigenem Relay arbeiten kann.

- Warum: Der Code ist ohne den PKCE-Verifier wertlos, also schützt PKCE auch dann, wenn eine fremde App das Schema
  beansprucht. Die Anmeldung hängt nicht an der Erreichbarkeit von metriowl.com.
- Verworfen: https-Rücksprung über `metriowl.com` (Universal Links, App Links). Er wäre gegen Schema-Übernahme
  robuster, macht aber jede Anmeldung von der Website und ihren Zuordnungsdateien abhängig, und der Code liefe über die
  Website, wenn die App nicht installiert ist.

### 3. Bestätigungsseite ohne Auswahl von Berechtigungen

`MetriOwlWeb.AuthLive.OAuthConsent` bekommt eine Variante für Geräte: Sie zeigt Gerätename, Plattform und App-Version
aus der Anfrage (als Text, längenbegrenzt, nie als Markup) und die Warnung, nur zu bestätigen, wenn man die Anmeldung
gerade selbst gestartet hat. Sie verlangt wie bisher eine höchstens 10 Minuten alte Anmeldung und bietet „Anmelden“
und „Ablehnen“. Ist der Schalter des Arbeitsbereichs aus, zeigt sie stattdessen den Hinweis an den Admin.

### 4. Rechte: Actor wie ein API-Token, Berechtigungen aus der Rolle, nie `manage`

Die Prüfung eines Geräte-Tokens liefert `%Actor{kind: :api_token, token_id: <Geräte-ID>, label: "app:<Geräte-ID>",
credential_confirmed?: false}`. Die `scopes` sind bei jedem Aufruf alle Berechtigungen des Katalogs, deren Stufe nicht
`manage` ist und deren Mindestrolle die Rolle erfüllt; `sales:financial` nur mit Finanzzugriff. Die Matrix wird nicht
gelesen. `GET /v1/permissions/me` nennt für `manage`-Berechtigungen den neuen Grund `device_session`.

- Warum `:api_token` statt `:user`: `Actor.permitted?/2` gibt einem `:user` alles frei, auch `manage` und Abläufe mit
  Step-up. Mit `:api_token` greifen Executor, Policies, Finanzprüfung und Protokoll unverändert.
- Folge: In der App kann auch ein Admin keine Reviews anderen zuweisen (`reviews:manage`), keine Installation sperren
  und keine Ankündigungen verwalten (`support:manage`). Das ist gewollt und steht in der App als Verweis aufs Web.

### 5. REST-Anmeldung mit zweiter Token-Art

Der API-Authenticator entscheidet am Präfix. Ein Geräte-Token braucht keinen Mandanten-Header, weil der Grant den
Mandanten festlegt; ein mitgesendeter Header, der nicht passt, führt zu 401. Der MCP-Endpunkt lehnt Geräte-Tokens ab,
die REST-API weiterhin MCP-Tokens (Bindung an die Ressource). Die Grenzwerte pro Zugang (120 Aufrufe, davon 60
schreibend, je Minute) gelten pro Gerät.

### 6. Lebensdauer und Ende

Zugriffstoken 1 Stunde. Das Erneuerungstoken gleitet 90 Tage (`refresh_idle_days` pro Grant-Art), eine absolute
Grenze gibt es für Geräte nicht (`absolute_expires_at` bleibt leer). Die vorhandene Prüfung bei jeder Verwendung
beendet den Grant bei deaktiviertem Mandanten oder Benutzer, ausgeschaltetem Schalter und geänderter Kontoversion.
Abmelden in der App widerruft den Grant (`POST /api/oauth/revoke` oder `DELETE /v1/devices/self`). Jedes Ende löscht
das Push-Abo des Geräts.

### 7. Schalter und Geräteliste

- `oauth_tenant_settings` erhält `mobile_enabled` (boolean, Standard `true`; eine fehlende Zeile gilt als an).
  Ausschalten widerruft alle Geräte-Grants des Mandanten; Einschalten verlangt Step-up. Ort: Einstellungen →
  Sicherheit, Abschnitt „Mobile Apps“. Audit `mobile_apps.updated`.
- Neue serverweite Resource `MetriOwl.Auth.OAuth.Device` (`oauth_devices`): `grant_id` (eindeutig, löscht mit),
  `tenant_id`, `user_id`, `name` (höchstens 120 Zeichen), `platform` (`ios`, `android`), `model`, `app_version`,
  `os_version`, `locale`, `created_at`. „Zuletzt verwendet“ kommt vom Grant.
- `MetriOwlWeb.SecurityLive.Index` zeigt „Angemeldete Geräte“ (eigene, mit Entfernen). Admins sehen im Abschnitt
  „Mobile Apps“ alle Geräte des Arbeitsbereichs. Audit `device.signed_in`, `device.signed_out`, `device.removed`.
- API: `GET`/`PATCH`/`DELETE /v1/devices/self` für das Gerät selbst (ohne zusätzliche Berechtigung, analog zu
  `DELETE /v1/tokens/self`); `GET /v1/devices` und `DELETE /v1/devices/:id` mit `security:manage` für API-Tokens und
  KI-Verbindungen.
- Serverweiter Notschalter `METRIOWL_MOBILE_APPS=off`: keine neuen Geräte-Grants, bestehende werden abgelehnt, die
  Fähigkeit verschwindet aus dem Versionsabgleich.

### 8. Versionsabgleich über `GET /api/v1/meta`

Öffentlich, ohne Zugang, 5 Minuten cachebar. Antwort: `{data: {service: "metriowl", version, apiLevel, capabilities,
demo, push: {relay}}}`. `apiLevel` ist eine ganze Zahl (beginnt mit 1) und steigt, wenn Fähigkeiten dazukommen, auf
die Apps bauen. `capabilities` ist eine Liste fester Namen: `device-sign-in`, `device-push`, `refresh-signals`,
`support-reply-aids`, `support-reply-images`, `support-read-state`, `support-search`, `home-summary`. Die Antwort
enthält nichts über Mandanten, Benutzer oder Einstellungen einzelner Arbeitsbereiche.

- Verworfen: `openapi.json` auswerten. Das Dokument beschreibt 399 Operationen und ist für einen Abgleich beim
  Verbinden zu groß; ein fehlender Endpunkt sagt außerdem nichts über Verhalten.

### 9. Geräte-Push als weiteres Abo im Kanal `push`

- `push_subscriptions` erhält `kind` (`web`, Standard, oder `device`), `device_id`, `platform`, `signal_endpoint`,
  `signal_topics`, `signal_pending`, `signal_sent_at`. Pro Gerät gilt höchstens ein Abo; ein neues ersetzt das alte.
- Der Kanal bleibt `push`: Hauptschalter, Matrix, stumme Apps, Ruhezeiten und Stundenbudget gelten für Browser und
  Geräte gemeinsam. `push_status` einer Meldung ist „gesendet“, sobald ein Abo sie angenommen hat (wie heute).
- Verschlüsselung und Signatur kommen aus `WebPush` (RFC 8291 und 8292). Signiert wird mit einem eigenen
  Schlüsselpaar pro Mandant, das beim ersten Geräte-Abo automatisch entsteht und mit dem Mandantenschlüssel
  verschlüsselt gespeichert wird. Es ist bewusst nicht das VAPID-Paar des Web-Push: Dessen Rotation löscht alle
  Browser-Abos und soll keine Geräte treffen, und Geräte-Push soll ohne Einrichtung durch den Admin funktionieren.
- Das Ziel eines Geräte-Abos muss unter der konfigurierten Relay-Adresse liegen (`METRIOWL_PUSH_RELAY_URL`, Standard
  `https://push.metriowl.com`). Der Versand läuft über `ExternalHTTP.vendor_request/3` mit dem Relay-Host als festem
  Ziel.
- Klartext vor der Verschlüsselung: `{v, id, type, class, title, body, url, tag, appId, reviewId, draftId,
  conversationId, sentAt}`, höchstens 2800 Bytes (der Text wird gekürzt), damit das Paket bei Apple und Google in
  4 KB passt. Die Kennungen erlauben der App Sprungziel und Aktionen ohne weiteren Abruf.
- Köpfe: `Urgency` aus der Klasse (`action` → `high`, `info` → `normal`, `report` → `low`), `Topic` aus dem
  vorhandenen Push-Tag (ersetzt ältere Hinweise gleicher Art), `TTL` 3600, bei `action` 86400.
- Anmelden: `PUT /v1/devices/self/push` mit `{endpoint, p256dh, auth, signalEndpoint, signalTopics}`,
  `DELETE /v1/devices/self/push`. Das erste Abo schaltet wie im Browser den persönlichen Hauptschalter für Push ein.
  `GET /v1/devices/self` liefert den öffentlichen Absenderschlüssel, den die App beim Relay angibt.
- Fehler: 404 oder 410 des Relays löscht das Abo; 429 und 5xx werden im nächsten Lauf erneut versucht (begrenzt wie
  bisher); die Meldung bleibt im Posteingang. Im Demo-Modus wird nichts versendet (vorhandene Sperre).

### 10. Aktualisierungssignale

- Neue Schnittstelle `MetriOwl.Notifications.Signals.touch(tenant_id, topic, opts)` mit den Themen `sales`,
  `reviews`, `approvals`, `support`, `rating`. Sie markiert die passenden Geräte-Abos als fällig
  (`signal_pending`), mehr nicht.
- Aufrufer: `Sales.Sync` nach einem Lauf mit importierten oder korrigierten Berichten; `reviews` bei neuen Reviews,
  Statuswechseln und Freigaben; `support` bei neuer Nutzer-Nachricht und Statuswechsel; die tägliche Auswertung der
  Bewertung. Es sind einzelne Aufrufe der Schnittstelle, keine neuen Abhängigkeiten zwischen den Bereichen.
- Empfänger: Geräte von Benutzern mit Zugriff auf die betroffene App, die das Thema abonniert haben; `sales` nur bei
  Finanzzugriff.
- Versand im vorhandenen 15-Sekunden-Takt der Zustellung: fällige Abos, deren letztes Signal mindestens 15 Minuten
  zurückliegt, bekommen genau eine Anfrage ohne Inhalt an `signal_endpoint`. Mehrere Änderungen im Fenster ergeben
  ein Signal.
- Signale sind keine Meldungen: kein Eintrag in `notifications`, kein Stundenbudget, keine Ruhezeiten, keine Matrix.

### 11. Relay als Betriebsart desselben Images

`METRIOWL_ROLE=push_relay` startet in `MetriOwl.Application` einen kleinen Baum: HTTP-Client, Zähler für Grenzwerte
(Hammer, ETS) und den Endpoint mit einem eigenen Router. `Repo`, Oban, Telegram und der Scheduler starten nicht, das
Startskript überspringt die Migration. Code in `lib/metriowl/push_relay/` und
`lib/metriowl_web/controllers/push_relay/`; der Bereich `push_relay` kommt in die Liste in `AGENTS.md`.

- Warum: Der Betreiber hat sich für einen eigenen Dienst entschieden, der den vorhandenen Versand wiederverwendet.
  Ein Image, eine Pipeline, und der Relay-Code ist öffentlich einsehbar. Verworfen: Cloudflare Worker (höhere
  Verfügbarkeit, aber neue Codebasis in einer zweiten Sprache); eigenes Mix-Projekt (doppelter Versandcode).
- Der Transport zu Apple und Google wandert aus `Support.Push.APNs`/`FCM` in ein Fundament-Modul
  (`MetriOwl.PushGateway`), das Zugangsdaten und Nachricht entgegennimmt. `support` ruft es mit den Zugangsdaten des
  Kunden auf (Verhalten unverändert, bestehende Tests sichern das), das Relay mit denen des Betreibers. Neu sind der
  Push-Typ `widgets` und ein frei gebautes `aps`-Objekt.
- Endpunkte:
  - `POST /v1/addresses` `{platform, kind, token, environment, app, senderKey}` → `{address}`. `kind` ist `alert`
    oder `signal`. Geprüft werden: App-Kennung auf der Erlaubnisliste, Form des Tokens, gültiger P-256-Schlüssel.
  - `POST /v1/push/<address>`: Web-Push-Anfrage mit `Authorization: vapid …`, `Content-Encoding: aes128gcm`, `TTL`,
    `Urgency`, `Topic`; Inhalt höchstens 3072 Bytes bei `alert`, leer bei `signal`.
  - `GET /health`.
- Adresse ohne Datenbank: `v1.<Schlüsselkennung>.<base64url(AES-256-GCM(…))>` enthält Plattform, Art, Token,
  Umgebung, App-Kennung und den Absenderschlüssel. Nur das Relay kann sie lesen. Mehrere Schlüssel sind gleichzeitig
  gültig, damit der Adress-Schlüssel gewechselt werden kann.
- Annahme: Adresse entschlüsseln, Signatur gegen den gebundenen Absenderschlüssel prüfen (`aud` = Adresse des Relays,
  Ablauf höchstens 24 Stunden), Grenzwerte prüfen, weiterreichen.
- Weitergabe an Apple, `alert`: `apns-push-type: alert`, `aps` mit `mutable-content`, einem neutralen Ersatztext als
  `loc-key` (die App zeigt ihn, falls sie nicht entschlüsseln kann) und `interruption-level` aus `Urgency`
  (`high` → `time-sensitive`, `normal` → `active`, `low` → `passive`); der verschlüsselte Inhalt als eigenes Feld.
  `signal`: `apns-push-type: widgets`, Thema `<bundle>.push-type.widgets`, `aps: {content-changed: true}`.
- Weitergabe an Google: Datennachricht mit dem verschlüsselten Inhalt; Priorität `high` nur bei `Urgency: high`,
  `collapse_key` aus `Topic`; `signal` als Datennachricht ohne Inhalt mit normaler Priorität.
- Antworten: 201 angenommen, 400 fehlerhaft, 403 falscher Absender, 404 unlesbare Adresse, 410 Token beim Anbieter
  abgemeldet, 413 zu groß, 429 mit `Retry-After`, 502/503 Anbieter gestört.
- Geheimnisse nur als Umgebungsvariablen des Dienstes: Adress-Schlüssel, APNs-Schlüssel (`.p8`, Key-ID, Team-ID),
  Service-Account für FCM, Liste erlaubter App-Kennungen. Logs enthalten Zähler und Statuscodes, nie Tokens,
  Adressen oder Inhalte.

### 12. Support über die API

Neue Operationen in `lib/metriowl/support/api_operations.ex`, die dieselben Schnittstellen wie das Web aufrufen:

| Operation | Pfad | Berechtigung |
|---|---|---|
| `support_templates_list` | `GET /v1/support/templates?app_id=` | `support:read` |
| `support_draft_create` | `POST /v1/support/conversations/:id/draft` | `support:write` |
| `support_translate` | `POST /v1/support/conversations/:id/translate` | `support:write` |
| `support_attachment_upload` | `POST /v1/support/attachments` (nur REST) | `support:write` |
| `support_conversation_read` | `PUT /v1/support/conversations/:id/read` | `support:read` |

- `support_reply_send` nimmt zusätzlich `attachmentIds`. Ein Upload ist ein einzelnes Bild, wird wie im Web über
  `Support.Images` bereinigt, unterliegt denselben Größen- und Mengengrenzen und verfällt nach einer Stunde, wenn
  keine Antwort ihn verwendet (Aufräumen im Wartungsjob).
- KI-Entwurf und Übersetzung folgen Datenschutz und Budget des Arbeitsbereichs und liefern nur Text zurück; gesendet
  wird erst mit `support_reply_send`.
- Lesestand: neue Resource `Support.ConversationRead` (Mandantenschema, `conversation_id`, `user_id`, `read_at`,
  eindeutig pro Paar). Ungelesen ist eine Konversation, wenn die letzte Nachricht des Nutzers neuer ist als
  `read_at` oder kein Eintrag existiert. Das Web setzt den Stand beim Öffnen und markiert ungelesene Zeilen; Liste und
  Zähler der API tragen `unread`.
- Suche und Filter: `support_conversations_list` nimmt zusätzlich `q` (Text, mindestens 2 Zeichen) und
  `assigned=me`. Die Textsuche arbeitet wie die Suche der Review-Arbeitsliste ohne Schemaänderung (Vergleich ohne
  Beachtung der Groß- und Kleinschreibung) über Nachrichten und interne Notizen, begrenzt auf die Konversationen,
  die die Person ohnehin sehen darf; verborgene Inhalte gesperrter Installationen bleiben ausgeschlossen. Beide
  Filter liegen in `Support.Inbox`, sodass der Posteingang im Web sie später ohne neue Logik nutzen kann; die
  Oberfläche im Web ändert sich mit diesem Change nicht.
- Verworfen: Volltextindex oder Trigramm-Index. Die Menge der Support-Nachrichten je Arbeitsbereich ist klein
  gegenüber Reviews, und ein Index lässt sich später ergänzen, ohne dass sich das Verhalten ändert.

### 13. Kompakte Übersicht `GET /v1/home/summary`

Ein Aufruf liefert, was Startseite und Widgets brauchen, optional gefiltert mit `app_id`:

| Block | Inhalt | Voraussetzung |
|---|---|---|
| `reviews` | offen gesamt, mir zugewiesen, heute fällig; `top` mit bis zu drei Einträgen in der Reihenfolge der Arbeitsliste | `reviews:read` |
| `approvals` | wartende Freigaben; `top` mit den bis zu drei ältesten | `reviews:publish` |
| `support` | offen, ungelesen für mich; `top` mit den bis zu drei jüngsten ungelesenen | `support:read` |
| `rating` | Schnitt der letzten 30 Tage, Veränderung, Antwortquote der letzten 30 Tage, Verlauf von 14 Tagen | `reviews:read` |
| `sales` | Stückzahlen des letzten Tages mit Verlauf von 14 Tagen; Umsatz, Veränderung, Zielfortschritt und Verlauf der Beträge | `sales:read`; Beträge nur mit Finanzzugriff |

- Ein Eintrag in `top` trägt Art, Kennung, App, eine kurze Vorschau des Textes und den Zeitpunkt; bei Reviews
  zusätzlich die Sterne. Damit zeichnen „Heute“ und die Widgets ihre Listen ohne weiteren Aufruf.
- Ohne Finanzzugriff enthält `sales` nur Stückzahlen, und `amountsWithheld` ist `true`. Das entspricht der
  Verkaufsübersicht der API, die ohne Finanzberechtigung ebenfalls Stückzahlen ohne Beträge liefert.
- Die Antwortquote stammt aus der vorhandenen Auswertung (`Intelligence.Analytics`), die Verläufe aus den
  vorhandenen Diagrammfunktionen; die Operation setzt nur zusammen.
- `ETag` mit `If-None-Match`, damit ein unveränderter Stand kaum Daten überträgt; dazu `generatedAt`.

## Risks / Trade-offs

- [Das Relay ist ein einzelner Dienst auf einem Server; fällt er aus, bekommt keine Instanz Push] → Instanzen
  behandeln den Ausfall als vorübergehend, Meldungen bleiben im Posteingang, Widgets folgen ihrem Zeitplan. Die
  Adresse kommt aus der Konfiguration der Instanz und aus dem Versionsabgleich, ein Umzug braucht nur DNS.
  Überwachung über `/health`.
- [Apple stellt Widget-Signale nach eigenem Ermessen zu; es gibt Berichte über nicht neu geladene Widgets] → Signale
  sind eine Ergänzung. Der regelmäßige Zeitplan der Widgets bleibt (Change `add-mobile-apps`), und der Weg wird früh
  auf echten Geräten geprüft.
- [Ein fremdes Programm beansprucht das private URI-Schema] → PKCE, Einmal-Code mit 60 Sekunden, Bestätigungsseite
  mit Gerätename.
- [Geräte-Sitzungen umgehen die Matrix; Admins, die die API eingeschränkt haben, rechnen nicht damit] → eigener
  Schalter, Hinweis in den Einstellungen und in `docs/MOBILE.md`, jede Anmeldung im Protokoll, nie `manage`.
- [Das Relay sieht Metadaten: Geräte-Token, Zeitpunkt, Größe, Dringlichkeit, Adresse der Instanz] → in der
  Datenschutzerklärung der App und in `docs/MOBILE.md` benennen; keine Logs mit Tokens oder Adressen.
- [Kann die App nicht entschlüsseln, zeigt sie nur den Ersatztext] → der Posteingang ist vollständig; die App meldet
  ihr Abo neu an, wenn der Schlüssel fehlt.
- [Jeder kann für ein Token, das er kennt, eine Adresse erzeugen] → eine Adresse nützt nur dem Besitzer des gebundenen
  Absenderschlüssels; dazu Grenzwerte je Adresse und je Herkunft und die Erlaubnisliste der App-Kennungen.
- [Der Umbau des Versands an Apple und Google berührt den Bereich `support`] → reine Verschiebung des Transports, die
  bestehenden Tests von `support` müssen unverändert bestehen.
- [Die Betriebsart Relay ändert `application.ex` und das Startskript] → Standard bleibt die heutige Betriebsart; ein
  Test startet beide Bäume.

## Migration Plan

1. Server ausliefern. Alle Migrationen sind additiv (`oauth_grants.kind`, `oauth_tenant_settings.mobile_enabled`,
   `oauth_devices`, neue Spalten in `push_subscriptions`, `support_conversation_reads`). Bestehende Tokens,
   Verbindungen und Browser-Abos bleiben gültig. Der Schalter ist an.
2. Relay unter `push.metriowl.com` als weiteren Dienst auf Coolify starten (gleiches Image,
   `METRIOWL_ROLE=push_relay`), DNS setzen, `/health` überwachen. Ohne Zugangsdaten einer Plattform antwortet es für
   diese Plattform mit 503; die Zugangsdaten kommen mit `add-mobile-apps`.
3. Rückbau: `METRIOWL_MOBILE_APPS=off` beendet alle Geräte-Sitzungen und entfernt die Fähigkeit aus dem
   Versionsabgleich, ohne Daten zu löschen. Das Relay kann unabhängig gestoppt werden.

## Open Questions

- Sollen Nachrichten in Konversationen, die mir zugewiesen sind, als „Handeln“ statt als „Hinweis“ zugestellt
  werden? Das ist eine eigene Änderung an den Benachrichtigungen und ändert hier nichts.
- Braucht das Relay später eine Prüfung der App-Echtheit (App Attest, Play Integrity) und einen zweiten Standort?
- Soll ein Admin die Geräte-Anmeldung einzelner Benutzer sperren können?
