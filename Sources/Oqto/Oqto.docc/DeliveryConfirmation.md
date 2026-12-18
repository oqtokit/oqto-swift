# Confirming deliveries

See which pushes reached the phone, not only which ones Apple accepted.

## Overview

Every oqto push is sent with `mutable-content`, so a Notification Service Extension can see it before iOS
shows it. The `OqtoNotificationService` library (a second product of this package, safe to link to an
app extension) uses that moment to tell oqto the push arrived. The notification itself is shown unchanged.

1. Add a **Notification Service Extension** target to your app (**File → New → Target…**).
2. Add the `OqtoNotificationService` package product to the extension target (not `Oqto`).
3. Make the extension's class a subclass:

```swift
import OqtoNotificationService

final class NotificationService: OqtoNotificationServiceExtension {}
```

4. Add two keys to the **extension's** Info.plist (an extension can't read the app's):

| Key | Value |
|---|---|
| `OqtoPublishableKey` | the same `pk_…` key you pass to `Oqto.start` |
| `OqtoBaseURL` | the same base URL |

The key and URL follow the same rules as `Oqto.start`: secret keys are refused, and http works only for a
local development server. If a setting is missing, confirmation is off and the extension logs why
(subsystem `me.oqto.sdk`, category `notification-service`); notifications still show.

### An extension you already have

Call the confirmation yourself, before the content handler:

```swift
override func didReceive(_ request: UNNotificationRequest,
                         withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    Task {
        await OqtoNotificationService.confirmDelivery(of: request)
        contentHandler(request.content)  // or your modified content
    }
}
```

Pushes that aren't from oqto are ignored. Each push makes one request with a 10-second timeout, well
inside the time iOS gives an extension.
