import Foundation
import Testing
@testable import Oqto

struct EventValidatorTests {
    @Test("accepts and rejects event names", arguments: [
        ("screen_view", EventKind.screen, true),
        ("Meal Logged", .track, true),
        ("checkout:step-2.done", .track, true),
        (String(repeating: "a", count: 64), .track, true),
        (String(repeating: "a", count: 65), .track, false),
        ("", .track, false),
        ("meal/logged", .track, false),
        ("obrok_ćevapi", .track, false),
        ("oqto_session_start", .track, false),   // reserved for the SDK
        ("OQTO_session_start", .track, false),
        ("oqto_session_start", .auto, true),
    ])
    func acceptsAndRejectsEventNames(name: String, kind: EventKind, valid: Bool) {
        #expect(EventValidator.isValidName(name, kind: kind) == valid)
    }

    @Test("drops properties that break a rule", arguments: [
        ("userEmail", PropertyValue.string("x"), EventValidator.Drop.sensitiveKey),
        ("password", .string("x"), .sensitiveKey),
        ("card_last4", .string("1234"), .sensitiveKey),
        ("PhoneNumber", .string("x"), .sensitiveKey),
        ("push_token", .string("x"), .sensitiveKey),
        ("note", .string("write to ana@example.com"), .sensitiveValue),
        ("note", .string(String(repeating: "x", count: 257)), .stringTooLong),
        ("ratio", .double(.nan), .notFinite),
        ("ratio", .double(.infinity), .notFinite),
        ("", .int(1), .invalidKey),
        (String(repeating: "k", count: 65), .int(1), .invalidKey),
        ("a{b}", .int(1), .invalidKey),
    ])
    func dropsPropertiesThatBreakARule(key: String, value: PropertyValue, reason: EventValidator.Drop) {
        let (kept, dropped) = EventValidator.sanitize([key: value, "plan": .string("pro")])
        #expect(kept == ["plan": .string("pro")])
        #expect(dropped == [key: reason])
    }

    @Test("keeps valid properties of every type") func keepsValidPropertiesOfEveryType() {
        let props: [String: PropertyValue] = [
            "tab": .string("today"), "count": .int(3), "ratio": .double(0.5), "first": .bool(true), "coupon": .null,
            "text": .string(String(repeating: "x", count: 256)), "domain": .string("example.com"), "at": .string("@home"),
        ]
        let (kept, dropped) = EventValidator.sanitize(props)
        #expect(kept == props)
        #expect(dropped.isEmpty)
    }

    @Test("keeps the first 50 properties by key") func keepsTheFirst50PropertiesByKey() {
        let props = Dictionary(uniqueKeysWithValues: (0..<60).map { (String(format: "p%02d", $0), PropertyValue.int($0)) })
        let (kept, dropped) = EventValidator.sanitize(props)
        #expect(kept.count == 50)
        #expect(kept["p49"] == .int(49))
        #expect(Set(dropped.keys) == Set((50..<60).map { String(format: "p%02d", $0) }))
        #expect(Set(dropped.values) == [.tooManyProperties])
    }

    @Test("property values round-trip through JSON") func propertyValuesRoundTripThroughJSON() throws {
        let props: [String: PropertyValue] = ["s": .string("a"), "i": .int(7), "d": .double(1.5), "b": .bool(false), "n": .null]
        let data = try JSONEncoder().encode(props)
        #expect(try JSONDecoder().decode([String: PropertyValue].self, from: data) == props)
    }
}

struct BackoffTests {
    @Test("doubles from 2 s and caps at 5 minutes", arguments: [
        (1, 2.0), (2, 4.0), (3, 8.0), (8, 256.0), (9, 300.0), (50, 300.0),
    ])
    func doublesFrom2SAndCapsAt5Minutes(failures: Int, expected: TimeInterval) {
        #expect(Backoff.delay(failures: failures, retryAfter: nil, random: 1) == expected)
        #expect(Backoff.delay(failures: failures, retryAfter: nil, random: 0.5) == expected / 2)
    }

    @Test("Retry-After wins when longer, capped at an hour") func retryAfterWinsWhenLongerCappedAtAnHour() {
        #expect(Backoff.delay(failures: 1, retryAfter: 60, random: 1) == 60)
        #expect(Backoff.delay(failures: 9, retryAfter: 10, random: 1) == 300)
        #expect(Backoff.delay(failures: 1, retryAfter: 86_400, random: 1) == 3600)
    }

    @Test("reads Retry-After seconds only", arguments: [
        ("120", 120.0 as TimeInterval?), (" 5 ", 5), ("-1", nil), ("Wed, 21 Oct 2026 07:28:00 GMT", nil),
    ])
    func readsRetryAfterSecondsOnly(header: String, expected: TimeInterval?) {
        let http = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": header])!
        #expect(Backoff.retryAfter(http) == expected)
    }
}
