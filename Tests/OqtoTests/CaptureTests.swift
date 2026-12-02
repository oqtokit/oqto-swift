import Foundation
import Testing
import UserNotifications
import os
@testable import Oqto

// MARK: - Notification opens

struct NotificationOpenTests {
    @Test("reads oqto's id and route", arguments: [
        (UNNotificationDefaultActionIdentifier, "open"),
        (UNNotificationDismissActionIdentifier, "dismiss"),
        ("snooze", "snooze"),
    ])
    func readsOqtosIdAndRoute(identifier: String, action: String) {
        let userInfo: [AnyHashable: Any] = ["aps": ["alert": "x"], "oqto": ["id": "n1", "route": "/meals/today"]]
        #expect(NotificationOpen.parse(userInfo: userInfo, actionIdentifier: identifier)
                == NotificationOpen(notificationID: "n1", action: action, route: "/meals/today"))
    }

    @Test("ignores notifications that aren't oqto's") func ignoresNotificationsThatArentOqtos() {
        let cases: [[AnyHashable: Any]] = [
            ["aps": ["alert": "x"]],
            ["oqto": ["route": "/meals"]],              // a route without an id
            ["oqto": ["id": ""]],
            ["oqto": "n1"],
            ["oqto": ["id": String(repeating: "x", count: 65)]],
        ]
        for userInfo in cases {
            #expect(NotificationOpen.parse(userInfo: userInfo, actionIdentifier: UNNotificationDefaultActionIdentifier) == nil)
        }
        #expect(NotificationOpen.parse(userInfo: ["oqto": ["id": "n1", "route": ""]], actionIdentifier: "x")?.route == nil)
    }
}

final class NotificationDelegateWithHandler: NSObject {
    let calls = Counter()
    @objc dynamic func userNotificationCenter(_ center: AnyObject, didReceiveNotificationResponse response: AnyObject,
                                              withCompletionHandler completion: @escaping () -> Void) {
        calls.increment()
        completion()
    }
}

final class NotificationDelegateWithoutHandler: NSObject {}

@MainActor
@Suite(.serialized)
struct NotificationDelegateHookTests {
    private typealias DidReceive = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, @convention(block) () -> Void) -> Void

    /// Calls the delegate method through the runtime, the way UserNotifications does.
    private func deliver(to delegate: AnyObject, response: AnyObject, completion: @escaping @convention(block) () -> Void) {
        let selector = NotificationDelegateHook.didReceiveSelector
        let imp = class_getMethodImplementation(type(of: delegate), selector)!
        unsafeBitCast(imp, to: DidReceive.self)(delegate, selector, NSObject(), response, completion)
    }

    @Test("the app's handler runs first, then oqto's") func theAppsHandlerRunsFirstThenOqtos() {
        let delegate = NotificationDelegateWithHandler()
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let appCalls = delegate.calls
        NotificationDelegateHook.handler = { _ in seen.withLock { $0.append(appCalls.count == 1 ? "oqto after app" : "oqto before app") } }
        #expect(NotificationDelegateHook.hook(delegate) != nil)
        #expect(NotificationDelegateHook.hook(delegate) == nil)  // once per class

        let completions = Counter()
        deliver(to: delegate, response: NSObject()) { completions.increment() }

        #expect(delegate.calls.count == 1)
        #expect(completions.count == 1)  // the app's handler completed it; oqto didn't add a second call
        #expect(seen.withLock { $0 } == ["oqto after app"])
    }

    @Test("adds a handler that completes when the app has none") func addsAHandlerThatCompletesWhenTheAppHasNone() {
        let delegate = NotificationDelegateWithoutHandler()
        let opens = Counter()
        NotificationDelegateHook.handler = { _ in opens.increment() }
        NotificationDelegateHook.hook(delegate)

        let completions = Counter()
        deliver(to: delegate, response: NSObject()) { completions.increment() }

        #expect(completions.count == 1)
        #expect(opens.count == 1)
    }
}

// MARK: - Taps

struct TapCaptureTests {
    @Test("uses the accessibility label, then the title") func usesTheAccessibilityLabelThenTheTitle() {
        #expect(TapCapture.describe(ControlInfo(element: .button, accessibilityLabel: "Log meal", title: "＋")) == .init(element: "button", label: "Log meal"))
        #expect(TapCapture.describe(ControlInfo(element: .button, accessibilityLabel: "  ", title: "Save")) == .init(element: "button", label: "Save"))
        #expect(TapCapture.describe(ControlInfo(element: .switch)) == .init(element: "switch", label: nil))
        #expect(TapCapture.describe(ControlInfo(element: .control)) == nil)  // e.g. UIKit's tab bar buttons
    }

    @Test("never records text input or content-like labels") func neverRecordsTextInputOrContentLikeLabels() {
        #expect(TapCapture.describe(ControlInfo(element: .control, accessibilityLabel: "Email", isTextInput: true)) == nil)
        #expect(TapCapture.describe(ControlInfo(element: .button, title: "ana@example.com"))?.label == nil)
        #expect(TapCapture.describe(ControlInfo(element: .button, title: String(repeating: "x", count: 65)))?.label == nil)
    }
}

// MARK: - Purchases

private func purchase(_ id: String, original: String? = nil, type: String = "auto_renewable", at date: Date,
                      revoked: Bool = false) -> PurchaseRecord {
    PurchaseRecord(transactionID: id, originalTransactionID: original ?? id, productID: "pro.monthly", productType: type,
                   purchaseDate: date, price: 4.99, currency: "EUR", quantity: 1, environment: "Sandbox",
                   offerType: nil, isRevoked: revoked)
}

struct PurchaseTrackerTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("ignores purchases from before the SDK's first scan") func ignoresPurchasesFromBeforeTheSDKsFirstScan() {
        var tracker = PurchaseTracker(preferences: MockPreferences())
        #expect(tracker.newPurchases(in: [purchase("1", at: t0 - 86_400)], now: t0).isEmpty)
    }

    @Test("reports each new purchase once, oldest first") func reportsEachNewPurchaseOnceOldestFirst() {
        let prefs = MockPreferences()
        var tracker = PurchaseTracker(preferences: prefs)
        _ = tracker.newPurchases(in: [], now: t0)
        let records = [purchase("3", at: t0 + 30), purchase("2", at: t0 + 20), purchase("2", at: t0 + 20)]
        #expect(tracker.newPurchases(in: records, now: t0 + 40).map(\.transactionID) == ["2", "3"])
        #expect(tracker.newPurchases(in: records, now: t0 + 50).isEmpty)

        var relaunched = PurchaseTracker(preferences: prefs)  // remembered across launches
        #expect(relaunched.newPurchases(in: records + [purchase("4", at: t0 + 60)], now: t0 + 70).map(\.transactionID) == ["4"])
    }

    @Test("skips refunded transactions") func skipsRefundedTransactions() {
        var tracker = PurchaseTracker(preferences: MockPreferences())
        _ = tracker.newPurchases(in: [], now: t0)
        #expect(tracker.newPurchases(in: [purchase("1", at: t0 + 1, revoked: true)], now: t0 + 2).isEmpty)
    }

    @Test("marks renewals and builds the event properties") func marksRenewalsAndBuildsTheEventProperties() {
        let renewal = purchase("9", original: "1", at: t0)
        #expect(renewal.isRenewal)
        #expect(!purchase("5", at: t0).isRenewal)
        #expect(!purchase("6", original: "1", type: "consumable", at: t0).isRenewal)
        #expect(renewal.properties == [
            "product_id": .string("pro.monthly"), "product_type": .string("auto_renewable"), "quantity": .int(1),
            "transaction_id": .string("9"), "original_transaction_id": .string("1"), "is_renewal": .bool(true),
            "price": .double(4.99), "currency": .string("EUR"), "environment": .string("Sandbox"),
        ])
    }
}

struct CoreCaptureTests {
    @Test("records purchases, opens and taps as events") func recordsPurchasesOpensAndTapsAsEvents() async {
        let clock = MockClock()
        let purchases = MockPurchases()
        let core = Core(env: makeEnvironment(clock: clock, purchases: purchases))
        await core.scanPurchases()                       // first scan: starting point
        purchases.set([purchase("7", at: clock.now + 5)])
        clock.advance(10)
        await core.scanPurchases()
        await core.scanPurchases()                       // nothing new
        await core.recordOpen(NotificationOpen(notificationID: "n1", action: "open", route: "/meals"))
        await core.recordTap(.init(element: "button", label: "Log meal"), screen: "Diary", ts: clock.now)

        let events = await core.pipeline.queued.map(\.event)
        #expect(events.map(\.name) == ["oqto_purchase", "oqto_notification_open", "oqto_tap"])
        #expect(events.map(\.kind) == [.purchase, .auto, .tap])
        #expect(events[0].ts == clock.now - 5)          // when it was bought, not when it was found
        #expect(events[1].properties == ["notification_id": .string("n1"), "action": .string("open"), "route": .string("/meals")])
        #expect(events[2].screen == "Diary")
        #expect(events[2].properties == ["element": .string("button"), "label": .string("Log meal")])
        #expect(await core.lastOpenedRoute == "/meals")
    }
}
