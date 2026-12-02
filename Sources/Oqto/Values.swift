import Foundation

/// A value for `track` properties, user properties and traits: text, a number or true/false.
/// Write plain literals: `["calories": 420, "plan": "pro", "first": true]`.
///
/// oqto keeps values flat and small (keys up to 64 characters, text up to 256) and drops
/// anything personal on the device: keys like `email`, `phone` or `password`, and text that
/// looks like an email address. Describe what people do, not who they are.
public enum OqtoValue: Sendable, Equatable, Hashable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    var property: PropertyValue {
        switch self {
        case let .string(s): .string(s)
        case let .int(i): .int(i)
        case let .double(d): .double(d)
        case let .bool(b): .bool(b)
        }
    }
}

extension OqtoValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension OqtoValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(value) }
}

extension OqtoValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}

extension OqtoValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

/// Something with a lifecycle that an action is about: an appointment, a plan, a cart, a
/// streak. With `startsAt`, oqto knows when it's coming up (for "your class starts in an
/// hour" reminders).
public struct OqtoEntity: Sendable, Equatable {
    public var type: String
    public var id: String
    public var startsAt: Date?

    /// - Parameters:
    ///   - type: what it is, e.g. `"appointment"`.
    ///   - id: your own ID for it (opaque, not a name).
    ///   - startsAt: when it begins, if it's time-bound.
    public init(type: String, id: String, startsAt: Date? = nil) {
        self.type = type
        self.id = id
        self.startsAt = startsAt
    }

    var properties: [String: PropertyValue] {
        var p: [String: PropertyValue] = ["entity_type": .string(type), "entity_id": .string(id)]
        if let startsAt {
            p["starts_at"] = .string(startsAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return p
    }
}

extension Dictionary where Key == String, Value == OqtoValue {
    var properties: [String: PropertyValue] { mapValues(\.property) }
}

/// User IDs must be opaque: oqto never stores contact details.
enum UserIDRule {
    static let maxLength = 256

    static func problem(_ id: String) -> String? {
        if id.isEmpty || id.count > maxLength { return "must be 1–\(maxLength) characters" }
        if id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "must not contain control characters" }
        if EventValidator.looksLikeEmail(id) { return "must be an opaque ID (your database or auth ID), not an email address" }
        return nil
    }
}
