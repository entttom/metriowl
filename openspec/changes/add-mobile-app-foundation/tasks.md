# Tasks

Prüfbefehl für alle Gruppen (aus AGENTS.md):
`mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`

Neue Texte stehen in jeder Gruppe in Deutsch und Englisch (Gettext der Bereichsdomäne bzw. `UserError`), neue Seiten
werden in beiden Themes und Sprachen geprüft. Geheimnisse (Tokens, Schlüssel, Adressen) erscheinen in keinem Log,
Audit-Detail oder Fehlertext; das prüft jeweils ein Test der Gruppe.

## 1. Versionsabgleich

- [x] 1.1 Modul `MetriOwl.Public.Meta` mit `api_level/0` (Start 1) und `capabilities/0` (feste Namen aus design.md Abschnitt 8, abhängig von `METRIOWL_MOBILE_APPS`, Demo-Modus und Relay-Adresse); Unit-Tests für normale Instanz, Demo-Modus und serverweit abgeschaltete Geräte-Anmeldung
- [x] 1.2 `GET /api/v1/meta` als öffentlicher Controller in `routes/public.ex` (ohne Zugang, `Cache-Control: public, max-age=300`, Grenzwert je Herkunft); Controller-Tests für alle Szenarien der Spec `mobile/server-compatibility`, darunter dass die Antwort bei ausgeschaltetem Schalter eines Mandanten gleich bleibt
- [x] 1.3 Endpunkt in der OpenAPI-Beschreibung als Operation ohne Anmeldung führen und in `docs/API.md` beschreiben; prüfen mit dem bestehenden OpenAPI-Test und einem Test, dass `meta` ohne Token 200 liefert

## 2. Geräte-Sitzung im OAuth-Server

- [x] 2.1 Migration und Resource: `oauth_grants.kind` (`mcp` Standard, `device`), `oauth_tenant_settings.mobile_enabled` (Standard `true`), neue Resource `MetriOwl.Auth.OAuth.Device` (`oauth_devices`) mit Policies (eigene Geräte lesen, Admin die des Mandanten, Schreiben nur System-Actor); prüfen mit `mix ash.codegen --check` und Policy-Tests über Kreuz mit `TestTenants.a/0` und `b/0`
- [x] 2.2 Feste App-Clients in `MetriOwl.Auth.OAuth.Config` (`metriowl-ios`, `metriowl-android`, je eine Rücksprungadresse mit privatem Schema, über `config/runtime.exs` erweiterbar) und Prüfung in `OAuth.Clients`, dass nur diese Clients die Ressource `/api/v1` anfordern dürfen; Tests für „Nur hinterlegte Apps“ (dynamischer Client abgelehnt, fremde Rücksprungadresse ohne Weiterleitung)
- [x] 2.3 Autorisierungsanfrage für Geräte: Pflicht für PKCE S256, Geräteangaben (Name, Plattform, Modell, App- und OS-Version, Sprache) längenbegrenzt übernehmen, Höchstzahl von 10 Geräten je Person; Tests für „Anmeldung über den Browser“ und „Mehrere Geräte“
- [x] 2.4 Token-Art für Geräte in `OAuth.Secrets` (`mo_app_at_…`, `mo_app_rt_…`), Code-Tausch legt Grant (`kind: device`) und `Device` an, Erneuerung gleitet 90 Tage ohne absolute Grenze, Wiederverwendung eines alten Erneuerungstokens beendet die Sitzung; Tests für „Lebensdauer“ mit festem Zeitpunkt statt Kalender
- [x] 2.5 `OAuth.verify_device_token/2`: prüft Ressource, Schalter des Mandanten, serverweiten Notschalter, Benutzer und Kontoversion und liefert den Actor nach design.md Abschnitt 4 (`kind: :api_token`, `label: "app:<id>"`, Berechtigungen aus der Rolle ohne `manage`, `sales:financial` nur mit Finanzzugriff, Matrix wird nicht gelesen); Tests für „Rechte einer Geräte-Sitzung“, „Kein Verwalten über Geräte“ und „Sofortiges Ende“ (Passwort, 2FA, Rolle, deaktiviert)
- [x] 2.6 MCP-Endpunkt lehnt Geräte-Tokens ab, Liste „Verbundene Apps“ filtert auf `kind: mcp`; Tests für „Bindung an die REST-API“ und Regressionstest, dass bestehende MCP-Verbindungen unverändert arbeiten
- [x] 2.7 Bestätigungsseite: Variante für Geräte in `MetriOwlWeb.AuthLive.OAuthConsent` (Gerätename als Text, Warnhinweis, „Anmelden“ und „Ablehnen“, Hinweis bei ausgeschaltetem Schalter, Grund bei 10 Geräten, frische Anmeldung höchstens 10 Minuten); LiveView-Tests für „Bestätigung des Geräts“ und ein Test, dass Markup im Gerätenamen nicht gerendert wird
- [x] 2.8 Demo-Modus: Geräte-Anmeldung an einem Demo-Arbeitsbereich zulassen; Test für „Demo aus der App starten“
- [x] 2.9 `docs/inventory/auth.md` um Geräte-Sitzungen ergänzen (Tabellen, Token-Arten, Lebensdauer, Audit-Ereignisse); prüfen durch Abgleich mit den Modulen dieser Gruppe

## 3. Anmeldung der REST-API mit Geräte-Sitzung

- [x] 3.1 API-Authenticator entscheidet am Präfix zwischen API-Token und Geräte-Token; Geräte-Token ohne Mandanten-Header gültig, mit abweichendem Header 401, MCP-Token an der REST-API 401; Controller-Tests für alle Szenarien von „Anmeldung an der REST-API“
- [x] 3.2 Grenzwerte pro Zugang je Gerät (`MachineRateLimit` mit der Geräte-ID als Schlüssel); Test für „Grenzwerte je Gerät“ mit zwei Geräten einer Person
- [x] 3.3 `GET /v1/permissions/me` nennt für Geräte den Grund `device_session` bei allen `manage`-Berechtigungen (Texte de/en in `Permissions.reason_text/2`); Test für „Auskunft über die eigenen Berechtigungen“
- [x] 3.4 Durchstich über alle Bereiche: je Bereich ein Test, dass ein Geräte-Actor eine Lese- und eine Schreib-Operation wie im Web ausführen darf, eine `manage`-Operation 403 `missing_permission` ergibt und bei ausgeschalteter Matrix-Berechtigung trotzdem arbeitet; Protokolleintrag trägt `app:<id>` und den Ereignisnamen des Webs
- [x] 3.5 `docs/API.md` (Abschnitt Anmeldung) um die zweite Token-Art ergänzen; prüfen, dass die Beispiele mit einem Geräte-Token aus einem Test funktionieren

## 4. Schalter, Geräteliste und Protokoll

- [x] 4.1 `MetriOwl.Auth.OAuth.Devices` als Schnittstelle (`list/1`, `list_all/1`, `remove/3`, `sign_out/1`, `update_self/2`, `set_enabled/3`), Ausschalten widerruft alle Geräte-Grants des Mandanten, Einschalten nur mit `StepUp`; Tests für „Schalter pro Arbeitsbereich“ und „Angemeldete Geräte“ über Kreuz mit zwei Mandanten
- [x] 4.2 Audit-Ereignisse `device.signed_in`, `device.signed_out`, `device.removed`, `mobile_apps.updated` mit Labels de/en in `Auth.EventLabels`; Test, dass kein Ereignis Tokens enthält und das Entfernen durch einen Admin den Admin nennt
- [x] 4.3 Seite Sicherheit: Abschnitt „Angemeldete Geräte“ (Name, Plattform, App-Version, angemeldet am, zuletzt verwendet, Entfernen) in `MetriOwlWeb.SecurityLive.Index`; LiveView-Tests und Sichtprüfung in Hell und Dunkel, Deutsch und Englisch
- [x] 4.4 Abschnitt „Mobile Apps“ für Admins (Schalter mit Step-up beim Einschalten, Hinweis dass die API-Matrix für Geräte nicht gilt, alle Geräte des Arbeitsbereichs mit Entfernen); LiveView-Tests für Admin, Mitglied und fremden Mandanten
- [x] 4.5 API-Operationen `devices_self_get`, `devices_self_update`, `devices_self_sign_out` (nur Geräte-Sitzungen, sonst 403 `forbidden`, nur REST), `security_device_list`, `security_device_remove`, `security_mobile_apps_get`, `security_mobile_apps_update` (`security:manage`, Einschalten 403 `confirmation_required`); Tests für „Geräte der mobilen Apps“ und „Geräte über API-Zugänge verwalten“
- [x] 4.6 Serverweiter Notschalter `METRIOWL_MOBILE_APPS=off` in `config/runtime.exs` und `docs/TECHNICAL.md`; Test, dass keine neuen Grants entstehen, bestehende abgelehnt werden und `device-sign-in` aus `meta` verschwindet
- [x] 4.7 Aufräumen im Wartungsjob: abgelaufene Geräte-Grants samt Geräten und Push-Zielen löschen; Test mit festem Zeitpunkt (91 Tage)

## 5. Versand an Apple und Google als gemeinsames Modul

- [x] 5.1 `MetriOwl.PushGateway` (Fundament) mit `APNs.deliver/4` und `FCM.deliver/3`, die Zugangsdaten und fertige Nachricht entgegennehmen; `Support.Push.APNs` und `Support.Push.FCM` rufen es auf; die bestehenden Tests von `support` bestehen unverändert
- [x] 5.2 Neu im Gateway: Push-Typ `widgets` mit Thema `<bundle>.push-type.widgets`, frei gebautes `aps`-Objekt (`mutable-content`, `interruption-level`, `loc-key`), `apns-collapse-id`, `apns-expiration`; bei FCM Datennachricht mit Priorität, `collapse_key` und `ttl`; Tests mit `Req.Test.stub` auf Kopfzeilen und Nutzdaten
- [x] 5.3 Ergebnis einheitlich (`:ok`, `{:error, :gone | :throttled | :unavailable | :rejected}`) ohne Wortlaut des Anbieters; Tests für 410, 429, 5xx und unbekannte Antworten; `docs/inventory/support.md` auf das neue Modul verweisen lassen

## 6. Push-Relay

- [x] 6.1 Betriebsart `METRIOWL_ROLE=push_relay` in `MetriOwl.Application` (ohne `Repo`, Oban, Scheduler, Telegram), eigener Router für diese Betriebsart, Startskript überspringt die Migration; Test, der beide Bäume startet, und Tests für „Getrennte Betriebsart“ (Relay ohne Datenbank, normale Instanz antwortet 404 auf Relay-Pfade)
- [x] 6.2 Konfiguration des Relays in `config/runtime.exs`: Adress-Schlüssel (mehrere, mit Kennung), APNs-Schlüssel mit Key-ID und Team-ID, FCM-Service-Account, erlaubte App-Kennungen, eigene öffentliche Adresse; Start scheitert mit klarer Meldung ohne Adress-Schlüssel; Test, dass keine dieser Werte in Logs oder Fehlern erscheinen
- [x] 6.3 `MetriOwl.PushRelay.Address`: Adresse erzeugen und lesen (AES-256-GCM, Schlüsselkennung, Plattform, Art, Token, Umgebung, App-Kennung, Absenderschlüssel); Unit-Tests für Hin- und Rückweg, veränderte Adresse, entfernten Schlüssel und „Wechsel des Adress-Schlüssels“
- [x] 6.4 `POST /v1/addresses` mit Prüfung von App-Kennung, Token-Form und P-256-Schlüssel und Grenzwert je Herkunft; Controller-Tests für „Adresse für ein Gerät“
- [x] 6.5 `MetriOwl.PushRelay.Vapid`: Signatur nach RFC 8292 gegen den gebundenen Schlüssel prüfen (`aud` gleich Relay-Adresse, Ablauf höchstens 24 Stunden); Tests für „Annahme nur vom gebundenen Absender“ einschließlich fremdem Schlüssel und abgelaufener Signatur
- [x] 6.6 `POST /v1/push/:address`: Größen- und Artprüfung (3072 Bytes, `signal` ohne Inhalt), Grenzwerte je Adresse und Herkunft (Hammer, ETS), Abbildung von `Urgency`, `Topic` und `TTL` auf Apple und Google nach design.md Abschnitt 11, Statuscodes 201/400/403/404/410/413/429/502/503; Controller-Tests mit gestubbtem Gateway für alle Szenarien von „Zustellung an Apple“, „Zustellung an Google“, „Rückmeldung über Erfolg und Fehler“ und „Grenzen“
- [x] 6.7 `GET /health` des Relays (läuft, eingerichtete Plattformen, sonst nichts) und Logging nur mit Zeitpunkt, Plattform, Art, Größe und Ergebnis; Tests für „Erreichbarkeit“ und „Keine Speicherung“ (Log-Aufzeichnung enthält weder Token noch Adresse)
- [x] 6.8 Bereich `push_relay` in `AGENTS.md` aufnehmen und `docs/MOBILE.md` anlegen (Ablauf, Protokoll des Relays, was es sieht, Betrieb eines eigenen Relays, Schlüsselwechsel); prüfen durch Abgleich mit den Endpunkten und Variablen dieser Gruppe

## 7. Push an Geräte

- [x] 7.1 Migration und Resource: `push_subscriptions` um `kind`, `device_id`, `platform`, `signal_endpoint`, `signal_topics`, `signal_pending`, `signal_sent_at` erweitern, höchstens ein Abo je Gerät; prüfen mit `mix ash.codegen --check` und Test, dass bestehende Browser-Abos unverändert zustellen
- [x] 7.2 Absenderschlüssel für Geräte pro Mandant (entsteht beim ersten Abruf, privater Teil mit `Crypto.encrypt_secret/2`), unabhängig vom VAPID-Paar des Web-Push; Tests für „Absenderschlüssel des Arbeitsbereichs“
- [x] 7.3 Operationen `devices_self_push_set` und `devices_self_push_delete` (`PUT`/`DELETE /v1/devices/self/push`, nur REST): Ziel muss unter `METRIOWL_PUSH_RELAY_URL` liegen, neues Abo ersetzt das alte, erstes Abo schaltet den persönlichen Hauptschalter ein; Tests für „Push-Ziel eines Geräts“
- [x] 7.4 Versand in `Notifications.Delivery`: Geräte-Abos neben Browser-Abos, Klartext nach design.md Abschnitt 9 mit Kennungen und Kürzung auf 2800 Bytes, Köpfe `Urgency`, `Topic`, `TTL`, Versand über `ExternalHTTP.vendor_request/3` an den Relay-Host; Tests, die das Paket mit dem Geräteschlüssel entschlüsseln, und Tests für „Meldungen nach den persönlichen Einstellungen“, „Inhalt nur für das Gerät lesbar“, „Dringlichkeit als einziger offener Hinweis“ und „Beträge nur mit Finanzzugriff“
- [x] 7.5 Fehlerbehandlung (404/410 löscht das Abo, 429/5xx begrenzte Wiederholung, Meldung bleibt im Posteingang) und Löschen des Abos bei jedem Ende der Sitzung; Tests für „Fehlerbehandlung“, „Ende der Sitzung entfernt das Ziel“ und „Trennung der Arbeitsbereiche“ mit zwei Mandanten
- [x] 7.6 Demo-Modus sendet nichts an das Relay, `device-push` fehlt in `meta`; Test für „Kein Versand im Demo-Modus“
- [x] 7.7 `docs/inventory/notifications.md` und `docs/NOTIFICATIONS_CONCEPT.md` um Geräte-Abos ergänzen, Benachrichtigungsseite im Web nennt angemeldete Geräte neben Browsern; LiveView-Test und Sichtprüfung in beiden Themes und Sprachen

## 8. Aktualisierungssignale

- [x] 8.1 Schnittstelle `MetriOwl.Notifications.Signals.touch/3` (Themen `sales`, `reviews`, `approvals`, `support`, `rating`; markiert Geräte-Abos von Personen mit App-Zugriff und abonniertem Thema, `sales` nur mit Finanzzugriff); Tests für „Aktualisierungssignale“ einschließlich App ohne Zugriff und nicht abonniertem Thema
- [x] 8.2 Versand im Takt der Zustellung: fällige Abos mit letztem Signal vor mindestens 15 Minuten bekommen genau eine leere Anfrage an `signal_endpoint`; Tests für „Bündelung der Signale“ mit festem Zeitpunkt und für „Signale sind keine Meldungen“ (kein Eintrag, kein Budget, trotz Ruhezeit)
- [x] 8.3 Aufrufe in den Bereichen: `Sales.Sync` nach Lauf mit importierten oder korrigierten Berichten, `reviews` bei neuen Reviews, Statuswechsel und Freigaben, `support` bei Nutzer-Nachricht und Statuswechsel, tägliche Bewertung; je Bereich ein Test, dass genau ein `touch` mit dem richtigen Thema entsteht und ein Lauf ohne Änderung keinen auslöst
- [x] 8.4 Kein Signal im Demo-Modus, `refresh-signals` in `meta` nur bei eingerichtetem Relay; Test und Ergänzung in `docs/MOBILE.md` (Themen, Bündelung, Grenzen der Zustellung bei Apple)

## 9. Support über die API

- [x] 9.1 Operationen `support_templates_list`, `support_draft_create`, `support_translate` über `Support.ReplyHelpers` (Berechtigungen nach design.md Abschnitt 12, 409 mit Grund wenn KI nicht verfügbar, 404 bei fremder App); Tests für „Antworthilfen im Support“ mit gestubbter KI und zwei Mandanten
- [x] 9.2 `POST /v1/support/attachments` (nur REST, ein Bild, `Support.Images`, Grenzen wie im Web, an Person und Mandant gebunden) und `attachmentIds` in `support_reply_send`; Tests für „Bilder in Support-Antworten“ einschließlich fremdem Bild, falschem Format und zu großer Datei
- [x] 9.3 Aufräumen nicht verwendeter Uploads nach einer Stunde im Wartungsjob; Test mit festem Zeitpunkt
- [x] 9.4 Resource `Support.ConversationRead` (Mandantenschema, eindeutig je Konversation und Person) mit Policies und Migration; Anfangsstand nach Spec (abgeschlossene gelesen, offene mit letzter Nutzer-Nachricht ungelesen) ohne Datenmigration über die Regel „kein Eintrag“ und den Status abbilden; Policy-Tests über Kreuz
- [x] 9.5 Lesestand im Web: Öffnen und Antworten setzen den Stand, Posteingang hebt ungelesene hervor, zeigt die Zahl und bietet den Filter „Ungelesen“, Aktualisierung über das vorhandene PubSub-Thema; LiveView-Tests für „Lesestand je Teammitglied“ und „Ungelesene im Posteingang“, Sichtprüfung in beiden Themes und Sprachen (gerendertes HTML in beiden Themes und Sprachen per LiveView-Test geprüft; Sichtprüfung im Browser steht noch aus)
- [x] 9.6 Lesestand in der API: `unread` in Liste und Einzelansicht, Zähler, Filter `unread=true`, Operation `support_conversation_read`; Tests für „Lesestand im Support“ und dafür, dass Web und API denselben Stand zeigen
- [x] 9.7 Suche und Filter in `Support.Inbox` und `support_conversations_list`: `q` (mindestens 2 Zeichen, ohne Beachtung der Groß- und Kleinschreibung, über Nachrichten und interne Notizen) und `assigned=me`, kombinierbar mit den vorhandenen Filtern; Tests für „Suche und Filter im Support-Posteingang“ einschließlich fremder App, gesperrter Installation und zwei Mandanten über Kreuz, dazu ein Test mit 5000 Nachrichten, der eine Obergrenze für die Zahl der Datenbankabfragen festhält
- [x] 9.8 Fähigkeit `support-search` in `MetriOwl.Public.Meta` aufnehmen; `docs/inventory/support.md`, `docs/API.md` und die Beschreibung der MCP-Tools ergänzen; Tests, die Operationen zählen oder den Katalog prüfen, an die neuen Operationen anpassen (Fähigkeit in `Meta` ergänzt das Fundament)

## 10. Kompakte Übersicht

- [x] 10.1 `MetriOwl.Public.HomeSummary.build/2` setzt vorhandene Funktionen der Bereiche zusammen (offene Reviews, Freigaben, Support mit Ungelesenen, Bewertung und Antwortquote 30 Tage, Verkäufe des letzten Tages mit Veränderung und Ziel), jeweils nur für zugängliche Apps; Unit-Tests je Block und mit `app_id`
- [x] 10.2 Dringendste Einträge je Block (`top`, höchstens drei: Reviews in der Reihenfolge der Arbeitsliste, Freigaben nach Alter, Support nach jüngster ungelesener Nachricht) mit Kennung, App, Sternen, kurzer Vorschau und Zeitpunkt; Tests für „Dringendste Einträge“ und dafür, dass kein Eintrag einer App ohne Zugriff oder einer gesperrten Installation erscheint
- [x] 10.3 Verläufe von 14 Tagen für Bewertung und Verkäufe aus den vorhandenen Diagrammfunktionen, Beträge nur mit Finanzzugriff, sonst Stückzahlen; Tests für alle Szenarien von „Verläufe in der kompakten Übersicht“ mit festem Zeitpunkt
- [x] 10.4 Operation `home_summary_get` (`GET /v1/home/summary`): Blöcke nur mit passender Lese-Berechtigung, Freigaben nur mit Freigaberecht, Beträge nur mit Finanzzugriff (`amountsWithheld`), `ETag` und 304; Tests für alle Szenarien von „Kompakte Übersicht“ und über Kreuz mit zwei Mandanten
- [x] 10.5 Antwortzeit prüfen: Test mit einem Mandanten mit 20 Apps und 5000 Reviews, der eine Obergrenze für die Zahl der Datenbankabfragen festhält; Endpunkt in `docs/API.md` beschreiben

## 11. Betrieb des Relays

Diese Aufgaben ändern Dinge außerhalb des Repositories und werden einzeln erst nach Rückfrage beim Betreiber
ausgeführt. Zugriff auf Coolify nur über die REST-API mit `curl`; das Projekt „HitzeApp“ bleibt unangetastet.

- [x] 11.1 Probelauf: Image in der Betriebsart Relay als vorübergehenden Dienst auf Coolify starten, `/health` und eine Anfrage mit Testadresse gegen gestubbte Zugangsdaten prüfen, Dienst danach stoppen; Nachweis ist die Antwort von `/health` und der gestoppte Dienst (am 15.12.2026 auf Wunsch des Betreibers direkt am endgültigen Dienst `metriowl-push` unter `push.metriowl.com` statt an einem vorübergehenden: mit Test-Zugangsdaten für Apple `/health` 200, Adresse 201, unsignierte Anfrage 403, signierte Anfrage 502 `provider_error` von Apple, unbekannte Adresse 404, Pfade der Instanz 404; danach Test-Zugangsdaten entfernt)
- [x] 11.2 Dienst `metriowl-push` auf Coolify anlegen (gleiches Image, `METRIOWL_ROLE=push_relay`, Adress-Schlüssel als Geheimnis, noch ohne Zugangsdaten für Apple und Google) und DNS-Eintrag `push.metriowl.com` setzen; prüfen, dass `https://push.metriowl.com/health` 200 liefert und für beide Plattformen „nicht eingerichtet“ meldet
- [x] 11.3 Überwachung von `/health` einrichten und in `docs/MOBILE.md` das Vorgehen bei Ausfall, Umzug und Schlüsselwechsel festhalten; prüfen durch einen ausgelösten Testalarm
- [x] 11.4 `METRIOWL_PUSH_RELAY_URL` in `metriowl-app` und `metriowl-demo` prüfen (Standard reicht) und nach dem Deployment `GET /api/v1/meta` beider Instanzen abrufen; erwartet: Version, `apiLevel` 1, Relay-Adresse, in der Demo ohne `device-push`

## 12. Abschluss

- [x] 12.1 Durchgängiger Test ohne echte Geräte: Anmeldung mit PKCE, Push-Ziel anmelden, Ereignis auslösen, Relay-Controller im Test statt HTTP aufrufen, Paket beim gestubbten Anbieter mit dem Geräteschlüssel entschlüsseln, Gerät entfernen, erneutes Ereignis erzeugt keine Anfrage
- [x] 12.2 README, `docs/TECHNICAL.md` und Website-Text um einen kurzen Abschnitt „Mobile Apps (Vorbereitung)“ ergänzen, ohne Apps anzukündigen, die es noch nicht gibt; prüfen durch Gegenlesen in beiden Sprachen
- [x] 12.3 Prüfbefehl vollständig grün und `openspec validate add-mobile-app-foundation --strict` ohne Fehler

## Workflow follow-up

- Zugangsdaten für Apple (APNs-Schlüssel) und Google (Firebase-Projekt) im Relay hinterlegen und die Zustellung auf echten Geräten prüfen: gehört zu `add-mobile-apps`, weil dafür Bundle-ID und Paketname der Apps feststehen müssen.
- Nach dem Archivieren dieses Changes entstehen die Specs `mobile/device-sign-in`, `mobile/device-push`, `mobile/push-relay` und `mobile/server-compatibility`; `add-mobile-apps` baut darauf auf.
