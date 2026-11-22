# Product analytics – SDK integration

How to send usage events from an iOS/iPadOS, macOS or Android app to ReviewRelay with the **official, unmodified
Aptabase SDKs**. Background, metric definitions and limits: [`PRODUCT_ANALYTICS.md`](PRODUCT_ANALYTICS.md); privacy:
[`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md).

The same steps are available inside every installation under **Product analytics → Add the SDK** (`/usage/setup`),
with the installation's host and, for admins, the real app key filled in.

The examples use a fictitious app with the features *absences*, *expenses*, *AI generation* and *notifications*. They
are examples for your own repositories – ReviewRelay does not change any app.

## What comes from the SDK and what ReviewRelay adds

| | Aptabase SDK (unchanged) | ReviewRelay / your app code |
|---|---|---|
| Transport | HTTP to `{host}/api/v0/events` (Swift) or `/api/v0/event` (Kotlin), header `App-Key` | receives, validates, stores per tenant and app |
| Session id | created by the SDK, new after 1 h inactivity | used for sessions; links events without installation id to the installation of their session |
| System properties | OS name and version, app version and build, device model, locale, SDK version, debug flag | stored per event (no IP, no User-Agent) |
| Queue / retry | Swift: in-memory queue, retry on network errors and 5xx; Kotlin: none | answers 4xx for client errors (never retried) |
| Installation id | – | **your app** generates and stores a random id and sends it as property `installation_id` |
| Feature state | – | **your app** sends `feature_state` with the complete state; ReviewRelay keeps the last state per installation |
| Dashboard, REST, MCP, retention, adoption | – | ReviewRelay |

## 1. Create a key

Admin in ReviewRelay: **Settings → Product analytics → App keys** → app + platform → *Create key*. One key per app and
platform (an iPhone/iPad app uses one iOS key; ReviewRelay still distinguishes iOS and iPadOS). The key looks like
`A-SH-NPWTLL3YIH6ULBZBXFIR3VW7`. It is **public by design** – it can only send events of this app – so it may be
committed to the app's source; rotate it in ReviewRelay if it is abused.

The host is the public URL of your ReviewRelay, e.g. `https://reviewrelay.example.com` (no path, no trailing slash).

## 2. iOS and iPadOS (Swift)

### Add the SDK

Xcode → *File → Add Package Dependencies…* → `https://github.com/aptabase/aptabase-swift` (version 0.4.0 or later),
or in `Package.swift`:

```swift
.package(url: "https://github.com/aptabase/aptabase-swift.git", from: "0.4.0")
```

### Initialise with the ReviewRelay host

```swift
import SwiftUI
import Aptabase

@main
struct TimaiApp: App {
    init() {
        Aptabase.shared.initialize(
            appKey: "A-SH-NPWTLL3YIH6ULBZBXFIR3VW7",           // from Settings → Product analytics
            with: InitOptions(host: "https://reviewrelay.example.com")
        )
        Analytics.track("app_started")
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

The `SH` in the key makes the SDK use the `host` you pass; without `host` it disables tracking.

### Installation id (random, local, resettable)

Store a random UUID in a file that is excluded from backups, so a restore on another device does not copy the id and
it disappears with the app. Never derive it from device data (no `identifierForVendor`, no advertising id, no
fingerprinting) and never share it with other apps (no App Group).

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

### Send events through one small wrapper

Add the installation id to **every** event. ReviewRelay can attribute events of the same session without it, but the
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

Limits enforced by ReviewRelay: event name ≤ 60 characters, ≤ 50 properties, keys ≤ 50 characters, string values ≤ 500
characters, no nested objects or arrays, ≤ 8 KB per event. Never send personal data (names, e-mail addresses, free text
typed by the user); ReviewRelay replaces values that look like an e-mail address with `[redacted]`.

### Feature state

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

In ReviewRelay define the features with the same keys (**Settings → Product analytics → Features**: key `absences`,
usage events `absence_created`, …). Keys that you send but have not defined appear as “reported but not defined yet”.

### Errors, offline, debug builds

* The Swift SDK keeps events in memory and sends them every 60 seconds (2 s in debug builds) and when the app goes to
  the background. On network errors and server errors (5xx) it keeps them and tries again; events still queued when
  the app is terminated are lost. ReviewRelay answers invalid requests with 4xx; the SDK then drops them and prints the
  reason in the Xcode console (`Aptabase: Failed to send …`).
* Tracking never blocks or throws in your code; there is nothing to catch.
* Before a planned termination you can call `await Aptabase.shared.flush()`.
* Debug builds are sent with `isDebug: true` and hidden in the dashboard by default. Force a mode with
  `InitOptions(host: …, trackingMode: .asRelease)` or `.asDebug`.
* Optional error reports: `Aptabase.shared.trackError(error)` sends to `/api/v0/error`. ReviewRelay stores them only if
  an admin linked the key to a generic telemetry source of the app; otherwise they are rejected (403, not retried).

## 3. macOS (Swift)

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
            with: InitOptions(host: "https://reviewrelay.example.com")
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

## 4. Android (Kotlin)

### Add the SDK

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

### Initialise with the ReviewRelay host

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
            InitOptions(host = "https://reviewrelay.example.com")
        )
        Analytics.init(this)
        Analytics.track("app_started")
        FeatureStateReporter.reportIfNeeded(this)
    }
}
```

### Installation id (random, local, not backed up)

Android Auto Backup restores `SharedPreferences` on a new device, which would copy the id. Store it in
`noBackupFilesDir` instead:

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

### Send events through one small wrapper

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

### Feature state

```kotlin
import android.content.Context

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

        Analytics.track("feature_state", state)
        prefs.edit().putString("featureState", encoded).putLong("featureStateSentAt", System.currentTimeMillis()).apply()
    }
}
```

### Errors, offline, debug builds

* The Kotlin SDK sends every event in its own HTTP request on a background thread pool. It has **no queue and no
  retry**: an event sent while offline or rejected by ReviewRelay is lost; the reason is printed to standard output
  (`trackEvent failed with status code …`). Re-sending the feature state at least once a day (above) repairs a lost
  state report.
* Tracking never throws into your code.
* Debug builds (`android:debuggable`) are sent with `isDebug: true`. Force a mode with
  `InitOptions(host = …, trackingMode = TrackingMode.asRelease)`.
* The Kotlin SDK has no error reporting (`/api/v0/error`).

## 5. Consent and opt-out

Whether you need consent depends on your app, your users and your jurisdiction (see the privacy document). The
wrappers above make it easy to respect a user choice: set `Analytics.isEnabled` / `Analytics.enabled` to `false` and
call `InstallationID.reset()` / `InstallationId.reset(context)` when the user turns analytics off. To have the data of an
old id deleted, an admin enters the id under **Settings → Product analytics → Delete data on request**; offer a way to
show the id in the app if you want to support such requests.

## 6. Check the integration

1. Run a debug build, trigger a few events, open **Product analytics** and switch on “Include debug builds”.
2. **Events** tab: the event names and their properties appear (Swift: within about 2 s in debug builds).
3. **Overview**: “Active installations” is a number, not “—”. If it says that events carry no installation id, the
   wrapper is not used for every event.
4. **Feature adoption**: choose the app; the features you defined show values, and keys you send but did not define are
   listed under “reported but not defined yet”.
5. With `curl` (replace key and host):

```bash
curl -i -X POST "https://reviewrelay.example.com/api/v0/event" \
  -H "Content-Type: application/json" -H "App-Key: A-SH-…" \
  -d '{"timestamp":"2026-11-21T10:00:00Z","sessionId":"test-session","eventName":"curl_test","systemProps":{"isDebug":true,"osName":"iOS","appVersion":"1.0","sdkVersion":"curl"},"props":{}}'
```

A `200` with `"accepted":1` means the key works; `401`/`403` name the problem in `error` (adjust the timestamp to the
current time – events older than 7 days are rejected).
