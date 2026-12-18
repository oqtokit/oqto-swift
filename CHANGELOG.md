# Changelog

All notable changes to the oqto Swift SDK. Versions follow [Semantic Versioning](https://semver.org).

## 0.3.0

See which pushes actually reached the phone. Nothing changes for apps on 0.2: the new library is optional and
only goes into a Notification Service Extension.

**Upgrading from 0.2:** nothing to change. To see confirmed deliveries, add a Notification Service Extension
target, link `OqtoNotificationService` to it (not to the app) and add `OqtoPublishableKey` and `OqtoBaseURL` to
the extension's Info.plist.

- `OqtoNotificationService`, a second library for a Notification Service Extension: subclass
  `OqtoNotificationServiceExtension` (or call `OqtoNotificationService.confirmDelivery(of:)` from your own
  extension) and oqto records which pushes reached the phone. Settings come from the extension's Info.plist
  (`OqtoPublishableKey`, `OqtoBaseURL`), with the same key and URL rules as `Oqto.start`. One request per push
  with a 10-second timeout; the notification is always shown unchanged.

## 0.2.0

One call at launch now does everything: token capture, sessions, screens, purchases, notification opens and the
push-setup report. Requires Xcode 16 or later.

**Upgrading from 0.1:** replace `Oqto.configure(apiKey:baseURL:)` with `Oqto.start(_:baseURL:)`, then delete your
`didRegisterForRemoteNotificationsWithDeviceToken` forwarding (the SDK captures the token itself; keep it only if you
set `OqtoAutomaticTokenCapture` to `NO`). Your `willPresent` handler keeps working; apps without a notification
delegate now get one that shows banners while the app is open. Add `.oqtoScreen("Name")` to your SwiftUI screens.

- `Oqto.start(_:baseURL:)`: one call at launch. Captures the APNs device token automatically (the app
  delegate needs no token code; turn off with `OqtoAutomaticTokenCapture = NO` in Info.plist) and refreshes
  it on every launch when notifications are allowed.
- `Oqto.requestPermission(provisional:)`: `provisional: true` delivers quietly without a prompt.
- `Oqto.permissionStatus()` and the `PermissionStatus` enum.
- The SDK refuses secret keys (`sk_…`) and non-https base URLs (http only for localhost or a local-network
  address in development).
- Each token is registered once per launch; a failed registration is retried on the next callback.
- Event pipeline (used by automatic capture in later 0.2.0 work): events are queued on disk (Application
  Support, excluded from backups; at most 1,000 events and 7 days), uploaded in batches (at 20 events, every
  30 seconds, when the app goes to the background and at launch) and retried with exponential backoff that
  honours `Retry-After`. Properties are limited in size, and keys like `email` or `password`, plus values that
  look like an email address, are dropped on the device.
- Sessions: a session starts at launch and again after 30 minutes in the background. Automatic events
  `oqto_session_start`, `oqto_first_open`, `oqto_app_updated`, `oqto_app_foreground` and `oqto_app_background`
  (with time in the foreground).
- Screen views: `.oqtoScreen("Name")` names a SwiftUI screen; UIKit view controllers are named by class
  (never by title); SwiftUI screens without the modifier are reported by position (`tab1/push1`, `sheet`) until
  the first modifier is seen. Turn the automatic part off with `OqtoAutomaticScreenTracking = NO` in Info.plist.
- Purchases: verified StoreKit 2 transactions are reported as `oqto_purchase` (product, type, price, currency,
  renewal), each once; purchases from before the SDK was added are skipped. Off with
  `OqtoAutomaticPurchaseTracking = NO`.
- Notification opens: opening an oqto notification records `oqto_notification_open` (notification ID, action,
  route). The app's own notification delegate keeps working; if the app sets none, oqto sets one that also shows
  notifications while the app is open. Off with `OqtoNotificationOpenCapture = NO`.
- Taps on UIKit controls (labels only, never text input), off unless `OqtoTapCapture = YES`.
- `Oqto.identify(_:traits:)` links the install to your own user ID after login (other devices of that person are
  linked too) and `Oqto.reset()` starts fresh at logout. User IDs must be opaque: email addresses are refused.
- `Oqto.track(_:_:entity:)` for your app's core actions, with an optional `OqtoEntity` (type, ID, start time).
- `Oqto.setUserProperty(_:_:)`, `Oqto.setMarketingConsent(_:)` (kept and retried until the server has it) and
  `Oqto.onNotificationOpen { route in }` (also delivers the route of the notification that launched the app).
- `OqtoValue`: property values written as plain literals (`["calories": 420, "plan": "pro"]`).
- Install report: the SDK tells oqto the notification permission, whether the build has the Push Notifications
  capability and which APNs environment it uses, so the dashboard checklist shows problems (such as a missing
  capability) without you digging through logs.
- App structure snapshot: bundle facts, localizations, your app's own UI strings (`Localizable.strings`, never text
  read off the screen), the screens and moves between them, tap labels (with tap capture on) and product IDs. Sent
  when it changes, at most once a day; it helps oqto understand your app.
- Privacy manifest (`PrivacyInfo.xcprivacy`): no tracking; declares the device ID, user ID, product interaction,
  purchase history and usage data (linked to the user) and the SDK's own UserDefaults use.
- DocC documentation (Product → Build Documentation) with Getting started, Screen tracking, Identify and privacy,
  Info.plist switches and Troubleshooting; README rewritten for 0.2.
- `Oqto.configure(apiKey:baseURL:)` is deprecated (still works, without automatic token capture).
- Requires Xcode 16 or later (Swift 6 language mode, `swift-tools-version: 6.0`).

## 0.1.1

Documentation only; no code changes.

- README: set the app delegate as `UNUserNotificationCenter` delegate and implement `willPresent`, so notifications
  also show while the app is open (handy for test pushes).
- README: implement `didFailToRegisterForRemoteNotificationsWithError`, so a missing Push capability isn't silent.

## 0.1.0

First public release.

- `Oqto.configure(apiKey:baseURL:)` with a publishable key.
- `Oqto.requestPermission()` shows the notification prompt and registers for remote notifications.
- `Oqto.registerDeviceToken(_:)` registers the APNs token with oqto (random install ID kept in the Keychain).
- `Oqto.shared.onDeviceRegistered` reports the device and end user IDs.
