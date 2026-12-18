import Foundation

/// Info.plist switches. `OqtoAutomaticTokenCapture = NO` turns off the app delegate swizzling;
/// then forward the token with `Oqto.registerDeviceToken(_:)` yourself.
enum InfoPlistSettings {
    static func automaticTokenCapture(_ info: [String: Any]?) -> Bool {
        flag("OqtoAutomaticTokenCapture", in: info, default: true)
    }

    static func automaticScreenTracking(_ info: [String: Any]?) -> Bool {
        flag("OqtoAutomaticScreenTracking", in: info, default: true)
    }

    /// Off unless the app turns it on: taps are privacy-sensitive.
    static func tapCapture(_ info: [String: Any]?) -> Bool {
        flag("OqtoTapCapture", in: info, default: false)
    }

    static func automaticPurchaseTracking(_ info: [String: Any]?) -> Bool {
        flag("OqtoAutomaticPurchaseTracking", in: info, default: true)
    }

    static func notificationOpenCapture(_ info: [String: Any]?) -> Bool {
        flag("OqtoNotificationOpenCapture", in: info, default: true)
    }

    /// A Bool switch that tolerates the ways people write one in Info.plist (Bool, "NO", 0).
    static func flag(_ key: String, in info: [String: Any]?, default fallback: Bool) -> Bool {
        switch info?[key] {
        case let flag as Bool: flag
        case let text as String: !["no", "false", "0"].contains(text.lowercased())
        case let number as NSNumber: number.boolValue
        default: fallback
        }
    }
}
