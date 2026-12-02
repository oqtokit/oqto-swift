import Foundation
import Testing
import UIKit
@testable import Oqto

/// A tracker whose clock and "after this SwiftUI update" step the test drives.
@MainActor
private final class Deferred {
    var work: [@MainActor @Sendable () -> Void] = []
}

@MainActor
private final class TrackerHarness {
    let clock = MockClock()
    private let deferred = Deferred()
    private(set) var views: [ScreenView] = []
    let tracker: ScreenTracker

    init() {
        let clock = self.clock
        let deferred = self.deferred
        tracker = ScreenTracker(now: { clock.now }, afterUpdate: { work in deferred.work.append(work) })
        tracker.sink = { [unowned self] in views.append($0) }
    }

    /// Ends the current SwiftUI update.
    func settle() {
        let work = deferred.work
        deferred.work = []
        work.forEach { $0() }
    }

    var names: [String] { views.map(\.name) }
}

@MainActor
struct ScreenTrackerTests {
    @Test("records each named screen with the previous one") func recordsEachNamedScreenWithThePreviousOne() {
        let h = TrackerHarness()
        let diary = UUID(), detail = UUID()
        h.tracker.appeared(diary, name: "Diary")
        h.clock.advance(4)
        h.tracker.appeared(detail, name: "MealDetail")
        #expect(h.views == [
            ScreenView(name: "Diary", source: .swiftui, previous: nil, previousMs: nil, ts: h.clock.now - 4),
            ScreenView(name: "MealDetail", source: .swiftui, previous: "Diary", previousMs: 4000, ts: h.clock.now),
        ])
    }

    @Test("a pop returns to the screen underneath") func aPopReturnsToTheScreenUnderneath() {
        let h = TrackerHarness()
        let diary = UUID(), detail = UUID()
        h.tracker.appeared(diary, name: "Diary")
        h.tracker.appeared(detail, name: "MealDetail")
        h.tracker.disappeared(detail)
        h.settle()
        #expect(h.names == ["Diary", "MealDetail", "Diary"])
    }

    @Test("dismissing a sheet returns to the presenter") func dismissingASheetReturnsToThePresenter() {
        let h = TrackerHarness()
        let profile = UUID(), settings = UUID()
        h.tracker.appeared(profile, name: "Profile")
        h.tracker.appeared(settings, name: "Settings")   // a sheet: Profile never disappears
        h.tracker.disappeared(settings)
        h.settle()
        #expect(h.names == ["Profile", "Settings", "Profile"])
    }

    @Test("a tab switch is one view, in either callback order") func aTabSwitchIsOneViewInEitherCallbackOrder() {
        for disappearFirst in [true, false] {
            let h = TrackerHarness()
            let diary = UUID(), stats = UUID()
            h.tracker.appeared(diary, name: "Diary")
            if disappearFirst {
                h.tracker.disappeared(diary)
                h.tracker.appeared(stats, name: "Stats")
            } else {
                h.tracker.appeared(stats, name: "Stats")
                h.tracker.disappeared(diary)
            }
            h.settle()
            #expect(h.names == ["Diary", "Stats"])
        }
    }

    @Test("the same screen twice in a row is one view") func theSameScreenTwiceInARowIsOneView() {
        let h = TrackerHarness()
        h.tracker.appeared(UUID(), name: "Diary")
        h.tracker.appeared(UUID(), name: "Diary")  // re-created by a state change
        #expect(h.names == ["Diary"])
    }

    @Test("anonymous SwiftUI paths stop once a modifier fires") func anonymousSwiftUIPathsStopOnceAModifierFires() {
        let h = TrackerHarness()
        h.tracker.structuralAppeared("tab1")
        h.tracker.uikitAppeared("Legacy")
        h.tracker.appeared(UUID(), name: "Diary")
        h.tracker.structuralAppeared("tab1/push1")   // ignored now
        h.tracker.uikitAppeared("Legacy")            // UIKit keeps working
        #expect(h.views.map { "\($0.source.rawValue):\($0.name)" } == ["structural:tab1", "uikit:Legacy", "swiftui:Diary", "uikit:Legacy"])
    }

    @Test("dismissing a UIKit modal returns to the SwiftUI screen") func dismissingAUIKitModalReturnsToTheSwiftUIScreen() {
        let h = TrackerHarness()
        h.tracker.appeared(UUID(), name: "Stats")
        h.tracker.uikitAppeared("Legacy")
        h.tracker.uikitDisappeared("Legacy")
        h.settle()
        #expect(h.names == ["Stats", "Legacy", "Stats"])
    }

    @Test("a UIKit push over a UIKit screen doesn't jump back to SwiftUI") func aUIKitPushOverAUIKitScreenDoesntJumpBackToSwiftUI() {
        let h = TrackerHarness()
        h.tracker.appeared(UUID(), name: "Stats")
        h.tracker.uikitAppeared("Legacy")
        h.tracker.uikitDisappeared("Legacy")
        h.tracker.uikitAppeared("LegacyDetail")
        h.settle()
        #expect(h.names == ["Stats", "Legacy", "LegacyDetail"])
    }

    @Test("background time doesn't count as time on screen") func backgroundTimeDoesntCountAsTimeOnScreen() {
        let h = TrackerHarness()
        h.tracker.appeared(UUID(), name: "Diary")
        h.clock.advance(3)
        // In the background for an hour.
        h.clock.advance(3600)
        h.tracker.appWillEnterForeground()
        h.clock.advance(2)
        h.tracker.appeared(UUID(), name: "Stats")
        #expect(h.views.last?.previousMs == 2000)
    }
}

struct ScreenClassifierTests {
    @Test("names app view controllers by class", arguments: [
        ("LegacyViewController", "Legacy"), ("ProfileController", "Profile"), ("Settings", "Settings"),
        ("ViewController", "ViewController"),
    ])
    func namesAppViewControllersByClass(typeName: String, name: String) {
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: typeName)) == .named(name))
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: typeName, parentIsContainer: true, navigationDepth: 2)) == .named(name))
    }

    @Test("skips containers, system classes and embedded children") func skipsContainersSystemClassesAndEmbeddedChildren() {
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: "UINavigationController", isContainer: true, isSystemClass: true)) == .skip)
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: "UIAlertController", isSystemClass: true)) == .skip)
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: "ChildPanel", parentIsContainer: false)) == .skip)
    }

    @Test("gives SwiftUI hosts a structural path", arguments: [
        (ControllerInfo(typeName: "UIHostingController<AnyView>"), "root"),
        (ControllerInfo(typeName: "NavigationStackHostingController<AnyView>", parentIsContainer: true, tabIndex: 1, navigationDepth: 0), "tab2"),
        (ControllerInfo(typeName: "NavigationStackHostingController<AnyView>", parentIsContainer: true, tabIndex: 1, navigationDepth: 1), "tab2/push1"),
        (ControllerInfo(typeName: "PresentationHostingController<AnyView>", presentation: .sheet), "sheet"),
        (ControllerInfo(typeName: "NavigationStackHostingController<AnyView>", parentIsContainer: true, presentation: .cover, navigationDepth: 2), "cover/push2"),
    ])
    func givesSwiftUIHostsAStructuralPath(info: ControllerInfo, path: String) {
        #expect(ScreenClassifier.classify(info) == .structural(path))
    }

    @Test("skips SwiftUI hosts that wrap a container or are embedded") func skipsSwiftUIHostsThatWrapAContainerOrAreEmbedded() {
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: "UIHostingController<AnyView>", wrapsContainer: true)) == .skip)
        #expect(ScreenClassifier.classify(ControllerInfo(typeName: "UIHostingController<AnyView>", parentIsContainer: false)) == .skip)
    }

    @Test("tells system classes from app classes") func tellsSystemClassesFromAppClasses() {
        #expect(ScreenClassifier.isSystemClass(UIViewController.self))  // a class, not an instance: UIKit stays cold
        #expect(!ScreenClassifier.isSystemClass(MockStore.self))
    }
}
