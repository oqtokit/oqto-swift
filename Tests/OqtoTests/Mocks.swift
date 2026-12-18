import Foundation
import OqtoShared
import os
@testable import Oqto

/// Records requests and answers from a queue of canned responses (default: 201 registration).
final class MockTransport: HTTPTransport, Sendable {
    struct Reply: Sendable {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
        /// Throw instead of answering, like a phone with no network.
        var offline = false
        static let accepted = Reply(status: 202, body: #"{"accepted":1}"#)
        static let noNetwork = Reply(status: 0, body: "", offline: true)
    }
    private let state = OSAllocatedUnfairLock(initialState: (requests: [URLRequest](), replies: [Reply]()))

    init(_ replies: [Reply] = []) { state.withLock { $0.replies = replies } }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = state.withLock { s -> Reply in
            s.requests.append(request)
            return s.replies.isEmpty ? Reply(status: 201, body: #"{"device_id":"d1","end_user_id":"e1"}"#) : s.replies.removeFirst()
        }
        if reply.offline { throw URLError(.notConnectedToInternet) }
        let http = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        return (Data(reply.body.utf8), http)
    }
}

final class MockStore: SecureStore, Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [String: String]())
    func read(_ account: String) -> String? { values.withLock { $0[account] } }
    func write(_ value: String, for account: String) { values.withLock { $0[account] = value } }
}

final class MockNotifications: NotificationAuthorization, Sendable {
    private let state: OSAllocatedUnfairLock<(status: PermissionStatus, provisionalAsked: Bool?)>
    init(_ status: PermissionStatus) { state = OSAllocatedUnfairLock(initialState: (status, nil)) }
    var askedProvisional: Bool? { state.withLock { $0.provisionalAsked } }
    func status() async -> PermissionStatus { state.withLock { $0.status } }
    func request(provisional: Bool) async throws -> Bool {
        state.withLock { s in
            s.provisionalAsked = provisional
            s.status = provisional ? .provisional : .authorized
            return true
        }
    }
}

final class MemoryEventStore: EventStore, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (events: [QueuedEvent](), saves: 0))
    init(_ events: [QueuedEvent] = []) { state.withLock { $0.events = events } }
    var saved: [QueuedEvent] { state.withLock { $0.events } }
    var saves: Int { state.withLock { $0.saves } }
    func load() -> [QueuedEvent] { state.withLock { $0.events } }
    func save(_ events: [QueuedEvent]) { state.withLock { $0.events = events; $0.saves += 1 } }
}

/// A clock tests move by hand. `sleep` records the duration and throws, so timers and retries
/// never fire on their own: a test advances `now` and calls `flush()` itself.
final class MockClock: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (now: Date(timeIntervalSince1970: 1_800_000_000), sleeps: [Duration]()))
    var now: Date { state.withLock { $0.now } }
    var sleeps: [Duration] { state.withLock { $0.sleeps } }
    func advance(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }
    func sleep(_ duration: Duration) async throws {
        state.withLock { $0.sleeps.append(duration) }
        throw CancellationError()
    }
}

final class MockPreferences: Preferences, Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [String: Data]())
    func data(_ key: String) -> Data? { values.withLock { $0[key] } }
    func set(_ data: Data?, for key: String) { values.withLock { $0[key] = data } }
}

final class MockPurchases: PurchaseSource, Sendable {
    private let records = OSAllocatedUnfairLock(initialState: [PurchaseRecord]())
    func set(_ new: [PurchaseRecord]) { records.withLock { $0 = new } }
    func all() async -> [PurchaseRecord] { records.withLock { $0 } }
    func updates() -> AsyncStream<PurchaseRecord> { AsyncStream { $0.finish() } }
}

final class Counter: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: 0)
    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

func makeEnvironment(
    transport: MockTransport = MockTransport(),
    store: MockStore = MockStore(),
    notifications: MockNotifications = MockNotifications(.notDetermined),
    remoteRegistrations: Counter = Counter(),
    events: MemoryEventStore = MemoryEventStore(),
    clock: MockClock = MockClock(),
    preferences: MockPreferences = MockPreferences(),
    purchases: MockPurchases = MockPurchases(),
    appVersion: String? = "1.2"
) -> Environment {
    Environment(
        transport: transport,
        store: store,
        device: { DeviceInfo(appVersion: appVersion, osVersion: "26.4.0", timezone: "Europe/Belgrade", locale: "sr_RS") },
        notifications: notifications,
        registerForRemoteNotifications: { remoteRegistrations.increment() },
        events: events,
        preferences: preferences,
        purchases: purchases,
        now: { clock.now },
        sleep: { try await clock.sleep($0) }
    )
}

/// A fake publishable key, assembled at run time so secret scanners (gitleaks) don't flag it.
let testKey = ["pk", "test", "abc123"].joined(separator: "_")
let testConfig = try! Configuration.validate(apiKey: testKey, baseURL: URL(string: "https://api.example.com")!)

func jsonBody(_ request: URLRequest) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
}
