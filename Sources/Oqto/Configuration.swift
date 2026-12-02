import Foundation

/// A validated key + API origin. The SDK refuses anything but a publishable key, so a secret key
/// pasted by mistake never leaves the device.
struct Configuration: Sendable, Equatable {
    let apiKey: String
    let baseURL: URL

    enum Problem: Error, Equatable {
        case secretKey, notAPublishableKey, insecureURL, notAnOrigin
    }

    static func validate(apiKey raw: String, baseURL: URL) throws(Problem) -> Configuration {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasPrefix("sk_") { throw .secretKey }
        guard key.hasPrefix("pk_live_") || key.hasPrefix("pk_test_"), key.count > 8 else { throw .notAPublishableKey }

        guard let scheme = baseURL.scheme?.lowercased(), let host = baseURL.host(), !host.isEmpty else { throw .notAnOrigin }
        let path = baseURL.path()
        guard path.isEmpty || path == "/", baseURL.query() == nil, baseURL.user() == nil else { throw .notAnOrigin }
        // http only for a development server: this Mac (the Simulator shares its network) or a Mac on
        // the local network (a physical iPhone in development). Everything else https.
        guard scheme == "https" || (scheme == "http" && isLocalNetwork(host)) else { throw .insecureURL }
        return Configuration(apiKey: key, baseURL: baseURL)
    }
}

/// localhost, loopback, private IPv4 ranges (RFC 1918) and mDNS `.local` names: the same set
/// Apple's App Transport Security allows over http with `NSAllowsLocalNetworking`.
func isLocalNetwork(_ host: String) -> Bool {
    let host = host.lowercased()
    if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "::1" { return true }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
    guard parts.count == 4 else { return false }
    switch (parts[0], parts[1]) {
    case (127, _), (10, _), (192, 168): return true
    case (172, 16...31): return true
    default: return false
    }
}

extension Configuration.Problem: CustomStringConvertible {
    var description: String {
        switch self {
        case .secretKey: "a secret key (sk_…) must never be in an app; use the publishable key (pk_…)"
        case .notAPublishableKey: "not a publishable key; copy pk_live_… or pk_test_… from the oqto dashboard"
        case .insecureURL: "baseURL must use https (http only for localhost or a local-network address in development)"
        case .notAnOrigin: "baseURL must be an origin like https://api.example.com, without a path"
        }
    }
}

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
