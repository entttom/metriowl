# Product analytics – SDK integration

How to send usage events from an iOS/iPadOS, macOS or Android app to MetriOwl. The recommended way is the **MetriOwl
SDK** (Swift and Kotlin, MIT license): it sends events and errors in the Aptabase-compatible format, keeps the
installation id for you and brings in-app support, announcements and push as optional extra modules. The official,
unmodified **Aptabase SDKs** with a small wrapper keep working and are documented as an
[alternative](#6-alternative-the-aptabase-sdk-with-a-wrapper): the ingestion stays Aptabase-compatible under
`/api/v0/*`.

Background, metric definitions and limits: [`PRODUCT_ANALYTICS.md`](PRODUCT_ANALYTICS.md); privacy:
[`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md); in-app support, announcements and push with the same
SDK: [`SUPPORT_SDK.md`](SUPPORT_SDK.md).

The same steps are available inside every installation under **Product analytics → Add the SDK** (`/usage/setup`),
with the installation's host and, for admins, the real app key filled in.

The examples use a fictitious app with the features *absences*, *expenses*, *AI generation* and *notifications*. They
are examples for your own repositories – MetriOwl does not change any app.

## 1. Which SDK

| | MetriOwl SDK (recommended) | Aptabase SDK + wrapper (alternative) |
|---|---|---|
| Swift | `https://github.com/entttom/metriowl-swift`, Swift Package Manager, iOS/iPadOS/macOS **26** or later | `https://github.com/aptabase/aptabase-swift`, any OS version the SDK supports |
| Kotlin | `com.github.entttom.metriowl-kotlin:metriowl:0.1.1` via JitPack, minSdk 26 | `com.github.aptabase:aptabase-kotlin:0.1.0` via JitPack |
| Events | `/api/v0/events` (batches), host is required | Swift `/api/v0/events`, Kotlin `/api/v0/event` (one request per event) |
| Installation id | the SDK adds `installation_id` to every event and keeps the id in the file this guide always recommended | your wrapper (section 6) |
| Errors | `trackError(error, fatal:)` in Swift **and** Kotlin | Swift `trackError`; Kotlin has none |
| Queue / retry | in memory; 5xx and network errors are retried, 4xx are dropped (Swift and Kotlin) | Swift: in-memory queue; Kotlin: none |
| Support, announcements, push | optional modules `MetriOwlSupport`, `MetriOwlSupportUI` / `metriowl-support`, `metriowl-support-ui` | not available |
| Feature state | **your app** sends `feature_state` | **your app** sends `feature_state` |

If your app must run on an older OS than iOS/macOS 26, use the Aptabase SDK (section 6). Both SDKs send the same
format; you can move from one to the other at any time (section 5).

## 2. Create a key

Admin in MetriOwl: **Settings → Product analytics → App keys** → app + platform → *Create key*. One key per app and
platform (an iPhone/iPad app uses one iOS key; MetriOwl still distinguishes iOS and iPadOS). The key looks like
`A-SH-NPWTLL3YIH6ULBZBXFIR3VW7`. It is **public by design** – it can only send events of this app – so it may be
committed to the app's source; rotate it in MetriOwl if it is abused. The same key is used by the support modules.

The host is the public URL of your MetriOwl, e.g. `https://metriowl.example.com` (no path, no trailing slash). The SDK
needs it: without `host` the `SH` key disables tracking (there is no hosted MetriOwl service to fall back to).

## 3. MetriOwl SDK – iOS, iPadOS and macOS (Swift)

Requires Swift 6.2 and iOS, iPadOS or macOS 26 or later.

### Add the SDK

Xcode → *File → Add Package Dependencies…* → `https://github.com/entttom/metriowl-swift` (version 0.1.1 or later), or
in `Package.swift`:

```swift
.package(url: "https://github.com/entttom/metriowl-swift", from: "0.1.1")
```

The package has three products. For analytics only add **`MetriOwl`** to your app target. `MetriOwlSupport` (client
without UI) and `MetriOwlSupportUI` (SwiftUI screens) are described in [`SUPPORT_SDK.md`](SUPPORT_SDK.md).

### Initialise with the MetriOwl host

```swift
import SwiftUI
import MetriOwl

@main
struct TimaiApp: App {
    init() {
        MetriOwl.shared.initialize(
            appKey: "A-SH-NPWTLL3YIH6ULBZBXFIR3VW7",           // from Settings → Product analytics
            with: InitOptions(host: "https://metriowl.example.com")
        )
        MetriOwl.shared.trackEvent("app_started")
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

`InitOptions` takes `host`, `flushInterval`, `trackingMode`, `appVersion` and `installationId`; only `host` is
required. `initialize` itself sends nothing: events leave the device only when you call `trackEvent` (or `trackError`).

### Events

```swift
// Own events: snake_case names, primitive property values only (String, Int, Double, Float, Bool).
MetriOwl.shared.trackEvent("absence_created", with: ["days": 3, "half_day": false])
MetriOwl.shared.trackEvent("expense_created", with: ["category": "travel"])
MetriOwl.shared.trackEvent("ai_generation_started")
MetriOwl.shared.trackEvent("ai_generation_completed", with: ["duration_ms": 812])
```

You do **not** add the installation id yourself: the SDK adds the property `installation_id` to every event (unless the
event already carries one). Limits enforced by MetriOwl: event name ≤ 60 characters, ≤ 50 properties, keys ≤ 50
characters, string values ≤ 500 characters, no nested objects or arrays, ≤ 8 KB per event. Never send personal data
(names, e-mail addresses, free text typed by the user); MetriOwl replaces values that look like an e-mail address with
`[redacted]`. A property of another type makes the SDK discard the whole event and print a message in the debug console.

### The installation id

MetriOwl counts installations, not people. The SDK creates a random UUID on first use and stores it in
`Application Support/analytics-installation-id`, a file that is excluded from backups (a restore on another device does
not copy it and it disappears with the app). It is never derived from device data and never shared with other apps.

* `InstallationIdentity.reset()` forgets the id (analytics switched off, user asks for a reset). The running client
  keeps the id it read at `initialize`; the new one is created at the next launch.
* `InitOptions(installationId:)` uses an id you pass instead of the stored one (8 to 64 characters of
  `A-Z a-z 0-9 _ -`; an invalid id is ignored). See [section 5](#5-moving-from-the-aptabase-sdk-to-the-metriowl-sdk).

### Feature state

Send the **complete** current state as `feature_state` – on the first launch with analytics, after every change, and at
most once a day on later launches (so stale states are refreshed). Use `1`/`0`: every SDK sends integers unchanged.

```swift
import Foundation
import MetriOwl

enum FeatureStateReporter {
    private static let lastKey = "analytics.featureState.last"
    private static let sentKey = "analytics.featureState.sentAt"

    static func current() -> [String: Int] {
        [
            "absences": Settings.absencesEnabled ? 1 : 0,
            "expenses": Settings.expensesEnabled ? 1 : 0,
            "ai": Settings.aiEnabled ? 1 : 0,
            "notifications": Settings.notificationsEnabled ? 1 : 0
        ]
    }

    /// Call on launch and after a feature was switched on or off.
    static func reportIfNeeded(force: Bool = false) {
        let state = current()
        let defaults = UserDefaults.standard
        let changed = (defaults.dictionary(forKey: lastKey) as? [String: Int]) != state
        let sentAt = defaults.object(forKey: sentKey) as? Date ?? .distantPast
        guard force || changed || Date().timeIntervalSince(sentAt) > 24 * 60 * 60 else { return }

        MetriOwl.shared.trackEvent("feature_state", with: state.mapValues { $0 as Value })
        defaults.set(state, forKey: lastKey)
        defaults.set(Date(), forKey: sentKey)
    }
}
```

In MetriOwl define the features with the same keys (**Settings → Product analytics → Features**: key `absences`,
usage events `absence_created`, …). Keys that you send but have not defined appear as “reported but not defined yet”.

### Errors and crashes

```swift
do { try save() } catch {
    MetriOwl.shared.trackError(error)                 // handled error, severity "error"
}

// An error the app cannot recover from: severity "fatal", kind "crash".
MetriOwl.shared.trackError(error, fatal: true)
```

* The report carries error type, message (≤ 5000 characters), a stack trace captured at the call site, severity, kind,
  OS, app version, SDK version, session id and debug flag; fields are truncated to the server's limits. Errors from
  Apple frameworks are reported by domain and code. Do not put personal data into error descriptions.
* Errors are sent at once and retried from memory on network errors and server errors. MetriOwl stores them only if an
  admin linked the key to a generic telemetry source of the app; otherwise it rejects them with 403, which the SDK does
  not retry.
* The SDK does not capture crashes automatically; `fatal: true` is for errors you catch yourself. For the optional
  “ask after a crash” prompt of the support module, `MetriOwl.shared.installUncaughtExceptionMarker()` leaves a note
  when the app ends because of an uncaught Objective-C exception (Swift runtime traps and signals are not caught).

### Offline, flushing, tracking mode

* Events are kept in memory and sent every 60 seconds (2 seconds in debug builds) and when the app goes to the
  background. On network errors and server errors (5xx) the SDK keeps them and tries again; events still queued when
  the app is terminated are lost. MetriOwl answers invalid requests with 4xx; the SDK then drops them and prints the
  reason in the Xcode console (`MetriOwl: Failed to send …`).
* Tracking never blocks or throws in your code; there is nothing to catch.
* Before a planned termination you can call `await MetriOwl.shared.flush()` (the `@objc` variant `flush()` returns
  before the events have been sent).
* A session ends after one hour of inactivity. `MetriOwl.shared.sessionID` returns the current one.
* **Tracking mode:** debug builds are sent with `isDebug: true` and hidden in the dashboard by default. Force a mode
  with `InitOptions(host: …, trackingMode: .asRelease)` (or `.asDebug`); the default is `.readFromEnvironment`
  (the `DEBUG` build flag). `InitOptions(appVersion:)` overrides the version read from the bundle.

### macOS

Same package, same code. Create a separate **macOS** key for a separate macOS app; a Mac Catalyst or “Designed for
iPad” build of an iOS app may use the iOS key (it reports `osName` `macOS`).

* The SDK flushes when the app becomes inactive and on `willTerminate`; the last flush is asynchronous and may not
  finish. For a sandboxed app the installation id file lives in the container's Application Support directory.
* `deviceModel` is the Mac model identifier (e.g. `Mac15,6`), `osVersion` e.g. `27.1.0`.
* Outgoing connections must be allowed (*App Sandbox → Outgoing Connections (Client)*).

## 4. MetriOwl SDK – Android (Kotlin)

minSdk 26.

### Add the SDK

`settings.gradle.kts`:

```kotlin
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://jitpack.io") }
    }
}
```

Module `build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.github.entttom.metriowl-kotlin:metriowl:0.1.1")                // analytics only
    // optional, see SUPPORT_SDK.md:
    // implementation("com.github.entttom.metriowl-kotlin:metriowl-support:0.1.1")     // support client
    // implementation("com.github.entttom.metriowl-kotlin:metriowl-support-ui:0.1.1")  // Compose screens
}
```

The SDK needs the `INTERNET` permission (merged from its manifest). `metriowl-support-ui` additionally needs
`compileSdk` 37.2 or newer (Compose 1.13); the analytics module does not.

### Initialise with the MetriOwl host

```kotlin
import android.app.Application
import com.metriowl.sdk.InitOptions
import com.metriowl.sdk.MetriOwl

class TimaiApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        MetriOwl.instance.initialize(
            this,
            "A-SH-RSLR3L5NS7HJC33LMFNK733R",                    // Android key
            InitOptions(host = "https://metriowl.example.com")
        )
        MetriOwl.instance.trackEvent("app_started")
        FeatureStateReporter.reportIfNeeded(this)
    }
}
```

`InitOptions` takes `host`, `flushIntervalMillis`, `trackingMode`, `appVersion` and `installationId`; only `host` is
required. Register the class in `AndroidManifest.xml` with `android:name=".TimaiApplication"`.

### Events

```kotlin
MetriOwl.instance.trackEvent("absence_created", mapOf("days" to 3, "half_day" to false))
MetriOwl.instance.trackEvent("ai_generation_completed", mapOf("duration_ms" to 812))
MetriOwl.instance.trackEvent("app_opened")                   // props are optional
```

Use only `String`, `Int`, `Long`, `Double`, `Float` and `Boolean` values; an event with any other value (a nested
`Map` or `List`, for example) is discarded by the SDK and a message is printed. The SDK adds `installation_id` to every
event itself. The limits of MetriOwl (name, number and size of properties, e-mail masking) are the same as for Swift.

### The installation id

Stored in `noBackupFilesDir/analytics-installation-id`: Android Auto Backup does not restore it on a new device, and it
is never derived from device data. `InstallationIdentity.reset(context)` forgets it (it is read at `initialize`, so the
new id appears at the next launch). `InitOptions(installationId = …)` passes an explicit id (8 to 64 characters of
`A-Z a-z 0-9 _ -`).

### Feature state

```kotlin
import android.content.Context
import com.metriowl.sdk.MetriOwl

object FeatureStateReporter {
    private const val PREFS = "analytics"

    fun current(): Map<String, Int> = mapOf(
        "absences" to if (Settings.absences) 1 else 0,
        "expenses" to if (Settings.expenses) 1 else 0,
        "ai" to if (Settings.ai) 1 else 0,
        "notifications" to if (Settings.notifications) 1 else 0,
    )

    fun reportIfNeeded(context: Context, force: Boolean = false) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val state = current()
        val encoded = state.entries.sortedBy { it.key }.joinToString(",") { "${it.key}=${it.value}" }
        val sentAt = prefs.getLong("featureStateSentAt", 0)
        val due = System.currentTimeMillis() - sentAt > 24 * 60 * 60 * 1000
        if (!force && !due && prefs.getString("featureState", null) == encoded) return

        MetriOwl.instance.trackEvent("feature_state", state)
        prefs.edit().putString("featureState", encoded).putLong("featureStateSentAt", System.currentTimeMillis()).apply()
    }
}
```

### Errors and crashes

```kotlin
try { save() } catch (e: Exception) {
    MetriOwl.instance.trackError(e)                    // handled error, severity "error"
}

// An error the app cannot recover from: severity "fatal", kind "crash".
MetriOwl.instance.trackError(throwable, fatal = true)
```

Errors are sent at once; network errors, 408, 429 and 5xx are retried from memory, 403 (no telemetry source linked, see
above) never. The SDK does not capture crashes automatically.
`MetriOwl.instance.installUncaughtExceptionMarker()` leaves a note for the “ask after a crash” prompt of the support
module and then hands over to the handler that was installed before (Crashlytics and the system dialog keep working).

### Offline, flushing, tracking mode

* Events are sent in batches of at most 25 per request on a background thread every 60 seconds (2 seconds in debug
  builds) and when the last activity stops. Network errors and 5xx are retried from an in-memory queue (at most 1000
  events); 4xx are final. Events still queued when the process dies are lost; the reason of a failure is printed to
  standard output (`MetriOwl: Failed to send …`). Re-sending the feature state at least once a day (above) repairs a lost
  state report.
* Tracking never throws into your code. `MetriOwl.instance.flush()` sends the queue asynchronously.
* A session ends after one hour of inactivity. `MetriOwl.instance.sessionId` returns the current one.
* **Tracking mode:** debug builds (`android:debuggable`) are sent with `isDebug: true`. Force a mode with
  `InitOptions(host = …, trackingMode = TrackingMode.asRelease)` (`import com.metriowl.sdk.TrackingMode`).

## 5. Moving from the Aptabase SDK to the MetriOwl SDK

The MetriOwl SDK keeps counting the **same installation**: it reads the id from the very file the wrapper in
section 6 writes (`Application Support/analytics-installation-id` on Apple platforms,
`noBackupFilesDir/analytics-installation-id` on Android). Use the same app key; there is no gap in the active
installations and no duplicate user. Steps:

1. Replace the dependency: remove `aptabase-swift` / `aptabase-kotlin`, add `metriowl-swift` (product `MetriOwl`) or
   `com.github.entttom.metriowl-kotlin:metriowl`.
2. Replace `import Aptabase` / `com.aptabase.*` with `import MetriOwl` / `com.metriowl.sdk.*`, and the calls:

   | Aptabase | MetriOwl |
   |---|---|
   | `Aptabase.shared.initialize(appKey:with:)` | `MetriOwl.shared.initialize(appKey:with:)` |
   | `Aptabase.shared.trackEvent(_:with:)` | `MetriOwl.shared.trackEvent(_:with:)` |
   | `Aptabase.shared.trackError(_:)` | `MetriOwl.shared.trackError(_:fatal:)` |
   | `Aptabase.instance.initialize(context, key, InitOptions(host = …))` | `MetriOwl.instance.initialize(context, key, InitOptions(host = …))` |
   | `Aptabase.instance.trackEvent(name, props)` | `MetriOwl.instance.trackEvent(name, props)` |

3. Delete the `InstallationID` / `InstallationId` helper and stop adding `installation_id` yourself; the SDK does. If
   your wrapper stored the id somewhere else, pass it once: `InitOptions(host: …, installationId: legacyId)` (Swift) or
   `InitOptions(host = …, installationId = legacyId)` (Kotlin). An explicit valid id wins and is written to the
   standard file, so you can drop the old storage afterwards.
4. Keep a switch for consent if you need one (below). `Analytics.isEnabled` can stay as it is and simply guard the
   `MetriOwl.shared.trackEvent` call.
5. Check **Product analytics** (section 8). A new analytics session starts at the switch; installation counts continue.

Moving the other way (back to the Aptabase SDK) works the same way, because the id file is shared.

## 6. Alternative: the Aptabase SDK with a wrapper

How to use the **official, unmodified Aptabase SDKs**. Use this path if your app targets an OS older than iOS/macOS
26 or if you do not want the MetriOwl SDK.

### What comes from the SDK and what MetriOwl adds

| | Aptabase SDK (unchanged) | MetriOwl / your app code |
|---|---|---|
| Transport | HTTP to `{host}/api/v0/events` (Swift) or `/api/v0/event` (Kotlin), header `App-Key` | receives, validates, stores per tenant and app |
| Session id | created by the SDK, new after 1 h inactivity | used for sessions; links events without installation id to the installation of their session |
| System properties | OS name and version, app version and build, device model, locale, SDK version, debug flag | stored per event (no IP, no User-Agent; see `PRODUCT_ANALYTICS_PRIVACY.md` for the daily user hash and GeoIP) |
| Queue / retry | Swift: in-memory queue, retry on network errors and 5xx; Kotlin: none | answers 4xx for client errors (never retried) |
| Installation id | – | **your app** generates and stores a random id and sends it as property `installation_id` |
| Feature state | – | **your app** sends `feature_state` with the complete state; MetriOwl keeps the last state per installation |
| Dashboard, REST, MCP, retention, adoption | – | MetriOwl |

### 6.1 iOS and iPadOS (Swift)

#### Add the SDK

Xcode → *File → Add Package Dependencies…* → `https://github.com/aptabase/aptabase-swift` (version 0.4.0 or later),
or in `Package.swift`:

```swift
.package(url: "https://github.com/aptabase/aptabase-swift.git", from: "0.4.0")
```

#### Initialise with the MetriOwl host

```swift
import SwiftUI
import Aptabase

@main
struct TimaiApp: App {
    init() {
        Aptabase.shared.initialize(
            appKey: "A-SH-NPWTLL3YIH6ULBZBXFIR3VW7",           // from Settings → Product analytics
            with: InitOptions(host: "https://metriowl.example.com")
        )
        Analytics.track("app_started")
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

The `SH` in the key makes the SDK use the `host` you pass; without `host` it disables tracking.

#### Installation id (random, local, resettable)

Store a random UUID in a file that is excluded from backups, so a restore on another device does not copy the id and
it disappears with the app. Never derive it from device data (no `identifierForVendor`, no advertising id, no
fingerprinting) and never share it with other apps (no App Group). Use exactly this file name: the MetriOwl SDK reads
the same file when you move to it (section 5).

```swift
import Foundation

enum InstallationID {
    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("analytics-installation-id")
    }

    /// The id of this installation, created on first use.
    static var current: String {
        if let data = try? Data(contentsOf: url), let id = String(data: data, encoding: .utf8), !id.isEmpty {
            return id
        }
        let id = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(id.utf8).write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
        return id
    }

    /// Forget the id (e.g. when the user turns analytics off or asks for a reset).
    static func reset() { try? FileManager.default.removeItem(at: url) }
}
```

#### Send events through one small wrapper

Add the installation id to **every** event. MetriOwl can attribute events of the same session without it, but the
SDK starts a new session after one hour of inactivity.

```swift
import Aptabase

enum Analytics {
    /// Set from the user's analytics consent / settings switch.
    static var isEnabled = true

    static func track(_ name: String, _ props: [String: Value] = [:]) {
        guard isEnabled else { return }
        var all = props
        all["installation_id"] = InstallationID.current
        Aptabase.shared.trackEvent(name, with: all)
    }
}

// Own events: snake_case names, primitive property values only (String, Int, Double, Bool).
Analytics.track("absence_created", ["days": 3, "half_day": false])
Analytics.track("expense_created", ["category": "travel"])
Analytics.track("ai_generation_started")
Analytics.track("ai_generation_completed", ["duration_ms": 812])
```

The limits enforced by MetriOwl are the same as in section 3.

#### Feature state

Send the **complete** current state as `feature_state` – on the first launch with analytics, after every change, and at
most once a day on later launches (so stale states are refreshed). Use `1`/`0`: every SDK sends integers unchanged.

```swift
import Foundation

enum FeatureStateReporter {
    private static let lastKey = "analytics.featureState.last"
    private static let sentKey = "analytics.featureState.sentAt"

    static func current() -> [String: Int] {
        [
            "absences": Settings.absencesEnabled ? 1 : 0,
            "expenses": Settings.expensesEnabled ? 1 : 0,
            "ai": Settings.aiEnabled ? 1 : 0,
            "notifications": Settings.notificationsEnabled ? 1 : 0
        ]
    }

    /// Call on launch and after a feature was switched on or off.
    static func reportIfNeeded(force: Bool = false) {
        let state = current()
        let defaults = UserDefaults.standard
        let changed = (defaults.dictionary(forKey: lastKey) as? [String: Int]) != state
        let sentAt = defaults.object(forKey: sentKey) as? Date ?? .distantPast
        guard force || changed || Date().timeIntervalSince(sentAt) > 24 * 60 * 60 else { return }

        Analytics.track("feature_state", state.mapValues { $0 as Value })
        defaults.set(state, forKey: lastKey)
        defaults.set(Date(), forKey: sentKey)
    }
}
```

Define the features in MetriOwl as described in section 3.

#### Errors, offline, debug builds

* The Swift SDK keeps events in memory and sends them every 60 seconds (2 s in debug builds) and when the app goes to
  the background. On network errors and server errors (5xx) it keeps them and tries again; events still queued when
  the app is terminated are lost. MetriOwl answers invalid requests with 4xx; the SDK then drops them and prints the
  reason in the Xcode console (`Aptabase: Failed to send …`).
* Tracking never blocks or throws in your code; there is nothing to catch.
* Before a planned termination you can call `await Aptabase.shared.flush()`.
* Debug builds are sent with `isDebug: true` and hidden in the dashboard by default. Force a mode with
  `InitOptions(host: …, trackingMode: .asRelease)` or `.asDebug`.
* Optional error reports: `Aptabase.shared.trackError(error)` sends to `/api/v0/error`. MetriOwl stores them only if
  an admin linked the key to a generic telemetry source of the app; otherwise they are rejected (403, not retried).

### 6.2 macOS (Swift)

Same SDK, same code as iOS. Create a separate **macOS** key for a separate macOS app; a Mac Catalyst or “Designed for
iPad” build of an iOS app may use the iOS key (it reports `osName` `macOS`).

```swift
import SwiftUI
import Aptabase

@main
struct TimaiMacApp: App {
    init() {
        Aptabase.shared.initialize(
            appKey: "A-SH-…",                                   // macOS key
            with: InitOptions(host: "https://metriowl.example.com")
        )
        Analytics.track("app_started")
        FeatureStateReporter.reportIfNeeded()
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

macOS specifics:

* The SDK flushes when the app becomes inactive and on `willTerminate`; the last flush is asynchronous and may not
  finish. For a sandboxed app the installation id file lives in the container's Application Support directory.
* `deviceModel` is the Mac model identifier (e.g. `Mac15,6`), `osVersion` e.g. `27.1.0`.
* Outgoing connections must be allowed (*App Sandbox → Outgoing Connections (Client)*).

### 6.3 Android (Kotlin)

#### Add the SDK

`settings.gradle.kts`:

```kotlin
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://www.jitpack.io") }
    }
}
```

Module `build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.github.aptabase:aptabase-kotlin:0.1.0")
}
```

The SDK needs the `INTERNET` permission (merged from its manifest).

#### Initialise with the MetriOwl host

```kotlin
import android.app.Application
import com.aptabase.Aptabase
import com.aptabase.InitOptions

class TimaiApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Aptabase.instance.initialize(
            applicationContext,
            "A-SH-RSLR3L5NS7HJC33LMFNK733R",                    // Android key
            InitOptions(host = "https://metriowl.example.com")
        )
        Analytics.init(this)
        Analytics.track("app_started")
        FeatureStateReporter.reportIfNeeded(this)
    }
}
```

#### Installation id (random, local, not backed up)

Android Auto Backup restores `SharedPreferences` on a new device, which would copy the id. Store it in
`noBackupFilesDir` instead (use exactly this file name: the MetriOwl SDK reads the same file when you move to it):

```kotlin
import android.content.Context
import java.io.File
import java.util.UUID

object InstallationId {
    private fun file(context: Context) = File(context.noBackupFilesDir, "analytics-installation-id")

    fun get(context: Context): String {
        val f = file(context)
        if (f.exists()) f.readText().trim().takeIf { it.isNotEmpty() }?.let { return it }
        val id = UUID.randomUUID().toString()
        f.writeText(id)
        return id
    }

    fun reset(context: Context) { file(context).delete() }
}
```

#### Send events through one small wrapper

```kotlin
import android.content.Context
import com.aptabase.Aptabase

object Analytics {
    @Volatile var enabled = true   // from the user's analytics setting
    private lateinit var installationId: String

    fun init(context: Context) { installationId = InstallationId.get(context) }

    fun track(name: String, props: Map<String, Any> = emptyMap()) {
        if (!enabled) return
        Aptabase.instance.trackEvent(name, props + ("installation_id" to installationId))
    }
}

Analytics.track("absence_created", mapOf("days" to 3, "half_day" to false))
Analytics.track("ai_generation_completed", mapOf("duration_ms" to 812))
```

Use only `String`, `Int`, `Long`, `Double` and `Boolean` values; a nested `Map` or `List` is sent as a JSON object or
array and the event is rejected.

#### Feature state

The `FeatureStateReporter` of section 4 works unchanged if you replace `MetriOwl.instance.trackEvent("feature_state",
state)` with `Analytics.track("feature_state", state)`.

#### Errors, offline, debug builds

* The Kotlin SDK sends every event in its own HTTP request on a background thread pool. It has **no queue and no
  retry**: an event sent while offline or rejected by MetriOwl is lost; the reason is printed to standard output
  (`trackEvent failed with status code …`). Re-sending the feature state at least once a day (above) repairs a lost
  state report.
* Tracking never throws into your code.
* Debug builds (`android:debuggable`) are sent with `isDebug: true`. Force a mode with
  `InitOptions(host = …, trackingMode = TrackingMode.asRelease)`.
* The Kotlin Aptabase SDK has no error reporting (`/api/v0/error`); the MetriOwl SDK has.

## 7. Consent and opt-out

Whether you need consent depends on your app, your users and your jurisdiction (see the privacy document). To respect
a user choice, do not call `trackEvent` while analytics is off (with the Aptabase wrapper: set `Analytics.isEnabled` /
`Analytics.enabled` to `false`) and call `InstallationIdentity.reset()` / `InstallationIdentity.reset(context)` (MetriOwl
SDK) or `InstallationID.reset()` / `InstallationId.reset(context)` (wrapper) when the user turns analytics off. The
MetriOwl SDK sends nothing before the first `trackEvent`/`trackError`, so an app can call `initialize` at launch and
add events only after consent. To have the data of an old id deleted, an admin enters the id under **Settings →
Product analytics → Delete data on request**; offer a way to show the id in the app if you want to support such
requests (`MetriOwl.shared.configuration?.installationID` in Swift, `MetriOwl.instance.configuration?.installationId`
in Kotlin). The deletion also removes the support data of that installation (see [`SUPPORT_SDK.md`](SUPPORT_SDK.md)).

If you add the support modules, note that they register the installation and read the support state at app start as
soon as the messenger is shown, independently of analytics events; see the privacy section of
[`SUPPORT_SDK.md`](SUPPORT_SDK.md#privacy-declarations-app-store-and-google-play).

## 8. Check the integration

1. Run a debug build, trigger a few events, open **Product analytics** and switch on “Include debug builds”.
2. **Events** tab: the event names and their properties appear (within about 2 s in debug builds).
3. **Overview**: “Active installations” is a number, not “—”. If it says that events carry no installation id, the
   wrapper is not used for every event (Aptabase path) or the id was invalid.
4. **Feature adoption**: choose the app; the features you defined show values, and keys you send but did not define are
   listed under “reported but not defined yet”.
5. With `curl` (replace key and host):

```bash
curl -i -X POST "https://metriowl.example.com/api/v0/event" \
  -H "Content-Type: application/json" -H "App-Key: A-SH-…" \
  -d '{"timestamp":"2026-11-21T10:00:00Z","sessionId":"test-session","eventName":"curl_test","systemProps":{"isDebug":true,"osName":"iOS","appVersion":"1.0","sdkVersion":"curl"},"props":{}}'
```

A `200` with `"accepted":1` means the key works; `401`/`403` name the problem in `error` (adjust the timestamp to the
current time – events older than 7 days are rejected).

## 9. Privacy declarations (App Store and Google Play)

What the analytics part sends and how to answer the App Store “App Privacy” questions and the Google Play data safety
form is in [`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md) (sections 7 and 8). With the MetriOwl SDK the
privacy manifest of the `MetriOwl` Swift target declares *Product Interaction*, but not the installation id: add
*Device ID* to your app's manifest as described there. If you also use the support, announcement and push modules, the
declarations grow (messages, photos, diagnostics, push token); see
[`SUPPORT_SDK.md`](SUPPORT_SDK.md#privacy-declarations-app-store-and-google-play). You are responsible for your own
declarations.

## 10. Support, announcements and push

The MetriOwl SDK also brings an in-app “Help & Feedback” chat, a speech bubble for new replies, one-time
announcements and push notifications, all managed in MetriOwl. Setup for iOS and Android, the permission rules for
notifications and the privacy declarations: [`SUPPORT_SDK.md`](SUPPORT_SDK.md).
