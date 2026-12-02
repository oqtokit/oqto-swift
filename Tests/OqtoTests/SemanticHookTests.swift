import Foundation
import Testing
@testable import Oqto

private func requests(_ transport: MockTransport, to path: String) -> [URLRequest] {
    transport.requests.filter { $0.url?.path == path }
}

private func makeCore(_ transport: MockTransport = MockTransport(), store: MockStore = MockStore(),
                      preferences: MockPreferences = MockPreferences()) -> Core {
    Core(env: makeEnvironment(transport: transport, store: store, preferences: preferences))
}

struct IdentifyTests {
    @Test("sends the user ID and stamps it on every event") func sendsTheUserIDAndStampsItOnEveryEvent() async throws {
        let transport = MockTransport()
        let store = MockStore()
        let core = makeCore(transport, store: store)
        await core.configure(testConfig)

        await core.identify("u_42", traits: ["plan": .string("pro"), "email": .string("a@b.co")])
        await core.track("meal_logged", properties: [:], entity: nil)

        let request = try #require(requests(transport, to: "/v1/identify").first)
        let body = try jsonBody(request)
        #expect(body["user_id"] as? String == "u_42")
        #expect(body["anonymous_id"] as? String == AnonymousID.current(in: store))

        let events = await core.pipeline.queued.map(\.event)
        #expect(events.map(\.name) == ["oqto_user_properties", "meal_logged"])
        #expect(events.allSatisfy { $0.userID == "u_42" })
        #expect(events[0].properties == ["plan": .string("pro")])  // the email trait never leaves the device
    }

    @Test("refuses user IDs that are email addresses or malformed", arguments: [
        "ana@example.com", "", String(repeating: "x", count: 257), "u\n1",
    ])
    func refusesUserIDsThatAreEmailAddressesOrMalformed(id: String) async {
        let transport = MockTransport()
        let core = makeCore(transport)
        await core.configure(testConfig)
        await core.identify(id, traits: [:])
        #expect(requests(transport, to: "/v1/identify").isEmpty)
        #expect(await core.userID == nil)
    }

    @Test("remembers the user across launches and retries an identify that failed") func remembersTheUserAcrossLaunches() async throws {
        let prefs = MockPreferences()
        let store = MockStore()
        let offline = MockTransport([.noNetwork])
        let first = makeCore(offline, store: store, preferences: prefs)
        await first.configure(testConfig)
        await first.identify("u_42", traits: [:])
        #expect(requests(offline, to: "/v1/identify").count == 1)

        let online = MockTransport()
        let relaunched = makeCore(online, store: store, preferences: prefs)
        #expect(await relaunched.userID == "u_42")
        await relaunched.configure(testConfig)  // sends what's pending
        #expect(requests(online, to: "/v1/identify").count == 1)

        let third = makeCore(online, store: store, preferences: prefs)
        await third.configure(testConfig)
        #expect(requests(online, to: "/v1/identify").count == 1, "confirmed, so not sent again")
    }

    @Test("identifying someone else starts fresh first") func identifyingSomeoneElseStartsFreshFirst() async throws {
        let transport = MockTransport()
        let store = MockStore()
        let core = makeCore(transport, store: store)
        await core.configure(testConfig)
        await core.register(tokenHex: "aa")
        await core.identify("ana", traits: [:])
        let anaInstall = AnonymousID.current(in: store)

        await core.identify("ben", traits: [:])

        let identifies = try requests(transport, to: "/v1/identify").map(jsonBody)
        #expect(identifies.map { $0["user_id"] as? String } == ["ana", "ben"])
        #expect(identifies[1]["anonymous_id"] as? String != anaInstall)
        let devices = try requests(transport, to: "/v1/devices").map(jsonBody)
        #expect(devices.count == 2, "the device is registered again for the new person")
        #expect(devices[1]["anonymous_id"] as? String == identifies[1]["anonymous_id"] as? String)
    }

    @Test("a conflict on the server starts fresh and tries once more") func aConflictOnTheServerStartsFreshAndTriesOnceMore() async throws {
        let conflict = MockTransport.Reply(status: 409, body: #"{"error":{"code":"identity_conflict","message":"x"}}"#)
        let transport = MockTransport([conflict])
        let store = MockStore()
        let core = makeCore(transport, store: store)
        await core.configure(testConfig)
        let before = AnonymousID.current(in: store)

        await core.identify("ben", traits: [:])

        let identifies = try requests(transport, to: "/v1/identify").map(jsonBody)
        #expect(identifies.count == 2)
        #expect(identifies[1]["anonymous_id"] as? String != before)
        #expect(await core.userID == "ben")
    }
}

struct ResetTests {
    @Test("forgets the user and registers the device for the next person") func forgetsTheUserAndRegistersTheDeviceForTheNextPerson() async throws {
        let transport = MockTransport()
        let store = MockStore()
        let prefs = MockPreferences()
        let core = makeCore(transport, store: store, preferences: prefs)
        await core.configure(testConfig)
        await core.appLaunched(inForeground: true)
        await core.register(tokenHex: "aa")
        await core.identify("ana", traits: [:])
        let session = await core.sessions.sessionID
        let install = AnonymousID.current(in: store)

        await core.reset()

        #expect(await core.userID == nil)
        #expect(prefs.value(String.self, for: Core.Key.userID) == nil)
        #expect(AnonymousID.current(in: store) != install)
        #expect(await core.sessions.sessionID != session)
        let devices = try requests(transport, to: "/v1/devices").map(jsonBody)
        #expect(devices.count == 2)
        #expect(devices[1]["anonymous_id"] as? String == AnonymousID.current(in: store))

        let queued = await core.pipeline.queued
        let end = try #require(queued.first { $0.event.name == "oqto_session_end" })
        #expect(end.event.sessionID == session)
        #expect(end.event.userID == "ana")
        #expect(end.context.anonymousID == install)
        let start = try #require(queued.last { $0.event.name == "oqto_session_start" })
        #expect(start.event.userID == nil)
        #expect(start.context.anonymousID == AnonymousID.current(in: store))

        await core.track("browse", properties: [:], entity: nil)
        let last = try #require(await core.pipeline.queued.last)
        #expect(last.event.userID == nil)
        #expect(last.context.anonymousID == AnonymousID.current(in: store))
    }
}

struct TrackTests {
    @Test("adds the entity and refuses reserved names") func addsTheEntityAndRefusesReservedNames() async {
        let core = makeCore()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await core.track("class_booked", properties: ["entity_id": .string("mine")],
                         entity: OqtoEntity(type: "class", id: "c1", startsAt: start))
        await core.track("oqto_fake", properties: [:], entity: nil)

        let events = await core.pipeline.queued.map(\.event)
        #expect(events.map(\.name) == ["class_booked"])
        #expect(events[0].kind == .track)
        #expect(events[0].properties == [
            "entity_type": .string("class"), "entity_id": .string("c1"), "starts_at": .string("2027-01-15T08:00:00.000Z"),
        ])
    }

    @Test("sets and clears user properties") func setsAndClearsUserProperties() async {
        let core = makeCore()
        await core.setUserProperty("plan", .string("pro"))
        await core.setUserProperty("plan", .null)
        await core.setUserProperty("phone", .string("123"))  // personal: not recorded at all
        let events = await core.pipeline.queued.map(\.event)
        #expect(events.map(\.properties) == [["plan": .string("pro")], ["plan": .null]])
    }

    @Test("OqtoValue literals map to properties") func oqtoValueLiteralsMapToProperties() {
        let values: [String: OqtoValue] = ["s": "a", "i": 3, "d": 1.5, "b": true]
        #expect(values.properties == ["s": .string("a"), "i": .int(3), "d": .double(1.5), "b": .bool(true)])
    }
}

struct ConsentTests {
    @Test("sends the answer and keeps it until the server has it") func sendsTheAnswerAndKeepsItUntilTheServerHasIt() async throws {
        let prefs = MockPreferences()
        let store = MockStore()
        let failing = MockTransport([.init(status: 503, body: "")])
        let core = makeCore(failing, store: store, preferences: prefs)
        await core.configure(testConfig)
        await core.setMarketingConsent(true)
        let request = try #require(requests(failing, to: "/v1/consent").first)
        #expect(try jsonBody(request)["marketing"] as? String == "granted")
        #expect(prefs.value(String.self, for: Core.Key.pendingConsent) == "granted")

        let online = MockTransport()
        let relaunched = makeCore(online, store: store, preferences: prefs)
        await relaunched.configure(testConfig)
        #expect(requests(online, to: "/v1/consent").count == 1)
        #expect(prefs.value(String.self, for: Core.Key.pendingConsent) == nil)
    }

    @Test("waits for start before sending") func waitsForStartBeforeSending() async {
        let transport = MockTransport()
        let core = makeCore(transport)
        await core.setMarketingConsent(false)
        #expect(transport.requests.isEmpty)
        await core.configure(testConfig)
        #expect(requests(transport, to: "/v1/consent").count == 1)
    }
}

@MainActor
@Suite(.serialized)
struct NotificationRouteTests {
    @Test("a route that arrives before the handler is delivered once") func aRouteThatArrivesBeforeTheHandlerIsDeliveredOnce() {
        Oqto.deliverRoute("/meals/today")  // cold start: the tap launched the app
        var routes: [String] = []
        Oqto.onNotificationOpen { routes.append($0) }
        #expect(routes == ["/meals/today"])
        Oqto.onNotificationOpen { routes.append($0) }  // not delivered twice
        Oqto.deliverRoute("/stats")
        #expect(routes == ["/meals/today", "/stats"])
    }
}
