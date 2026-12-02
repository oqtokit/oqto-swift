import Foundation
import Security
import UIKit
import UserNotifications

// The SDK's outside world, behind small protocols so tests run without network,
// Keychain or the notification center. Production uses the `Live*` types.

/// Sends one HTTP request.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Small string values that must survive reinstalls of the same app (the anonymous install ID).
protocol SecureStore: Sendable {
    func read(_ account: String) -> String?
    func write(_ value: String, for account: String)
}

/// The parts of `UNUserNotificationCenter` the SDK uses.
protocol NotificationAuthorization: Sendable {
    func status() async -> PermissionStatus
    func request(provisional: Bool) async throws -> Bool
}

/// Facts about the install, read once per registration.
struct DeviceInfo: Sendable, Equatable {
    var appVersion: String?
    var osVersion: String
    var timezone: String
    var locale: String

    static func current() -> DeviceInfo {
        // ProcessInfo, unlike UIDevice, is not main-actor isolated.
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceInfo(
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            osVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
            timezone: TimeZone.current.identifier,
            locale: Locale.current.identifier
        )
    }
}

/// Everything the core needs from outside, injected as one value.
struct Environment: Sendable {
    var transport: any HTTPTransport
    var store: any SecureStore
    var device: @Sendable () -> DeviceInfo
    var notifications: any NotificationAuthorization
    /// `UIApplication.shared.registerForRemoteNotifications()`; APNs answers through the app delegate.
    var registerForRemoteNotifications: @MainActor @Sendable () -> Void
    /// The event queue on disk.
    var events: any EventStore
    var preferences: any Preferences
    var purchases: any PurchaseSource
    /// "development" or "production" (`APSEnvironment.live`).
    var apsEnvironment: @Sendable () -> String = { APSEnvironment.live }
    /// Bundle facts and UI strings for the structure snapshot.
    var appBundle: @Sendable () -> AppBundle = { AppBundle.current() }
    var now: @Sendable () -> Date
    /// Waits; tests pass one that records the duration and returns or throws at once.
    var sleep: @Sendable (Duration) async throws -> Void

    static let live = Environment(
        transport: LiveTransport(),
        store: KeychainStore(service: "me.oqto.sdk"),
        device: { DeviceInfo.current() },
        notifications: LiveNotificationAuthorization(),
        registerForRemoteNotifications: { UIApplication.shared.registerForRemoteNotifications() },
        events: FileEventStore(),
        preferences: UserDefaultsPreferences(suiteName: "me.oqto.sdk"),
        purchases: StoreKitPurchaseSource(),
        now: { Date() },
        sleep: { try await Task.sleep(for: $0) }
    )
}

struct LiveTransport: HTTPTransport {
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OqtoError.invalidResponse }
        return (data, http)
    }
}

struct KeychainStore: SecureStore {
    let service: String

    func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String, for account: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(match as CFDictionary)
        var add = match
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct LiveNotificationAuthorization: NotificationAuthorization {
    func status() async -> PermissionStatus {
        PermissionStatus(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
    }

    func request(provisional: Bool) async throws -> Bool {
        var options: UNAuthorizationOptions = [.alert, .sound, .badge]
        if provisional { options.insert(.provisional) }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: options)
    }
}
