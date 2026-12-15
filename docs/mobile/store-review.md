# MetriOwl: Store-Einträge und Freigabe

**Entwurf für iOS und Android. Nicht eingereicht oder veröffentlicht.** Zu
[1.3, 1.4 und 20.1–20.5](../../openspec/changes/add-mobile-apps/tasks.md).
Die Texte beschreiben den geplanten Funktionsumfang. Vor Übernahme jede Aussage mit dem
signierten Build, der [Abnahme](abnahme.md) und den veröffentlichten Datenschutzhinweisen
abgleichen. Hier sind keine Konten, Signaturen, Screenshots oder Freigaben nachgewiesen.

## 1. Store-Texte (20.1)

### Deutsch

- Name: **MetriOwl**
- App Store, Untertitel: **Reviews, Support und Zahlen**
- Google Play, Kurzbeschreibung: **Beantworte Reviews und Supportanfragen und verfolge die Zahlen deiner Apps.**

**Beschreibung für beide Stores** (als Klartext übernehmen)

Welche Reviews warten auf dich? Hat jemand auf deine letzte Supportnachricht geantwortet?
In „Heute“ siehst du, was als Nächstes ansteht. Tippe auf einen Eintrag, um direkt beim
Review oder im Chat weiterzumachen.

- **Reviews:** Übernimm eine Bewertung, lies frühere Antworten und passe eine Vorlage an.
  Wenn dein Team Antworten vor der Veröffentlichung prüft, reiche deinen Text zur Freigabe ein.
- **Support:** Antworte mit Text oder Bild. Halte in einer internen Notiz fest, was dein
  Team noch prüfen soll.
- **Zahlen:** Vergleiche Bewertungen, Verkäufe und Nutzung über 7, 30 oder 90 Tage.
  Mit Finanzzugriff siehst du auch Umsätze.
- **Mitteilungen und Widgets:** Lass dich über neue Aufgaben informieren oder sieh auf dem
  Home-Bildschirm nach, wie viele Reviews noch offen sind.

Wähle „Demo ausprobieren“, um MetriOwl mit Beispieldaten kennenzulernen. Dafür brauchst
du kein Konto. Für die Arbeit im Team verbindest du die App mit der MetriOwl-Instanz
deines Teams. Welche Funktionen du siehst, hängt von der Einrichtung und deinen Rechten ab.
Deinen Arbeitsbereich verwaltest du im Browser.

### English

- Name: **MetriOwl**
- App Store subtitle: **Reviews, support and numbers**
- Google Play short description: **Reply to reviews and support messages and see how your apps are doing.**

**Description for both stores** (copy as plain text)

Which reviews need a reply? Has a customer written back? Today shows what needs your
attention. Tap an item to go straight to the review or conversation.

- **Reviews:** Pick up a review, look up past replies and adapt a template. If your team
  checks replies before publication, send your draft for approval.
- **Support:** Reply with text or an image. Leave an internal note so your team knows
  what to check next.
- **Numbers:** Compare ratings, sales and usage over 7, 30 or 90 days. If you have
  financial access, you can also see revenue.
- **Notifications and widgets:** Get notified about new tasks or check your Home Screen
  to see how many reviews are still open.

Choose “Try the demo” to explore MetriOwl with sample data. No account is needed for the
demo. To work with your team, connect the app to your team’s MetriOwl instance. Available
features depend on your team’s setup and your permissions. Manage your workspace in the browser.

## 2. Hinweise für die Prüfung (20.2)

### Deutsch

1. Starte die App und wähle „Demo ausprobieren“. Wähle im Systembrowser „Eigene Demo
   starten“ und bestätige das Gerät. Du brauchst weder ein Teamkonto noch einen eigenen Server.
2. Öffne in der App unter „Heute“ ein Review und entwirf eine Antwort. Sieh dir unter
   „Support“ einen Chat an und wechsle unter „Zahlen“ den Zeitraum.
   Die Demo verwendet Beispieldaten, die regelmäßig zurückgesetzt werden.
3. Die Demo sendet keine Push-Mitteilungen und fragt deshalb nicht nach der Berechtigung.
   Bei einer Team-Instanz mit Geräte-Push erklären wir vor der ersten Systemabfrage,
   wofür Mitteilungen verwendet werden, etwa für zugewiesene Reviews. „Weiter“ öffnet direkt
   die Systemabfrage. Erst dort entscheidest du. Bei Ablehnung bleibt die App nutzbar,
   einschließlich des Posteingangs in der App.

### English

1. Launch the app and choose “Try the demo”. In the system browser, choose “Start your own demo”
   and confirm the device. You don’t need a team account or your own server.
2. Back in the app, open a review from Today and draft a reply. Open a conversation in
   Support and change the date range in Numbers. The demo uses sample data that resets regularly.
3. The demo does not send push notifications, so it never requests notification permission.
   On a team instance with device push enabled, a screen explains what notifications are for,
   such as a review assigned to you. “Continue” immediately opens the system prompt. You make
   your choice there. If you decline, the app still works, including its notification inbox.

### Probedurchlauf vor Einreichung

- [ ] Je Plattform eine saubere Installation ohne gespeicherte Sitzung oder Browser-Anmeldung
  verwenden. Beide Sprachfassungen vom Start bis zur Rückkehr aus dem Browser durchgehen.
  Für den Rücksprung `com.metriowl.app:/oauth/callback` und die Anmeldung mit PKCE prüfen.
- [ ] Gegenprobe mit Abbruch: zurück zum Start ohne Fehlermeldung. Demo erneut starten,
  Beispieldaten öffnen, Beschriftungen oben abgleichen, abmelden. Keine Push-Abfrage, keine
  Geräte-Push-Anmeldung und kein Versand an echte Nutzer oder Stores.
- [ ] Auf einer separaten Testinstanz ohne bisherige Berechtigungsentscheidung die Erklärung
  prüfen: nur „Weiter“, kein „Erlauben“, „Später“ oder Schließen. Ablehnen, Posteingang öffnen,
  neu starten, keine Wiederholung. Danach in den Systemeinstellungen erlauben und Empfang
  testen. Ohne `device-push` darf die Abfrage nicht erscheinen.
- [ ] Je Plattform Build, Betriebssystem, Datum, Sprache und Ergebnis bei C04–C05 und N01–N03
  in der [Abnahme](abnahme.md) festhalten. Fehlt im Kandidaten ein Schritt oder benötigt die
  Prüfung zusätzliche Zugänge, Einreichung stoppen und Prüfhinweise korrigieren. Keine
  persönlichen Konten oder Zugangsdaten in die Hinweise schreiben.

## 3. Screenshots (20.1)

Je Plattform und Sprache die vier Motive auf Telefon und Tablet aufnehmen, jeweils hell und
dunkel. Das ergibt 64 Originale. Für jeden Store nur die eigene Oberfläche und passende
Geräteklasse verwenden. Bei weiteren geforderten Größen neu aufnehmen. Die ersten vier Bilder
im Eintrag abwechselnd in Hell und Dunkel zeigen, damit beide Modi sichtbar sind.

| Nr. | Aufnahme mit Beispieldaten | Optionale Bildzeile DE | Optional caption EN |
| --- | --- | --- | --- |
| 01 | Heute: Zuweisungen und ungelesene Chats, beide Ringe | Was wartet heute auf dich? | What needs your attention today? |
| 02 | Review mit bearbeitetem Entwurf vor dem Versand | Vom Review zur Antwort | From review to reply |
| 03 | Support: Chat und deutlich getrennte interne Notiz | Eine Notiz nur für dein Team | A note just for your team |
| 04 | Zahlen: 30 Tage, Sternverteilung mit gewähltem Wert | Wie haben sich die Bewertungen verändert? | How have ratings changed? |

- **Apple:** Beispielsweise iPhone 1320 × 2868 und iPad 2064 × 2752 Pixel im Hochformat.
  Vor Export die [zulässigen Displaygrößen](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)
  mit dem ausgewählten Gerät abgleichen.
- **Google Play:** Telefon z. B. 1080 × 1920, Tablet z. B. 1920 × 1080 Pixel im Querformat
  mit sichtbarer Liste und Detailansicht. Die [Vorgaben für Vorschaumaterial](https://support.google.com/googleplay/android-developer/answer/9866151?hl=en)
  pro Geräteklasse sowie App-Symbol und Feature-Grafik separat prüfen.
- **Kontrolle:** `<Plattform>/<Sprache>/<Gerät>/<Modus>/<Nr>.png` mit Buildnummer im
  Abnahmeprotokoll referenzieren. Keine Kunden-, Kontakt- oder Anmeldedaten, Instanzadressen,
  echten Umsätze, QR-Codes oder fremden Mitteilungen. Keine nachgebaute UI. Sprachmischung,
  abgeschnittene Texte, Kontrast, Währungsformat und Aussage jeder Bildzeile prüfen.


## 4. Datenschutzangaben vor der Einreichung (20.1)

**Arbeitsblatt, keine abschließende Erklärung.** Die App verbindet sich mit einer vom Team
gewählten Instanz. Die Nutzungsanalyse der **MetriOwl-App selbst** und „Hilfe und Feedback“
senden Daten dagegen an den Hersteller. Das ist nicht der Support-Posteingang des Teams.
Mit dem [Relay-Vertrag](../MOBILE.md), den [SDK-Datenflüssen](../SUPPORT_SDK.md#privacy-declarations-app-store-and-google-play)
und der [Analyse-Dokumentation](../PRODUCT_ANALYTICS_PRIVACY.md) gegenprüfen.

| Datenfluss und Zweck | App Store: zu prüfende Datentypen | Google Play: zu prüfende Datentypen |
| --- | --- | --- |
| Team-Instanz: Anmeldung im Systembrowser, Gerät und Sitzung zuordnen. Kein Passwort in der App. Kontodaten und Empfänger tatsächlich ermitteln. | User ID, Device ID, ggf. Email Address; App Functionality | User IDs, Device or other IDs, ggf. Email address; Account management / App functionality |
| Team-Instanz: Antworten, Notizen und angehängte Bilder. Bei Veröffentlichung auch zum gewählten Store. Für optionale KI-Hilfen den tatsächlich konfigurierten Dienst berücksichtigen. | Emails or Text Messages, Other User Content, Photos or Videos; App Functionality | Other in-app messages, Other user-generated content, Photos; App functionality |
| Geräte-Push: Relay verarbeitet APNs-/FCM-Token und Zustellmetadaten, leitet an Apple bzw. Google weiter. Inhalt für das Gerät verschlüsselt, Relay ohne Datenbank. | Device ID; App Functionality. Speicherung bei Instanz und Diensten getrennt bewerten. | Device or other IDs; App functionality. Flüchtige Verarbeitung und Speicherung getrennt bewerten. |
| Hersteller: Nutzungsereignisse wie „Antwort gesendet“, Zeitpunkt, Sitzungs- und ggf. Installationskennung, technische Geräte- und Versionsangaben. Keine Namen von Apps, Adressen der Team-Instanz oder Nachrichten. | Product Interaction, ggf. Device ID; Analytics | App interactions, ggf. Device or other IDs; Analytics |
| Hersteller: „Hilfe und Feedback“, Registrierung mit Installationskennung, freiwillige Texte, Bilder und freigegebene Diagnose. | Customer Support, Photos or Videos, Device ID, Other Diagnostic Data; App Functionality | Other in-app messages, Photos, Device or other IDs, Diagnostics; App functionality |

**Vor jeder Abgabe prüfen:**

- [ ] Je Plattform die tatsächlich eingebundenen SDKs und ihre Versionen, Manifest, Zielserver,
  bei der ersten Nutzung gesendete Felder, Speicherung, Aufbewahrung und Löschwege abgleichen.
  Nur Feldnamen und Zwecke dokumentieren. Auch Demo, Push-Ablehnung, Hintergrund, Widgets und
  die Rückkehr aus dem Browser testen. Anzeige eines Team-Umsatzes allein ist kein Beleg für
  eine Übertragung von Finanzdaten an den Hersteller.
- [ ] Analyse laut Design standardmäßig an, jederzeit abschaltbar. Vor dem ersten Ereignis
  klären, ob eine Einwilligung erforderlich ist. Wenn ja, vor Zustimmung nichts senden.
  Abschalten muss sofort wirken, auch für wartende Ereignisse. Diagnose nur nach Freigabe.
  Bei Verknüpfbarkeit über die Installationskennung nicht pauschal „anonym“ angeben.
- [ ] **Apple:** Je Datentyp Sammlung, Zweck, Verknüpfung und Tracking im
  [App-Privacy-Formular](https://developer.apple.com/app-store/app-privacy-details/)
  prüfen. Kontogebundene Daten und wiedererkennbare Support-Installationen als verknüpft
  behandeln. „Kein Tracking“ nur nach Prüfung aller SDKs und Empfänger. Datenschutzbericht
  des Archivs einschließlich Erweiterungen, `PrivacyInfo.xcprivacy` und API-Gründen abgleichen.
- [ ] **Google Play:** Im [Data-Safety-Formular](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)
  pro Typ Sammlung, Weitergabe, Zweck, verpflichtende oder optionale Erhebung und flüchtige
  Verarbeitung prüfen. Ausnahmen für Dienstleister oder nutzerinitiierte Weitergabe nicht
  pauschal anwenden. Transportverschlüsselung, Löschanfragen und ggf. Kontolöschung prüfen.
  Abschaltbare Analyse allein macht einen auch für die Anmeldung nötigen Datentyp nicht optional.
- [ ] Die im Build und Store verlinkten Texte in [Deutsch](https://metriowl.com/de/datenschutz/)
  und [Englisch](https://metriowl.com/en/privacy/) ohne Anmeldung aufrufen. Empfänger,
  Schalter, Speicherfristen, Löschung und Kontakt mit beiden Formularen vergleichen.
  Unterschiede oder ungeklärte Einwilligung blockieren die Einreichung.

## 5. Konten und signierte Ersttests

Jede Änderung an Konten, Stores, Relay, DNS und Website braucht vorher die einzelne Freigabe
des Betreibers. Vorhandene Kennungen und Schlüssel zuerst abgleichen, insbesondere die für
Aufgabe 1.5 bereits eingerichteten Relay-Zugänge. Keine Schlüssel auf Verdacht ersetzen.
Schlüssel, Zertifikatsdateien, Tokens und Zugänge gehören weder ins Repository noch in Belege.

### Apple (1.3)

- [ ] App-ID `com.metriowl.app` sowie `com.metriowl.app.widgets` und
  `com.metriowl.app.notifications` im richtigen Team zuordnen. App-Gruppe
  `group.com.metriowl.app` und Schlüsselbund-Gruppe `$(AppIdentifierPrefix)com.metriowl.app.shared`
  in der App und beiden Erweiterungen abgleichen.
- [ ] Push Notifications, Time Sensitive Notifications und `applinks:metriowl.com` einrichten.
  APNs-Schlüssel und Relay-Zuordnung bestätigen, nur falls erforderlich separat bereitstellen.
  Tatsächliche Berechtigungen der signierten App und Erweiterungen prüfen, nicht nur das Projekt.
  APNs-Umgebung des jeweiligen Builds mit dem Relay abgleichen.
- [ ] **Nachweis 1.3:** Signierten leeren Build auf einem echten Gerät installieren und starten.
  Datum, Gerät, OS, Buildnummer und Ergebnis protokollieren. Simulator oder unsignierter Build
  genügt nicht. Den späteren Kandidaten über TestFlight erneut prüfen.

### Google (1.4)

- [ ] Paket `com.metriowl.app` in Play Console und im zugehörigen Firebase-Projekt abgleichen.
  Ausschließlich Cloud Messaging vorsehen. Keine zusätzlichen Analyse- oder Werbeprodukte
  aktivieren. FCM-Projekt und Relay-Zuordnung bestätigen.
- [ ] Play App Signing und Upload-Schlüssel auseinanderhalten. Für App Links den SHA-256-Abdruck
  des **App-Signaturschlüssels** aus Play verwenden, nicht den des Upload-Schlüssels.
- [ ] **Nachweis 1.4:** Signiertes leeres App Bundle im internen Test bereitstellen, als Tester
  aus Play installieren und starten. Datum, Gerät, Android-Version, Track, Versionscode und
  Ergebnis festhalten. Ein lokal installiertes Debug-APK ersetzt diesen Nachweis nicht.

## 6. Vom internen Test zu öffentlichen Links

| Schritt | Entscheidung und erforderlicher Beleg | Stand |
| --- | --- | --- |
| 20.3 Interner Test | TestFlight und interner Play-Test gegen dieselbe eigene Testinstanz. [Abnahme](abnahme.md) je Anforderung, Geräteabläufe und Prüfläufe dokumentieren. | offen |
| 20.4 Teamtest | Nach Freigabe einige Teams zum offenen Test einladen. Rückmeldungen über „Hilfe und Feedback“ nach Plattform, Build und Auswirkung zusammenfassen. Fehler beheben und auf dem neuen Build nachprüfen. | offen |
| 20.4 Freigabe | Texte, Bilder und Formulare vom Betreiber freigeben lassen. Bei Datenverlust, falschem Empfänger, Rechteverletzung oder doppeltem Versand stoppen. Build, Datum, Freigabeentscheidung und beide öffentlichen Einträge festhalten. | offen |
| 20.5 Links | Erst nach öffentlicher Verfügbarkeit pro Plattform aktivieren und alle Einstiege unten testen. | offen |

Die erste Version über wachsende Testgruppen erproben, dann ausdrücklich für die vereinbarten
Märkte freigeben. Die prozentweise Auslieferung von **Updates** bei
[Apple](https://developer.apple.com/help/app-store-connect/update-your-app/release-a-version-update-in-phases)
und [Google](https://support.google.com/googleplay/android-developer/answer/6346149?hl=en)
ist kein Ersatz für diese Staffelung der ersten Veröffentlichung.

### Öffentliche Links prüfen (20.5)

- [ ] Für Universal Links und App Links die öffentlich ausgelieferten Zuordnungsdateien mit
  den signierten Apps abgleichen. Im Website-Build `METRIOWL_ANDROID_SHA256` mit dem
  Play-Signaturabdruck in Doppelpunkt-Schreibweise abgleichen. Bei mehreren Abdrücken mit
  Komma trennen.
- [ ] Erst mit bestätigter öffentlicher Zielseite die numerische App-Store-ID über
  `METRIOWL_IOS_APP_ID` bzw. den Play-Eintrag über `METRIOWL_GOOGLE_PLAY_LIVE=1` für
  Website-Build und Instanz freigeben. Kein TestFlight-, Testtrack- oder Platzhalter-Link.
- [ ] Jeweils auf Deutsch und Englisch testen: „Mein Konto → Mobile App verbinden“
  (`/settings/mobile`), `https://metriowl.com/connect` und die Website. Beide Links ohne
  Testkonto öffnen und Name, Anbieter und App-ID bzw. Paket mit dem freigegebenen Eintrag
  abgleichen. Pro Einstieg, Sprache und Store Ziel und Datum belegen.
- [ ] QR mit und ohne installierte App prüfen. Der Adressteil hinter `#` bleibt auf dem Gerät
  und darf weder an die Website noch an Analysedienste oder Stores gelangen. Mit App muss die
  Adresse vor Anmeldung bestätigt werden. Bei falschem Store-Ziel die betroffene Verlinkung
  nach Rücksprache wieder deaktivieren.
