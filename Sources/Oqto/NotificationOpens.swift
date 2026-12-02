import ObjectiveC
import UIKit
import UserNotifications
import os

/// An opened oqto notification: the payload's `oqto` object (`{"id", "route"?}`, set by the
/// oqto server) and what the person did with it.
struct NotificationOpen: Equatable, Sendable {
    var notificationID: String
    var action: String
    var route: String?

    /// nil for notifications that didn't come from oqto (no `oqto.id`).
    static func parse(userInfo: [AnyHashable: Any], actionIdentifier: String) -> NotificationOpen? {
        guard let meta = userInfo["oqto"] as? [String: Any],
              let id = meta["id"] as? String, !id.isEmpty, id.count <= 64
        else { return nil }
        let action: String
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier: action = "open"
        case UNNotificationDismissActionIdentifier: action = "dismiss"
        default: action = String(actionIdentifier.prefix(EventLimits.maxNameLength))
        }
        let route = (meta["route"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return NotificationOpen(notificationID: id, action: action, route: route)
    }
}

/// Captures notification opens through the app's `UNUserNotificationCenter` delegate.
///
/// Whenever the app sets a delegate, oqto adds itself to that class's
/// `userNotificationCenter(_:didReceive:withCompletionHandler:)`: the app's handler runs first,
/// and if the class has none, oqto adds one that calls the completion handler. If the app sets
/// no delegate by the end of launch, oqto sets its own, which also shows banners while the app
/// is open. Turn it off with `OqtoNotificationOpenCapture = NO` in Info.plist.
@MainActor
enum NotificationDelegateHook {
    typealias Handler = @MainActor (_ response: AnyObject) -> Void

    nonisolated static let didReceiveSelector = NSSelectorFromString("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:")
    private nonisolated static let setDelegateSelector = NSSelectorFromString("setDelegate:")

    static var handler: Handler?  // internal: tests set it directly
    private static var hooked: Set<ObjectIdentifier> = []
    private static let log = Logger(subsystem: "me.oqto.sdk", category: "opens")

    // (self, _cmd, center, response, completionHandler)
    private typealias DidReceiveIMP = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, AnyObject) -> Void
    private typealias SetDelegateIMP = @convention(c) (AnyObject, Selector, AnyObject?) -> Void

    /// Hooks the current delegate, every delegate the app sets later, and installs oqto's own
    /// delegate after launch if there is none. Idempotent.
    static func install(_ handler: @escaping Handler) {
        guard self.handler == nil else { return }
        self.handler = handler
        hookSetDelegate()
        if let current = UNUserNotificationCenter.current().delegate {
            hook(current)
        }
        // After didFinishLaunching the app has had its chance to set a delegate. Started later
        // than that (the app is already active), decide now.
        if UIApplication.shared.applicationState == .active {
            installOwnDelegateIfNeeded()
        } else {
            TokenCaptureWaiter.shared.waitForDelegate { installOwnDelegateIfNeeded() }
        }
    }

    private static func installOwnDelegateIfNeeded() {
        guard UNUserNotificationCenter.current().delegate == nil else { return }
        UNUserNotificationCenter.current().delegate = OqtoNotificationDelegate.shared
        log.info("no notification delegate set by the app; oqto's shows banners while the app is open")
    }

    /// Adds oqto to `delegate`'s class. Returns the class hooked, or nil if it already was.
    @discardableResult
    static func hook(_ delegate: AnyObject) -> AnyClass? {
        let cls: AnyClass = type(of: delegate)
        guard hooked.insert(ObjectIdentifier(cls)).inserted else { return nil }
        let selector = didReceiveSelector
        let original = class_getInstanceMethod(cls, selector).map(method_getImplementation)
        let block: @convention(block) (AnyObject, AnyObject, AnyObject, AnyObject) -> Void = { object, center, response, completion in
            if let original {
                unsafeBitCast(original, to: DidReceiveIMP.self)(object, selector, center, response, completion)
            } else {
                // Nobody else will: iOS waits for this call.
                typealias Completion = @convention(block) () -> Void
                unsafeBitCast(completion, to: Completion.self)()
            }
            MainActor.assumeIsolated { NotificationDelegateHook.handler?(response) }
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(block), "v@:@@@?")
        log.info("notification opens captured on \(NSStringFromClass(cls), privacy: .public)")
        return cls
    }

    /// Hooks whatever delegate the app assigns, whenever it does.
    private static func hookSetDelegate() {
        let cls: AnyClass = UNUserNotificationCenter.self
        let selector = setDelegateSelector
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: SetDelegateIMP.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { center, delegate in
            if let delegate {
                if Thread.isMainThread {
                    MainActor.assumeIsolated { _ = NotificationDelegateHook.hook(delegate) }
                } else {
                    // Rare (UIKit expects the main thread). Hooking touches shared state, so hop there.
                    let box = UncheckedBox(delegate)
                    DispatchQueue.main.async { _ = NotificationDelegateHook.hook(box.value) }
                }
            }
            original(center, selector, delegate)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

/// Carries an Objective-C object to the main thread; the delegate is only touched there.
private struct UncheckedBox: @unchecked Sendable {
    let value: AnyObject
    init(_ value: AnyObject) { self.value = value }
}

/// oqto's delegate for apps that set none: shows notifications while the app is open (iOS hides
/// them otherwise) and lets the hook record opens.
final class OqtoNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = OqtoNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()  // the hook added to this class records the open
    }
}
