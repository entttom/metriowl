# Design

## Context

`GET /state` liefert eine fällige Ankündigung anhand der Belege der Installation. Ohne Installation fehlt dieses Wissen
auf dem Server.

## Goals / Non-Goals

**Goals:** Ankündigungen ohne jede Kennung; bestehende SDKs unverändert; Zahlen an einer Stelle.

**Non-Goals:** genaue Zählung je Gerät, Push, Land und Feature-Flag.

## Decisions

- **Eigene Pfade statt optionaler Installation.** Bestehende Wege verlangen weiter das Geheimnis; ein vergessener Header
  wird nicht still zu einer anonymen Anfrage.
- **Liste statt einer Ankündigung.** Der Server weiß nicht, was gesehen wurde. Die App wählt aus der Liste (höchstens
  20, bei mehr die neuesten, damit neue Ankündigungen erreichbar bleiben).
- **Unbekanntes passt nicht.** Wie bei Installationen: Land und Feature-Flag sind unbekannt, also werden so
  eingeschränkte Ankündigungen nicht geliefert, statt sie allen zu zeigen.
- **Summen in Spalten statt Belegzeilen.** Eine Zeile je Meldung bräuchte einen Schlüssel oder hielte Zeitpunkte einzelner
  Geräte fest. `updated_at` bleibt beim Zählen stehen, damit der ETag anderer Installationen gültig bleibt.
- **Grenze je App-Key** (1200 Belege pro Minute) zusätzlich zu den allgemeinen Grenzen je IP.

## Risks / Trade-offs

- Der App-Key ist öffentlich, Summen lassen sich also fälschen → wie bei der Nutzungsanalyse hingenommen und begrenzt.
- Eine neu installierte App zählt erneut → in der Doku genannt.
