import Foundation

/// Limits shared with the server. The server enforces the same numbers.
enum EventLimits {
    static let maxEventsPerBatch = 100
    static let maxBatchBytes = 512 * 1024
    static let maxNameLength = 64
    static let maxProperties = 50
    static let maxKeyLength = 64
    static let maxStringLength = 256
    static let reservedPrefix = "oqto_"
}

/// Checks an event against the limits and drops what may not leave the device.
/// Pure, so every rule is unit-tested without a pipeline.
enum EventValidator {
    enum Drop: Equatable, Sendable {
        case invalidKey, sensitiveKey, sensitiveValue, stringTooLong, notFinite, tooManyProperties
    }

    /// Key fragments that mark a property as personal or secret. Matched case-insensitively
    /// anywhere in the key, so `userEmail` and `card_number` are caught too.
    static let sensitiveKeyFragments = ["password", "passcode", "secret", "token", "card", "cvv", "ssn", "email", "phone"]

    /// A name is 1–64 characters from letters, digits, space, `_`, `.`, `:` and `-`.
    /// The `oqto_` prefix is reserved for events the SDK records itself.
    static func isValidName(_ name: String, kind: EventKind) -> Bool {
        guard (1...EventLimits.maxNameLength).contains(name.count),
              name.unicodeScalars.allSatisfy(isNameScalar)
        else { return false }
        return kind != .track || !name.lowercased().hasPrefix(EventLimits.reservedPrefix)
    }

    /// The properties that may be sent, plus what was dropped (key → reason) for the log.
    /// With more than 50 valid properties, the first 50 by key order are kept, so the result is stable.
    static func sanitize(_ properties: [String: PropertyValue]) -> (kept: [String: PropertyValue], dropped: [String: Drop]) {
        var kept: [String: PropertyValue] = [:]
        var dropped: [String: Drop] = [:]
        for key in properties.keys.sorted() {
            let value = properties[key]!  // key comes from the dictionary itself
            if let reason = problem(key: key, value: value) {
                dropped[key] = reason
            } else if kept.count == EventLimits.maxProperties {
                dropped[key] = .tooManyProperties
            } else {
                kept[key] = value
            }
        }
        return (kept, dropped)
    }

    private static func problem(key: String, value: PropertyValue) -> Drop? {
        guard (1...EventLimits.maxKeyLength).contains(key.count),
              key.unicodeScalars.allSatisfy(isNameScalar)
        else { return .invalidKey }
        let lower = key.lowercased()
        if sensitiveKeyFragments.contains(where: lower.contains) { return .sensitiveKey }
        switch value {
        case let .string(s):
            if s.count > EventLimits.maxStringLength { return .stringTooLong }
            if looksLikeEmail(s) { return .sensitiveValue }
        case let .double(d):
            if !d.isFinite { return .notFinite }  // JSON has no NaN or infinity
        case .int, .bool, .null:
            break
        }
        return nil
    }

    static func looksLikeEmail(_ s: String) -> Bool {
        s.contains(/[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}/)
    }

    private static func isNameScalar(_ s: Unicode.Scalar) -> Bool {
        switch s {
        case "a"..."z", "A"..."Z", "0"..."9", " ", "_", ".", ":", "-": return true
        default: return false
        }
    }
}
