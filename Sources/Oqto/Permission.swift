import UserNotifications

/// Whether this install may show notifications.
public enum PermissionStatus: String, Sendable, Codable {
    /// The person hasn't been asked yet.
    case notDetermined = "not_determined"
    /// The person said no (or turned notifications off in Settings).
    case denied
    /// The person said yes.
    case authorized
    /// Delivered quietly to Notification Center without asking first (see ``Oqto/requestPermission(provisional:)``).
    case provisional
    /// Temporarily allowed for an App Clip.
    case ephemeral

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .provisional: self = .provisional
        case .ephemeral: self = .ephemeral
        @unknown default: self = .denied
        }
    }

    /// APNs gives a token in every state where notifications can arrive.
    var canReceive: Bool { self == .authorized || self == .provisional || self == .ephemeral }
}
