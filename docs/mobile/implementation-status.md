# Mobile integration: implementation and verification

This review spans three repositories. The server and website changes are in this pull request.
The exact app revisions are in [companions.json](companions.json). Review the two app diffs separately:

- [iOS changes](https://github.com/entttom/metriowl-ios/compare/1276082ad0bc1584a00dd20a5e996f2a81cc9581...c2ab092d0a57ecac6eb84dd47ee0536fc84b7075).
- [Android changes](https://github.com/entttom/metriowl-android/compare/2c3aae5666187e0f65efe08b2255f6cd5bc6fae7...9addf8988d8905964215a3166d04f31680ea90e6).

This is not a release or final acceptance. The central PR does not merge code in the two app repositories.

## Implemented and checked locally

| Component | Changes | Local evidence |
| --- | --- | --- |
| Server / website | Signed-in QR pairing, bilingual connect and landing pages, configuration-gated store links and association files, loopback contract mock | 144 targeted ExUnit tests passed; the 12 focused tests were rerun after final edits. Website build and five Node tests passed; four mock tests passed. QR contents and two page layouts checked. |
| iOS | Numbers, search, notification registration and actions, widgets and shortcuts; launch, tablet and settings updates | Generated sources, Swift syntax checks, and portable Swift smoke tests passed. Full Xcode compile, simulator and device tests not run locally. |
| Android | Native app, authenticated API and cache, reviews and support, metrics and search, notifications, widgets and adaptive layouts | Debug and instrumentation APKs compiled and verified; 15 local JVM tests passed, including the shared mock and push vectors. Instrumentation tests were compiled, not run on a device. |

## Still open before release

The [acceptance matrix](abnahme.md) is the source for end-to-end coverage. Keep the OpenSpec
change open until its acceptance criteria are met. Among the remaining gates:

- Native iOS build and simulator suite, Android emulator/device test execution, and cross-platform accessibility and tablet coverage.
- Real role-specific flows, Apple/Google association checks, signed distribution builds, live push and notification actions,
  locked-device behavior, and 24-hour widget checks.
- Production store URLs, screenshots from running apps, store privacy declarations, signed device tests, internal and open
  testing, and phased publication. The [store review notes](store-review.md) are drafts.
- The full server suite is not reported green; targeted tests are listed separately from broader runs.
