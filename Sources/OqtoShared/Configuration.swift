import Foundation

// Shared by the app SDK (`Oqto`) and the app-extension library (`OqtoNotificationService`), so the
// key and URL rules exist once. Extension-safe: no UIApplication.

/// A validated key + API origin. The SDK refuses anything but a publishable key, so a secret key
/// pasted by mistake never leaves the device.
package struct Configuration: Sendable, Equatable {
    package let apiKey: String
    package let baseURL: URL

    package enum Problem: Error, Equatable {
        case secretKey, notAPublishableKey, insecureURL, notAnOrigin
    }

    package static func validate(apiKey raw: String, baseURL: URL) throws(Problem) -> Configuration {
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
package func isLocalNetwork(_ host: String) -> Bool {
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
    package var description: String {
        switch self {
        case .secretKey: "a secret key (sk_…) must never be in an app; use the publishable key (pk_…)"
        case .notAPublishableKey: "not a publishable key; copy pk_live_… or pk_test_… from the oqto dashboard"
        case .insecureURL: "baseURL must use https (http only for localhost or a local-network address in development)"
        case .notAnOrigin: "baseURL must be an origin like https://api.example.com, without a path"
        }
    }
}
