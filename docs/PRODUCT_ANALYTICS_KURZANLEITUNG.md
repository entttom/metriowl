# Nutzungsanalyse – Kurzanleitung für Administratoren

So aktivierst du die Nutzungsanalyse für eine neue App. Ausführlich (englisch): [`PRODUCT_ANALYTICS.md`](PRODUCT_ANALYTICS.md),
SDK-Anleitungen: [`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md) (englisch; empfohlen ist das MetriOwl SDK, das Aptabase-SDK bleibt möglich), In-App-Support und Push: [`SUPPORT_SDK.md`](SUPPORT_SDK.md), Datenschutz:
[`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md).

1. **Schlüssel erstellen:** *Einstellungen → Nutzungsanalyse → App-Schlüssel* → App und Plattform (iOS/iPadOS, macOS,
   Android) wählen → *Schlüssel erstellen* → *Kopieren*. Der Schlüssel (`A-SH-…`) steckt später in der App und ist
   deshalb **öffentlich**: Er erlaubt nur das Senden von Ereignissen dieser App, nie das Lesen von Daten. Für Web-Apps
   die Plattform *Web* wählen, für Desktop-Apps *Windows*/*Linux* oder *Andere*.
2. **SDK einbinden:** das MetriOwl SDK (empfohlen, siehe SDK-Anleitung) oder das offizielle Aptabase-SDK unverändert hinzufügen (Swift Package
   `https://github.com/aptabase/aptabase-swift`, Android `com.github.aptabase:aptabase-kotlin:0.1.0` über JitPack) und mit
   dem Schlüssel und der Adresse dieses Servers als `host` initialisieren. Die Seite *Nutzungsanalyse → SDK einbinden*
   (`/usage/setup`) führt Schritt für Schritt durch iOS/iPadOS, macOS, Android und Web (`@aptabase/web`) – mit deinem
   Host und dem echten Schlüssel zum Kopieren – und verlinkt die übrigen Aptabase-SDKs (Flutter, React Native, .NET
   MAUI, Electron, Tauri, Unity, Unreal).
3. **Installationskennung (empfohlen):** Die App erzeugt einmalig eine zufällige UUID, speichert sie lokal (ohne Backup)
   und sendet sie bei jedem Ereignis als Eigenschaft `installation_id`. Ohne sie zeigt MetriOwl nur Sitzungen –
   aktive Installationen und Retention sind dann „nicht verfügbar“.
4. **Funktionen festlegen (optional):** *Einstellungen → Nutzungsanalyse → Funktionen* – Schlüssel wie im
   `feature_state`-Ereignis (z. B. `absences`) und die Nutzungsereignisse (z. B. `absence_created`). Die App meldet den
   vollständigen Zustand als `feature_state` (Werte `1`/`0`) beim ersten Start, nach jeder Änderung und höchstens einmal
   täglich.
5. **Prüfen:** *Nutzungsanalyse* öffnen, bei Debug-Builds im Filter *Builds* „Nur Debug-Builds“ wählen. Ereignisse
   erscheinen nach wenigen Sekunden.

Weitere Aufgaben:

* **Schlüssel rotieren:** *Rotieren* erzeugt einen neuen Schlüssel; der alte gilt je nach Auswahl noch 0, 7, 30 oder
  90 Tage weiter (für App-Versionen, die ihn noch enthalten). *Pausieren* lehnt Ereignisse vorübergehend ab (403),
  *Widerrufen* endgültig (401).
* **Fehlerberichte** (`trackError` des SDKs): erscheinen im Reiter *Fehler* – gruppiert, mit Stacktrace, Filtern und
  Sprung zur Sitzung. Optional beim Schlüssel unter *Bearbeiten* eine generische Telemetriequelle wählen; sie werden
  dann zusätzlich als Telemetrie-Signale geführt. Tageslimit unter *Aufbewahrung und Limits*.
* **Tägliche Nutzer und GeoIP:** *Aufbewahrung und Limits* – „Tägliche Nutzer zählen“ (Hash aus IP-Adresse und
  User-Agent mit täglich wechselndem Salt, standardmäßig an) und „Land und Region bestimmen“ (standardmäßig aus; dann
  in den Datenschutzangaben der Stores „ungefährer Standort“ angeben). Die IP-Adresse wird nie gespeichert.
* **Übersicht anpassen:** *Anpassen* auf der Übersicht – Blöcke verschieben, ein-/ausklappen, ausblenden, Breite
  ändern; *Ereignisse vergleichen* zeigt bis zu 8 Ereignisse nebeneinander. Gilt pro Nutzer.
* **Alle Apps:** Ohne gewählte App vergleicht die Übersicht die Apps (*Apps im Vergleich*). Versionen, Builds und der
  Versionsfilter erscheinen, sobald eine App gewählt ist; *Retention* zeigt immer eine App.
* **Sitzungen:** Reiter *Sitzungen* – vergangene Sitzungen mit Dauer, Gerät und Land, Ablauf jeder Sitzung.
* **Abgewiesene Anfragen:** bei jedem App-Schlüssel die Abweisungen der letzten 7 Tage nach Grund.
* **Aufbewahrung:** Rohdaten 180 Tage (60–730), Tagesaggregate ohne Kennungen unbegrenzt (oder 365–3650 Tage).
* **Löschen auf Anfrage:** *Daten auf Anfrage löschen* – alles zu einer Installationskennung oder alle Analytics-Daten
  einer App.
* **Feature-Flags:** *Einstellungen → Nutzungsanalyse → Feature-Flags* – Schlüssel, Wert und Builds (alle, Release,
  Debug). Apps lesen sie mit ihrem App-Schlüssel unter `GET /api/v0/feature-flags`. Werte sind für jeden mit dem
  Schlüssel lesbar – keine Geheimnisse eintragen.
* **Live-Ansicht:** Reiter *Live* – die letzten 30 Minuten, alle 10 Sekunden aktualisiert, mit Sitzungsdetails.
* **Rohdaten-Export:** im CSV-Export-Menü und im Reiter *Export* (pro Monat, nur Admins) als CSV oder JSON Lines, mit
  Sitzungs- und Installationskennungen; jeder Export steht im Aktivitätsprotokoll.
* **API und MCP:** API-Token mit der Berechtigung *Nutzungsanalyse lesen* (`usage:read`) für `/api/v1/usage/*` und
  die MCP-Werkzeuge `usage_*`.
