# oqto for iOS

The Swift SDK for [oqto](https://github.com/oqtokit): push notifications and retention for iOS apps.
One call at launch registers the device, keeps its push token current and records how the app is used,
so oqto can send the right notification at the right time and show you whether it worked.

- iOS 16+, Xcode 16+ (Swift 6)
- No third-party dependencies
- Ships a privacy manifest; no tracking, no IDFA

## Install

In Xcode choose **File → Add Package Dependencies…**, paste

```
https://github.com/oqtokit/oqto-swift
```

choose **Up to Next Major Version** from `0.3.0`, and add the `Oqto` product to your app target.
Then add the **Push Notifications** capability (target → **Signing & Capabilities** → **+ Capability**).

## Start

```swift
import Oqto
import SwiftUI

@main
struct MyApp: App {
    init() {
        Oqto.start("pk_live_…", baseURL: URL(string: "https://api.example.com")!)
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

In a UIKit app, call `Oqto.start` in `application(_:didFinishLaunchingWithOptions:)`. That's all the setup:
the SDK captures the APNs device token from your app delegate by itself (no token code) and refreshes it on
every launch.

Ask for notification permission when it makes sense to the person:

```swift
let allowed = await Oqto.requestPermission()            // shows the system prompt
let quiet   = await Oqto.requestPermission(provisional: true) // no prompt; delivered quietly
```

Then send a test push from the oqto dashboard (**Push → Send test push**).

## Name your screens (SwiftUI)

```swift
List { … }
    .oqtoScreen("Diary")
```

Put it on the root of each tab, each pushed destination and each sheet. Use a stable name, never user
content. UIKit view controllers are recorded automatically, named after their class.

## Optional: people and actions

```swift
Oqto.identify(user.id, traits: ["plan": "pro"])  // after login; an opaque ID, not an email
Oqto.reset()                                       // at logout

Oqto.track("meal_logged", ["calories": 420])
Oqto.track("class_booked", entity: OqtoEntity(type: "class", id: booking.id, startsAt: booking.start))

Oqto.setUserProperty("plan", "pro")
Oqto.setMarketingConsent(true)                     // needed for promotional notifications

Oqto.onNotificationOpen { route in                 // e.g. "/meals/today"
    router.open(route)
}
```

## Optional: confirm deliveries (Notification Service Extension)

Apple accepting a push doesn't mean it reached the phone. To see real deliveries in oqto, add a
**Notification Service Extension** target to your app (**File → New → Target…**), add the
`OqtoNotificationService` product to that target, and make its class a subclass:

```swift
import OqtoNotificationService

final class NotificationService: OqtoNotificationServiceExtension {}
```

Add `OqtoPublishableKey` (the same `pk_…` key) and `OqtoBaseURL` to the **extension's** Info.plist. The
notification is shown unchanged. If you already have an extension, call
`await OqtoNotificationService.confirmDelivery(of: request)` in `didReceive` before the content handler.

## What the SDK records automatically

- Sessions (a new one after 30 minutes in the background) and time in the foreground
- Screen views (see above)
- Verified StoreKit 2 purchases
- Opens of oqto notifications
- Your push setup: permission, Push capability, APNs environment (shown on the dashboard checklist)
- A structural snapshot: screen names and the moves between them, your app's own UI strings
  (`Localizable.strings`), localizations, product IDs; sent when it changes, at most once a day

Events are queued on the device and uploaded in batches, so the SDK works offline and never blocks your app.

## Info.plist switches

| Key | Default | |
|---|---|---|
| `OqtoAutomaticTokenCapture` | `YES` | With `NO`, call `Oqto.registerDeviceToken(_:)` from your app delegate |
| `OqtoAutomaticScreenTracking` | `YES` | UIKit screens and unnamed SwiftUI positions; `.oqtoScreen` always works |
| `OqtoTapCapture` | `NO` | Taps on UIKit controls (labels only) |
| `OqtoAutomaticPurchaseTracking` | `YES` | StoreKit 2 transactions |
| `OqtoNotificationOpenCapture` | `YES` | Notification opens; installs a delegate that shows notifications in the foreground if your app has none |

## Keys

Use a **publishable** key (`pk_…`) in the app: it can only register devices and report usage.
**Secret** keys (`sk_…`) send notifications and belong on your server; the SDK refuses them.
`baseURL` must be `https` (plain `http` only for a development server on your local network).

## Privacy

- The install ID is random, per app, and kept in your app's Keychain. The SDK never reads the IDFA and doesn't
  track people across apps.
- Personal data is dropped on the device: property keys such as `email`, `phone`, `password` or `token`, text that
  looks like an email address, and anything typed into text fields.
- `PrivacyInfo.xcprivacy` declares what is collected (device ID, user ID, product interaction, purchase history,
  usage data; linked to the user, not used for tracking). Xcode merges it into your app's privacy report; reflect
  the same in your App Store privacy answers.

## Documentation

Reference and articles are in the package's DocC catalog: in Xcode, **Product → Build Documentation**.

## License

MIT. See [LICENSE](LICENSE).
