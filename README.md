# Nabd for iOS

Push notifications, Live Activities and delivery receipts for iPhone apps, from [Nabd](https://trynabd.com).
Swift Package, iOS 15+, no other dependencies.

- Registers the phone and keeps it registered (new token, permission, language, app version, once a day).
- Links the phone to your user with a token your server signs, so nobody else can sign in as them.
- Tags for segments, kept and sent again until Nabd has them, also after a restart or a network outage.
- Pictures, buttons, the badge count and the «delivered» receipt through a ready Notification Service Extension.
- Taps and button presses, with the message link and your data.
- Live Activities: push-to-start and update tokens reported for you.
- Works next to other code that shows notifications: anything that is not a Nabd push goes to the delegate that was there before.

The full API, every field and every error code: <https://trynabd.com/docs/api-reference>.

## 1. Add the package

Xcode → File → Add Package Dependencies → `https://github.com/arayyamedia/nabd-ios`.
Add the product **Nabd** to your app target.

In the app target's *Signing & Capabilities*: add **Push Notifications** and an **App Group** (for example
`group.com.yourcompany.yourapp`). In the app's `Info.plist`, add `NabdAppGroup` with that group name.

In the Nabd dashboard: **App settings → iPhone**, your bundle id and APNs key (.p8 file, Key ID, Team ID), then **Test**.

## 2. AppDelegate

```swift
import Nabd
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    Nabd.start(appId: "YOUR-APP-ID")   // before this returns, so a tap that launched the app is kept
    Nabd.onOpened = { opened in
      // opened.url, opened.data, opened.actionId: check the link like any outside link before you navigate
    }
    return true
  }

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Nabd.setDeviceToken(deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    Nabd.registrationFailed(error)
  }
}
```

A scene-based app also passes the launch tap from its scene delegate:

```swift
func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
  Nabd.handleLaunch(options.notificationResponse)
}
```

Testing against a Nabd on your own machine: a debug build accepts an http endpoint
(`Nabd.start(appId:endpoint: URL(string: "http://192.168.1.20:4700")!)`). App Transport Security still applies, so add
`NSAppTransportSecurity` → `NSAllowsLocalNetworking` = YES to the app's Info.plist for that debug build. Release builds
need https.

Ask for permission when it makes sense to the person (not at first launch):

```swift
let answer = await Nabd.promptForPermission()   // .granted, .provisional, .denied or .notAsked
```

Nabd becomes the notification center delegate in `Nabd.start`. If your app sets its own delegate
(`UNUserNotificationCenter.current().delegate = …`), or uses other code that does (another push SDK), do that BEFORE
`Nabd.start`: Nabd keeps the delegate it finds and hands it every notification that is not from Nabd. A delegate set
AFTER `Nabd.start` replaces Nabd, and Nabd's taps, receipts and foreground display stop working.

## 3. Your user

Your server signs who is signed in with the app's identity secret (dashboard → App settings):

```
token = "<exp>.<base64url( HMAC_SHA256(identity_secret, "<app_id>|<external_id>|<exp>") )>"
```

Then, after sign-in and on each app start while signed in:

```swift
try await Nabd.login(externalId: user.id, identityToken: tokenFromYourServer)
Nabd.onLoginNeeded = { /* get a fresh token from your server and call login again */ }

try await Nabd.setTags(["plan": "pro", "city": nil])   // nil removes a tag
try await Nabd.setLanguage("ar")                        // "ar" or "en"; default: the phone's language
await Nabd.logout()                                     // on sign-out: the phone is linked to nobody
```

`login` throws a `NabdError` with Nabd's error code: `identity_*` when the token is refused, `not_registered` when
the phone has no push token yet (call again later), `not_sent` when Nabd could not be reached (it is retried while the
token is still valid).

## 4. Notification Service Extension (pictures, buttons, badge, «delivered»)

1. Xcode → File → New → Target → **Notification Service Extension**.
2. Add the package product **NabdNotificationService** to the extension target.
3. Give the extension the same **App Group**, and add `NabdAppGroup` to the extension's `Info.plist` too.
4. Replace the extension's code with:

```swift
import NabdNotificationService

class NotificationService: NabdNotificationService {}
```

Without the extension, notifications still arrive with their title, text and sound, and taps are counted.
iOS does not run the extension for silent pushes or when notifications are off, and gives it about 30 seconds, so
«delivered» can count a little less than reality.

## 5. Live Activities (optional)

Your widget and your `ActivityAttributes` type stay your own. Nabd reports the tokens so your server can start,
update and end activities through the Nabd API:

```swift
if #available(iOS 16.1, *) {
  NabdLiveActivities.setup(OrderAttributes.self) { $0.attributes.orderId }   // the id your server uses
}
```

`await Nabd.stopLiveActivities()` stops reporting on this phone and makes Nabd forget its tokens;
`await Nabd.resumeLiveActivities()` starts again.

## More

| | |
|---|---|
| `Nabd.deviceId` | this phone's Nabd id, for support and «Add as test device» |
| `await Nabd.reachable(externalId:)` | true when Nabd can reach this phone now, linked to that user |
| `await Nabd.tagsSynced` | true when every tag change was accepted |
| `try await Nabd.setPushEnabled(false)` | the person's own switch in your app's settings |
| `Nabd.onReceived` | a Nabd push that arrived while the app is on screen |
| `Nabd.clearBadge()` | clears the icon badge and Nabd's count |
| `Nabd.start(appId:showInForeground: false)` | do not show Nabd pushes while the app is open |

Privacy: the package ships `PrivacyInfo.xcprivacy` (device id for app functionality, no tracking). The device secret
lives in the Keychain on this device only; Nabd's small store is excluded from backups, so a backup restored on another
iPhone never carries this phone's identity.

## What it stores

| Where | What |
|---|---|
| Keychain (this device only) | the device secret |
| Application Support file marked «not backed up» | Nabd device id, last sent fields, tags and logout waiting to be sent |
| App Group and the app's own UserDefaults | app id and endpoint |
| App Group | badge count, recent button sets (for the extension) |

## License

MIT. Security reports: see [SECURITY.md](SECURITY.md).
