import Foundation
import Testing
@testable import Oqto

/// A provisioning profile as it sits in an app: a signed container around an XML plist.
/// Assembled at run time; the "signature" bytes are filler.
private func fakeProfile(apsEnvironment: String?) -> Data {
    var entitlements = "<key>application-identifier</key><string>TEAM.com.example.app</string>"
    if let apsEnvironment { entitlements += "<key>aps-environment</key><string>\(apsEnvironment)</string>" }
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>Name</key><string>Dev</string><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
    """
    return Data([0x30, 0x82, 0x0A, 0x00]) + Data(plist.utf8) + Data([0xA0, 0x82, 0x01])
}

private func requests(_ transport: MockTransport, to path: String) -> [URLRequest] {
    transport.requests.filter { $0.url?.path == path }
}

struct CapabilityTests {
    @Test("detects the APNs environment") func detectsTheAPNsEnvironment() {
        #expect(APSEnvironment.detect(isSimulator: true, provisioningProfile: nil) == "development")
        #expect(APSEnvironment.detect(isSimulator: false, provisioningProfile: nil) == "production")  // App Store / TestFlight
        #expect(APSEnvironment.detect(isSimulator: false, provisioningProfile: fakeProfile(apsEnvironment: "development")) == "development")
        #expect(APSEnvironment.detect(isSimulator: false, provisioningProfile: fakeProfile(apsEnvironment: "production")) == "production")
        #expect(APSEnvironment.fromProfile(fakeProfile(apsEnvironment: nil)) == nil)
        #expect(APSEnvironment.fromProfile(Data("not a profile".utf8)) == nil)
    }

    @Test("only the missing-entitlement error means the capability is missing") func onlyTheMissingEntitlementErrorMeansTheCapabilityIsMissing() {
        #expect(PushCapability.from(registrationError: NSError(domain: NSCocoaErrorDomain, code: 3000)) == .missing)
        #expect(PushCapability.from(registrationError: NSError(domain: NSCocoaErrorDomain, code: 3010)) == nil)
        #expect(PushCapability.from(registrationError: NSError(domain: NSURLErrorDomain, code: 3000)) == nil)
    }
}

struct InstallReportTests {
    private func makeCore(_ transport: MockTransport, prefs: MockPreferences = MockPreferences()) -> Core {
        var env = makeEnvironment(transport: transport, preferences: prefs)
        env.apsEnvironment = { "development" }
        return Core(env: env)
    }

    @Test("reports the push setup once, and again when it changes") func reportsThePushSetupOnceAndAgainWhenItChanges() async throws {
        let transport = MockTransport()
        let core = makeCore(transport)
        await core.configure(testConfig)
        await core.setPermission(.notDetermined)
        await core.reportInstall()
        await core.reportInstall()
        #expect(requests(transport, to: "/v1/install").count == 1)
        let first = try jsonBody(#require(requests(transport, to: "/v1/install").first))
        #expect(first["permission"] as? String == "not_determined")
        #expect(first["push_capability"] as? String == "unknown")
        #expect(first["aps_environment"] as? String == "development")
        #expect(first["sdk_version"] as? String == Oqto.version)

        await core.setPermission(.authorized)
        await core.register(tokenHex: "aa")  // a token proves the capability
        await core.reportInstall()
        let second = try jsonBody(#require(requests(transport, to: "/v1/install").last))
        #expect(requests(transport, to: "/v1/install").count == 2)
        #expect(second["permission"] as? String == "authorized")
        #expect(second["push_capability"] as? String == "present")
    }

    @Test("reports a missing Push capability right away") func reportsAMissingPushCapabilityRightAway() async throws {
        let transport = MockTransport()
        let prefs = MockPreferences()
        let core = makeCore(transport, prefs: prefs)
        await core.configure(testConfig)
        await core.registrationFailed(NSError(domain: NSCocoaErrorDomain, code: 3000))
        let body = try jsonBody(#require(requests(transport, to: "/v1/install").last))
        #expect(body["push_capability"] as? String == "missing")
        #expect(await makeCore(MockTransport(), prefs: prefs).pushCapability == .missing, "remembered across launches")
    }

    @Test("sends a failed report again") func sendsAFailedReportAgain() async {
        let transport = MockTransport([.noNetwork])
        let core = makeCore(transport)
        await core.configure(testConfig)
        await core.reportInstall()
        await core.reportInstall()
        #expect(requests(transport, to: "/v1/install").count == 2)
    }
}

struct SnapshotTests {
    private let bundle = AppBundle(
        name: "Calorie Tracker", bundleID: "com.example.cal", version: "1.0", build: "7", developmentRegion: "en",
        minimumOS: "16.0", backgroundModes: ["remote-notification"], localizations: ["sr", "en"],
        strings: ["Log your lunch", "Daily goal", "Log your lunch", "  ", "two\nlines", String(repeating: "x", count: 201)]
    )

    private func makeCore(_ transport: MockTransport, prefs: MockPreferences = MockPreferences(), clock: MockClock = MockClock()) -> Core {
        var env = makeEnvironment(transport: transport, clock: clock, preferences: prefs)
        let bundle = self.bundle
        env.appBundle = { bundle }
        return Core(env: env)
    }

    @Test("cleans, sorts and caps what it sends") func cleansSortsAndCapsWhatItSends() {
        var learned = LearnedStructure()
        _ = learned.addScreen("Stats", from: "Diary")
        _ = learned.addScreen("Diary", from: nil)
        _ = learned.addLabel("Log meal")
        let snapshot = StructureSnapshot(bundle: bundle, learned: learned)
        #expect(snapshot.strings == ["Daily goal", "Log your lunch"])  // de-duplicated; blank, multi-line, too long dropped
        #expect(snapshot.localizations == ["en", "sr"])
        #expect(snapshot.screens == ["Diary", "Stats"])
        #expect(snapshot.edges == [["Diary", "Stats"]])
        #expect(snapshot.labels == ["Log meal"])

        let many = (0..<600).map { "s\($0)" }
        var big = bundle
        big.strings = many
        #expect(StructureSnapshot(bundle: big, learned: learned).strings.count == StructureSnapshot.maxStrings)
    }

    @Test("the hash depends on content, not order") func theHashDependsOnContentNotOrder() {
        var a = LearnedStructure(), b = LearnedStructure()
        _ = a.addScreen("Diary", from: nil); _ = a.addScreen("Stats", from: "Diary")
        _ = b.addScreen("Stats", from: "Diary"); _ = b.addScreen("Diary", from: nil)
        #expect(StructureSnapshot(bundle: bundle, learned: a).hash == StructureSnapshot(bundle: bundle, learned: b).hash)
        _ = b.addLabel("Save")
        #expect(StructureSnapshot(bundle: bundle, learned: a).hash != StructureSnapshot(bundle: bundle, learned: b).hash)
    }

    @Test("learns screens, labels and products and remembers them") func learnsScreensLabelsAndProductsAndRemembersThem() async {
        let prefs = MockPreferences()
        let core = makeCore(MockTransport(), prefs: prefs)
        await core.recordScreen(ScreenView(name: "Diary", source: .swiftui, previous: nil, previousMs: nil, ts: .now))
        await core.recordScreen(ScreenView(name: "MealDetail", source: .swiftui, previous: "Diary", previousMs: 10, ts: .now))
        await core.recordTap(.init(element: "button", label: "Log meal"), screen: "Diary", ts: .now)
        await core.recordTap(.init(element: "switch", label: nil), screen: "Diary", ts: .now)
        await core.recordPurchases([PurchaseRecord(transactionID: "1", originalTransactionID: "1", productID: "pro.monthly",
                                                   productType: "auto_renewable", purchaseDate: .now, price: nil, currency: nil,
                                                   quantity: 1, environment: nil, offerType: nil, isRevoked: false)])
        let relaunched = makeCore(MockTransport(), prefs: prefs)
        let learned = await relaunched.learned
        #expect(learned.screens == ["Diary", "MealDetail"])
        #expect(learned.edges == [.init(from: "Diary", to: "MealDetail")])
        #expect(learned.labels == ["Log meal"])
        #expect(learned.products == ["pro.monthly"])
    }

    @Test("sends when it changed, at most once a day") func sendsWhenItChangedAtMostOnceADay() async throws {
        let transport = MockTransport([.init(status: 200, body: #"{"stored":true}"#)])
        let prefs = MockPreferences()
        let clock = MockClock()
        let core = makeCore(transport, prefs: prefs, clock: clock)
        await core.configure(testConfig)

        await core.sendSnapshotIfNeeded()
        let body = try jsonBody(#require(requests(transport, to: "/v1/snapshot").first))
        let snapshot = try #require(body["snapshot"] as? [String: Any])
        #expect(Set(snapshot.keys) == ["bundle", "localizations", "strings", "screens", "edges", "labels", "products"])
        #expect((snapshot["bundle"] as? [String: Any])?["bundle_id"] as? String == "com.example.cal")

        await core.recordScreen(ScreenView(name: "Diary", source: .swiftui, previous: nil, previousMs: nil, ts: clock.now))
        await core.sendSnapshotIfNeeded()
        #expect(requests(transport, to: "/v1/snapshot").count == 1, "changed, but already sent today")

        clock.advance(24 * 3600)
        await core.sendSnapshotIfNeeded()
        #expect(requests(transport, to: "/v1/snapshot").count == 2, "a day later the change goes out")

        clock.advance(24 * 3600)
        await core.sendSnapshotIfNeeded()
        #expect(requests(transport, to: "/v1/snapshot").count == 2, "unchanged: nothing to send")
    }
}
