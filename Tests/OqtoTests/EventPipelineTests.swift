import Foundation
import Testing
@testable import Oqto

/// A pipeline wired to fakes, configured unless `configured: false`.
private struct Harness {
    let transport: MockTransport
    let store: MemoryEventStore
    let clock = MockClock()
    let pipeline: EventPipeline

    init(_ replies: [MockTransport.Reply] = [], stored: [QueuedEvent] = [], settings: EventPipeline.Settings = .init(), configured: Bool = true) async {
        transport = MockTransport(replies)
        store = MemoryEventStore(stored)
        let env = makeEnvironment(transport: transport, events: store, clock: clock)
        pipeline = EventPipeline(env: env, settings: settings)
        if configured {
            await pipeline.configure(APIClient(baseURL: testConfig.baseURL, apiKey: testConfig.apiKey, transport: transport))
        }
    }

    func event(_ name: String = "meal_logged", _ props: [String: PropertyValue] = [:], ago: TimeInterval = 0) -> Event {
        Event(name: name, kind: .track, ts: clock.now.addingTimeInterval(-ago), screen: "Diary", properties: props)
    }

    func bodies() throws -> [[String: Any]] { try transport.requests.map(jsonBody) }
}

private let context = EventContext(anonymousID: "anon", appVersion: "1.2", osVersion: "26.4.0", locale: "sr_RS",
                                   timezone: "Europe/Belgrade", sdk: "oqto-swift/\(Oqto.version)")

struct EventPipelineTests {
    @Test("sends a batch in the wire format") func sendsABatchInTheWireFormat() async throws {
        let h = await Harness()
        await h.pipeline.enqueue(h.event("meal_logged", ["calories": .int(420), "tab": .string("today")]))
        await h.pipeline.flush()

        let request = try #require(h.transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.example.com/v1/events")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testKey)")
        let body = try jsonBody(request)
        #expect(Set(body.keys) == ["sent_at", "context", "events"])
        #expect(body["sent_at"] as? String == "2027-01-15T08:00:00.000Z")
        let ctx = try #require(body["context"] as? [String: Any])
        #expect(Set(ctx.keys) == ["anonymous_id", "app_version", "os_version", "locale", "timezone", "sdk"])
        #expect(ctx["sdk"] as? String == "oqto-swift/\(Oqto.version)")
        let events = try #require(body["events"] as? [[String: Any]])
        let event = try #require(events.first)
        #expect(Set(event.keys) == ["id", "name", "kind", "ts", "screen", "properties"])  // nil fields are omitted
        #expect(event["kind"] as? String == "track")
        #expect(event["screen"] as? String == "Diary")
        #expect((event["properties"] as? [String: Any])?["calories"] as? Int == 420)
        #expect(await h.pipeline.queued.isEmpty)
        #expect(h.store.saved.isEmpty)
    }

    @Test("redacts properties before they are queued") func redactsPropertiesBeforeTheyAreQueued() async {
        let h = await Harness(configured: false)
        await h.pipeline.enqueue(h.event("signup", ["email": .string("a@b.co"), "plan": .string("pro")]))
        #expect(await h.pipeline.queued.first?.event.properties == ["plan": .string("pro")])
    }

    @Test("drops an event with an invalid name") func dropsAnEventWithAnInvalidName() async {
        let h = await Harness(configured: false)
        await h.pipeline.enqueue(h.event("oqto_fake"))
        await h.pipeline.enqueue(h.event(""))
        #expect(await h.pipeline.queued.isEmpty)
    }

    @Test("holds events until configured") func holdsEventsUntilConfigured() async {
        let h = await Harness(configured: false)
        for _ in 0..<25 { await h.pipeline.enqueue(h.event()) }
        await h.pipeline.flush()
        #expect(h.transport.requests.isEmpty)
        #expect(await h.pipeline.queued.count == 25)
    }

    @Test("flushes on its own at 20 events") func flushesOnItsOwnAt20Events() async throws {
        let h = await Harness()
        for _ in 0..<19 { await h.pipeline.enqueue(h.event()) }
        #expect(h.transport.requests.isEmpty)
        await h.pipeline.enqueue(h.event())
        #expect(h.transport.requests.count == 1)
        #expect((try h.bodies().first?["events"] as? [Any])?.count == 20)
    }

    @Test("splits into batches of 100") func splitsIntoBatchesOf100() async throws {
        let stored = (0..<250).map { _ in QueuedEvent(event: Event(name: "x", kind: .track, ts: MockClock().now), context: context) }
        let h = await Harness(stored: stored)
        await h.pipeline.flush()
        #expect(try h.bodies().map { ($0["events"] as? [Any])?.count } == [100, 100, 50])
    }

    @Test("keeps each batch to one context") func keepsEachBatchToOneContext() async throws {
        var updated = context
        updated.appVersion = "1.3"
        let now = MockClock().now
        let stored = [context, context, updated].map { QueuedEvent(event: Event(name: "x", kind: .track, ts: now), context: $0) }
        let h = await Harness(stored: stored)
        await h.pipeline.flush()
        let versions = try h.bodies().map { ($0["context"] as? [String: Any])?["app_version"] as? String }
        #expect(versions == ["1.2", "1.3"])
        #expect(try h.bodies().map { ($0["events"] as? [Any])?.count } == [2, 1])
    }

    @Test("keeps the batch under 512 KB") func keepsTheBatchUnder512KB() async throws {
        // 100 events × 50 properties × 256 characters is about 1.3 MB: the batch must be split.
        let props = Dictionary(uniqueKeysWithValues: (0..<50).map { (String(format: "p%02d", $0), PropertyValue.string(String(repeating: "x", count: 256))) })
        let now = MockClock().now
        let stored = (0..<100).map { _ in QueuedEvent(event: Event(name: "x", kind: .track, ts: now, properties: props), context: context) }
        let h = await Harness(stored: stored)
        await h.pipeline.flush()
        #expect(h.transport.requests.count > 1)
        #expect(h.transport.requests.allSatisfy { ($0.httpBody?.count ?? 0) <= EventLimits.maxBatchBytes })
        #expect(try h.bodies().reduce(0) { $0 + (($1["events"] as? [Any])?.count ?? 0) } == 100)
    }

    @Test("drops a batch the server refuses", arguments: [400, 401, 403, 404, 413, 422])
    func dropsABatchTheServerRefuses(status: Int) async {
        let h = await Harness([.init(status: status, body: #"{"error":{"code":"bad","message":"no"}}"#)])
        await h.pipeline.enqueue(h.event())
        await h.pipeline.flush()
        #expect(await h.pipeline.queued.isEmpty)
        #expect(await h.pipeline.retryAt == nil)
    }

    @Test("keeps the batch and backs off when sending can succeed later", arguments: [
        MockTransport.Reply(status: 500, body: ""), .init(status: 503, body: ""), .init(status: 429, body: ""),
        .init(status: 408, body: ""), .noNetwork,
    ])
    func keepsTheBatchAndBacksOff(reply: MockTransport.Reply) async throws {
        let h = await Harness([reply])
        await h.pipeline.enqueue(h.event())
        await h.pipeline.flush()

        #expect(await h.pipeline.queued.count == 1)
        #expect(await h.pipeline.failures == 1)
        let retryAt = try #require(await h.pipeline.retryAt)
        let delay = retryAt.timeIntervalSince(h.clock.now)
        #expect((1...2).contains(delay))  // 2 s with jitter

        await h.pipeline.flush()          // still backing off: nothing sent
        #expect(h.transport.requests.count == 1)

        h.clock.advance(2)
        await h.pipeline.flush()          // the retry (default reply: success)
        #expect(h.transport.requests.count == 2)
        #expect(await h.pipeline.queued.isEmpty)
        #expect(await h.pipeline.failures == 0)
    }

    @Test("waits longer after each failure") func waitsLongerAfterEachFailure() async throws {
        let h = await Harness(Array(repeating: .noNetwork, count: 3))
        await h.pipeline.enqueue(h.event())
        var delays: [TimeInterval] = []
        for _ in 0..<3 {
            await h.pipeline.flush()
            let retryAt = try #require(await h.pipeline.retryAt)
            delays.append(retryAt.timeIntervalSince(h.clock.now))
            h.clock.advance(400)
        }
        #expect((1...2).contains(delays[0]))
        #expect((2...4).contains(delays[1]))
        #expect((4...8).contains(delays[2]))
    }

    @Test("honours Retry-After") func honoursRetryAfter() async throws {
        let h = await Harness([.init(status: 429, body: "", headers: ["Retry-After": "120"])])
        await h.pipeline.enqueue(h.event())
        await h.pipeline.flush()
        let retryAt = try #require(await h.pipeline.retryAt)
        #expect(retryAt.timeIntervalSince(h.clock.now) == 120)
        #expect(await eventually { h.clock.sleeps.contains(.seconds(120)) })  // the retry task waits that long
    }

    @Test("keeps events recorded during an upload") func keepsEventsRecordedDuringAnUpload() async throws {
        let h = await Harness()
        await h.pipeline.enqueue(h.event("first"))
        async let upload: Void = h.pipeline.flush()
        await h.pipeline.enqueue(h.event("second"))
        await upload
        await h.pipeline.flush()
        let names = try h.bodies().flatMap { ($0["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
        #expect(names.sorted() == ["first", "second"])
        #expect(Set(names).count == names.count)  // nothing sent twice
    }

    @Test("concurrent flushes send once") func concurrentFlushesSendOnce() async {
        let h = await Harness()
        await h.pipeline.enqueue(h.event())
        async let a: Void = h.pipeline.flush()
        async let b: Void = h.pipeline.flush()
        _ = await (a, b)
        #expect(h.transport.requests.count == 1)
    }

    @Test("restores the queue from disk and drops stale events") func restoresTheQueueFromDiskAndDropsStaleEvents() async {
        let now = MockClock().now
        let fresh = QueuedEvent(event: Event(name: "fresh", kind: .track, ts: now.addingTimeInterval(-6 * 86_400)), context: context)
        let stale = QueuedEvent(event: Event(name: "stale", kind: .track, ts: now.addingTimeInterval(-8 * 86_400)), context: context)
        let h = await Harness(stored: [stale, fresh], configured: false)
        #expect(await h.pipeline.queued.map(\.event.name) == ["fresh"])
    }

    @Test("drops the oldest events beyond the cap") func dropsTheOldestEventsBeyondTheCap() async {
        var settings = EventPipeline.Settings()
        settings.maxQueued = 3
        let h = await Harness(settings: settings, configured: false)
        for name in ["a", "b", "c", "d", "e"] { await h.pipeline.enqueue(h.event(name)) }
        #expect(await h.pipeline.queued.map(\.event.name) == ["c", "d", "e"])
    }

    @Test("saves the queue so it survives a relaunch") func savesTheQueueSoItSurvivesARelaunch() async {
        let h = await Harness(configured: false)
        await h.pipeline.enqueue(h.event("a"))
        await h.pipeline.flushForBackground()
        #expect(h.store.saved.map(\.event.name) == ["a"])

        let relaunched = EventPipeline(env: makeEnvironment(events: h.store, clock: h.clock))
        #expect(await relaunched.queued.map(\.event.name) == ["a"])
    }

    @Test("schedules the periodic flush every 30 s") func schedulesThePeriodicFlushEvery30S() async throws {
        let h = await Harness()
        #expect(await eventually { h.clock.sleeps.contains(.seconds(30)) })
    }
}

struct FileEventStoreTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "oqto-tests-\(UUID().uuidString)").appending(path: "events.json")
    }

    @Test("round-trips events through the file") func roundTripsEventsThroughTheFile() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileEventStore(url: url)
        let ts = Date(timeIntervalSince1970: 1_800_000_000.123)
        let events = [QueuedEvent(event: Event(name: "a", kind: .screen, ts: ts, sessionID: UUID(), screen: "Diary",
                                               properties: ["n": .int(1), "ok": .bool(true)]), context: context)]
        store.save(events)
        let loaded = store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.event.properties == events.first?.event.properties)
        #expect(abs((loaded.first?.event.ts.timeIntervalSince1970 ?? 0) - ts.timeIntervalSince1970) < 0.001)
        let excluded = try url.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)

        store.save([])
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("starts empty when the file is damaged") func startsEmptyWhenTheFileIsDamaged() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(FileEventStore(url: url).load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

/// Polls a condition set by an unstructured task (timer, retry), for up to two seconds.
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
