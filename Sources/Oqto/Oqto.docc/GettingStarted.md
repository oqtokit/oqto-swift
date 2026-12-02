# Getting started

Add the package, start the SDK, ask for permission, send a test push.

## Add the package

In Xcode choose **File → Add Package Dependencies…**, enter the package URL from the oqto dashboard docs and add the
`Oqto` library to your app target.

Then add the **Push Notifications** capability: select the app target → **Signing & Capabilities** →
**+ Capability** → **Push Notifications**. Without it, APNs refuses to register the device and the dashboard checklist
shows *Push entitlement: Missing*.

## Start the SDK

Call ``Oqto/start(_:baseURL:)`` once, as early as possible: in your `App`'s `init()` or in
`application(_:didFinishLaunchingWithOptions:)`.

```swift
Oqto.start("pk_live_…", baseURL: URL(string: "https://api.example.com")!)
```

- Use the **publishable** key (`pk_live_…` or `pk_test_…`). The SDK refuses secret keys (`sk_…`): they never belong
  in an app.
- `baseURL` must be `https`. Plain `http` works only for a development server on `localhost` or your local network.

## Ask for permission

Ask when the value is clear to the person, not at first launch if you can avoid it:

```swift
let allowed = await Oqto.requestPermission()
```

Pass `provisional: true` to skip the system prompt: notifications then arrive quietly in Notification Center until
the person decides to keep them.

Once notifications are allowed, the SDK registers with APNs and sends the device token to oqto by itself. To get the
IDs back (for example to send from your own server), set ``Oqto/onDeviceRegistered``.

## Send a test push

Open your app on the oqto dashboard, go to **Push** and choose **Send test push** with the app in the background.
If it's open, the banner appears too when your app has no notification delegate of its own: oqto then installs one
that shows notifications while the app is open.
