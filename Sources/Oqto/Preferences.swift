import Foundation

/// Small, non-secret SDK state that should survive relaunches (the session, the last seen app version).
/// UserDefaults in production; tests use a dictionary.
protocol Preferences: Sendable {
    func data(_ key: String) -> Data?
    func set(_ data: Data?, for key: String)
}

extension Preferences {
    func value<T: Decodable>(_ type: T.Type, for key: String) -> T? {
        data(key).flatMap { try? EventCoding.decoder().decode(T.self, from: $0) }
    }

    func setValue<T: Encodable>(_ value: T?, for key: String) {
        set(value.flatMap { try? EventCoding.encoder().encode($0) }, for: key)
    }
}

/// A suite of its own, so the SDK never collides with the app's keys.
struct UserDefaultsPreferences: Preferences {
    let suiteName: String

    // UserDefaults is looked up per call: the type isn't Sendable, the suite name is.
    func data(_ key: String) -> Data? { UserDefaults(suiteName: suiteName)?.data(forKey: key) }
    func set(_ data: Data?, for key: String) { UserDefaults(suiteName: suiteName)?.set(data, forKey: key) }
}
