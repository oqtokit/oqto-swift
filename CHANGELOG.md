# Changelog

All notable changes to the oqto Swift SDK. Versions follow [Semantic Versioning](https://semver.org).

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
