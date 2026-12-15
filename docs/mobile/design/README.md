# Gestaltungsvorgaben der MetriOwl-Apps

Gemeinsame Vorgaben für `metriowl-ios` und `metriowl-android` (Change `add-mobile-apps`, Aufgabe 2.4; Entscheidungen
in `design.md`, Abschnitte 11 und 12). Beide App-Repositories verlinken diese Seite. Bedienelemente kommen
unverändert vom System (Liquid Glass, Material 3); die Marke steckt in Blau, Eule, Ringen und Diagrammen.

| Datei | Inhalt |
|---|---|
| [`colors.json`](colors.json) | Farben für Hell und Dunkel, erzeugt aus `assets/css/tokens.css` (ein Servertest hält sie aktuell) |
| [`owl.svg`](owl.svg) | Die Eule als Vektor (App-Symbol, Leerzustände), identisch mit dem Symbol der Weboberfläche |
| [`owl-launch.svg`](owl-launch.svg) | Erstes Bild der Startanimation: Augen geschlossen, Teile mit `id` benannt |
| [`../push-vectors.json`](../push-vectors.json) | Testvektoren für die Entschlüsselung der Mitteilungen |
| [`../operations.txt`](../operations.txt) | API-Operationen, aus denen die Apps ihren Client erzeugen |

## Farben

`colors.json` hat die Schlüssel `brand`, `light` und `dark`. Die Apps nehmen die Werte ihres Modus (Hell, Dunkel oder
Automatisch nach System, wählbar in der App).

| Token | Verwendung in den Apps |
|---|---|
| `brand` (`#4361ee`) | Fläche des App-Symbols und der Eule; nicht für Text |
| `accent` | Akzentfarbe: Tint, ausgewählte Elemente, Fortschritt in Ringen, Kurven der eigenen Kennzahl |
| `accent-solid`, `on-accent` | gefüllte Hauptschaltfläche und ihr Text, wo das System eine eigene Füllung zulässt |
| `accent-soft`, `accent-line` | Spur der Ringe, Hervorhebung ungelesener Einträge, Rahmen von Hinweisen |
| `bg`, `panel`, `panel2`, `panel3` | Hintergrund, Karten, verschachtelte Flächen; auf iOS nur, wo kein Systemmaterial liegt |
| `line`, `line-strong` | Trennlinien, Achsen, Gitter der Diagramme (`line`) |
| `text`, `text-secondary`, `muted` | Haupttext, Nebentext, Stand-Zeile „Stand: …“ |
| `success`, `warning`, `danger`, `info` (+ `-bg`) | Statusfarben wie im Web: gut, Warnung, kritisch, Hinweis. Immer zusammen mit Symbol oder Wort, nie Farbe allein |
| `neutral-bg` | neutrale Statusmarke (z. B. „Erledigt“) |
| `star` | Sterne der Bewertungen |
| `chart-1` … `chart-8` | Reihen in Diagrammen, fest nach Platz, nie im Kreis; mehr als acht Reihen werden zu „Sonstige“. Text trägt nie eine Reihenfarbe |

Android verwendet ein festes Farbschema aus diesen Werten (keine dynamischen Systemfarben); das thematische Symbol
auf dem Home-Bildschirm folgt dem System. Kontraste: Text auf `bg` und `panel` erfüllt in beiden Modi WCAG AA, weil
dieselben Paare im Web geprüft sind; neue Paare prüfen die Apps mit ihren Bedienungshilfen-Werkzeugen.

## Schrift und Zahlen

Schrift des Systems in allen Größen, dynamische Schriftgrößen ohne abgeschnittene Texte. Kennzahlen mit Ziffern fester
Breite (iOS `.monospacedDigit()`, Android `FontFeature "tnum"`). Beträge und Zahlen in der Sprache der App formatiert,
Währung wie vom Server geliefert.

## Ringe

Ringe zeigen Verhältnisse; auf „Heute“ stehen zwei nebeneinander, gleich groß.

| Teil | Vorgabe |
|---|---|
| Spur | voller Kreis in `accent-soft` |
| Fortschritt | Bogen in `accent`, beginnt oben (12 Uhr), läuft im Uhrzeigersinn, runde Enden; bei 100 % und mehr voller Kreis in `success` |
| Strichstärke | 12 % des Durchmessers |
| Mitte | Wert in Ziffern fester Breite (Bewertung `4,6`, Quote `72 %`), darunter klein die Einheit |
| Unter dem Ring | Bezeichnung und Veränderung (`+0,1`, `−18 %`) mit Pfeil; Farbe nur über Symbol plus `success`/`danger` |
| Bildschirmleser | ein Element: „Bewertung 4,6 von 5, plus 0,1 in 30 Tagen“ |

Linker Ring: durchschnittliche Bewertung der letzten 30 Tage (Anteil = Wert / 5). Rechter Ring: Fortschritt zum
Umsatzziel des Monats; ohne Finanzzugriff oder ohne Ziel die Antwortquote der letzten 30 Tage (Spec
`mobile/app-home`, „Kennzahlen als Ringe“). Leere Daten: nur die Spur, in der Mitte „–“.

## Kurven

Verläufe als Linie in `accent` (eigene Kennzahl) bzw. `chart-n` (mehrere Reihen), Fläche darunter mit 12 % Deckkraft,
Gitter in `line`. Auswahl eines Punktes per Finger mit Wert und Datum; jeder Punkt ist für den Bildschirmleser
vorlesbar.

## Eule und Leerzustände

`owl.svg` (512 × 512) ist das Symbol der Weboberfläche. Leerzustände zeigen die Eule klein (etwa 64 pt/dp) über
einer Zeile, die den Erfolg nennt („Alles beantwortet“), nicht den Mangel.

## Startanimation

Höchstens etwa eine Sekunde, nur beim Kaltstart, nie beim Start über Mitteilung oder Widget (Spec
`mobile/app-experience`, „Startanimation“). Das Laden läuft währenddessen.

| Zeit | Schritt |
|---|---|
| 0 ms | Startbild: `owl-launch.svg` mittig auf `bg`, Kachel 120 pt/dp. iOS: statisches Startbild, erster Bildschirm deckungsgleich; Android: Startbildschirm des Systems mit diesem Symbol |
| 0–200 ms | Augen öffnen: `pupil-left`/`pupil-right` von `ry` 4 auf 23 (Ease-out) |
| 200–350 ms | Pause, die Eule schaut |
| 350–550 ms | `tile`, `body` und `beak` blenden aus; `eye-left`/`eye-right` werden vom gefüllten Kreis zum Ring (Füllung → Strich 12 % des Durchmessers, Farbe `brand` → `accent`) |
| 350–900 ms | Die beiden Ringe wandern mit passender Geometrie an die Positionen und Größen der Ringe von „Heute“; liegen Daten im Cache, füllt sich der Fortschritt dabei auf den Wert |
| 900–1000 ms | Inhalte von „Heute“ blenden ein |

Geometrie in `owl-launch.svg` (Raster 512): Augen `cx` 190 und 322, `cy` 274, `r` 60; Pupillen `cx` 198 und 330,
`cy` 266 (geöffnet), `r` 23. Bei reduzierter Bewegung ersetzt eine Überblendung von 250 ms vom Startbild zu „Heute“
die Animation.

## Bewegung und Haptik

Sparsam und mit Bedeutung: Veröffentlichen, Freigeben, Übernehmen bekommen eine kurze Bestätigung (iOS
`.sensoryFeedback(.success)`, Android `HapticFeedbackConstants.CONFIRM`). Übergang vom Listeneintrag ins Detail mit
dem Zoom des Systems.
