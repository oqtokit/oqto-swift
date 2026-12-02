# Screen tracking

Tell oqto which screen people are on, in your app's own words.

## Name SwiftUI screens

SwiftUI doesn't expose which screen is visible, so name each top-level screen once:

```swift
struct DiaryView: View {
    var body: some View {
        List { … }
            .oqtoScreen("Diary")
    }
}
```

Put the modifier on the root of each tab, each pushed destination and each sheet. Use a stable name that describes
the screen (`"MealDetail"`), never user content (not the meal's name). Returning from a sheet or a pushed screen
is detected too.

## UIKit screens

View controllers of your own app are recorded automatically, named after their class: `SettingsViewController`
becomes `Settings`. The SDK skips containers (navigation, tab, page and split controllers), Apple's own view
controllers and child controllers embedded in a screen. It never reads `title`, which often holds personal content.

## Screens without a name

Until the first ``SwiftUICore/View/oqtoScreen(_:)`` runs, SwiftUI screens are reported by position only, such as
`tab1/push1` or `sheet`, so sessions and navigation depth work before you add names.

Turn the automatic part off with `OqtoAutomaticScreenTracking` set to `NO` in Info.plist; the modifier keeps working.
