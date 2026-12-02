# Troubleshooting

The usual reasons a notification doesn't arrive, and what to check.

## The checklist says "Push entitlement: Missing"

The build has no Push Notifications capability, so APNs refuses to register the device. Add it under the app target
→ **Signing & Capabilities** → **+ Capability** → **Push Notifications**, then run the app again.

## Nothing shows while the app is open

iOS shows notifications to an app in the foreground only if its notification delegate asks for it. If your app sets
its own `UNUserNotificationCenter` delegate, return `[.banner, .list, .sound]` from
`userNotificationCenter(_:willPresent:)`. If it sets none, oqto's delegate does this for you.

## The Simulator stopped receiving pushes

The dashboard shows the push as sent, but nothing arrives. After the Mac changes networks, the Simulator's
connection to APNs can go stale. Restart the Simulator and open the app once.

## No device appears in the dashboard

- Check that ``Oqto/start(_:baseURL:)`` runs at launch and that notifications are allowed.
- Look for `me.oqto.sdk` messages in the Xcode console: a refused key or a non-https URL is logged there.
- On a physical device, `baseURL` must be reachable from the phone (not `localhost`).
