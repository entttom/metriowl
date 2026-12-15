# MetriOwl 1.0: Abnahme auf iOS und Android

**Stand: Prüfplan, keine Abnahme.** Alle Läufe sind offen. Dieses Protokoll gehört zu
[20.3 und 21.1–21.3](../../openspec/changes/add-mobile-apps/tasks.md). Für Konten, signierte Builds,
Demo, Datenschutz und Store-Freigaben siehe [Store-Prüfung](store-review.md).

## Einen Lauf anlegen

1. Je Plattform den signierten Kandidaten aus TestFlight bzw. dem internen Play-Test installieren.
   Ab iOS/iPadOS 26 und Android 13 testen, jeweils Mindestversion und aktuelle Version einbeziehen.
   Identische Testdaten und dieselbe Serverversion verwenden. Auslieferungswege und Änderungen
   außerhalb der Repositories vorher einzeln mit dem Betreiber klären.
2. Eigene, freigegebene Testinstanz ohne Kundendaten verwenden. Zwei getrennte Arbeitsbereiche,
   je zwei Apps, Admin, Editor und Viewer, mit und ohne Finanzzugriff vorbereiten. Eine App hat
   Support, Nutzungsdaten und Umsatzziel, die andere nicht. Für schreibende Tests nur Testnutzer
   und isolierte Store-Adapter verwenden. Keine Antwort an echte Nutzer oder öffentliche Reviews.
   Für echte Push-Tests braucht es eine Nicht-Demo-Instanz mit freigegebenem Relay.
3. Pro Gruppe beide Sprachen, Hell/Dunkel und Telefon/Tablet abdecken. Varianten mit alter
   Instanz, fehlender Fähigkeit, entzogenem Recht, leerem Cache und Netzverlust ergänzen.
   Je Gruppe mit einem Test belegen, dass Logs frei von Zugangsdaten, Schlüsseln, Adressen und Inhalten sind.
   Bei Paralleltests je Gerät eigene Fälle anlegen, außer bei ausdrücklich gleichzeitigen Aktionen.
4. Je Lauf Datum mit Zeitzone, Prüfer, Server- und App-Commit, Buildnummer, Gerät, Systemversion,
   Sprache, Darstellung, Rolle und Testdaten-Version eintragen. Im Repository nur bereinigte
   Referenzen auf Belege ablegen. Keine Rohprotokolle, QR-Codes oder echten Kontodaten.

| Lauf | Datum / Prüfer | Commit Server / App, Build | Gerät / OS | Varianten / Testdaten | Beleg |
| --- | --- | --- | --- | --- | --- |
| TestFlight | offen | – | – | – | – |
| Interner Play-Test | offen | – | – | – | – |

## Durchgängige Tests auf echten Geräten

Beide Abläufe **je Plattform** ausführen. Davor die Widgets „Offen“ und „Heute“ platzieren,
Mitteilungen erlauben und den Ausgangsstand mit dem Web abgleichen. Nur synthetische Daten
anzeigen. Die Demo ersetzt diese Läufe nicht.

| ID | Schritt | Erwartung / Nachweis | iOS | Android |
| --- | --- | --- | --- | --- |
| Review 1 | Gerät sperren, im Web ein offenes Review zuweisen. | Benachrichtigung zum richtigen Review gemäß Vorschau-Einstellung; Zuweisung und Eingangszeit notiert. | offen | offen |
| Review 2 | „Übernehmen“ aus der Mitteilung wählen. | Richtiger Bearbeiter im Web, kein zweiter Vorgang. Zusätzlich ein noch freies Review übernehmen. | offen | offen |
| Review 3 | In der App antworten, zum Home-Bildschirm wechseln. | Einmalige Antwort am Testadapter und im Verlauf; „Offen“ und „Heute“ zeigen den neuen Stand, ohne auf den Zeitplan zu warten. | offen | offen |
| Review 4 | Mit Freigabepflicht wiederholen. Als Admin am gesperrten Gerät „Freigeben“ wählen. | Vor Entsperrung keine Veröffentlichung, danach genau eine. Liste und Widgets prüfen. | offen | offen |
| Support 1 | Vom Testgerät des Support-Nutzers eine neue Nachricht senden. Gerät des Editors ist gesperrt. | Mitteilung führt zum richtigen Chat, ungelesener Stand stimmt in Web und Widget nach Aktualisierung. | offen | offen |
| Support 2 | Eine zweite Nachricht direkt in der Mitteilung beantworten, ohne den Chat zu öffnen. | Genau eine Antwort beim Testnutzer und im Web. Chat für Editor gelesen, Web, zweites Gerät und Widgets nach Aktualisierung konsistent. | offen | offen |
| Support 3 | Als Viewer und bei Netzverlust wiederholen. | Viewer ohne Antwortaktion. Editor erhält bei Sendefehler einen Hinweis mit Sprung zum Chat. Wiederholen erzeugt keine Dublette. | offen | offen |

### Widgets: Messung über 24 Stunden (11.3 / 19.3)

Je Plattform einen Tag lang Änderungen mit bekannten Zeitpunkten erzeugen. Zuerst nur „Umsatz“,
dann weitere Widgets platzieren, zum Schluss alle entfernen. Eine Serie von Änderungen innerhalb
von 15 Minuten und ein Intervall ohne Signal einplanen. [Serverregeln](../MOBILE.md) getrennt
von der tatsächlichen Zustellung prüfen: höchstens ein Signal je Gerät pro 15 Minuten und
Zusammenfassung weiterer Änderungen. Der Zeitplan von etwa 30 Minuten hängt vom Betriebssystem ab.
Ohne `refresh-signals` muss er allein funktionieren.

| Gerät | Start / Ende | Änderungen / Signale gesendet / empfangen | Widget aktualisiert per Signal / Zeitplan / App | Größte Verzögerung, Netz / Energiesparen, Beleg |
| --- | --- | --- | --- | --- |
| iOS | offen | – | – | – |
| Android | offen | – | – | – |

Zeitstempel und Zähler vergleichen, nicht den Inhalt protokollieren. Fehlende Messwerte als
„nicht gemessen“ ausweisen, nicht als Null. Drosselung und fehlende Berechtigungen getrennt
untersuchen. Nach Entfernen des letzten Widgets darf kein Thema abonniert bleiben.

## Abgleich je Anforderung

Die acht verlinkten App-Specs sind maßgeblich. Jeder Prüfhinweis ist nur ein Einstieg:
**alle** Szenarien der Anforderung mit ihren Vorbedingungen und Erwartungen ausführen.
`offen` bedeutet nicht geprüft. Nur bei vollständigem Nachweis `bestanden` eintragen, sonst
`blockiert` oder `fehlgeschlagen` mit Szenario, beobachtetem Verhalten, Lauf-ID und Ticket.
`n. a.` gilt nur für ausdrücklich plattformspezifische Vorgaben. Bei gemischten Zeilen die
jeweils passenden Szenarien prüfen. Unterschiede beheben und nachprüfen oder eine begründete
Plattformabweichung als eigenes Szenario in der Spec festhalten.

### [Verbinden und Anmelden](../../openspec/changes/add-mobile-apps/specs/mobile/app-connection/spec.md) (11 Anforderungen, 29 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| C01 | Instanz über ihre Adresse verbinden | Adresse ohne Schema ergänzen; HTTP ablehnen. Bei Verbindungsfehler erneut versuchen, ungültiges Zertifikat und fremden Dienst nicht akzeptieren. | offen | offen | – |
| C02 | Verbinden per QR-Code | QR mit und ohne installierte App öffnen; Adresse vorab bestätigen. Ohne App nur Store-Auswahl, kein Fragment am Server. Kontowechsel ablehnen. | offen | offen | – |
| C03 | Instanzen ohne Unterstützung für die App | `device-sign-in` fehlt: Mindestversion nennen. Gesperrten Arbeitsbereich von veraltetem Server unterscheiden. | offen | offen | – |
| C04 | Anmeldung im Browser des Systems | Im Systembrowser anmelden, abbrechen und wiederholen. Kein Passwort in der App; Gerät im Web sichtbar. | offen | offen | – |
| C05 | Demo ohne eigenen Server | Ohne Konto mit Beispieldaten starten, keinen Systemdialog für Push zeigen. Demo beenden. | offen | offen | – |
| C06 | Angemeldet bleiben | Sitzung nach drei Wochen erneuern, auch bei gleichzeitigem Widget-Abruf. Gerät im Web entfernen: Anmeldung und lokale Daten verwerfen. | offen | offen | – |
| C07 | Abmelden | Offline abmelden: sofort lokale Daten, Widgets und Push entfernen; Widerruf nach Rückkehr ins Netz prüfen. | offen | offen | – |
| C08 | Genau ein Konto | Eine zweite Instanz oder die Demo erst nach Abmeldung verbinden. Keine Daten des vorherigen Kontos zeigen. | offen | offen | – |
| C09 | Fähigkeiten der Instanz beachten | Fähigkeiten täglich neu prüfen. Ohne `support-reply-images` kein Bildknopf; neuere unbekannte Fähigkeiten stören nicht. | offen | offen | – |
| C10 | App-Sperre | Sperrfrist fünf Minuten, nach zehn Minuten öffnen: Biometrie oder Gerätecode nötig. App-Umschalter verdeckt Inhalte. | offen | offen | – |
| C11 | Schutz der Daten auf dem Gerät | Backup und Protokolle prüfen: keine Zugangsdaten im Backup, keine Geheimnisse, Adressen oder Inhalte in Logs. | offen | offen | – |

### [Heute](../../openspec/changes/add-mobile-apps/specs/mobile/app-home/spec.md) (7 Anforderungen, 19 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| H01 | Aufgaben zuerst | Drei zugewiesene Reviews und zwei Chats: richtige Reihenfolge, Zähler und gefiltertes Ziel. Danach alle Aufgaben erledigen. | offen | offen | – |
| H02 | Nur was die Person tun darf | Editor sieht keine Freigaben, Viewer keine Schreibaktionen; ohne eingerichteten Support keine Support-Aufgaben. | offen | offen | – |
| H03 | Kennzahlen als Ringe | Bewertung der letzten 30 Tage und Ziel prüfen; ohne Ziel Antwortquote, ohne Finanzzugriff keine Beträge. | offen | offen | – |
| H04 | Auswahl der App | Nur zugängliche Apps auswählen, nach Neustart beibehalten, bei Entzug auf alle zugänglichen Apps zurückfallen. | offen | offen | – |
| H05 | Aktualität | Gespeicherten Stand zuerst zeigen; im Vordergrund und nach Push aktualisieren. Bei älterem Stand Zeitangabe kontrollieren. | offen | offen | – |
| H06 | Ohne Verbindung | Flugmodus mit und ohne Daten: letzten Stand mit Zeitpunkt oder erneuten Versuch anbieten. | offen | offen | – |
| H07 | Zugang zu Mitteilungen und Konto | Vier ungelesene Einträge über die Glocke öffnen. Vom Konto aus zu den Einstellungen wechseln. | offen | offen | – |

### [Reviews](../../openspec/changes/add-mobile-apps/specs/mobile/app-reviews/spec.md) (10 Anforderungen, 32 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| R01 | Warteschlange | Reihenfolge und Folgeseite mit dem Web vergleichen, leere Warteschlange prüfen. | offen | offen | – |
| R02 | Filter und gespeicherte Ansichten | Nach Sprache, App und Status filtern, gespeicherte Ansicht wählen und erneut öffnen. | offen | offen | – |
| R03 | Schnellaktionen in der Liste | Durch Wischen übernehmen, bis morgen verschieben, erledigen und rückgängig machen. Als Viewer nicht möglich. | offen | offen | – |
| R04 | Detailansicht | Übersetzung unter dem Original, Kontext und ähnliche Fälle prüfen. Gelöschtes Review führt zurück zur Liste. | offen | offen | – |
| R05 | Bearbeiten nach den Regeln des Webs | Status, Priorität, Labels und interne Notiz mit dem Web abgleichen. Fremdzuteilung und Rechte beachten. | offen | offen | – |
| R06 | Antwort schreiben | Vorlage und KI-Entwurf bearbeiten, rückübersetzen, verlassen und wieder öffnen. Kein automatischer Versand; manuell ohne KI schreiben. | offen | offen | – |
| R07 | Quality Gate vor dem Veröffentlichen | Warnung und Blockade getrennt auslösen. Editor kann Blockade nicht umgehen, Admin nur nach bewusster Bestätigung. | offen | offen | – |
| R08 | Veröffentlichen nach den Freigaberegeln | Direkte Veröffentlichung und wartende Freigabe unterscheiden. Bei Fehler Text erhalten; Doppeltipp erzeugt nur eine Antwort. | offen | offen | – |
| R09 | Freigaben erteilen | Zwei Admins geben gleichzeitig frei: nur einmal veröffentlichen. Editor sieht die Freigabeaktion nicht. | offen | offen | – |
| R10 | Ohne Verbindung | Ohne Netz gespeicherten Stand datieren, Schreiben sperren und Antwortentwurf behalten. | offen | offen | – |

### [Support](../../openspec/changes/add-mobile-apps/specs/mobile/app-support/spec.md) (11 Anforderungen, 34 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| S01 | Posteingang | Neueste Konversation zuerst. Nur zugängliche Apps; eigene Chats filtern und mit `support-search` auch ungeladene finden. | offen | offen | – |
| S02 | Ungelesen erkennen | Chat öffnen, Lesestand im Web abgleichen. Ohne `support-read-state` keine erfundenen Zähler. | offen | offen | – |
| S03 | Chat | Neueste Nachrichten zuerst laden, ältere nachladen. Interne Notiz unterscheiden und Bild vergrößern. | offen | offen | – |
| S04 | Neue Nachrichten im offenen Chat | Im offenen Chat neue Nachrichten binnen Sekunden genau einmal anzeigen; kein zweites Banner. | offen | offen | – |
| S05 | Antworten | Text und Bild als Editor senden, auf Nutzer warten oder lösen. Fehler erneut versuchen, keine Dubletten. Viewer ohne Eingabe. | offen | offen | – |
| S06 | Bilder nach den Regeln der Instanz | `supportImages` beachten: Formate, Anzahl, Größe und Verkleinerung prüfen. Ohne Fähigkeit kein Anhängen. | offen | offen | – |
| S07 | Antworthilfen | Vorlage einsetzen und KI nur auf Wunsch nutzen. Original neben Übersetzung erhalten; fehlende Fähigkeit berücksichtigen. | offen | offen | – |
| S08 | Status, Zuweisung und Notizen | Selbst übernehmen, Status ändern, wieder öffnen. Interne Notiz erscheint nicht beim Nutzer. | offen | offen | – |
| S09 | Diagnose | Ohne Freigabe nur Basisangaben wie Plattform und Version. Freigegebene Diagnosedaten getrennt prüfen. | offen | offen | – |
| S10 | Verwaltung nur im Web | Konfiguration im Web öffnen, nicht in der App verwalten. | offen | offen | – |
| S11 | Ohne Verbindung | Im Flugmodus letzten Stand zeigen, nicht senden und Text für später erhalten. | offen | offen | – |

### [Zahlen](../../openspec/changes/add-mobile-apps/specs/mobile/app-metrics/spec.md) (9 Anforderungen, 19 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| M01 | Überblick | App und Zeitraum (7, 30, 90 Tage) wechseln, Vergleichswerte kontrollieren. Fehlende Nutzungsdaten erklären. | offen | offen | – |
| M02 | Umsatz nur mit Finanzzugriff | Umsatz und Erlös in gewählter Währung prüfen. Nach Rechteentzug nur Stückzahlen, auch in gespeicherten Ansichten. | offen | offen | – |
| M03 | Stand der Verkaufsdaten | Bei verzögertem Import letzten verfügbaren Tag zeigen, fehlende Werte nicht als Null zählen. | offen | offen | – |
| M04 | Bewertungen | Ein-Stern-Balken öffnet passende Reviews. Verteilung und Antwortquote mit Web und Version abgleichen. | offen | offen | – |
| M05 | Nutzung | Aktive Installationen, Sitzungen, Versionen und häufigste Fehler vergleichen. | offen | offen | – |
| M06 | Auffälligkeiten | Editor und Admin bestätigen eine Auffälligkeit, Änderung im Web prüfen. Ohne Finanzrecht kein Betrag. | offen | offen | – |
| M07 | Diagramme zum Anfassen | Datum und Wert durch Ziehen und mit VoiceOver bzw. TalkBack ermitteln. | offen | offen | – |
| M08 | Aktualität und fehlende Verbindung | Offline einen bekannten und einen neuen Zeitraum öffnen: datierter Stand oder Hinweis statt leeren Diagramms. | offen | offen | – |
| M09 | Einrichtung nur im Web | Zur Einrichtung ins Web wechseln; kein Ändern der Konfiguration in der App. | offen | offen | – |

### [Mitteilungen](../../openspec/changes/add-mobile-apps/specs/mobile/app-notifications/spec.md) (10 Anforderungen, 32 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| N01 | Seite vor der Systemabfrage | Nur vor erster Systemabfrage erklären. Ein neutrales „Weiter“, kein Schließen oder Überspringen, sofortiger Systemdialog. Nie in der Demo. | offen | offen | – |
| N02 | Nach einer Ablehnung | Ablehnen, weiterarbeiten, neu starten. Kein erneutes Fragen; über Systemeinstellungen erlauben und automatisch anmelden. | offen | offen | – |
| N03 | Gerät für Mitteilungen anmelden | Privaten Schlüssel nur auf dem Gerät erzeugen. Erste Zuweisung und Tokenwechsel testen; ohne `device-push` keine Abfrage. | offen | offen | – |
| N04 | Anzeige | Vorschau im Sperrzustand respektieren. Bei falschem Schlüssel neutraler Text und erneute Registrierung, ohne Finanzrecht kein Betrag. | offen | offen | – |
| N05 | Dringlichkeit und Zusammenfassen | Handeln dringlich, Hinweise normal, Berichte leise. Ersetzen, Gruppieren und drei Android-Kanäle prüfen. | offen | offen | – |
| N06 | Sprung zum Gegenstand | Kaltstart direkt zum Ziel, gegebenenfalls erst entsperren. Bei gelöschtem Ziel oder Rechteentzug zur passenden Liste. | offen | offen | – |
| N07 | Aktionen aus der Mitteilung | Antworten, lesen, übernehmen, nur entsperrt freigeben. Berechtigung vor Aktion prüfen, Fehlerhinweis führt zum Gegenstand. | offen | offen | – |
| N08 | Posteingang in der App | Alle lesen, mit Web abgleichen. Symbol zählt nur ungelesene Handeln-Einträge, abschaltbar. Posteingang auch ohne Push. | offen | offen | – |
| N09 | Persönliche Einstellungen | Ereignis je Kanal, Hauptschalter, Ruhezeit 22 bis 7 Uhr und stumme App auf zweitem Gerät und im Web prüfen. | offen | offen | – |
| N10 | Ende der Mitteilungen | Abmelden: vorhandene Mitteilungen verschwinden, neue kommen nicht an. | offen | offen | – |

### [Widgets](../../openspec/changes/add-mobile-apps/specs/mobile/app-widgets/spec.md) (10 Anforderungen, 26 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| W01 | Angebotene Widgets | Umsatz und Offen klein/mittel, Bewertung klein, Heute groß. Vorschauen, Tönung und drei iOS-Sperrbildschirmvarianten prüfen. | offen | offen | – |
| W02 | Inhalte | Stand, Vortag, 14-Tage-Trend, Ziel, 30-Tage-Bewertung und drei dringendste Einträge prüfen. Freigaben nur mit Recht. | offen | offen | – |
| W03 | Eine App oder alle | Zwei Widgets für verschiedene Apps konfigurieren. Bei Rechteentzug Hinweis zur Neuauswahl statt Zahlen. | offen | offen | – |
| W04 | Beträge | Gesperrt Geldbeträge standardmäßig verbergen, Einstellung umschalten. Ohne Finanzzugriff immer nur Stückzahlen. | offen | offen | – |
| W05 | Aktualisierung | Signal, Zeitplan ohne Signal und nach App-Aktion neuen Stand auf dem Home-Bildschirm prüfen. 24-Stunden-Lauf oben. | offen | offen | – |
| W06 | Nur nötige Signale | Nur Umsatz platziert: ausschließlich Verkäufe abonnieren. Letztes Widget entfernen: keine Themen. | offen | offen | – |
| W07 | Antippen und Aktionen | Zum richtigen Bereich der gewählten App springen. In Offen (mittel) und Heute übernehmen, Konflikt aktualisieren; Viewer ohne Aktion. | offen | offen | – |
| W08 | Ohne Anmeldung | Nach Abmelden und Geräteentzug Hinweis mit Sprung zur Anmeldung, keine alten Daten. | offen | offen | – |
| W09 | Ohne Verbindung | Bei Netzverlust alten Stand mit Uhrzeit behalten, keinen technischen Fehler zeigen. | offen | offen | – |
| W10 | Schnellzugriffe des Systems | iOS-Kontrollzentrum öffnet offene Reviews; Android-App-Symbol bietet Reviews, Support und Zahlen. | offen | offen | – |

### [Bedienung](../../openspec/changes/add-mobile-apps/specs/mobile/app-experience/spec.md) (14 Anforderungen, 46 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| E01 | Navigation | Vier Bereiche wechseln, Position und Zähler prüfen. Android-Zurückgeste mit Vorschau testen. | offen | offen | – |
| E02 | Suche | Review und Chat nach Text, App nach Namensanfang suchen. Gruppen und Filter prüfen, auch ohne `support-search`. | offen | offen | – |
| E03 | Gestaltung nahe am System | Systemtypische Bedienelemente, feste Akzentfarbe und Status zusätzlich durch Symbole unterscheiden. | offen | offen | – |
| E04 | Startanimation | Kaltstart höchstens eine Sekunde ohne künstliche Wartezeit. Reduzierte Bewegung: Überblendung. Direkteinstieg: sofort zum Ziel. | offen | offen | – |
| E05 | Darstellungsmodi | Systemmodus wechseln und Hell/Dunkel in der App erzwingen; alle Ansichten kontrollieren. | offen | offen | – |
| E06 | Sprachen | Deutsch und Englisch je App umstellen. Aktionen, Widgets, Datum und Währung prüfen. Andere Sprache fällt auf Englisch zurück. | offen | offen | – |
| E07 | Große Bildschirme | Tablet mit drei Spalten, Fenstergröße wechseln, iPad-Mehrfenster und Foldable testen. Entwurf bleibt erhalten. | offen | offen | – |
| E08 | Tastatur | Externe Tastatur verwenden, Kurzbefehle und Menüs prüfen. | offen | offen | – |
| E09 | Bedienungshilfen | Größte Schrift, Kontrast, Fokusreihenfolge und vorgelesene Aktionen prüfen. Status nicht nur farblich erkennbar. | offen | offen | – |
| E10 | Fehler und Leerzustände | Leere Listen, Netzfehler und 429 mit `Retry-After` auslösen. Verständlicher nächster Schritt, keine Rohfehler. | offen | offen | – |
| E11 | Verweis ins Web | Verwaltungsfunktionen führen ins Web der verbundenen Instanz. | offen | offen | – |
| E12 | Kurzbefehle und Systemsuche auf iOS | Siri und Systemsuche: offene Reviews, Support, gestriger Umsatz. Beträge nur entsperrt und mit Finanzrecht. | offen | n. a. | – |
| E13 | Nutzungsanalyse der App | Standardzustand und Abschalten prüfen. Nur erlaubte Ereignisse zum Hersteller, keine Namen, Inhalte oder Instanzadressen. Nach Abschaltung kein Versand. | offen | offen | – |
| E14 | Hilfe und Feedback | Herstellersupport statt Team-Posteingang. Diagnose nur nach Freigabe, ohne Zugangsdaten. | offen | offen | – |

## Ergänzende Vertragsprüfungen

Die folgenden beiden Deltas separat gegen dieselbe Serverversion prüfen. Sie ersetzen keine App-Szenarien.

### [REST v1](../../openspec/changes/add-mobile-apps/specs/api/rest-v1/spec.md) (7 Anforderungen, 16 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| A01 | Interne Notizen und Wiedereröffnen von Reviews | Notiz im Web sichtbar; Wiedereröffnen stellt vorigen Status her. Beide Schreibversuche als Viewer: 403. | offen | offen | – |
| A02 | Sprache und Gerät in der Arbeitsliste | `language=de` trifft auch de-AT und de_DE. Sprachen und gemeldetes Android-Gerät anzeigen, kein Apple-Gerät erfinden. | offen | offen | – |
| A03 | Sternverteilung | Summe der fünf Sternklassen stimmt mit 30-Tage-Gesamtzahl überein; fremde App: 404. | offen | offen | – |
| A04 | Nutzungszahlen einer App | Nicht konfiguriert: 200 mit `configured: false`. Fremde App: 404. | offen | offen | – |
| A05 | Auffälligkeiten zur Kenntnis nehmen | Als Editor bestätigen, im Web prüfen. Viewer: 403; sonstige Status bleiben Verwaltung vorbehalten. | offen | offen | – |
| A06 | Zielfortschritt ohne Verwaltungsrecht | Mit Finanzrecht Ziel, Ist und Anteil. Sonst kein Betrag. Ohne Ziel: 200 ohne Ziel. | offen | offen | – |
| A07 | Support für die Apps | Von 120 Nachrichten zuerst die neuesten 50 mit Cursor. Ohne eingerichteten Support leere App-Liste. | offen | offen | – |

### [Server-Kompatibilität](../../openspec/changes/add-mobile-apps/specs/mobile/server-compatibility/spec.md) (2 Anforderungen, 4 Szenarien)

| ID | Anforderung | Prüfschritt und Soll (Auszug) | iOS | Android | Beleg / Abweichung |
| --- | --- | --- | --- | --- | --- |
| K01 | Fähigkeiten für die Apps 1.0 | Sieben zusätzliche Fähigkeiten in `/api/v1/meta` mit Operationen abgleichen. Ohne `usage-read` nur Verweis ins Web statt Nutzung. | offen | offen | – |
| K02 | Grenzen für Bilder im Support | Mit `support-reply-images`: JPEG/PNG, 8 000 000 Bytes, fünf Bilder. Ohne Fähigkeit kein `supportImages`. | offen | offen | – |

## Abschlussprotokoll (21.3)

In den drei zugehörigen Checkouts auf den oben festgehaltenen Commits ausführen.
Bei parallelen Serverläufen eine eigene Testdatenbank verwenden (`MIX_TEST_PARTITION=_mobile`).
Nie gegen Produktivdaten testen. Simulatoren und Emulatoren nach jedem Lauf herunterfahren,
auch bei Fehlern. Nur bereinigte Testergebnisse verlinken.

| Prüfung | Befehl / Umfang | Ergebnis und Beleg |
| --- | --- | --- |
| Server | `mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict && mix sobelow --exit && mix test` | offen |
| iOS | `make check` gemäß [README](https://github.com/entttom/metriowl-ios#build-and-check) | offen |
| Android | `./gradlew :app:assembleDebug testDebugUnitTest` für Build und Unit-Tests; vollständigen Prüflauf gemäß [README](https://github.com/entttom/metriowl-android) ergänzen | offen |
| Vertrag | `openspec validate add-mobile-apps --strict` im Server-Repository | offen |

Je App zusätzlich statische Prüfung, Oberflächentests und Bildvergleiche belegen, soweit nicht
im jeweiligen Prüfbefehl enthalten. Die [Testvektoren](push-vectors.json) in Server und beiden
Apps gegen dieselbe Version prüfen. Ein grüner Build ersetzt keine Geräteabnahme.

**Entscheidung: offen.** Erst nach dokumentiertem Plattformvergleich, erfolgreichen Geräteläufen,
grünen Prüfungen und geklärten Abweichungen zur [Store-Prüfung](store-review.md) übergehen.
