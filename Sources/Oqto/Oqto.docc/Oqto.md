# ``Oqto``

Push notifications and retention for your iOS app, from one line of code.

## Overview

Call ``Oqto/start(_:baseURL:)`` once at launch with your app's publishable key. From then on the SDK:

- registers the device with oqto and keeps its APNs token current (no app delegate code needed),
- records sessions, screen views, purchases and notification opens,
- reports your push setup (permission, Push capability, APNs environment) to the dashboard checklist,
- sends a small structural snapshot of your app so oqto understands what it is for.

```swift
import Oqto
import SwiftUI

@main
struct CalorieApp: App {
    init() {
        Oqto.start("pk_live_…", baseURL: URL(string: "https://api.example.com")!)
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

Everything else is optional: name your screens with ``SwiftUICore/View/oqtoScreen(_:)``, tell oqto who is signed in
with ``Oqto/identify(_:traits:)``, and record your app's core actions with ``Oqto/track(_:_:entity:)``.

The SDK never blocks or crashes your app: failures are logged under the `me.oqto.sdk` subsystem and retried.

## Topics

### Essentials

- <doc:GettingStarted>
- ``Oqto/start(_:baseURL:)``
- ``Oqto/requestPermission(provisional:)``
- ``Oqto/permissionStatus()``
- ``PermissionStatus``

### Screens

- <doc:ScreenTracking>
- ``SwiftUICore/View/oqtoScreen(_:)``

### People and actions

- <doc:IdentifyAndPrivacy>
- ``Oqto/identify(_:traits:)``
- ``Oqto/reset()``
- ``Oqto/track(_:_:entity:)``
- ``OqtoEntity``
- ``OqtoValue``
- ``Oqto/setUserProperty(_:_:)``
- ``Oqto/setMarketingConsent(_:)``

### Notifications

- ``Oqto/onNotificationOpen(_:)``
- ``Oqto/onDeviceRegistered``
- ``DeviceRegistration``
- ``Oqto/registerDeviceToken(_:)``

### Configuration

- <doc:InfoPlistSwitches>
- <doc:DeliveryConfirmation>
- <doc:Troubleshooting>

### Errors and versions

- ``OqtoError``
- ``Oqto/version``
- ``Oqto/shared``
- ``Oqto/configure(apiKey:baseURL:)``
