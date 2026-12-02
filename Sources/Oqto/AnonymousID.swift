import Foundation

/// A random ID for this install, kept in the app's own Keychain. It is per app (never shared with
/// other apps, never the IDFA) and survives reinstalls until the device is erased.
enum AnonymousID {
    static let account = "anonymous_id"

    static func current(in store: any SecureStore) -> String {
        if let existing = store.read(account), !existing.isEmpty { return existing }
        let fresh = UUID().uuidString.lowercased()
        store.write(fresh, for: account)
        return fresh
    }

    /// A new ID, for `Oqto.reset()` at logout: the next person on this phone starts fresh.
    @discardableResult
    static func rotate(in store: any SecureStore) -> String {
        let fresh = UUID().uuidString.lowercased()
        store.write(fresh, for: account)
        return fresh
    }
}
