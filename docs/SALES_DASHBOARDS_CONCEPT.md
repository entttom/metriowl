# Konzept: Personalisierbare Übersicht, Einnahmen und anpassbare Verkaufsdiagramme

Stand 26.11.2026. **Umgesetzt** (alle drei Lieferstufen). Offene Prüfungen stehen in Abschnitt 13, die Umsetzung in
Abschnitt 14.

## 1. Ziel

* Die Übersicht (`/`) lässt sich pro Person anpassen, Admins können Team-Vorlagen vorgeben.
* Die Übersicht zeigt, wie viel Geld eingenommen wurde.
* Die Verkaufsseite (`/sales`) bekommt anpassbare Diagramme, z. B. „Einnahmen pro Tag nach App“.

## 2. Begriffe

| Begriff | Apple | Google Play |
|---|---|---|
| **Einnahmen** | Entwickleranteil laut Verkaufsbericht (`proceeds_total`, nach Provision, ohne Steuer), nur positive Zeilen | Hochgerechnet aus der Kundenzahlung (Abschnitt 5), nach Abrechnung ersetzt durch die echten Zahlen des Einnahmenberichts |
| **Rückerstattungen** | negative Zeilen (`units < 0`) | `Charge refund`-Zeilen bzw. hochgerechnet wie die Einnahmen |
| **Auszahlungen** | Finanzberichte (Apple-Geschäftsmonat) | Einnahmenbericht (Kalendermonat) |

Rückerstattungen werden **nie** von den Einnahmen abgezogen, sondern als eigene Kennzahl gezeigt.

## 3. Beträge anzeigen als

Einstellung **pro gespeicherter Ansicht** (Übersicht und `/sales`):

| Modus | Bedeutung |
|---|---|
| **Pro Währung** (Standard) | Originalbeträge, nichts umgerechnet (wie heute). Diagramme mit mehreren Währungen zeigen zuerst die Währung mit dem größten Anteil, mit Umschalter für die anderen. |
| **Umgerechnet in Zielwährung** | Alle Beträge in einer Währung, Tageskurs (Abschnitt 4). **Ohne Hinweise an den Zahlen** (kein „≈“, kein Kursdatum). Nur die Auswahl selbst erklärt in einem Satz, was sie tut. |
| **Tatsächliche Auszahlungen** | Apple-Finanzberichte und Google-Einnahmenberichte. Nur Takt „Monat“; Tag und Woche sind ausgegraut mit Begründung. |

* **Zielwährung:** Der Admin legt einen Team-Standard fest, jede Person kann für sich abweichen.
* Gespeichert bleiben immer die Originalbeträge; umgerechnet wird nur bei der Anzeige.

## 4. Wechselkurse

* Quelle: EZB-Referenzkurse, einmal täglich abgerufen (`ExternalHTTP.vendor_request/3`, neuer fester Vendor-Host),
  gespeichert in einer serverweiten Kurstabelle (keine Mandantentabelle; Migration im Fundament).
* Es gilt der Kurs des Berichtstags; gibt es keinen (Wochenende, Feiertag, noch nicht veröffentlicht), der letzte
  verfügbare davor, ohne Markierung.
* Eine Währung **ganz ohne Kurs** fällt nicht aus der Summe: Sie steht als eigene Zeile neben der Summe
  („+ 300 XYZ“).
* Demo-Modus: feste Kurse aus den Demodaten, kein Abruf.

## 5. Google Play: Hochrechnung

Googles täglicher Verkaufsbericht enthält nur die Kundenzahlung (mit Steuer, vor Googles Gebühr). Der echte Anteil
kommt erst mit dem Einnahmenbericht nach Monatsende. Darum:

* **Quote** = echter Anteil ÷ Kundenzahlung, aus den **letzten drei abgerechneten Monaten**.
* Stufen, die feinste verfügbare zuerst: App und Land → App → alle Google-Apps des Mandanten.
* **Noch kein abgerechneter Monat:** feste Quote **0,70** (15 % Gebühr, Steuer pauschal), bis der erste
  Einnahmenbericht da ist.
* Die Quote enthält Googles Umrechnung in die Auszahlungswährung; hochgerechnete Google-Beträge stehen deshalb auch im
  Modus „Pro Währung“ in der Auszahlungswährung.
* Rückerstattungen werden mit derselben Quote hochgerechnet.
* Kommt der Einnahmenbericht, ersetzen dessen Zahlen die Hochrechnung für diesen Monat, ohne Hinweis. Vergangene Werte
  können sich dadurch leicht verschieben.

## 6. Personalisierbare Übersicht

* Gleiches Prinzip wie die Ansichten von `/sales` (`Sales.DashboardLayout`/`Sales.Dashboards`): Blöcke verschieben,
  ausblenden, einklappen, Breite halb/voll; gespeichert pro Person.
* **Team-Vorlagen:** Admins legen sie an; wer eine wählt, bekommt eine eigene Kopie. Eine Vorlage kann
  „Standard für neue Mitglieder“ sein. Startvorlagen: **Support** (Reviews, Probleme), **Umsatz** (Einnahmen,
  Top-Apps, Ziel), **Alles**.
* **Blöcke:** die heutigen (Kennzahlen Reviews, Als Nächstes, Probleme, Zustand der Stores, Sicherung) und neu:
  * **Einnahmen:** gestern, 7 Tage, dieser Monat, jeweils mit Vergleich und kleiner Verlaufslinie; darunter klein die
    Rückerstattungen. Klick führt nach `/sales`.
  * **Top-Apps nach Einnahmen** (Top 3–5).
  * **Monatsziel mit Prognose** (Abschnitt 8).
  * **Angeheftete Diagramme** aus `/sales` (Abschnitt 7).
* **„Gestern“ ist die kleinste Einheit**, mit Datum: der letzte Tag, für den die Berichte da sind. Ein Feld „heute“
  gibt es nicht, weil die Stores mit Verzögerung liefern. Apple-Tage sind Pacific-Time-Tage, Google-Tage UTC; das wird
  hingenommen, nicht umgerechnet.
* Auf dem Handy werden Blöcke im Anpassen-Modus mit Pfeilen hoch/runter verschoben statt per Ziehen.
* Höchstens **12 Blöcke** pro Ansicht.

## 7. Diagramm-Block (`/sales`, anheftbar an die Übersicht)

Mehrfach pro Ansicht möglich (Blöcke brauchen dafür eigene Instanz-IDs). Einstellungen pro Block:

| Einstellung | Werte |
|---|---|
| Kennzahl | Einnahmen, Rückerstattungen, Downloads, Installationen, verkaufte Stück, aktive Abos, neue Abos, gekündigte Abos, MRR, Einnahmen pro Download, Einnahmen pro aktivem Nutzer |
| Aufgeteilt nach | nichts, App, Store, Land, Produkt, Art (Abo / In-App-Kauf / App-Kauf) |
| Darstellung | gestapelte Balken, Linien, Fläche, nach Wochentag (Muster über den Zeitraum) |
| Takt | Tag, Woche, Monat (Modus „Auszahlungen“: nur Monat); Zeitraum kommt aus dem Filter der Seite |
| Top N | 3, 5, 10 und „Rest“ |
| Vergleich | keiner, Zeitraum davor, Vorjahr (fehlen Vorjahresdaten: keine Linie statt Nulllinie) |
| Ebenen | Releases (Standard an), Bewertungsschnitt, Häufungen von 1-Stern-Bewertungen |

* **Bedienung:** Klick auf die Legende blendet eine Reihe aus/ein. Klick auf einen Balken öffnet den Tag im Detail:
  Einnahmen nach App, Produkt und Land, die Bewertungen dieses Tages und ein Link in die Rezensionen.
  Zoomen per Ziehen gibt es nicht.
* **Rückerstattungen** in einem Einnahmen-Diagramm: eigene Reihe als Balken unter der Nulllinie, App-Farbe heller.
* **Häufung von 1-Stern-Bewertungen:** mindestens doppelt so viele wie im Schnitt der letzten 30 Tage und mindestens 3
  an einem Tag.
* **Pro aktivem Nutzer** nur für Apps mit SDK der Nutzungsanalyse, sonst „—“.
* **MRR und Abo-Kennzahlen** folgen dem Beträge-Modus der Ansicht.
* Geteilt werden Diagramme nur über gespeicherte Ansichten, nicht per eigenem Link.
* Neue Vorlage in `DashboardLayout.presets/0`: **„Einnahmen pro Tag nach App“** (gestapelte Balken, Takt Tag,
  aufgeteilt nach App, Top 5 + Rest).

## 8. Prognose und Monatsziel

* **Prognose bis Monatsende:** aus den letzten 28 Tagen, Wochentage gewichtet; erst ab 14 Tagen Daten, sonst keine
  Prognose. Darstellung z. B. „bisher 820 €, Prognose etwa 1.400 €“.
* **Monatsziel nur fürs Team:** setzt ein Admin in den Verkaufseinstellungen, in der Zielwährung des Teams; optional
  zusätzlich pro App. Gemessen wird immer gegen die umgerechneten Einnahmen, auch wenn die Ansicht „pro Währung“ zeigt.
* Das Ziel gilt pro Monat und wird übernommen, bis jemand es ändert. Vergangene Monate behalten ihr damaliges Ziel.
* Audit: `sales.goal_updated`.

## 9. Rechte

* Alles mit Geld (Einnahmen, Rückerstattungen, Auszahlungen, MRR, Pro-Kopf-Werte, Ziel, Prognose) nur mit
  `Actor.financial?/1`. Ohne Finanzrechte fehlen diese Blöcke, auch wenn eine Team-Vorlage sie enthält, und Diagramme
  bieten nur Kennzahlen ohne Geld an.
* App-Sichtbarkeit wie bisher über `Sales.Access.scope/1`.
* Team-Vorlagen und Team-Zielwährung: nur Admins, auditiert.

## 10. Was beim Original bleibt

Berichte, Warnungen und MCP zeigen weiter die Originalbeträge pro Währung. Der CSV-Export liefert die Originalbeträge,
auf Wunsch zusätzlich eine Spalte mit den umgerechneten Beträgen.

## 11. Bewusste Abweichungen von bestehenden Produktregeln

`docs/inventory/sales.md`, „Hard product rules“, wird bei der Umsetzung angepasst:

* **Regel 1 (keine Schätzungen):** Ausnahme für die Google-Hochrechnung (Abschnitt 5) und die Prognose (Abschnitt 8).
* **Regel 3 (nie umrechnen):** bleibt der Standard; Umrechnung nur im gewählten Modus „Umgerechnet“ und für das
  Monatsziel.

## 12. Lieferstufen

Jede Stufe wird einzeln getestet und ausgeliefert.

1. **Grundlagen:** Kurstabelle und täglicher Abruf, Google-Hochrechnung, Kennzahlen Einnahmen und Rückerstattungen,
   Beträge-Modi, Zielwährung.
2. **Ansichten:** Diagramm-Block (mehrfach, alle Einstellungen außer Ebenen), personalisierbare Übersicht mit Vorlagen,
   Blöcke Einnahmen und Top-Apps, Anheften, Handy-Bedienung, Vorlage „Einnahmen pro Tag nach App“.
3. **Erweiterungen:** Prognose und Monatsziel, Ebenen (Releases, Bewertungen, 1-Stern-Häufungen), Tagesdetail,
   Vorjahresvergleich, Wochentag-Muster, Abo-Kennzahlen und MRR, Pro-Download- und Pro-Nutzer-Werte.

Zu jeder Stufe: Demodaten (mehrere Monate Einnahmen, Abrechnungen, Kurse), Texte in Deutsch und Englisch, Tests mit
zwei Mandanten. Am Ende README und Website.

**Später:** Tagesmeldung per Telegram/E-Mail („Gestern: 54 €, Top-App X“). **Verworfen:** Zoomen per Ziehen.

## 13. Vorab zu prüfen

* Spalten des Google-Einnahmenberichts an einem echten Bucket prüfen (der Parser ist bisher nicht an echten Daten
  geprüft), bevor die Hochrechnung darauf aufbaut.
* Ob Googles Verkaufsbericht Erstattungen enthält oder sie nur im Einnahmenbericht stehen.
* Definition von MRR aus den Apple-Abo-Berichten (aktive Abos × auf einen Monat umgelegter Anteil) und was Google dazu
  liefert.
* Wem die Speicherung der Übersicht-Ansichten gehört (Bereich `reviews`, dem `/` gehört, oder Fundament) und wie die
  Sales-Blöcke über eine Schnittstellenfunktion von `ReviewRelay.Sales` in die Übersicht kommen.

## 14. Umsetzung

| Teil | Module |
|---|---|
| Kurse | `Sales.ExchangeRate` (Tabelle `exchange_rates`, öffentliches Schema), `Sales.FX`, `Sales.FX.Fetch`, `Sales.FX.Parser`, `Workers.ExchangeRates` (Cron alle 6 Stunden) |
| Einnahmen, Hochrechnung | `Sales.Earnings`, `Sales.ChartQuery` |
| Diagramme | `Sales.Charts`, `ReviewRelayWeb.SalesLive.ChartBlock`, Hook `SalesChart` (Klick/Enter öffnet das Tagesdetail) |
| Block-System | `Sales.DashboardLayout` (Scopes `:sales` und `:home`, Diagramm-Blöcke `chart-…`, höchstens 12 sichtbar) |
| Übersicht | `Sales.HomeViews` (`sales_dashboards` mit `scope: "home"`, `default_template`), `Sales.Home`, `ReviewRelayWeb.SalesLive.HomeBlocks`, `ReviewRelayWeb.DashboardLive` |
| Zielwährung, Ziel | `Sales.SalesPreference`, `Sales.Preferences`, `Sales.SalesGoal`, `Sales.Goals`, Seite `/settings/sales/goals` |
| Aktive Nutzer | `ProductAnalytics.Signals.daily_active/5` |

Audit-Ereignisse: `sales.goal_updated`, `sales.target_currency_updated`, `sales.home_template_published`,
`sales.home_template_deleted`, `sales.home_template_default`.

Abweichungen vom Konzept:

* „Einnahmen" der App Store-Zahlen sind die Erlöse der positiven Zeilen (`proceeds + refund_proceeds`), Erstattungen
  die Erlöse der erstatteten Zeilen.
* MRR wird aus den App-Store-Abo-Verkäufen mit Laufzeit berechnet (Google meldet keine Laufzeit); aktive und
  gekündigte Abos kommen aus den Apple-Abo-Berichten.
* Ein Kurs gilt bis zu 10 Tage weiter (Wochenenden, Feiertage); eine Währung, die die EZB nicht (mehr) führt, wird
  getrennt angezeigt („Nicht umgerechnet").
