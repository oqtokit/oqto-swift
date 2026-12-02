import Foundation
import Testing
@testable import Oqto

struct SessionTrackerTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("first launch records first open and a session start") func firstLaunchRecordsFirstOpenAndASessionStart() {
        var tracker = SessionTracker(preferences: MockPreferences())
        let records = tracker.launched(appVersion: "1.0", now: t0, inForeground: true)
        #expect(records.map(\.name) == ["oqto_session_start", "oqto_first_open"])
        #expect(records[0].properties == ["cold_start": .bool(true)])
        #expect(tracker.sessionID != nil)
    }

    @Test("an update records the previous version") func anUpdateRecordsThePreviousVersion() {
        let prefs = MockPreferences()
        var first = SessionTracker(preferences: prefs)
        _ = first.launched(appVersion: "1.0", now: t0, inForeground: true)
        var second = SessionTracker(preferences: prefs)
        let records = second.launched(appVersion: "1.1", now: t0 + 3600, inForeground: true)
        #expect(records.contains(.init(name: "oqto_app_updated", properties: ["previous_version": .string("1.0")])))
        var third = SessionTracker(preferences: prefs)
        #expect(!third.launched(appVersion: "1.1", now: t0 + 7200, inForeground: true).map(\.name).contains("oqto_app_updated"))
    }

    @Test("a background launch waits for the first foreground") func aBackgroundLaunchWaitsForTheFirstForeground() {
        // Also how a SwiftUI app launches: still in the background state when App.init calls start.
        var tracker = SessionTracker(preferences: MockPreferences())
        #expect(tracker.launched(appVersion: "1.0", now: t0, inForeground: false).isEmpty)
        #expect(tracker.sessionID == nil)
        let first = tracker.enteredForeground(now: t0 + 5)
        #expect(first.map(\.name) == ["oqto_session_start", "oqto_first_open"])
        #expect(first[0].properties == ["cold_start": .bool(true)])
        _ = tracker.enteredBackground(now: t0 + 10)
        #expect(tracker.enteredForeground(now: t0 + 20).map(\.name) == ["oqto_app_foreground"])
    }

    @Test("background reports foreground time") func backgroundReportsForegroundTime() {
        var tracker = SessionTracker(preferences: MockPreferences())
        _ = tracker.launched(appVersion: "1.0", now: t0, inForeground: true)
        #expect(tracker.enteredBackground(now: t0 + 12.3456) == [.init(name: "oqto_app_background", properties: ["foreground_ms": .int(12_346)])])
        #expect(tracker.enteredBackground(now: t0 + 20).isEmpty)  // not in the foreground: nothing to report
    }

    static let awayCases: [(TimeInterval, Bool)] = [(1740, false), (1800, false), (1801, true)]

    @Test("the session continues within 30 minutes and restarts after", arguments: awayCases)
    func theSessionContinuesWithin30MinutesAndRestartsAfter(away: TimeInterval, newSession: Bool) {
        var tracker = SessionTracker(preferences: MockPreferences())
        _ = tracker.launched(appVersion: "1.0", now: t0, inForeground: true)
        let first = tracker.sessionID
        _ = tracker.enteredBackground(now: t0 + 60)
        let records = tracker.enteredForeground(now: t0 + 60 + away)
        #expect(records.map(\.name).contains("oqto_session_start") == newSession)
        #expect((tracker.sessionID != first) == newSession)
        #expect(records.last?.name == "oqto_app_foreground")
    }

    @Test("a quick relaunch continues the session") func aQuickRelaunchContinuesTheSession() {
        let prefs = MockPreferences()
        var before = SessionTracker(preferences: prefs)
        _ = before.launched(appVersion: "1.0", now: t0, inForeground: true)
        _ = before.enteredBackground(now: t0 + 60)

        var relaunched = SessionTracker(preferences: prefs)
        #expect(relaunched.launched(appVersion: "1.0", now: t0 + 120, inForeground: true).isEmpty)
        #expect(relaunched.sessionID == before.sessionID)

        var muchLater = SessionTracker(preferences: prefs)
        #expect(muchLater.launched(appVersion: "1.0", now: t0 + 86_400, inForeground: true).map(\.name) == ["oqto_session_start"])
    }

    @Test("a foreground before start still records first open") func aForegroundBeforeStartStillRecordsFirstOpen() {
        var tracker = SessionTracker(preferences: MockPreferences())
        #expect(tracker.enteredForeground(now: t0).map(\.name) == ["oqto_session_start"])
        #expect(tracker.launched(appVersion: "1.0", now: t0 + 1, inForeground: true).map(\.name) == ["oqto_first_open"])
    }

    @Test("a restart ends the old session with its foreground time") func aRestartEndsTheOldSessionWithItsForegroundTime() {
        var tracker = SessionTracker(preferences: MockPreferences())
        _ = tracker.launched(appVersion: "1.0", now: t0, inForeground: true)
        let first = tracker.sessionID
        let records = tracker.restart(now: t0 + 35)
        #expect(records == [
            .init(name: "oqto_session_end", properties: ["foreground_ms": .int(35_000), "reason": .string("reset")]),
            .init(name: "oqto_session_start", properties: ["cold_start": .bool(false)]),
        ])
        #expect(tracker.sessionID != first)
        #expect(tracker.enteredBackground(now: t0 + 40).first?.properties["foreground_ms"] == .int(5000))
    }

    @Test("a second foreground call is ignored") func aSecondForegroundCallIsIgnored() {
        var tracker = SessionTracker(preferences: MockPreferences())
        _ = tracker.launched(appVersion: "1.0", now: t0, inForeground: true)
        #expect(tracker.enteredForeground(now: t0 + 1).isEmpty)
    }
}

struct CoreLifecycleTests {
    @Test("lifecycle events are stamped with the session") func lifecycleEventsAreStampedWithTheSession() async {
        let store = MemoryEventStore()
        let clock = MockClock()
        let core = Core(env: makeEnvironment(events: store, clock: clock))
        await core.appLaunched(inForeground: true)
        clock.advance(5)
        await core.recordScreen(ScreenView(name: "Diary", source: .swiftui, previous: nil, previousMs: nil, ts: clock.now))
        clock.advance(5)
        await core.appDidEnterBackground()

        let events = await core.pipeline.queued.map(\.event)
        #expect(events.map(\.name) == ["oqto_session_start", "oqto_first_open", "oqto_screen_view", "oqto_app_background"])
        let session = await core.sessions.sessionID
        #expect(session != nil)
        #expect(events.allSatisfy { $0.sessionID == session })
        #expect(events[2].kind == .screen)
        #expect(events[2].screen == "Diary")
        #expect(events[2].properties == ["source": .string("swiftui")])
        #expect(events[3].properties["foreground_ms"] == .int(10_000))
    }
}
