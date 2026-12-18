import Foundation
import OqtoShared
import os

let logger = Logger(subsystem: "me.oqto.sdk", category: "notification-service")

/// The delivery ID oqto puts in each push (`oqto.delivery`), one per device.
enum DeliveryReceipt {
    static func deliveryID(in userInfo: [AnyHashable: Any]) -> String? {
        guard let oqto = userInfo["oqto"] as? [String: Any],
              let id = oqto["delivery"] as? String,
              id.count == 36, UUID(uuidString: id) != nil
        else { return nil }
        return id
    }
}

/// The extension's settings, from the extension's own Info.plist (an extension can't read the
/// app's): `OqtoPublishableKey` and `OqtoBaseURL`. The key and URL follow the same rules as
/// `Oqto.start`: publishable keys only, https except on a local development network.
enum ExtensionSettings {
    static let keyName = "OqtoPublishableKey"
    static let urlName = "OqtoBaseURL"

    enum Problem: Error, Equatable, CustomStringConvertible {
        case missingKey, missingBaseURL
        case invalid(Configuration.Problem)

        var description: String {
            switch self {
            case .missingKey: "\(keyName) is missing from the extension's Info.plist"
            case .missingBaseURL: "\(urlName) is missing from the extension's Info.plist (or is not a URL)"
            case let .invalid(problem): problem.description
            }
        }
    }

    static func configuration(from info: [String: Any]?) -> Result<Configuration, Problem> {
        let key = (info?[keyName] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { return .failure(.missingKey) }
        guard let raw = info?[urlName] as? String, let url = URL(string: raw.trimmingCharacters(in: .whitespaces)) else {
            return .failure(.missingBaseURL)
        }
        do {
            return .success(try Configuration.validate(apiKey: key, baseURL: url))
        } catch {
            return .failure(.invalid(error))
        }
    }
}

/// Tells oqto that a push reached this device: `POST /v1/deliveries/confirm`. One attempt with a
/// short timeout: the extension has about 30 seconds, and a lost confirmation only costs a statistic.
struct DeliveryConfirmer: Sendable {
    let config: Configuration
    let transport: any HTTPTransport

    static let timeout: TimeInterval = 10

    /// Whether the server took it. Never throws: a failure is logged, the push is shown anyway.
    @discardableResult
    func confirm(_ deliveryID: String) async -> Bool {
        var request = URLRequest(url: config.baseURL.appending(path: "/v1/deliveries/confirm"))
        request.httpMethod = "POST"
        request.timeoutInterval = Self.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("oqto-swift/\(sdkVersion) notification-service", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONEncoder().encode(["delivery_id": deliveryID])
        do {
            let (_, http) = try await transport.send(request)
            guard (200..<300).contains(http.statusCode) else {
                logger.error("delivery confirmation refused: HTTP \(http.statusCode)")
                return false
            }
            return true
        } catch {
            logger.error("delivery confirmation failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// Hands the notification to the system exactly once: after the confirmation, or earlier when
/// the system says time is up. Both paths can race, hence the lock.
final class PendingNotification<Content>: @unchecked Sendable { // @unchecked: all state behind `lock`
    private let lock = NSLock()
    private var handler: ((Content) -> Void)?
    private let content: Content

    init(content: Content, handler: @escaping (Content) -> Void) {
        self.content = content
        self.handler = handler
    }

    func finish() {
        lock.lock()
        let handler = self.handler
        self.handler = nil
        lock.unlock()
        handler?(content)
    }
}
