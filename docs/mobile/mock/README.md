# Lokaler Testserver für iOS und Android

Aus dem Wurzelverzeichnis dieses Repositorys, mit Python 3.9 oder neuer, ohne weitere Pakete:

```sh
python3 -m unittest discover -s docs/mobile/mock
python3 docs/mobile/mock/server.py
```

Der Server lauscht **nur auf 127.0.0.1:8765**. Für den Simulator oder lokale JVM-Tests
`METRIOWL_MOCK_URL=http://127.0.0.1:8765` in der Testumgebung setzen, für den Android-Emulator ggf.
`adb reverse tcp:8765 tcp:8765`. Bereitschaft: `GET /api/v1/meta`. Nur im Test-Transport verwenden,
nie echte Zugangsdaten senden und die HTTPS-Prüfung der App nicht abschalten. Für Tests mit TLS:
`--cert <lokales Testzertifikat> --key <lokaler Testschlüssel>` (auf dem Testgerät muss dem
Zertifikat für 127.0.0.1 vertraut werden). Zertifikate gehören nicht ins Repository.

`--scenario` wählt das Verhalten beim Start, der Header `X-MetriOwl-Scenario` pro Anfrage.
`default` liefert Beispieldaten, `empty` leere Listen und passende Zähler, `no-finance` keine
Geldbeträge (auch keine Umsatzmeldungen im Posteingang), `401` eine abgelaufene Sitzung
(öffentliche Meta-Auskunft bleibt erreichbar), `429` ein Limit mit `Retry-After: 30`.
GET unterstützt `If-None-Match` und 304. Beispiel:

```sh
curl -i -H 'X-MetriOwl-Scenario: no-finance' http://127.0.0.1:8765/api/v1/home/summary
```

Die Routen in `routes.json` stammen aus der OpenAPI-Beschreibung für die Operationen aus
[`operations.txt`](../operations.txt). Neu erzeugen und prüfen:
`METRIOWL_WRITE_MOBILE_CONTRACT=1 mix test test/metriowl_web/public/mobile_contract_test.exs`.
Der Server liefert statische Antworten, keine Datenbank, OAuth- oder Push-Simulation. Pfadparameter,
Filter und Schreibinhalte ändern sie nicht. Er protokolliert keine Anfragen und ruft keine anderen Dienste auf.

`recorded/` enthält unveränderte Demo-Antworten vom 15.12.2026 (Admin mit Finanzzugriff).
Jede Datei enthält `operation`, `request`, `status` und `response`; Varianten haben einen Namenszusatz.
Wo die Demo noch API-Stufe 1, Fehler oder keinen Support-Chat lieferte, ergänzt `examples.py` synthetische
Daten nach den API-Operationen der Stufe 2. Die alten 404/422-Antworten bleiben als Negativbeispiele
erhalten. Nur mit frischer Demo-Sitzung neu aufzeichnen und vor dem Einchecken auf Geheimnisse prüfen.
