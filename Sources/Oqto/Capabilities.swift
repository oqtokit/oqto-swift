import Foundation

/// Whether the build has the Push Notifications capability (the `aps-environment`
/// entitlement), as far as APNs has told us.
enum PushCapability: String, Codable, Sendable {
    /// APNs handed out a token.
    case present
    /// APNs refused: "no valid aps-environment entitlement string found" (Cocoa error 3000).
    case missing
    /// Not known yet (permission not given, so the SDK hasn't asked APNs).
    case unknown

    /// The error APNs reports when the entitlement is missing.
    static let missingEntitlementCode = 3000

    static func from(registrationError error: NSError) -> PushCapability? {
        error.domain == NSCocoaErrorDomain && error.code == missingEntitlementCode ? .missing : nil
    }
}

/// Which APNs environment the build talks to. Public file reads only:
/// - the Simulator always uses the sandbox;
/// - development and ad-hoc builds carry `embedded.mobileprovision`, whose entitlements say it;
/// - App Store and TestFlight builds carry no profile and always use production.
enum APSEnvironment {
    static func detect(isSimulator: Bool, provisioningProfile: Data?) -> String {
        if isSimulator { return "development" }
        guard let provisioningProfile else { return "production" }
        return fromProfile(provisioningProfile) ?? "production"
    }

    /// The `aps-environment` entitlement from a provisioning profile. The profile is a signed
    /// (CMS) container with a plain XML property list inside; the plist is read, the signature
    /// isn't needed for this.
    static func fromProfile(_ data: Data) -> String? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let value = entitlements["aps-environment"] as? String,
              ["development", "production"].contains(value)
        else { return nil }
        return value
    }

    static var live: String {
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        return detect(isSimulator: simulator, provisioningProfile: profile)
    }
}

/// `POST /v1/install`: the install's push setup, for the dashboard checklist.
struct InstallReport: Codable, Equatable, Sendable {
    var anonymousID: String
    var permission: String
    var pushCapability: String
    var apsEnvironment: String?
    var sdkVersion: String
    var appVersion: String?

    enum CodingKeys: String, CodingKey {
        case anonymousID = "anonymous_id"
        case permission
        case pushCapability = "push_capability"
        case apsEnvironment = "aps_environment"
        case sdkVersion = "sdk_version"
        case appVersion = "app_version"
    }
}
