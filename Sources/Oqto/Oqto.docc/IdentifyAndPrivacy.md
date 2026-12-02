# Identify and privacy

Link devices to the people using your app, and know what the SDK collects.

## Identify after login

```swift
Oqto.identify(user.id, traits: ["plan": "pro"])   // after login
Oqto.reset()                                        // at logout
```

Use your own **opaque** user ID: your database or auth ID, never an email address (the SDK refuses those). The
person's other devices are linked to this one, so a notification from your server reaches all of them. ``Oqto/reset()``
starts a new anonymous ID and session and registers the device again, so the previous person's notifications stop
arriving on this phone.

## Record core actions

```swift
Oqto.track("meal_logged", ["calories": 420])
Oqto.track("class_booked", entity: OqtoEntity(type: "class", id: booking.id, startsAt: booking.start))
```

Use stable names: letters, digits, spaces, `_ . : -`, up to 64 characters. Names starting with `oqto_` are reserved.

## What is collected

| Data | Examples |
|---|---|
| Install ID | a random ID per app install, kept in your app's Keychain; never the IDFA |
| User ID | only after ``Oqto/identify(_:traits:)`` |
| Usage | sessions, screen views, notification opens, your ``Oqto/track(_:_:entity:)`` calls |
| Purchases | verified StoreKit 2 transactions: product, price, currency |
| Push setup | permission, Push capability, APNs environment |
| App structure | screen names, navigation between screens, your app's own UI strings (`Localizable.strings`), product IDs |

There is no tracking across apps. Properties are limited in size, and personal data is dropped on the device: keys
such as `email`, `phone`, `password` or `token`, and text that looks like an email address. Text typed into fields is
never captured. The SDK ships a privacy manifest (`PrivacyInfo.xcprivacy`) that Xcode merges into your app's
privacy report.

## Marketing consent

Promotional notifications need consent. Record the person's answer:

```swift
Oqto.setMarketingConsent(true)
```

It is kept on the device and sent again until oqto's server has it.
