# In-app support, announcements and push – guide for app developers

How to add a “Help & Feedback” chat, a speech bubble for new replies, one-time announcements and push notifications to
an iOS, iPadOS, macOS or Android app with the **MetriOwl SDK**, and how to manage all of it in MetriOwl. The SDK is open
source (MIT) and shares its app key and installation id with the usage analytics:
[`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md) covers installation, events and errors; this guide covers
everything on top.

| | Swift (iOS, iPadOS, macOS 26+) | Kotlin (Android, minSdk 26) |
|---|---|---|
| Repository | `https://github.com/entttom/metriowl-swift` | `https://github.com/entttom/metriowl-kotlin` |
| Version of this guide | tag `0.4.0`, Swift 6.2 | `0.4.0` via JitPack, `compileSdk` 37.2 for the UI module |
| Analytics core | product `MetriOwl` | module `metriowl` |
| Support client (no UI) | product `MetriOwlSupport` | module `metriowl-support` |
| Screens (SwiftUI / Compose) | product `MetriOwlSupportUI` | module `metriowl-support-ui` |

How the app talks to the server (headers, endpoints, error codes, limits) is specified in
[`SUPPORT_PROTOCOL.md`](SUPPORT_PROTOCOL.md) (German); you do not need it to use the SDK. Developer contract of the
server area: [`inventory/support.md`](inventory/support.md).

Contents: [1 Overview](#1-overview) · [2 Prepare MetriOwl](#2-prepare-metriowl) · [3 iOS and iPadOS](#3-ios-ipados-and-macos-swift) ·
[4 Android](#4-android-kotlin) · [5 What users see](#5-what-users-see) · [6 Diagnostics and app state](#6-diagnostics-and-app-state) ·
[7 Triggers](#7-shake-screenshot-and-crash-follow-up) · [8 Announcements](#8-announcements) · [9 Push](#9-push-notifications) ·
[10 Checks and offline](#10-when-the-app-asks-the-server-and-what-happens-offline) · [11 Limits and blocking](#11-limits-and-blocking) ·
[12 Deleting data](#12-deleting-data) · [13 API and MCP](#13-api-and-mcp) ·
[Privacy declarations](#privacy-declarations-app-store-and-google-play)

## 1. Overview

* **Conversations.** A user starts as many conversations as they like (category *Problem*, *Bug*, *Idea* or
  *Question*) with text, up to 5 photos per message and, if they agree, diagnostic data. The team answers in the
  MetriOwl web inbox. After a conversation is resolved the user can rate it (helpful / not helpful).
* **Identity is the installation.** There are no accounts: each installation registers itself and gets a secret that
  stays in the Keychain (Apple, this-device-only) or an Android-Keystore-encrypted file outside backups. After a
  reinstall or on a new device the conversations are deliberately gone.
* **Speech bubble.** `…Messenger` shows a bubble on the app's main screen when the team has answered; a tap opens an
  animated chat window (a cross-fade when the system asks for reduced motion).
* **Announcements.** One-time messages with an optional image and button, targeted by platform, version, language,
  country and feature flag.
* **Push** (optional). Replies and, if you like, announcements arrive as APNs/FCM notifications. Without push the app
  checks at start, when it comes to the foreground and while the chat is open.
* **MetriOwl side.** Inbox, answers (templates, AI drafts, translation), status, assignment, link to known issues,
  announcements, blocking, settings, REST API and MCP tools.

Everything is available in German and English, in light, dark and automatic mode, on iPhone and iPad (and Mac).

## 2. Prepare MetriOwl

1. **The app and its key.** Support belongs to an app that exists in MetriOwl. Create the
   app key under **Settings → Product analytics → App keys** (see
   [`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md#2-create-a-key)); the **same key** serves analytics and
   support, and the SDK needs the host of your MetriOwl (`https://metriowl.example.com`). Support has no on/off switch
   per app: it is live as soon as an app with this key registers its first installation. A revoked or disabled key
   makes every support request fail with `invalid_app_key`.
2. **Support settings** (admins): **Settings → In-app support** (`/settings/in-app-support`, also reachable with the
   *Support settings* button of the inbox). Choose the app, then:
   * *Chat* – **Expected response time** (*No statement*, *Within a few minutes*, *Within a few hours*, *Within a day*,
     *Within a few days*) and the **Away message** in German and English (shown while nobody is available; English is
     used for every other language). The chat of the app shows both.
   * *Ways to report a problem* – the three switches **Shake to report**, **Offer to report after a screenshot** and
     **Ask after a crash**. The SDK reads them with every check, so you can switch them off without an app update (see
     [section 7](#7-shake-screenshot-and-crash-follow-up)).
   * *Data* – **Keep conversations for (days)** (7 to 3650, default 365; applies to the whole workspace) and the storage
     used by the images of the app.
   * *Push notifications to app users (optional)* – the Apple and Google credentials ([section 9](#9-push-notifications)).
3. **The team.** The inbox is **Support** in the sidebar (`/support`): status tabs (*Open*, *Waiting for the user*,
   *Resolved*), filters for app, category and platform, ratings after resolution, and the buttons **Announcements**,
   **Blocked installations** and **Support settings**. Roles: everybody with access to the app reads; editors reply, add
   internal notes and change status; admins block installations, delete conversations and manage announcements,
   settings and push credentials. Team members get a notification of the type *Support message* for new conversations
   and messages (personal notification settings decide the channel).
4. **Optional:** link a conversation to a *known issue* of the intelligence area (automatic reply, closing message when
   the issue is fixed), and find every new conversation as an entry of the built-in source “In-App” in *Customer feedback*.

## 3. iOS, iPadOS and macOS (Swift)

### Install

```swift
// Package.swift – or Xcode: File → Add Package Dependencies…
.package(url: "https://github.com/entttom/metriowl-swift", from: "0.4.0")
```

Add the products `MetriOwl`, `MetriOwlSupport` and `MetriOwlSupportUI` to your app target. Requires iOS, iPadOS or macOS
26 and Swift 6.2; for older systems there is no support module.

### Initialise and add the messenger

```swift
import SwiftUI
import MetriOwl
import MetriOwlSupport
import MetriOwlSupportUI

@main
struct TimaiApp: App {
    @UIApplicationDelegateAdaptor(MetriOwlAppDelegate.self) private var appDelegate   // only for push, see section 9

    init() {
        MetriOwl.shared.initialize(
            appKey: "A-SH-NPWTLL3YIH6ULBZBXFIR3VW7",
            with: InitOptions(host: "https://metriowl.example.com")
        )
        Task {
            // Optional: the app's own state for a report, only sent when the user agrees to diagnostics.
            await SupportCenter.shared.setAppStateProvider { ["screen": "home", "signed_in": true] }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .metriowlMessenger(MessengerOptions(shakeToReport: true, screenshotPrompt: true, crashFollowUp: true))
        }
    }
}
```

`MetriOwl.shared.initialize` is required: the support client reads the key, host and installation id from it. It does
not send events by itself. `.metriowlMessenger()` adds, over the view it is attached to: the speech bubble, the chat
window, the announcement popup and the triggers you switch on. Attach it **once** to the root view to cover every
screen, or to your main screen to show the bubble there only. `MessengerOptions` (all `Bool`):

| Option | Default | Meaning |
|---|---|---|
| `showsBubble` | `true` | speech bubble for new replies |
| `showsAnnouncements` | `true` | announcements as a popup |
| `shakeToReport` | `false` | offer a report after a shake (iOS) |
| `screenshotPrompt` | `false` | offer a report after a screenshot (iOS) |
| `crashFollowUp` | `false` | offer a report after the last run ended with a fatal error |

On macOS use `NSApplicationDelegateAdaptor(MetriOwlAppDelegate.self)`; shake and screenshot triggers exist on iOS only.

### Entry in the app's settings

Present `SupportView` – the full “Help & Feedback” list with a new-conversation button – from your settings screen:

```swift
struct SettingsView: View {
    @State private var showSupport = false

    var body: some View {
        Form {
            // …
            Button("Help & Feedback") { showSupport = true }
        }
        .sheet(isPresented: $showSupport) {
            SupportView(onClose: { showSupport = false })
        }
    }
}
```

`SupportView()` also works as the destination of a `NavigationLink`. Without a close action the view has no close
button. Tapping the speech bubble opens the same screen in the animated chat window.

### Without the SDK's screens

`MetriOwl.shared.support` (the same object as `SupportCenter.shared`) is the client without UI: `conversations()`,
`conversation(id:)`, `createConversation(_:)` with a `NewConversationDraft`, `send(_:in:)` with a `MessageDraft`,
`markRead(conversationID:)`, `rate(conversationID:rating:)`, `pendingMessages()`, `announcementToPresent()` and
`reportAnnouncement(_:kind:)`, `registerPushToken(_:environment:announcements:)`, `removePushToken()` and
`deleteEverything()`. Add only `MetriOwlSupport` to the target if you build your own UI.

## 4. Android (Kotlin)

### Install

```groovy
// settings.gradle
dependencyResolutionManagement { repositories { google(); mavenCentral(); maven { url 'https://jitpack.io' } } }

// app/build.gradle
dependencies {
    implementation 'com.github.entttom.metriowl-kotlin:metriowl-support-ui:0.4.0'   // brings metriowl and metriowl-support
}
```

Use `metriowl-support` alone if you build your own UI. `metriowl-support-ui` needs `compileSdk` 37.2 or newer
(Compose 1.13, Material 3).

### Initialise and add the messenger

```kotlin
class TimaiApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        MetriOwl.instance.initialize(this, "A-SH-RSLR3L5NS7HJC33LMFNK733R", InitOptions(host = "https://metriowl.example.com"))
        // Optional: the app's own state for a report, only sent when the user agrees to diagnostics.
        MetriOwl.instance.support.setAppStateProvider { JSONObject().put("screen", "home").put("signed_in", true) }
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MetriOwlTheme {                 // optional: Automatic, Light or Dark for the app and the SDK: MetriOwlUi.appearance
                MetriOwlMessenger(MessengerOptions(shakeToReport = true, screenshotPrompt = true, crashFollowUp = true)) {
                    TimaiApp()
                }
            }
        }
        // A tap on a push notification of the team carries the conversation.
        MetriOwlPush.conversationIdFrom(intent)?.let { SupportModel.openChat(it) }
    }
}
```

Imports: `com.metriowl.sdk.MetriOwl`, `com.metriowl.sdk.InitOptions`, `com.metriowl.sdk.support.support` (the extension
`MetriOwl.instance.support`), `com.metriowl.sdk.support.MetriOwlPush`, `com.metriowl.sdk.support.ui.MetriOwlMessenger`,
`MessengerOptions`, `MetriOwlTheme` and `SupportModel` from `com.metriowl.sdk.support.ui`, `org.json.JSONObject`.
`MessengerOptions` has the same five options and defaults as in Swift (`showsBubble`, `showsAnnouncements`,
`shakeToReport`, `screenshotPrompt`, `crashFollowUp`); shake uses the accelerometer, the screenshot offer needs
Android 14 or newer.

The module declares the permissions `INTERNET`, `ACCESS_NETWORK_STATE` (send queued messages when the network is back),
`POST_NOTIFICATIONS` and `DETECT_SCREEN_CAPTURE`. The SDK stores everything in `noBackupFilesDir` and the Android
Keystore; copy the exclude rules of `metriowl_backup_rules.xml` (Android 11 and older, `android:fullBackupContent`) and
`metriowl_data_extraction_rules.xml` (Android 12 and newer, `android:dataExtractionRules`) from `metriowl-support` into
your manifest as a second line of defence.

### Entry in the app's settings

Either open the messenger's chat window (needs `MetriOwlMessenger` above in the tree):

```kotlin
Button({ SupportModel.openChat() }) { Text("Help & Feedback") }
```

or embed the screen in your own navigation (list and conversation sit side by side from 600 dp width):

```kotlin
MetriOwlTheme { SupportScreen(onClose = { navController.popBackStack() }) }     // onClose is optional
```

### Without the SDK's screens

`MetriOwl.instance.support` (the object `SupportCenter.shared`) offers `createConversation(NewConversationDraft(…))`,
`send(MessageDraft(…), conversationId)`, `conversations()`, `conversation(id)`, `markRead`, `rate`, `pendingMessages()`,
`announcementToPresent()`, `reportAnnouncement`, `registerPushToken`, `removePushToken()` and `deleteEverything()`;
errors are typed (`SupportError.Api`, `Transport`, `InvalidImage`, …).

## 5. What users see

* **Help & Feedback.** The list of the user's conversations (newest activity first, at most 50) with unread counts, the
  expected response time and the away message of the app ([section 2](#2-prepare-metriowl)), a button for a new
  conversation, a notification row ([section 9](#9-push-notifications)) and, for messages waiting for the network, a
  *Waiting to be sent* section. Several conversations can run in parallel (limits: [section 11](#11-limits-and-blocking)).
* **New conversation.** Category (*Problem*, *Bug*, *Idea*, *Question*), optional subject (≤ 200 characters), text
  (≤ 8000), up to 5 photos, and the switch **Send diagnostic data** (on by default, see
  [section 6](#6-diagnostics-and-app-state)). Replies can carry photos; the diagnostics switch belongs to the new conversation (the SDK sends no
  diagnostics with replies). A conversation that was `waiting_for_user` or `resolved` becomes `open` again with the next user message.
* **Photos and redaction.** Photos come from the system photo picker (no photo-library permission is needed). Before the
  upload the SDK re-encodes every picture: no location or camera data (EXIF/XMP), rotated upright, longest edge at most
  2048 px, JPEG or PNG. The user can **cover areas in black** before sending (the editor opens from the thumbnail); the
  covered pixels are replaced on the device, so they are really gone. The server cleans pictures as well, but only the SDK
  can make sure a redaction is final. Screenshots offered by the triggers are handled the same way.
* **Speech bubble.** “New reply from the team” with a counter and a preview of the latest reply; a close button hides it
  until there are more unread replies. Tapping it opens the conversation.
* **Look.** Light, dark or automatic; on Apple platforms follow the app's `preferredColorScheme`, on Android
  `MetriOwlUi.appearance` (`Automatic`, `Light`, `Dark`). English and German; layouts for iPhone, iPad and large
  Android screens.

## 6. Diagnostics and app state

The switch **Send diagnostic data** decides what is stored with a message:

* **Off:** the server stores the platform and the app version only (the SDK always sends `app_version`).
* **On:** the SDK adds the id of the current analytics session and, if you set one, the **app state**. The server adds,
  from the usage analytics: version, build, platform, OS, device model, the last reported *feature state*, the **names**
  (never the properties) of the last 20 events of that session and the last 5 errors of the installation. The team sees
  this in the diagnostics panel of the conversation, with links into **Product analytics**. The snapshot is stored with
  the message, so it stays readable after old events were deleted.
* **App state** is a small JSON object your app provides through `setAppStateProvider` (Swift: `JSONValue`, Kotlin:
  `JSONObject`): the current screen, a feature flag, the selected plan. At most 16 KB; the server cuts depth (6), keys
  per object (50), list length (50) and text length (500) and masks e-mail addresses, phone numbers, card numbers, IP
  addresses and tokens. Do not put personal data into it. The provider is called only when the user agreed.

Because the server builds the context from the analytics, diagnostics are richest when the app also tracks events and
feature state ([`PRODUCT_ANALYTICS_SDK.md`](PRODUCT_ANALYTICS_SDK.md)); without any events only platform and version
arrive. The installation id of analytics and support is the same.

## 7. Shake, screenshot and crash follow-up

Three optional triggers open the report form with context prepared. Each has two switches that both must be on:
**in the app** (`MessengerOptions`, default off) and **in MetriOwl** (**Settings → In-app support → Ways to report a
problem**, default on, read with every check):

| Trigger | App option | MetriOwl switch | What happens |
|---|---|---|---|
| Shake the device | `shakeToReport` | *Shake to report* | an alert asks “Do you want to report a problem?” and offers a picture of the screen as an attachment |
| Screenshot | `screenshotPrompt` | *Offer to report after a screenshot* | the same alert; the picture is the app's own window (iOS: the system screenshot notification; Android 14+: `DETECT_SCREEN_CAPTURE`) |
| After a crash | `crashFollowUp` | *Ask after a crash* | at the next start: “The app ended unexpectedly”, the new report is of category *Bug* and connected to the error of that session |

**Users can turn the shake off** (since SDK 0.3.0 on Apple platforms, 0.2.0 on Android). When the app uses
`shakeToReport` and the team allows it, the SDK's help screen (`SupportView` / `SupportScreen`) shows the switch *Shake to
report a problem*. It is on by default, is stored on the device and only ever turns the offer off. To show the same switch
in your own settings, use `MetriOwlShakeToggle()`; to read or set the choice, `MetriOwlShakeSetting.isEnabled` (Swift) or
`MetriOwlShakeSetting.isEnabled(context)` / `setEnabled(context, …)` (Kotlin).

The user can always cover areas of the attached picture before sending. The crash prompt needs a *fatal error marker*:
the SDK writes it when the app ends with an uncaught exception (the messenger installs the handler when `crashFollowUp`
is on; the handler chains to the one installed before, so Crashlytics and the system dialog keep working) or when you
report `MetriOwl.shared.trackError(error, fatal: true)` / `MetriOwl.instance.trackError(error, fatal = true)`. On Apple
platforms only uncaught Objective-C exceptions are caught automatically; Swift runtime traps and signals leave no marker,
so report such errors yourself where you can. The marker is offered once.

## 8. Announcements

Announcements are written in MetriOwl and shown once per installation.

**Create one:** **Support → Announcements** (`/support/announcements`; everybody with access reads, admins manage).
*New announcement* creates a draft; **nothing reaches the app until you *Publish* it**. Fields:

* *Title* and *Text* in English (also used for every language without its own text) and German. *Add language* adds
  title, text and button label in a further language; the app shows the language of the device. Regional variants are
  one language (`pt` covers Brazil and Portugal). The text supports inline Markdown (bold, italic, links). Optional
  *Image* (JPEG or PNG up to 8 MB, metadata removed; uploads in the web only).
* *Button* – optional *Label* (without one in the language of the device the app shows the English one) and *Address*:
  an `https://…` link or a deep link of your app. The app opens it when the user taps the button; register the URL
  scheme in your app for deep links.
* *Audience* – leave everything empty to reach every installation of the app, or restrict by *Platforms* (`ios`,
  `android`, `macos`), *Device languages* (`de`, `en`), *From version* / *Up to version* (numeric, inclusive: `2.3`
  also covers `2.3.1`), *Countries* (ISO codes) and *Feature flag* (only installations whose last `feature_state` has
  this feature on). An installation whose fact is unknown (no country, no feature state) does not match a restriction
  on it.
* *Schedule and push* – optional start and end (UTC) and **Also send a push notification** (only works with push
  credentials and only reaches installations that allowed push for announcements, once).
* Status: *Draft*, *Published*, *Paused*, *Ended* (ending is final); the list shows the counts **Shown**, **Closed**
  and **Button tapped**.

**What the app does:** the state check ([section 10](#10-when-the-app-asks-the-server-and-what-happens-offline)) carries
at most **one** due announcement – the oldest published one inside its time window that matches the audience and that
the installation has not yet reported as shown. The messenger shows it as a popup at the next check after it was
published (app start or return to the foreground), reports *shown* immediately, and *closed* or *button tapped* when the
user acts. Each kind counts at most once per installation. The SDK also remembers on the device that the user saw it, so
it does not come back when the receipt could not be sent (offline); the receipt is sent later. Blocked installations
(section 11) still receive announcements. An app that uses `MetriOwlSupport` without the messenger calls
`announcementToPresent()` and `reportAnnouncement(_:kind:)` itself.

### When to announce something

Prepare an announcement ("What's new") together with every release that brings **major** new features, a fundamental
change or an important fix. Leave it out for small changes, minor bug fixes and anything users would not miss. Write
it in German and English, restrict it with *From version* to the release that contains the news, add a picture when it
explains more than words, and publish it once the release is available in the store. Every app offers the latest
announcement again in its settings (`MetriOwlAnnouncements.shared.showLatest()`).

### Announcements without an installation id (both SDKs, from 0.4.0)

For apps that promise to send no id at all. Instead of the messenger attach

```swift
ContentView().metriowlAnnouncements(isEnabled: hasConsent)
```

or on Android, on the main screen,

```kotlin
MetriOwlAnnouncementHost(isEnabled = hasConsent)
```

It needs an initialised client and works with `InitOptions(sendsInstallationId: false)`: the SDK neither
creates nor reads an installation id and does not register. It sends the app key, platform, app version and language,
MetriOwl answers with the matching announcements, and the device remembers which ones were shown (one per app start).
With `isEnabled: false` it sends nothing. Call `AnnouncementFeed.shared.skipCurrent()` once after a **new** user finished your
onboarding, so that news of versions they never used do not appear.

The latest announcement and its picture stay on the device. Offer them in your settings: when
`MetriOwlAnnouncements.shared.hasLatest` is `true`, a button calls `showLatest()`. That sends nothing.

**Consent:** with `InitOptions(requiresConsent: true)` events, error reports and these announcements wait until the user
agreed. `.metriowlConsentPrompt(MetriOwlConsentDetails(…))` asks once and lists what is sent and what never is;
`MetriOwlConsentToggle()` belongs on your privacy screen, `MetriOwlConsentView` into your own onboarding.

**Android** uses the same names: `MetriOwlAnnouncements.hasLatest` / `showLatest()`, `InitOptions(requiresConsent = true)`,
`MetriOwlConsentPrompt(MetriOwlConsentDetails(…))`, `MetriOwlConsentToggle()` and `MetriOwlConsentView`.

Differences: *Countries* and *Feature flag* cannot be checked, so announcements restricted by them never appear; there is
no push; the counts are plain sums (a reinstalled app counts again) and are added to those of installations. If the app
also uses the messenger, pass `MessengerOptions(showsAnnouncements: false)`, otherwise users see announcements twice.
The protocol is described in [`SUPPORT_PROTOCOL.md`](SUPPORT_PROTOCOL.md), section 3.12.

## 9. Push notifications

Push is optional. Without it everything works; the app checks at start, in the foreground and while the chat is open.
With push the user also gets a notification when the team replies (title “New reply”, a short preview, the badge/unread
count; in the language of the device) and, if you switch it on per announcement, when you publish one. Internal notes
never produce a push. Blocked installations get no reply push.

### 9.1 Upload the credentials in MetriOwl

Admins: **Settings → In-app support** → app → *Push notifications to app users (optional)*. Keys are stored encrypted and
never shown again; each provider has **Test** and **Remove**, and a status (*Not set up*, *Saved, not tested yet*,
*Working*, *Rejected by the provider*).

* **Apple (APNs):** *Key ID* and *Team ID* (10 characters each), *Bundle ID* of the app, *Environment*
  (*Production* or *Sandbox*; used only when the app does not send one with its token) and the **Authentication key
  (.p8)** from the Apple Developer account (*Certificates, Identifiers & Profiles → Keys*, with “Apple Push
  Notifications service (APNs)” enabled). A team-scoped key works for all your apps.
* **Google (FCM):** the **Service account (JSON)** of the Firebase project of the app (*Project settings → Service
  accounts → Generate new private key*); MetriOwl shows project and service account. The app must use the same Firebase
  project.

If a provider refuses the credential, MetriOwl shows a warning and stops sending until you save a working one; replies
stay available in the app.

### 9.2 iOS: capability and token

1. In Xcode add the capability **Push Notifications** (entitlement `aps-environment`) and, as the example app does,
   **Background Modes → Remote notifications** (`UIBackgroundModes: remote-notification`, optional; the example app
   enables it). The notifications MetriOwl sends are visible alerts and do not depend on it.
2. Use the SDK's app delegate (`@UIApplicationDelegateAdaptor(MetriOwlAppDelegate.self)`, see above). It sets itself as
   the notification center delegate, sends the APNs token to MetriOwl, reads the state once when a push arrives and
   opens the conversation when the user taps the notification. The token's environment is `sandbox` in debug builds
   and `production` otherwise (`PushEnvironment.automatic`).
3. If your app already has a delegate, forward the same calls: in
   `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`
   `await SupportCenter.shared.registerPushToken(deviceToken)`; in
   `application(_:didReceiveRemoteNotification:)` `await SupportCenter.shared.refreshState(reason: .manual)`; and when
   the user taps a notification set `SupportModel.shared.requestedConversationID` from
   `userInfo["conversation_id"]` and `SupportModel.shared.isChatOpen = true`.

### 9.3 Android: Firebase and the three forwards

The SDK has no Firebase dependency; your app owns Firebase (`google-services.json`, the Firebase Messaging dependency,
the service declaration) and forwards:

```kotlin
class AppMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) = MetriOwlPush.onNewToken(token)
    override fun onMessageReceived(message: RemoteMessage) {
        if (!MetriOwlPush.onMessageReceived(message.data)) { /* your own push */ }
    }
}

// In Application.onCreate: after the user allowed notifications in the system dialog, fetch the token.
MetriOwlPush.onPermissionGranted = {
    FirebaseMessaging.getInstance().token.addOnSuccessListener { MetriOwlPush.onNewToken(it) }
}
```

`onMessageReceived` returns whether the message was one of MetriOwl (data key `metriowl` or `conversation_id`); the SDK
then reads the state once. The notification itself is shown by Firebase when the app is in the background. When the user
taps it, `MetriOwlPush.conversationIdFrom(intent)` gives the conversation (see `MainActivity` above; call it in
`onNewIntent` as well if the activity is `singleTop`). `onNewToken` does nothing before
`MetriOwl.instance.initialize(…)`, so initialise in `Application.onCreate`. Remove the permission with
`<uses-permission android:name="android.permission.POST_NOTIFICATIONS" tools:node="remove" />` in your manifest if the
app does not offer push at all.

### 9.4 The permission pre-prompt (Apple App Review guideline 5.1.1(iv))

If an app shows its own explanation before the system permission prompt, Apple requires: **one neutral button**
(“Continue” / “Weiter”, never “Allow”, “Erlauben”, “Enable” or anything that tells the user how to answer), **no way to
postpone or skip** the explanation (no “Later”, “Not now”, “Skip”, close button) and the system prompt **right after**
the button. Skip options may appear only after the system prompt was shown. If a feature cannot work after a denial,
explain that and link to the Settings app instead of asking again. Apple rejected an app for breaking this; the SDK
follows the rule on both platforms (it is applied on Android too):

* **Swift:** `.metriowlPushPrompt(isPresented:)` presents a sheet that looks at the permission first. While the system
  has not asked yet it shows the explanation with the single button **Continue**, which calls the system prompt at once
  (the sheet cannot be dismissed by swiping). After a denial it shows *Notifications are off* with **Open Settings** and
  **Close** instead of asking again; when notifications are on it closes itself. The notification row inside
  `SupportView` uses the same screen. `PushPromptView` is the explanation alone.
* **Kotlin:** `MetriOwlPushPrompt(visible = show, onFinished = { show = false })` is a full-screen dialog with the same
  rules (one **Continue** button, Back is swallowed, Continue opens the Android 13 permission dialog at once, a
  denial leads to an explanation with a link to the notification settings of the app). On Android 12 and older there is
  no runtime permission; Continue just proceeds.

Use it as it is. If you build your own explanation screen, apply the rules above to **every** permission your app asks
for, on every path (including shortcuts such as a restored or pre-configured setup that jumps past later steps).

### 9.5 The announcements switch

The notification row of Help & Feedback has a switch **Also tell me about news** (Swift and Android). The
server records the choice per installation (`announcements` with the push token) and sends announcement pushes only
to installations that said yes. The switch starts **off** (since SDK 0.1.1): announcement pushes are opt-in, and the
switch always shows what the server uses. Flipping it sends the choice right away; a later token update without
`announcements` keeps it. If your app asks for this consent elsewhere (for example in onboarding), pass it with
`registerPushToken(_:announcements:)` (Swift; `MetriOwlAppDelegate` is `open`, override its token method) or
`MetriOwlPush.onNewToken(token, announcements = true)` (Kotlin). Replies to the user's own conversations are always
pushed once the user allowed notifications; the switch is only about announcements.

## 10. When the app asks the server and what happens offline

* **Checks.** The SDK reads `GET /api/v0/support/state` (with the last `ETag`; an unchanged state costs an empty `304`)
  **at app start, when the app comes to the foreground and while the chat or `SupportView`/`SupportScreen` is open**
  (every 45 seconds, growing up to 10 minutes after failures and honouring `Retry-After`; at least 5 seconds between
  two checks triggered by the app). The answer drives the speech bubble, expected response time, away message, trigger
  switches and the due announcement.
* **No background polling.** The only request the SDK makes outside the foreground is **one** state read when a push
  arrives. A reply therefore shows up at the next check; with push it shows up as a notification immediately.
* **Offline.** A new conversation, a message and an announcement receipt are written to a queue on the device first and
  sent with a stable `Idempotency-Key`, so nothing is stored twice. The user sees the conversation at once (*Waiting to
  be sent*); the queue is sent when the connection is back (network monitor) and retried with growing delays (5 seconds
  to 15 minutes). Rate limits (429) pause the queue until `Retry-After`; a permanent refusal is kept, shown with its
  reason and can be deleted.
* **Lost secret.** If the server does not know the installation any more (for example after erasing its data in
  MetriOwl), the SDK registers again once and repeats the request; the conversations are then gone.

## 11. Limits and blocking

* **Limits per installation** (the server counts in memory; a refused request counts nothing): 5 new conversations per
  day, 30 messages per hour, 20 pictures per day (5 per message, 8 MB each), checks of the state 120 per hour (also
  `304`), push-token calls 30 per hour, announcement receipts 120 per hour; per app key registrations 600 and announcement receipts without an id 1200 per minute;
  generous per-IP and per-key limits for all `/api/v0/` paths. A refused request returns `429` with `Retry-After`; the
  SDK queues and retries, the user only sees that the message is waiting. While testing you can hit “5 conversations
  per day”: use a fresh installation (reinstall or reset the installation id).
* **Blocking (shadow ban).** Admins block an installation from its conversation (**Administration → Block
  installation**) and list/unblock them at **Support → Blocked installations** (`/support/blocked`). The blocked user
  notices nothing: the app gets the same answers as before (201, same shape), their own conversations and pictures stay
  visible to them, they get no error and the SDK cannot and must not detect it. For the team the content is invisible:
  no notification, no feedback-hub entry, no AI call, no counts, no reply push. Blocking hides the existing content
  of the installation too; unblocking shows its conversations to the team again. Announcements still
  reach blocked installations. Blocked installations run through the same limits so that nothing differs.

## 12. Deleting data

* **In the app.** `try await SupportCenter.shared.deleteEverything()` (Swift) / `MetriOwl.instance.support.deleteEverything()`
  (Kotlin, `suspend`) deletes everything the installation has in the support area – registration, conversations,
  messages, pictures, push token, announcement receipts – on the server and the local copy and the secret on the device.
  `removePushToken()` removes only the token and the announcement consent (user turned notifications off or signed out).
  Offer these in your privacy settings if you want users to delete themselves.
* **In MetriOwl.** Admins delete one conversation (**Delete conversation**) or erase all data of one installation id
  under **Settings → Product analytics → Delete data on request**, which also removes the support data of that
  installation (conversations, messages, images, push token, receipts) in one go; the same is possible through the API
  (`POST /v1/support/installations/:id/erase`). Deleting an app removes its support data and attachment files.
* **Automatically.** Conversations whose last message is older than the retention period (**Settings → In-app support
  → Data**, default 365 days, any status) are deleted with their messages, pictures and feedback entries; installations
  that registered but never wrote are cleaned up as well. Raw analytics events follow their own retention
  ([`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md)).

## 13. API and MCP

The team inbox is also available to scripts and AI apps, with the same rules as the web (role, app access, push, audit
log): conversations, replies, internal notes, status, assignment, known-issue links, blocking and erasing
installations, announcements, support settings and push credentials. Operations and permissions (`support:read`,
`support:write`, `support:manage`) are listed in the “Support” section of [`API.md`](API.md#support-in-app-konversationen);
the MCP tools (`support_*`) follow from them, see [`MCP.md`](MCP.md). The app protocol itself
(`/api/v0/support/*`) is in [`SUPPORT_PROTOCOL.md`](SUPPORT_PROTOCOL.md).

## Privacy declarations (App Store and Google Play)

> **You are responsible for your own declarations.** This section describes what the SDK and MetriOwl actually send and
> store, and suggests answers. It is a technical description, not legal advice. What you must declare, whether you need
> consent and what your privacy notice must say depends on your app, your users and the law that applies; check every
> answer against your own app, your own additions (for example texts in `app_state` or in event properties) and the
> current wording of Apple's and Google's forms. Roles: the operator of your MetriOwl processes the data on your behalf;
> nothing is sent to Aptabase or any other third party by these features. Analytics specifics:
> [`PRODUCT_ANALYTICS_PRIVACY.md`](PRODUCT_ANALYTICS_PRIVACY.md).

### What the SDKs send

| Data | When | Module | Required? | Stored by MetriOwl |
|---|---|---|---|---|
| **Analytics events**: event name, timestamp, session id, your properties, `installation_id`, locale (language code), OS name and version, app version and build, device model, SDK version, debug flag | only when your code calls `trackEvent` | `MetriOwl` | your decision (consent, setting) | yes, see the analytics privacy document |
| **Error reports**: error type, message, stack trace, severity, session id, OS, app version | only when your code calls `trackError` | `MetriOwl` | your decision | yes, if a telemetry source is linked |
| **Installation id**: random UUID, no device data | with every analytics event and at support registration | `MetriOwl`, `MetriOwlSupport` | yes for support | yes |
| **Registration**: installation id, platform (`ios`, `macos`, `android`), device language | automatically at the first start of the messenger/support client | `MetriOwlSupport` | yes while the messenger is used | yes; the returned secret is stored as a hash, in the Keychain/Keystore on the device |
| **State checks**: no content, only the headers (app key, installation id, secret, `Accept-Language`) | start, foreground, open chat | `MetriOwlSupport` | yes while the messenger is used | “last seen” time of the installation |
| **Messages**: category, subject, text | only when the user writes | `MetriOwlSupport(UI)` | optional (user action) | yes, until the retention period ends or deletion |
| **Photos / screenshots**: re-encoded, without location and camera data, with covered areas blacked out | only when the user attaches | `MetriOwlSupport(UI)` | optional (user action) | yes, files below the workspace's data directory |
| **Diagnostics** (switch on): app version, analytics session id, optional `app_state`; the server adds OS, device model, feature state, names of recent events, recent errors | only with the user's switch | `MetriOwlSupport(UI)` | optional; on by default, visible switch | yes, with the message |
| **Push token** (APNs or FCM) and the announcement opt-in | after the user allowed notifications | `MetriOwlSupport(UI)`, your delegate/service | optional | yes, encrypted |
| **Announcement receipts**: shown, closed, button tapped | when an announcement is shown | `MetriOwlSupport(UI)` | yes while announcements are on (`showsAnnouncements`) | yes, per installation and announcement |
| **Announcements without an id**: app key, platform, app version, language; then shown, closed, button tapped | when `metriowlAnnouncements(isEnabled:)` / `MetriOwlAnnouncementHost` is on | `MetriOwlSupport(UI)` | your decision (consent, setting) | only three sums per announcement, nothing about the device |

Not collected by the SDKs: advertising id, vendor id (`identifierForVendor`), Android ID, account data, contacts,
location, camera or microphone. The IP address and the User-Agent reach the server with every request like with any
HTTP request; the support feature does not store them (the analytics privacy document describes the in-memory use for
rate limits and the optional daily hash). Your own reverse proxy may log them. Everything travels over HTTPS if your host
is `https://` (iOS and Android block clear text HTTP by default). The data is **not used for tracking** and not combined
with data of other companies.

### Apple App Store: App Privacy (“nutrition label”)

Suggested answers when you use analytics **and** support. Apple asks per data type, not per SDK, so the strictest use
of a type decides the answers.

| Apple data type | Covers | Linked to the user? | Tracking | Purposes |
|---|---|---|---|---|
| User Content → **Customer Support** | subject, text and category of conversations | **Yes** – stored with the installation id, the user sees their history under it | No | App Functionality |
| User Content → **Photos or Videos** | pictures and screenshots the user attaches | **Yes** | No | App Functionality |
| Identifiers → **Device ID** | the installation id (analytics and support) and the push token | **Yes** (it ties the user's messages together; if you only use analytics, the analytics privacy document suggests *not linked*) | No | Analytics, App Functionality |
| Diagnostics → **Other Diagnostic Data** | diagnostics attached with the user's switch (OS, device model, recent event names, errors, app state); Crash Data if you also report fatal errors with `trackError` | **Yes** (attached to the message) | No | App Functionality (support) and Analytics for error reports |
| Usage Data → **Product Interaction** | analytics events, announcement receipts | per the analytics document: **No** if you add no account data | No | Analytics (and App Functionality for announcements) |
| Contact Info, Location, Financial, Health, Purchases, Browsing, Search, Sensitive Info | not collected by the SDKs (the user can type anything into a message: if your app invites users to send e-mail addresses or similar, include it in *Customer Support*) | – | – | – |

*Tracking* (ATT): **No** – no data is combined with third-party data for advertising and the host must not be listed in
`NSPrivacyTrackingDomains`. No `NSUserTrackingUsageDescription` is needed. If you target announcements by country or
feature flag you may also consider *Product Personalization* as a purpose.

**Privacy manifest (`PrivacyInfo.xcprivacy`).** The Swift package ships one manifest, in the `MetriOwl` target. It
declares: `NSPrivacyTracking` = false, no tracking domains, no accessed-API reasons, and one collected data type –
`NSPrivacyCollectedDataTypeProductInteraction` (not linked, not used for tracking, purpose
`NSPrivacyCollectedDataTypePurposeAnalytics`). The targets `MetriOwlSupport` and `MetriOwlSupportUI` ship **no**
manifest, and the shipped one does not mention the installation id, support content, diagnostics or push token. Add to
**your app's** manifest what you collect, for example:

* `NSPrivacyCollectedDataTypeDeviceID` – linked, not tracking, purposes `…PurposeAnalytics` and `…PurposeAppFunctionality`;
* `NSPrivacyCollectedDataTypeCustomerSupport` and `NSPrivacyCollectedDataTypePhotosorVideos` – linked, not tracking,
  purpose `…PurposeAppFunctionality`;
* `NSPrivacyCollectedDataTypeOtherDiagnosticData` – linked, not tracking, purpose `…PurposeAppFunctionality`;
* required-reason API `NSPrivacyAccessedAPICategoryUserDefaults` with reason `CA92.1` (reading and writing your own
  app's defaults): `MetriOwlSupportUI` stores the announcement switch with `@AppStorage`, and the feature-state example
  of the integration guide uses `UserDefaults` too.

Apart from that I found no required-reason API (file timestamps, boot time, disk space, keyboards) in the SDK sources;
verify with *Product → Archive → Generate Privacy Report* in Xcode, which merges all manifests. The photo picker
(`PhotosPicker`) runs out of process, so no `NSPhotoLibraryUsageDescription` is needed; the SDK uses no camera. Push
needs the capability (above), not a usage string.

### Google Play: Data safety form

| Play data type | Covers | Collected | Shared | Optional? | Purposes |
|---|---|---|---|---|---|
| Messages → **Other in-app messages** | subject and text of conversations | yes | no | optional – only when the user writes | App functionality |
| Photos and videos → **Photos** | pictures and screenshots the user attaches | yes | no | optional – only when the user attaches | App functionality |
| App activity → **App interactions** | analytics events, announcement receipts | yes | no | per your consent/settings | Analytics, App functionality |
| App info and performance → **Crash logs** / **Diagnostics** | error reports (`trackError`), diagnostics attached with the user's switch (device model, OS, recent events, errors, app state) | yes | no | diagnostics: optional (visible switch, on by default); error reports: your decision | App functionality, Analytics |
| Device or other IDs → **Device or other IDs** | the installation id and the FCM token | yes | no | the installation id is required while the messenger/analytics run; the token only after the user allowed notifications | App functionality, Analytics, Developer communications (announcement push) |
| Personal info, Financial info, Health, Location, Contacts, Audio, Files | not collected by the SDKs (a user can type anything into a message; declare *Personal info* only if your app asks for it) | – | – | – | – |

* **Shared: no** – the data goes to your own MetriOwl server, which processes it on your behalf; Google does not count
  transfers to a service provider acting for you as sharing (check the current definition).
* **Processed ephemerally: no.** **Encrypted in transit: yes** with an `https://` host. **Users can request deletion:
  yes** – inside the app with `deleteEverything()`, on request through your admins ([section 12](#12-deleting-data)), and
  automatically after the retention period.
* Permissions the modules add to your manifest: `INTERNET`, `ACCESS_NETWORK_STATE`, `POST_NOTIFICATIONS` (Android 13+,
  removable if you do not use push) and `DETECT_SCREEN_CAPTURE` (the screenshot offer, Android 14+). Photos are picked
  with the system photo picker, so no media permission is needed. The SDK does not use the advertising id.

### Practical steps

1. Decide per module what you ship (analytics only, or support, announcements, push) and fill in both forms for exactly
   that.
2. Mention analytics, support (what users can send, diagnostics, retention) and push in your privacy notice, with your
   MetriOwl host as the place where data is processed and the deletion options above.
3. Gate the messenger (and analytics) behind your consent flow where the law requires it: the messenger registers the
   installation and checks the state as soon as it appears. Keep personal data out of event properties and `app_state`.
4. Set the retention period (**Settings → In-app support → Data**) to what you need.
5. Keep the declarations in sync when you update the SDK (read the release notes) or change what the app sends.
