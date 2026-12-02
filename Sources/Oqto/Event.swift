import Foundation

// The event wire format. `POST /v1/events` takes an `EventBatch`; the queue on disk
// stores `QueuedEvent`s, each with the context it was recorded in.

/// What produced an event. Stored as the event's `kind` on the server.
enum EventKind: String, Codable, Sendable {
    case auto, screen, tap, purchase, track, system
}

/// A property value: flat, no nesting, so every value is one key and one stored value.
enum PropertyValue: Codable, Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        // Bool before the numbers: JSON `true` would otherwise not round-trip.
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .string(s): try c.encode(s)
        case let .int(i): try c.encode(i)
        case let .double(d): try c.encode(d)
        case let .bool(b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }
}

struct Event: Codable, Sendable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: EventKind
    var ts: Date
    var sessionID: UUID?
    var userID: String?
    var screen: String?
    var properties: [String: PropertyValue] = [:]

    enum CodingKeys: String, CodingKey {
        case id, name, kind, ts
        case sessionID = "session_id"
        case userID = "user_id"
        case screen, properties
    }
}

/// Facts that are the same for every event of an install and app version; sent once per batch.
struct EventContext: Codable, Sendable, Equatable {
    var anonymousID: String
    var appVersion: String?
    var osVersion: String
    var locale: String
    var timezone: String
    var sdk: String

    enum CodingKeys: String, CodingKey {
        case anonymousID = "anonymous_id"
        case appVersion = "app_version"
        case osVersion = "os_version"
        case locale, timezone, sdk
    }
}

struct QueuedEvent: Codable, Sendable, Equatable {
    var event: Event
    var context: EventContext
}

struct EventBatch: Encodable, Sendable {
    var sentAt: Date
    var context: EventContext
    var events: [Event]

    enum CodingKeys: String, CodingKey {
        case sentAt = "sent_at"
        case context, events
    }
}

/// JSON coding shared by the wire and the queue file: ISO 8601 UTC with milliseconds.
enum EventCoding {
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(format.format(date))
        }
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            return try format.parse(s)
        }
        return d
    }
}
