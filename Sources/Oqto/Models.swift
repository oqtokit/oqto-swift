import Foundation

struct DeviceRegistrationRequest: Encodable {
    let anonymousID: String
    let token: String
    let platform: String
    let appVersion: String?
    let osVersion: String?
    let timezone: String?
    let locale: String?

    enum CodingKeys: String, CodingKey {
        case anonymousID = "anonymous_id"
        case token, platform
        case appVersion = "app_version"
        case osVersion = "os_version"
        case timezone, locale
    }
}

/// The result of a successful device registration.
public struct DeviceRegistration: Decodable, Sendable, Equatable {
    /// oqto's ID for this device.
    public let deviceID: String
    /// oqto's ID for the person using this install. `POST /v1/send` addresses notifications to it.
    public let endUserID: String

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case endUserID = "end_user_id"
    }
}

struct IdentifyRequest: Encodable {
    let anonymousID: String
    let userID: String

    enum CodingKeys: String, CodingKey {
        case anonymousID = "anonymous_id"
        case userID = "user_id"
    }
}

struct IdentifyResponse: Decodable {
    let endUserID: String
    enum CodingKeys: String, CodingKey { case endUserID = "end_user_id" }
}

struct ConsentRequest: Encodable {
    let anonymousID: String
    let marketing: String
    enum CodingKeys: String, CodingKey {
        case anonymousID = "anonymous_id"
        case marketing
    }
}

struct ConsentResponse: Decodable {}

struct APIErrorResponse: Decodable {
    struct Body: Decodable {
        let code: String
        let message: String
    }
    let error: Body
}

/// Errors the SDK logs when a call to oqto fails.
public enum OqtoError: Error, LocalizedError, Sendable {
    case notConfigured
    case invalidResponse
    case server(status: Int, code: String?, message: String?)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Oqto.start must be called before use"
        case .invalidResponse: return "Invalid response from server"
        case let .server(status, code, message):
            return "Server error \(status): \(code ?? "unknown") – \(message ?? "")"
        }
    }
}