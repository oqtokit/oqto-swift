# Info.plist switches

Turn automatic parts of the SDK on or off, without code.

| Key | Default | What it does |
|---|---|---|
| `OqtoAutomaticTokenCapture` | `YES` | Captures the APNs device token from your app delegate. With `NO`, call ``Oqto/registerDeviceToken(_:)`` from `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`. |
| `OqtoAutomaticScreenTracking` | `YES` | Records UIKit screens and unnamed SwiftUI positions. ``SwiftUICore/View/oqtoScreen(_:)`` works either way. |
| `OqtoTapCapture` | `NO` | Records taps on UIKit controls (labels only, never text input). |
| `OqtoAutomaticPurchaseTracking` | `YES` | Records verified StoreKit 2 transactions. |
| `OqtoNotificationOpenCapture` | `YES` | Records opens of oqto notifications through your notification delegate, and installs one if your app has none. |

Values may be Booleans or the strings `YES` / `NO`.
