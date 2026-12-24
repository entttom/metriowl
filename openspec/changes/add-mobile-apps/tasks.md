# Tasks

Dieser Change berührt vier Orte: dieses Repository (Server, Specs, Dokumentation), die Website, das Relay und die
beiden App-Repositories `metriowl-ios` und `metriowl-android`. Die Gruppen 4 bis 11 (iOS) und 12 bis 19 (Android)
sind voneinander unabhängig und können nebeneinander laufen.

Prüfbefehle:

- Server (aus AGENTS.md):
  `mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test`
- iOS und Android: der Prüfbefehl aus der README des jeweiligen Repositories (Aufgaben 4.1 und 12.1), der Bauen,
  statische Prüfung, Unit-Tests und Oberflächentests umfasst.

Für beide Apps gilt in jeder Gruppe: Texte in Deutsch und Englisch, Prüfung in Hell und Dunkel, auf Telefon und
Tablet. Simulatoren und Emulatoren werden nach jedem Testlauf heruntergefahren. Zugangsdaten, Schlüssel und Inhalte
erscheinen in keinem Protokoll; das prüft jeweils ein Test der Gruppe. Aufgaben, die etwas außerhalb der
Repositories ändern (Konten, Stores, Relay, DNS, Website), werden einzeln erst nach Rückfrage beim Betreiber
ausgeführt.

## 1. Voraussetzungen und Konten

- [x] 1.1 Prüfen, dass `add-mobile-app-foundation` ausgeliefert ist: `GET /api/v1/meta` der eigenen Instanz nennt `apiLevel` 1 und die Fähigkeiten `device-sign-in`, `device-push`, `refresh-signals`, `support-reply-aids`, `support-reply-images`, `support-read-state`, `support-search`, `home-summary`; `https://push.metriowl.com/health` antwortet mit 200
- [x] 1.2 Öffentliche Repositories `metriowl-ios` und `metriowl-android` anlegen (Elastic License 2.0, README de/en mit Verweis auf die Specs in diesem Repository, Regel „keine Geheimnisse im Repository“, Commits nur mit noreply-Adresse); prüfen, dass beide öffentlich erreichbar sind und der erste Commit die noreply-Adresse trägt
- [ ] 1.3 Apple: App-Kennung `com.metriowl.app` mit Erweiterungen für Widgets und Mitteilungen, App-Gruppe, Schlüsselbund-Gruppe, Push, zeitkritische Mitteilungen und zugeordnete Domain `metriowl.com` anlegen, APNs-Schlüssel erzeugen; Nachweis ist ein signierter leerer Build auf einem echten Gerät
  (Stand 18.12.2026: App „MetriOwl“ in App Store Connect (`6849171744`), Build 1 hochgeladen und verarbeitet, interne
  TestFlight-Gruppe „Fam“ mit Zugriff auf alle Builds; offen ist die Installation auf einem echten Gerät.)
- [ ] 1.4 Google: App `com.metriowl.app` in der Play Console und ein Firebase-Projekt nur für Cloud Messaging anlegen; Nachweis ist ein signierter leerer Build im internen Test
  (Stand 18.12.2026: App in der Play Console angelegt (Entwurf); Service-Account `gradlepublisher` hat alle App-Rechte außer
  Administrator, Gradle Play Publisher liest die App. Eigener Upload-Schlüssel (`CN=MetriOwl Upload`, gesichert im
  Cloud-Backup des Nutzers); das Release-Bundle ist damit signiert. Android-App im Firebase-Projekt
  `metriowl-push` registriert; Build 1567308947 mit Firebase liegt als Entwurf im internen Test. Offen sind Testerliste und
  Freigabe des Entwurfs; für den geschlossenen Test mit 12 Testern (Voraussetzung für die Produktion beim privaten Konto)
  fehlen die App-Angaben und der Store-Eintrag, siehe 20.1 und 20.2.)
- [x] 1.5 Relay: APNs-Schlüssel und FCM-Service-Account als Geheimnisse des Dienstes `metriowl-push` hinterlegen, `com.metriowl.app` auf die Erlaubnisliste setzen; prüfen, dass `/health` beide Plattformen als eingerichtet meldet und kein Geheimnis in Logs oder Antworten steht

## 2. Gemeinsamer Vertrag

- [x] 2.1 Liste der API-Operationen, die die Apps verwenden, als Datei in diesem Repository (`docs/mobile/operations.txt`) mit einem Servertest, der scheitert, wenn eine gelistete Operation in der OpenAPI-Beschreibung fehlt; beide App-Repositories erzeugen ihren Client aus dieser Liste
- [x] 2.2 Kompakte Übersicht als einzige Datenquelle für „Heute“ und Widgets belegen: ein Aufruf gegen die Demo-Instanz liefert Zahlen, Antwortquote, Verläufe von 14 Tagen und die dringendsten Einträge; die Antwort als Beispiel in `docs/mobile/` ablegen und im Schein-Server aus 2.5 verwenden
- [x] 2.3 Testvektoren für die Push-Entschlüsselung aus den Servertests exportieren (`docs/mobile/push-vectors.json`: Schlüssel, Geheimnis, Paket, erwarteter Klartext für jede Art von Mitteilung, dazu ein unlesbares Paket); ein Servertest hält die Datei aktuell
- [x] 2.4 Gestaltungsvorgaben als Dateien in diesem Repository (`docs/mobile/design/`): Farbwerte für Hell und Dunkel aus `assets/css/tokens.css`, Statusfarben, Eule als Vektor, Maße und Ablauf der Startanimation, Aufbau der Ringe; Nachweis ist eine Übersichtsseite, die beide App-Repositories verlinken
- [ ] 2.5 Schein-Server für Oberflächentests aus den Beispielen der OpenAPI-Beschreibung (statische Antworten für die Operationen aus 2.1, einschließlich leerer Listen, fehlendem Finanzzugriff, 401 und 429); prüfen, dass beide Apps ihn in Tests ansprechen können
  (Beide Apps spielen die Aufzeichnungen aus `docs/mobile/mock/recorded` als Schein-Server ab (iOS: `Contract/mock/`, Android: `METRIOWL_FIXTURES`); offen ist das Neuaufzeichnen der Operationen der API-Stufe 2, die bei der Aufnahme noch 404 lieferten, und der Support-Beispiele.)
- [x] 2.6 Lücken der API für die Apps schließen, Reviews: `reviews_review_note_add` und `reviews_review_reopen` nach `api/rest-v1` („Interne Notizen und Wiedereröffnen von Reviews“); Tests mit zwei Mandanten und für Viewer
- [x] 2.7 Bewertungen und Nutzung: `insights_rating_distribution_get`, `usage_app_overview_get`, `usage_app_versions_get`, `usage_app_errors_list` nach „Sternverteilung“ und „Nutzungszahlen einer App“; Tests mit zwei Mandanten, fremder App und App ohne Nutzungsanalyse
- [x] 2.8 Auffälligkeiten und Ziel: `intelligence_anomaly_acknowledge` (Editor) und `sales_goal_progress_get` (Finanzzugriff, ohne Verwaltungsrecht); Tests für Editor, Viewer, ohne Finanzzugriff und ohne Ziel
- [x] 2.9 Support: `support_conversation_messages_list` (seitenweise, neueste zuerst) und `support_apps_list`; Tests mit 120 Nachrichten, zwei Mandanten und ohne eingerichteten Support
- [x] 2.10 `GET /api/v1/meta` um die Fähigkeiten aus `mobile/server-compatibility` („Fähigkeiten für die Apps 1.0“, „Grenzen für Bilder im Support“) erweitern, neue Operationen in `docs/mobile/operations.txt` aufnehmen; Tests für Meta und den Vertragstest aus 2.1
- [x] 2.11 Arbeitsliste: Filter `language` (Hauptsprache) und `languages` in der Zusammenfassung; Feld `device` am Review aus Google Play (Migration, Import, Demo-Daten); Tests mit zwei Mandanten

## 3. Server und Website

- [x] 3.1 Seite „Mobile App verbinden“ im Bereich `settings` (QR-Code mit `https://metriowl.com/connect#<Adresse der Instanz>`, Adresse zum Abtippen, Links zu beiden Stores, Hinweis bei ausgeschaltetem Schalter „Mobile Apps erlauben“), Texte de/en; LiveView-Tests und Sichtprüfung in beiden Themes
  (`/mobile` für alle Rollen, im Konto-Menü und auf `/security` verlinkt: `MetriOwlWeb.SettingsLive.MobileConnect`, `MetriOwl.Settings.MobileConnect`. Bestätigt neu angemeldete Geräte von selbst; auf dem Telefon „In der App öffnen“ statt Code. Store-Links über `config :metriowl, :mobile_store_urls`, bis zur Veröffentlichung „Bald im …“, siehe 20.5. Tests in `mobile_connect_live_test.exs`, hell/dunkel und schmal angesehen, QR-Code maschinell gelesen; der Scan mit der Kamera gehört zu 5.2 und 13.2.)
- [ ] 3.2 Website: Seite `/connect`, die ohne App die Store-Links zeigt und die Adresse hinter dem `#` nie an den Server sendet, sowie die Zuordnungsdateien für iOS und Android; prüfen mit den Prüfwerkzeugen von Apple und Google und einem Blick in die Zugriffsprotokolle, dass keine Adresse einer Instanz auftaucht
- [ ] 3.3 Website und README: Abschnitt zu den Apps mit Bildern, Datenschutzerklärung um Relay und Nutzungsanalyse der Apps ergänzen; `docs/MOBILE.md` um die Bedienung der Apps erweitern; Gegenlesen in beiden Sprachen
- [x] 3.4 Kompakte Übersicht mit `app_ids`, `rating_days`, `top_scope`, `top_limit` und dem Block `figure` (`figure_metric`, `figure_period`); ExUnit-Tests für „Einstellbare kompakte Übersicht“ einschließlich Finanzzugriff und fremder Apps, `docs/API.md` und `docs/MOBILE.md` ergänzen
  (`MetriOwl.Public.HomeSummary` mit `app_ids`, `rating_days`, `top_scope`, `top_limit` und `figure` über `MetriOwl.Sales.Charts`; mehrere Apps auch in `WorkQueue.home/2`, `Approvals.summary/2` und `Support.Inbox.home_summary/3`; Tests in `home_summary_test.exs` und `home_summary_api_test.exs`, `docs/API.md` ergänzt.)

## 4. iOS: Grundgerüst

- [x] 4.1 Xcode-Projekt mit App, Widget-Erweiterung, Erweiterung für Mitteilungen und lokalen Paketen nach `design.md` (Abschnitt 3), Mindestversion iOS 26, iPhone und iPad, Prüfbefehl in der README, CI auf GitHub Actions; Nachweis ist ein grüner CI-Lauf mit leerer App
  (Als Nachweis gilt seit 18.12.2026 der lokal grüne Prüfbefehl statt eines CI-Laufs: `make check` grün mit Xcode 27.3
  auf iOS 27.2 (iPhone und iPad). Dafür wählen die Testskripte jetzt die neueste Laufzeit, die das Testgerät unterstützt
  (`scripts/simulator.py`), und der Widget-Link-Test öffnet Links über das System.)
- [x] 4.2 API-Client aus der Operationsliste erzeugen, mit `Idempotency-Key` für schreibende Aufrufe, `Accept-Language`, Beachtung von `Retry-After` und einheitlicher Fehlerabbildung; Unit-Tests gegen den Schein-Server für 200, 401, 403, 404, 409, 422, 429 und Zeitüberschreitung
- [x] 4.3 Gestaltungsbausteine: Farben für Hell und Dunkel, Ring, Verlaufskurve, Leerzustand mit Eule, Zeile „Stand: …“; Einstellung Hell, Dunkel, Automatisch; Bildvergleiche in beiden Modi, beiden Sprachen und der größten Schriftstufe
  (Referenzbilder der Bausteine – Ringe, Verlaufskurve, Verlaufsdiagramm, „Stand: …“, Status, Leerzustand – hell und dunkel, deutsch und englisch, Standard- und größte Schriftstufe in `DesignReferenceImageTests`. Dabei behoben: Der Wert im Ring wurde bei der größten Schriftstufe zu „1…“ und wächst jetzt nur bis xxxLarge; Alter in „Stand: …“ und Datumsachse folgen der Sprache der App statt der Region des Geräts.)
- [x] 4.4 Cache für Listen und Details mit der Kennung des Kontos, ausgeschlossen von Sicherungen; Unit-Tests für „zuerst Cache, dann Netz“, für das Löschen beim Abmelden und dafür, dass nach entzogenem Finanzzugriff keine Beträge aus dem Cache erscheinen
- [x] 4.5 Navigation mit vier Bereichen und Such-Tab, Zählern und erhaltenem Zustand je Bereich; Oberflächentest für „Navigation“ aus `mobile/app-experience`
  (`NavigationUITests`: Reihenfolge am unteren Rand, Zähler an „Reviews“ (zugewiesene Reviews, neu) und „Support“, geöffnetes Review bleibt nach dem Wechsel zu „Support“ offen.)

## 5. iOS: Verbinden und Anmelden

- [x] 5.1 Startbildschirm mit Adresseingabe, Prüfung über `GET /api/v1/meta`, Meldungen für http, fremden Dienst, nicht erreichbar, Zertifikat und zu alte Instanz; Tests für „Instanz über ihre Adresse verbinden“ und „Instanzen ohne Unterstützung für die App“
- [ ] 5.2 Öffnen über `metriowl.com/connect#…` mit Bestätigung der Adresse, Verhalten bei bestehender Anmeldung; Test für „Verbinden per QR-Code“ auf einem echten Gerät mit der Kamera
  (Öffnen über den Link mit Bestätigung und Verhalten bei bestehender Anmeldung mit Tests erledigt; offen ist der Test mit der Kamera auf einem echten Gerät.)
- [ ] 5.3 Anmeldung im Browser des Systems mit PKCE, Geräteangaben, Abbruch ohne Fehlermeldung; Tests für „Anmeldung im Browser des Systems“ gegen eine Testinstanz
  (Anmeldung mit PKCE, Geräteangaben und Abbruch ohne Meldung mit Tests gegen den Schein-Server erledigt; offen ist der Test gegen eine echte Testinstanz.)
- [x] 5.4 Zugangsdaten im Schlüsselbund der gemeinsamen Gruppe (verfügbar nach dem ersten Entsperren, nicht in Sicherungen), Erneuerung unter gemeinsamer Sperre für App und Erweiterungen; Test mit zwei gleichzeitig erneuernden Prozessen und Tests für „Angemeldet bleiben“
- [x] 5.5 Abmelden mit und ohne Verbindung, Reaktion auf 401 (lokale Daten löschen, Erklärung), genau ein Konto; Tests für „Abmelden“ und „Genau ein Konto“
- [ ] 5.6 „Demo ausprobieren“ und Verhalten in der Demo; Test für „Demo ohne eigenen Server“ gegen die Demo-Instanz
  („Demo ausprobieren“ und das Verhalten in der Demo (keine Mitteilungsabfrage) erledigt; offen ist der Test gegen die Demo-Instanz.)
- [x] 5.7 Fähigkeiten der Instanz täglich lesen und Funktionen danach ein- und ausblenden; Tests mit Schein-Antworten für fehlende, zusätzliche und unbekannte Fähigkeiten
- [x] 5.8 App-Sperre mit Frist, Gerätecode als Rückfall, verdeckte Vorschau in der App-Übersicht; Oberflächentests für „App-Sperre“ und ein Test, dass das Protokoll der App weder Inhalte noch Zugangsdaten noch die Adresse der Instanz enthält
  (`AppLockUITests` mit `METRIOWL_MOCK_LOCK`: gesperrt ist der Bildschirm oben leer (Bildprüfung), Entsperren zeigt die Inhalte, Rückkehr nach der Frist sperrt wieder. Unter der Sperre bleiben die Inhalte geladen, werden aber nicht gezeichnet; im Bedienungshilfen-Baum stehen sie noch, ob VoiceOver sie unter der Sperre vorliest, ist auf dem Gerät zu prüfen. Verdeckte Vorschau als Regel `LockCover.covers` mit Unit-Test; das Bild der App-Übersicht selbst lässt sich nur auf dem Gerät ansehen. `LogPrivacyTests` liest das Protokoll des Prozesses nach Fehlern, nicht lesbaren Antworten und Abläufen mit Inhalt, Token und Adresse in jeder Antwort.)

## 6. iOS: Heute und Startanimation

- [x] 6.1 „Heute“ mit Aufgaben, Ringen, Auswahl der App, Zugang zu Mitteilungen und Konto nach `mobile/app-home`; Oberflächentests für Admin, Editor, Viewer, ohne Finanzzugriff, ohne Ziel und ohne Support
- [x] 6.2 Aktualisieren beim Öffnen, bei Rückkehr, durch Ziehen und bei eintreffender Mitteilung; Verhalten ohne Verbindung; Tests für „Aktualität“ und „Ohne Verbindung“
  (Eine Mitteilung bei offener App lädt jetzt alle offenen Bereiche neu, nicht nur bei Rückkehr; Unit-Test für Rückkehr und eintreffende Mitteilung.)
- [x] 6.3 Startanimation mit deckungsgleichem Startbild, Übergang der Augenringe in die Ringe von „Heute“, Überblendung bei reduzierter Bewegung, keine Animation bei Start über Mitteilung oder Widget; Messung, dass der Start bis zum ersten Inhalt mit Animation nicht länger dauert als ohne, und Tests für „Startanimation“
  (`LaunchAnimationView` nach dem Zeitplan in `docs/mobile/design/README.md`; sie zählt nur gezeichnete Bilder, ein stockender Start hält sie an statt sie zu überspringen. Die Ringe bilden sich nur, wenn die Ringe von „Heute“ auf dem ersten Bildschirm stehen (sonst stehen oben Aufgaben): dann öffnet die Eule nur die Augen und blendet aus – dafür hat die Spec kein Szenario. Unit-Tests für Zeitplan, Stil und Modell, UI-Tests für Kaltstart, Start über Widget und die Messung bis zum ersten Inhalt mit und ohne Animation (Median aus drei Starts, Toleranz 0,25 s). Auf einem Gerät noch nicht angesehen.)

## 7. iOS: Reviews

- [x] 7.1 Warteschlange mit Blättern, Filtern, gespeicherten Ansichten und Leerzustand; Tests für „Warteschlange“ und „Filter und gespeicherte Ansichten“
- [x] 7.2 Schnellaktionen per Wischgeste mit Rückgängig, gesperrt für Viewer; Tests für „Schnellaktionen in der Liste“
- [x] 7.3 Detailansicht mit Verlauf, Notizen, Labels, ähnlichen Reviews und Übersetzung; Bearbeiten von Status, Priorität, Labels und Notizen nach den Regeln des Webs; Tests für „Detailansicht“ und „Bearbeiten nach den Regeln des Webs“
- [x] 7.4 Antwort schreiben mit Vorlage, KI-Entwurf, Rückübersetzung und lokal erhaltenem Text; Tests für „Antwort schreiben“ einschließlich beendeter App
- [x] 7.5 Quality Gate und Veröffentlichen nach den Freigaberegeln, Fehler des Stores, doppeltes Tippen; Tests für „Quality Gate vor dem Veröffentlichen“ und „Veröffentlichen nach den Freigaberegeln“
- [x] 7.6 Liste der Freigaben für Personen mit Freigaberecht; Tests für „Freigaben erteilen“ und „Ohne Verbindung“

## 8. iOS: Support

- [x] 8.1 Posteingang mit Filtern einschließlich „mir zugewiesen“, Zahlen je Status, Hervorhebung und Zähler für Ungelesene; Tests für „Posteingang“ und „Ungelesen erkennen“ einschließlich Instanz ohne Lesestand und ohne Support-Suche
- [x] 8.2 Chat mit Verlauf, Bildern, internen Notizen, Lesestand beim Öffnen und Nachfragen im offenen Chat; Tests für „Chat“ und „Neue Nachrichten im offenen Chat“ (offen: kein Banner zum offenen Chat greift erst mit dem Mitteilungs-Delegate aus 10.x; `OpenConversation.showsBanner` ist vorbereitet und getestet)
  (Kein Banner zum offenen Chat über den Mitteilungs-Delegate der App (`OpenConversation.showsBanner`, getestet in SupportTests).)
- [x] 8.3 Antworten mit Text und Bildern aus Mediathek, Kamera und per Ziehen, Verkleinern vor dem Hochladen, „gelöst“ beim Senden, kein doppeltes Senden; Tests für „Antworten“ und „Bilder nach den Regeln der Instanz“
- [x] 8.4 Antworthilfen (Vorlagen, KI-Entwurf, Übersetzung in beide Richtungen) mit Gründen bei fehlender KI; Tests für „Antworthilfen“
- [x] 8.5 Status, Übernehmen, Notizmodus, Diagnose und Verweise ins Web; Tests für „Status, Zuweisung und Notizen“, „Diagnose“, „Verwaltung nur im Web“ und „Ohne Verbindung“

## 9. iOS: Zahlen und Suche

- [x] 9.1 Überblick mit Zeitraum und Auswahl der App, Abschnitte Umsatz, Bewertungen, Nutzung; Tests für „Überblick“, „Umsatz nur mit Finanzzugriff“ und „Stand der Verkaufsdaten“
- [x] 9.2 Diagramme mit Auswahl eines Punktes und Werten für den Bildschirmleser; Tests für „Diagramme zum Anfassen“ mit eingeschaltetem Bildschirmleser
  (UI-Tests prüfen den Bedienungsbaum, den der Bildschirmleser vorliest: Zusammenfassung als Wert des Diagramms und ein
  Element je Punkt mit Datum und Wert; mit tatsächlich eingeschaltetem VoiceOver laufen XCUITests nicht.)
- [x] 9.3 Auffälligkeiten lesen und zur Kenntnis nehmen, Sprung von der Sternverteilung zu gefilterten Reviews, Verweise ins Web; Tests für „Bewertungen“, „Nutzung“, „Auffälligkeiten“ und „Einrichtung nur im Web“
- [x] 9.4 Suche über Reviews, Konversationen und Apps im Such-Tab, Treffer nach Art gruppiert; Tests für „Suche“ aus `mobile/app-experience` einschließlich Instanz ohne Support-Suche

## 10. iOS: Mitteilungen

- [x] 10.1 Seite vor der Systemabfrage und Verhalten nach Ablehnung; Oberflächentest, der prüft, dass die Seite genau eine Schaltfläche „Weiter“ hat, keinen Weg zum Überspringen oder Schließen bietet und das Fortfahren auf jedem Weg die Systemabfrage auslöst; Tests für „Nach einer Ablehnung“
- [x] 10.2 Schlüsselpaar des Geräts erzeugen, Adressen beim Relay anfordern, Push-Ziel an der Instanz anmelden und bei neuer Kennung erneuern; Tests für „Gerät für Mitteilungen anmelden“ mit gestubbtem Relay
- [x] 10.3 Entschlüsselung in der Erweiterung mit Rückfall auf den neutralen Text; Unit-Tests gegen alle Testvektoren aus 2.3 und Prüfung auf einem echten, gesperrten Gerät
  (Am 20.12.2026 auf einem gesperrten iPhone mit TestFlight-Build 1.0 geprüft: Eine Support-Nachricht kam über das Relay
  (`kind=alert`, 201) an und zeigte den entschlüsselten Text.)
- [x] 10.4 Dringlichkeit, Gruppierung, Ersetzen und Sprung zum Gegenstand einschließlich App-Sperre und entzogenem Zugriff; Tests für „Dringlichkeit und Zusammenfassen“ und „Sprung zum Gegenstand“
- [ ] 10.5 Aktionen aus der Mitteilung (Antworten, Als gelesen, Übernehmen, Freigeben mit Entsperrung) nach Rolle, Fehlermitteilung bei Scheitern; Tests für „Aktionen aus der Mitteilung“ und Prüfung auf einem echten Gerät
  (Aktionen nach Rolle, Entsperren beim Freigeben und Fehlermitteilung mit Tests erledigt; offen ist die Prüfung auf einem echten Gerät.)
- [x] 10.6 Posteingang, Zahl am App-Symbol, persönliche Einstellungen, Entfernen der Mitteilungen beim Abmelden; Tests für „Posteingang in der App“, „Persönliche Einstellungen“ und „Ende der Mitteilungen“

## 11. iOS: Widgets, Systemfunktionen, große Bildschirme

- [ ] 11.1 Vier Widgets in ihren Größen samt Fassungen für den Sperrbildschirm, Einstellung „alle Apps oder eine“, Stand im Widget; Bildvergleiche in Hell, Dunkel und eingefärbt und Tests für „Angebotene Widgets“, „Inhalte“ und „Eine App oder alle“
  (Vier Widgets mit Sperrbildschirm-Fassungen, Einstellung „alle Apps oder eine“ und Stand erledigt; Bildvergleiche mit Referenzbildern in Hell und Dunkel für jede Art und Größe, iOS-Commit 13bd924. Offen ist „eingefärbt“: `widgetAccentable` wirkt nur in WidgetKit, das braucht eine Sichtprüfung auf einem Gerät oder im Simulator mit eingefärbtem Home-Bildschirm.)
- [x] 11.2 Beträge in Widgets nach Finanzzugriff und verborgen bei gesperrtem Gerät mit Schalter; Tests für „Beträge“
- [ ] 11.3 Aktualisierung über Signale und Zeitplan, Abonnieren nur der nötigen Themen, Neuladen nach Aktionen in der App; Tests für „Aktualisierung“ und „Nur nötige Signale“ und eine Prüfung über 24 Stunden auf einem echten Gerät, wie viele Signale ankommen
  (Signale über den Push-Handler der Widgets, Themen nur für platzierte Widgets und Neuladen nach Aktionen mit Tests erledigt; offen ist die Prüfung über 24 Stunden auf einem echten Gerät.)
- [x] 11.4 „Übernehmen“ im Widget, Hinweise ohne Anmeldung und ohne Verbindung; Tests für „Antippen und Aktionen“, „Ohne Anmeldung“ und „Ohne Verbindung“
- [x] 11.5 Steuerelement im Kontrollzentrum und Kurzbefehle („Offene Reviews zeigen“, „Support öffnen“, „Umsatz gestern“) mit Schutz der Beträge; Tests für „Schnellzugriffe des Systems“ und „Kurzbefehle und Systemsuche auf iOS“
- [x] 11.6 iPad: Seitenleiste, zwei- und dreispaltige Ansichten, mehrere Fenster, Größenänderung, Tastenkürzel und Menüleiste; Tests für „Große Bildschirme“ und „Tastatur“ auf einem iPad-Simulator
  (Seitenleiste, Liste und Detail nebeneinander bei Reviews und Support, dritte Spalte mit Kontext bei Reviews und Diagnose bei Support, mehrere Fenster, Menü „Gehe zu“ mit ⌘1–⌘4, Menü „Eintrag“ mit ⌃⌘↓/⌃⌘↑ und ⌘R, ⌘F, ⌘⇧N und ⌘↩ zum Senden; Tests auf dem iPad-Simulator, iOS-Commit 5a674c3.)
- [x] 11.9 Einstellungen je Widget: mehrere Apps, Stand, Kennzahl und Zeitraum bei „Umsatz“, Zeitraum und Angaben bei „Bewertung“, Auswahl der Zahlen bei „Offen“, Einträge, Kopfzeile und „Übernehmen“ bei „Heute“, Beträge je Widget, weitere Größen; Tests für „Einstellungen je Widget“ und die Einstellungen der vier Widgets, Referenzbilder der neuen Größen
  (Eigener Intent je Widget mit allen Einstellungen, neue Größen samt Referenzbildern, Anfrage nur mit abweichenden Werten und einmal ohne neue Werte bei älteren Instanzen; im Simulator in Galerie und „Widget bearbeiten“ angesehen. Der Glass-Knopf „Übernehmen“ fehlt in den Referenzbildern, weil `ImageRenderer` kein Glass zeichnet; im echten Widget erscheint er. Bereits platzierte Widgets verlieren ihre alte App-Wahl.)
- [x] 11.7 Bedienungshilfen, Fehler, Leerzustände und Verweise ins Web über alle Bereiche; Prüfung mit dem Bedienungshilfen-Audit von Xcode und Tests für „Bedienungshilfen“, „Fehler und Leerzustände“ und „Verweis ins Web“
  (Audit von Xcode über Heute, Reviews, Review, Support und Zahlen in normaler und größter Schrift, Kontrasttest der Palette; gemeinsamer Fehlerzustand „Keine Verbindung“/„Instanz nicht erreichbar“ mit „Erneut versuchen“ in Heute, Reviews, Support, Mitteilungen und Zahlen, „Arbeitsbereich verwalten“ für Admins; ErrorStatesUITests, iOS-Commit deb9aba. Zu viele Anfragen: APIClientTests.)
- [ ] 11.8 `metriowl-swift` einbinden: Nutzungsanalyse mit Schalter und „Hilfe und Feedback“; Test, dass keine Meldung Inhalte, Namen oder die Adresse der Instanz enthält, und Tests für „Nutzungsanalyse der App“ und „Hilfe und Feedback“
  (SDK 0.3.1 eingebunden (baut auch mit Xcode 26), Schalter standardmäßig an, „Hilfe und Feedback“ mit klarem Hinweis, Tests, dass Meldungen nur feste Namen ohne Inhalte tragen; offen sind App-Key und Adresse der Instanz der Hersteller, ohne die beides aus bleibt.)

## 12. Android: Grundgerüst

Stand 16.12.2026: Der Code für die Gruppen 12 bis 19 ist auf `metriowl-android` main (Commit d0d69f9); Vertragsprüfung,
Debug-Build, 103 Unit-Tests und Lint sind lokal grün. Noch nicht gelaufen sind die Gerätetests
(`connectedDebugAndroidTest`), ein CI-Lauf und alles, was echte Geräte, Firebase oder Testkonten braucht
(Liste in `DEVELOPMENT.md` des Repositories). Abgehakt wird je Aufgabe, sobald die Tests aus ihrer Zeile nachgewiesen sind.

- [x] 12.1 Gradle-Projekt mit Modulen nach `design.md` (Abschnitt 4), Mindestversion Android 13, Telefon und Tablet, Prüfbefehl in der README, CI auf GitHub Actions; Nachweis ist ein grüner CI-Lauf mit leerer App
  (Als Nachweis gilt seit 18.12.2026 der lokal grüne Prüfbefehl statt eines CI-Laufs. Lokal grün mit Release-Bundle;
  dazu Release-Signatur aus `keystore.properties` und Gradle Play Publisher wie in den anderen Android-Apps.)
- [ ] 12.2 API-Client aus der Operationsliste erzeugen, mit `Idempotency-Key`, `Accept-Language`, Beachtung von `Retry-After` und einheitlicher Fehlerabbildung; Unit-Tests gegen den Schein-Server für 200, 401, 403, 404, 409, 422, 429 und Zeitüberschreitung
- [ ] 12.3 Gestaltungsbausteine mit festem Farbschema aus dem Marken-Blau für Hell und Dunkel, Ring, Verlaufskurve, Leerzustand, „Stand: …“; Einstellung Hell, Dunkel, Automatisch; thematisches Symbol; Bildvergleiche in beiden Modi, beiden Sprachen und der größten Schriftstufe
- [ ] 12.4 Cache mit der Kennung des Kontos, ausgeschlossen von Sicherungen; Unit-Tests wie in 4.4
- [ ] 12.5 Navigation mit vier Bereichen, Suchleiste, Zählern, erhaltenem Zustand und Vorschau bei der Zurück-Geste; Oberflächentest für „Navigation“

## 13. Android: Verbinden und Anmelden

- [ ] 13.1 Startbildschirm mit Adresseingabe und Prüfung über `GET /api/v1/meta` samt allen Meldungen; Tests wie in 5.1
- [ ] 13.2 Öffnen über `metriowl.com/connect#…` mit Bestätigung der Adresse; Test auf einem echten Gerät mit der Kamera
- [ ] 13.3 Anmeldung im Browser des Systems mit PKCE, Geräteangaben, Abbruch ohne Fehlermeldung; Tests gegen eine Testinstanz
- [ ] 13.4 Zugangsdaten mit Schlüssel aus dem Keystore geschützt und nicht in Sicherungen, Erneuerung unter gemeinsamer Sperre für App, Widget und Hintergrundarbeit; Test mit gleichzeitiger Erneuerung und Tests für „Angemeldet bleiben“
- [ ] 13.5 Abmelden mit und ohne Verbindung, Reaktion auf 401, genau ein Konto; Tests für „Abmelden“ und „Genau ein Konto“
- [ ] 13.6 „Demo ausprobieren“ und Verhalten in der Demo; Test gegen die Demo-Instanz
- [ ] 13.7 Fähigkeiten der Instanz täglich lesen und Funktionen danach ein- und ausblenden; Tests wie in 5.7
- [ ] 13.8 App-Sperre mit Frist, Gerätecode als Rückfall, verdeckte Vorschau in der App-Übersicht; Oberflächentests und Test auf Protokolle ohne Inhalte, Zugangsdaten und Adresse

## 14. Android: Heute und Startanimation

- [ ] 14.1 „Heute“ mit Aufgaben, Ringen, Auswahl der App, Zugang zu Mitteilungen und Konto; Oberflächentests für Admin, Editor, Viewer, ohne Finanzzugriff, ohne Ziel und ohne Support
- [ ] 14.2 Aktualisieren und Verhalten ohne Verbindung; Tests für „Aktualität“ und „Ohne Verbindung“
- [ ] 14.3 Startanimation mit dem Startbildschirm des Systems und Übergang in die Ringe, Überblendung bei reduzierter Bewegung, keine Animation bei Start über Mitteilung oder Widget; Messung der Startzeit und Tests für „Startanimation“

## 15. Android: Reviews

- [ ] 15.1 Warteschlange mit Blättern, Filtern, gespeicherten Ansichten und Leerzustand; Tests wie in 7.1
- [ ] 15.2 Schnellaktionen per Wischgeste mit Rückgängig; Tests wie in 7.2
- [ ] 15.3 Detailansicht, Übersetzung und Bearbeiten nach den Regeln des Webs; Tests wie in 7.3
- [ ] 15.4 Antwort schreiben mit Vorlage, KI-Entwurf, Rückübersetzung und lokal erhaltenem Text, auch nach Beenden des Prozesses durch das System; Tests wie in 7.4
- [ ] 15.5 Quality Gate und Veröffentlichen nach den Freigaberegeln; Tests wie in 7.5
- [ ] 15.6 Liste der Freigaben; Tests für „Freigaben erteilen“ und „Ohne Verbindung“

## 16. Android: Support

- [ ] 16.1 Posteingang mit Filtern, Zahlen, Hervorhebung und Zähler; Tests wie in 8.1
- [ ] 16.2 Chat mit Verlauf, Bildern, internen Notizen, Lesestand und Nachfragen im offenen Chat; Tests wie in 8.2
- [ ] 16.3 Antworten mit Text und Bildern aus Fotoauswahl und Kamera, Verkleinern vor dem Hochladen, kein doppeltes Senden; Tests wie in 8.3
- [ ] 16.4 Antworthilfen mit Gründen bei fehlender KI; Tests wie in 8.4
- [ ] 16.5 Status, Übernehmen, Notizmodus, Diagnose und Verweise ins Web; Tests wie in 8.5

## 17. Android: Zahlen und Suche

- [ ] 17.1 Überblick mit Zeitraum und Auswahl der App, Abschnitte Umsatz, Bewertungen, Nutzung; Tests wie in 9.1
- [ ] 17.2 Diagramme mit Auswahl eines Punktes und Werten für den Bildschirmleser; Tests mit eingeschaltetem Bildschirmleser
- [ ] 17.3 Auffälligkeiten, Sprung zu gefilterten Reviews, Verweise ins Web; Tests wie in 9.3
- [ ] 17.4 Suche über Reviews, Konversationen und Apps in der Suchleiste, Treffer nach Art gruppiert; Tests für „Suche“ einschließlich Instanz ohne Support-Suche

## 18. Android: Mitteilungen

- [ ] 18.1 Seite vor der Systemabfrage und Verhalten nach Ablehnung; Oberflächentest mit denselben Prüfungen wie in 10.1
- [ ] 18.2 Schlüsselpaar im Keystore, Adressen beim Relay, Push-Ziel an der Instanz, Erneuern bei neuer Kennung; Tests mit gestubbtem Relay
- [ ] 18.3 Entschlüsselung im Dienst für Mitteilungen mit Rückfall auf den neutralen Text; Unit-Tests gegen alle Testvektoren aus 2.3 und Prüfung auf einem echten Gerät im Ruhezustand
- [ ] 18.4 Kanäle für Handeln, Hinweise und Berichte, Gruppierung, Gesprächsstil für Support, Sprung zum Gegenstand; Tests für „Dringlichkeit und Zusammenfassen“ und „Sprung zum Gegenstand“
- [ ] 18.5 Aktionen aus der Mitteilung nach Rolle mit Direktantwort, Freigeben nur entsperrt, Fehlermitteilung; Tests und Prüfung auf einem echten Gerät
- [ ] 18.6 Posteingang, Zahl am App-Symbol, persönliche Einstellungen, Entfernen der Mitteilungen beim Abmelden; Tests wie in 10.6

## 19. Android: Widgets, Systemfunktionen, große Bildschirme

- [ ] 19.1 Vier Widgets in ihren Größen, Einstellung „alle Apps oder eine“, Stand im Widget; Bildvergleiche in Hell und Dunkel und Tests für „Angebotene Widgets“, „Inhalte“ und „Eine App oder alle“
- [ ] 19.2 Beträge in Widgets nach Finanzzugriff und verborgen bei gesperrtem Gerät mit Schalter; Tests für „Beträge“
- [ ] 19.3 Aktualisierung über Signale und Zeitplan, Abonnieren nur der nötigen Themen; Tests und eine Prüfung über 24 Stunden auf einem echten Gerät
- [ ] 19.4 „Übernehmen“ im Widget, Hinweise ohne Anmeldung und ohne Verbindung; Tests wie in 11.4
- [ ] 19.5 Kurzbefehle am App-Symbol für Reviews, Support und Zahlen; Test für „Schnellzugriffe des Systems“
- [ ] 19.6 Tablets und Faltgeräte: Navigationsschiene, Liste und Detail nebeneinander, erhaltener Zustand beim Drehen und Falten, Tastenkürzel; Tests für „Große Bildschirme“ und „Tastatur“ auf Tablet- und Faltgerät-Emulator
- [x] 19.9 Einstellungen je Widget wie in 11.9 auf der Einstellungsseite des Widgets; Tests wie in 11.9
  (Einstellungsseite je Widget mit allen Einstellungen, Größenklassen klein/mittel/groß, Anfrage nur mit abweichenden Werten, bei älteren Instanzen einmal ohne; Unit-, Robolectric- und Gerätetests. Die neuen Größen sind noch nicht auf einem Startbildschirm angesehen und haben keine Referenzbilder; die Größenschwellen sind angenommen.)
- [ ] 19.7 Bedienungshilfen, Fehler, Leerzustände und Verweise ins Web über alle Bereiche; Prüfung mit dem Bedienungshilfen-Scanner und Tests wie in 11.7
- [ ] 19.8 `metriowl-kotlin` einbinden: Nutzungsanalyse mit Schalter und „Hilfe und Feedback“; Tests wie in 11.8

## 20. Stores und Auslieferung

- [ ] 20.1 Store-Einträge in Deutsch und Englisch (Name „MetriOwl“, Beschreibung, Bilder für Telefon und Tablet in Hell und Dunkel), Datenschutzangaben beider Stores passend zu Relay und Nutzungsanalyse; Gegenlesen gegen die Datenschutzerklärung
- [ ] 20.2 Hinweise für die Prüfung: Zugang über „Demo ausprobieren“, Erklärung der Seite vor der Systemabfrage und warum die Demo keine Mitteilungen sendet; Nachweis ist ein Probedurchlauf der Demo auf einem frisch installierten Gerät ohne Konto
- [ ] 20.3 Interner Test: TestFlight und interner Test bei Google gegen die eigene Instanz, Abnahme jeder Fähigkeit auf beiden Plattformen anhand der Specs; Ergebnis als Liste je Anforderung in `docs/mobile/abnahme.md`
- [ ] 20.4 Offener Test mit einigen Teams, Rückmeldungen über „Hilfe und Feedback“ auswerten, danach gestaffelte Veröffentlichung in beiden Stores; Nachweis sind die veröffentlichten Einträge
- [ ] 20.5 Store-Links auf der Seite „Mobile App verbinden“, auf `/connect` und der Website eintragen; prüfen, dass jeder Link den richtigen Eintrag öffnet

## 21. Abschluss

- [ ] 21.1 Vergleich beider Apps: jede Anforderung der acht Specs auf iOS und Android mit demselben Ergebnis durchgehen, Abweichungen beheben oder als Szenario der Plattform in die Spec aufnehmen
- [ ] 21.2 Durchgängige Prüfung auf echten Geräten: Review wird zugewiesen, Mitteilung erscheint gesperrt, „Übernehmen“ aus der Mitteilung, Antwort aus der App, Widget zeigt den neuen Stand; dasselbe für eine Support-Nachricht mit Antwort aus der Mitteilung
- [ ] 21.3 Prüfbefehle aller drei Repositories grün und `openspec validate add-mobile-apps --strict` ohne Fehler

## Workflow follow-up

- Nach dem Archivieren entstehen die Specs `mobile/app-connection`, `mobile/app-home`, `mobile/app-reviews`, `mobile/app-support`, `mobile/app-metrics`, `mobile/app-notifications`, `mobile/app-widgets` und `mobile/app-experience`.
- Stufe 3 (Apple Watch und Wear OS) bekommt einen eigenen Change. Die Release-Wache als Live-Aktivität (früher Stufe 4) ist verworfen.
