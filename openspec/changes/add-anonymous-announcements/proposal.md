# Proposal

## Why

Ankündigungen erreichen heute nur Apps, die sich mit einer Installations-ID registrieren. Apps, die ihren Nutzern
zusagen, keine Kennung zu senden (`sendsInstallationId: false`), können sie nicht nutzen, obwohl „Was ist neu“ keine
Kennung braucht.

## What Changes

- Neue App-Endpunkte unter `/api/v0/support/anonymous/announcements` (Liste, Bild, Beleg), nur mit `App-Key`.
- Der Server wählt nach Plattform, Version und Sprache aus der Anfrage aus und speichert nichts über das Gerät. Was
  schon gezeigt wurde, merkt sich die App.
- Belege ohne Kennung erhöhen nur Summen; Web und API zeigen sie zusammen mit den Installationen.
- Swift-Paket 0.4.0: `AnnouncementFeed` und `.metriowlAnnouncements(isEnabled:)`.

Nicht Teil dieses Changes: Push ohne Kennung, Zielgruppen nach Land oder Feature-Flag ohne Kennung, das Kotlin-Paket.

## Capabilities

### New Capabilities

Keine.

### Modified Capabilities

- `support/announcements`: Ausliefern und Zählen ohne Installations-ID.

## Impact

- `lib/metriowl/support/announcements.ex`, `announcement.ex`, `rate_limit.ex`, neuer `AnonymousController`, Routen.
- Migration: drei Spalten mit Vorgabe 0 auf `support_announcements`. Bestehende Endpunkte und SDKs bleiben unverändert.
- Doku: `docs/SUPPORT_PROTOCOL.md`, `docs/SUPPORT_SDK.md`.
