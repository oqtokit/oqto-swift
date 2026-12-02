import SwiftUI
import UIKit
import ObjectiveC

// Screen views: `.oqtoScreen("Name")` names SwiftUI screens; a hook on
// `UIViewController.viewDidAppear` names UIKit screens by class and gives un-annotated SwiftUI
// screens an anonymous structural path (`tab1/push2`, `sheet`) until the first modifier fires.

public extension View {
    /// Names this screen for oqto. Put it on each top-level screen (the root of a tab, a pushed
    /// destination, a sheet). Use a stable name that describes the screen, never user content:
    /// `"MealDetail"`, not the meal's name.
    func oqtoScreen(_ name: String) -> some View {
        modifier(OqtoScreenModifier(name: name))
    }
}

struct OqtoScreenModifier: ViewModifier {
    let name: String
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { Oqto.shared.screens.appeared(token, name: name) }
            .onDisappear { Oqto.shared.screens.disappeared(token) }
    }
}

struct ScreenView: Equatable, Sendable {
    enum Source: String, Sendable { case swiftui, uikit, structural }
    var name: String
    var source: Source
    var previous: String?
    /// Time on the previous screen while the app was in the foreground.
    var previousMs: Int?
    var ts: Date
}

/// Decides which screen is current and reports each change once.
///
/// SwiftUI screens are kept as a stack of visible modifiers: when the top one disappears and
/// nothing new appears in the same update (a sheet dismissed, a pop), the screen underneath is
/// current again. UIKit fires no `viewDidAppear` on the presenter in that case, so this is the
/// only way to see "back to Profile".
@MainActor
final class ScreenTracker {
    private struct Visible { let token: UUID; let name: String }

    private let now: @Sendable () -> Date
    /// Runs work after the current SwiftUI update; tests run it by hand.
    private let afterUpdate: @MainActor @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    private var visible: [Visible] = []
    private var revealScheduled = false
    private(set) var current: (name: String, source: ScreenView.Source, since: Date)?
    /// Set once any `.oqtoScreen` fired: anonymous SwiftUI events stop for this launch.
    private(set) var modifierSeen = false
    var sink: (@MainActor (ScreenView) -> Void)?

    nonisolated init(now: @escaping @Sendable () -> Date,
                     afterUpdate: @escaping @MainActor @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
                         DispatchQueue.main.async { work() }
                     }) {
        self.now = now
        self.afterUpdate = afterUpdate
    }

    func appeared(_ token: UUID, name: String) {
        modifierSeen = true
        visible.removeAll { $0.token == token }
        visible.append(Visible(token: token, name: name))
        show(name, source: .swiftui)
    }

    func disappeared(_ token: UUID) {
        guard let index = visible.firstIndex(where: { $0.token == token }) else { return }
        let wasTop = index == visible.count - 1
        visible.remove(at: index)
        guard wasTop, !revealScheduled else { return }
        revealScheduled = true
        afterUpdate { [self] in
            revealScheduled = false
            if let top = visible.last { show(top.name, source: .swiftui) }
        }
    }

    func uikitAppeared(_ name: String) { show(name, source: .uikit) }

    /// A UIKit screen went away (a modal dismissed over SwiftUI): unless something else appeared
    /// meanwhile, the topmost SwiftUI screen is current again.
    func uikitDisappeared(_ name: String) {
        guard let current, current.name == name, current.source == .uikit else { return }
        afterUpdate { [self] in
            guard let now = self.current, now.name == name, now.source == .uikit, let top = visible.last else { return }
            show(top.name, source: .swiftui)
        }
    }

    func structuralAppeared(_ path: String) {
        guard !modifierSeen else { return }
        show(path, source: .structural)
    }

    /// Time in the background doesn't count as time on the screen.
    func appWillEnterForeground() {
        current?.since = now()
    }

    private func show(_ name: String, source: ScreenView.Source) {
        if let current, current.name == name, current.source == source { return }
        let t = now()
        let view = ScreenView(
            name: name, source: source, previous: current?.name,
            previousMs: current.map { max(0, Int((t.timeIntervalSince($0.since) * 1000).rounded())) },
            ts: t
        )
        current = (name, source, t)
        sink?(view)
    }
}

// MARK: - UIKit

/// The facts about a view controller that decide what its `viewDidAppear` means. A plain value,
/// so the rules are unit-tested without UIKit (the first view controller in a hostless test
/// process costs UIKit's whole start-up, 10–40 s).
struct ControllerInfo: Equatable {
    enum Presentation: String { case sheet, cover }

    var typeName: String
    var isContainer = false
    var isSystemClass = false
    /// nil: no parent. Otherwise whether the parent is a navigation, tab, page or split controller.
    var parentIsContainer: Bool?
    /// SwiftUI's root host that only wraps a TabView or NavigationStack.
    var wrapsContainer = false
    var presentation: Presentation?
    /// 0-based index of the tab it (or its navigation controller) sits in.
    var tabIndex: Int?
    /// 0 for a navigation root, 1 for the first push.
    var navigationDepth: Int?
}

extension ControllerInfo {
    @MainActor
    init(_ vc: UIViewController) {
        let nav = vc.navigationController
        let top = nav ?? vc
        var presentation: Presentation?
        if top.parent == nil, let presenter = top.presentingViewController, presenter.presentedViewController === top {
            presentation = [.fullScreen, .overFullScreen].contains(top.modalPresentationStyle) ? .cover : .sheet
        }
        self.init(
            typeName: String(describing: type(of: vc)),
            isContainer: ScreenClassifier.isContainer(vc),
            isSystemClass: ScreenClassifier.isSystemClass(type(of: vc)),
            parentIsContainer: vc.parent.map(ScreenClassifier.isContainer),
            wrapsContainer: Self.hasContainer(below: vc, depth: 3),
            presentation: presentation,
            tabIndex: Self.tabIndex(of: top),
            navigationDepth: nav?.viewControllers.firstIndex(of: vc)
        )
    }
}

extension ControllerInfo {
    /// The tab this controller sits in. SwiftUI's TabView (iOS 26) puts wrapper controllers
    /// between the tab bar controller and each tab's content, so walk up all the parents.
    @MainActor
    static func tabIndex(of vc: UIViewController) -> Int? {
        var node = vc
        while let parent = node.parent {
            if let tabs = parent as? UITabBarController { return tabs.viewControllers?.firstIndex(of: node) }
            node = parent
        }
        return nil
    }

    /// Whether a container sits a few levels down: SwiftUI's root host wraps its TabView that way.
    @MainActor
    static func hasContainer(below vc: UIViewController, depth: Int) -> Bool {
        guard depth > 0 else { return false }
        return vc.children.contains { ScreenClassifier.isContainer($0) || hasContainer(below: $0, depth: depth - 1) }
    }
}

/// What a `viewDidAppear` means for screen tracking.
enum ScreenClassifier {
    enum Kind: Equatable {
        case named(String)
        case structural(String)
        case skip
    }

    static func classify(_ info: ControllerInfo) -> Kind {
        if info.isContainer { return .skip }
        if info.typeName.contains("HostingController") {
            if info.wrapsContainer { return .skip }
            if info.parentIsContainer == false { return .skip }
            return .structural(path(info))
        }
        if info.isSystemClass { return .skip }                 // alerts, keyboards, remote view controllers
        if info.parentIsContainer == false { return .skip }    // a child embedded in a screen
        return .named(displayName(info.typeName))
    }

    @MainActor
    static func isContainer(_ vc: UIViewController) -> Bool {
        vc is UINavigationController || vc is UITabBarController || vc is UIPageViewController || vc is UISplitViewController
    }

    /// `LegacyViewController` → `Legacy`. Never reads `title`, which is often user content.
    static func displayName(_ typeName: String) -> String {
        guard let suffix = ["ViewController", "Controller"].first(where: typeName.hasSuffix),
              typeName.count > suffix.count
        else { return typeName }
        return String(typeName.dropLast(suffix.count))
    }

    /// Position, not content: presentation, tab (1-based) and navigation depth, e.g. `tab2/push1`.
    static func path(_ info: ControllerInfo) -> String {
        var parts: [String] = []
        if let p = info.presentation { parts.append(p.rawValue) }
        if let tab = info.tabIndex { parts.append("tab\(tab + 1)") }
        if let depth = info.navigationDepth, depth > 0 { parts.append("push\(depth)") }
        return parts.isEmpty ? "root" : parts.joined(separator: "/")
    }

    static func isSystemClass(_ cls: AnyClass) -> Bool {
        let path = Bundle(for: cls).bundlePath
        return path.contains("/System/Library/") || path.contains("/usr/lib/")  // also under the Simulator's runtime root
    }
}

/// Hooks `UIViewController.viewDidAppear(_:)` and `viewDidDisappear(_:)` once. Subclasses call
/// `super`, so every screen passes through; the original implementation always runs first.
@MainActor
enum ViewControllerHook {
    typealias Handler = @MainActor (UIViewController, _ appeared: Bool) -> Void
    private static var handler: Handler?

    static func install(_ handler: @escaping Handler) {
        guard self.handler == nil else { return }
        self.handler = handler
        hook(#selector(UIViewController.viewDidAppear(_:)), appeared: true)
        hook(#selector(UIViewController.viewDidDisappear(_:)), appeared: false)
    }

    private static func hook(_ selector: Selector, appeared: Bool) {
        guard let method = class_getInstanceMethod(UIViewController.self, selector) else { return }
        typealias Original = @convention(c) (UIViewController, Selector, Bool) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (UIViewController, Bool) -> Void = { vc, animated in
            original(vc, selector, animated)
            MainActor.assumeIsolated { ViewControllerHook.handler?(vc, appeared) }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
