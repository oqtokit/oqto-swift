import ObjectiveC
import UIKit
import os

/// Automatic APNs token capture: adds oqto to the app delegate's
/// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` and
/// `application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
///
/// If the delegate implements a method, oqto's code runs **after** the app's own; if it doesn't,
/// oqto adds it. Public runtime functions only (`class_replaceMethod`), no private API.
/// Turn it off with `OqtoAutomaticTokenCapture = NO` in Info.plist.
@MainActor
enum AppDelegateHook {
    typealias TokenHandler = @Sendable (Data) -> Void
    typealias FailureHandler = @Sendable (NSError) -> Void

    nonisolated static let tokenSelector = NSSelectorFromString("application:didRegisterForRemoteNotificationsWithDeviceToken:")
    nonisolated static let failureSelector = NSSelectorFromString("application:didFailToRegisterForRemoteNotificationsWithError:")

    /// (class, selector) pairs already hooked, so a second `start` never wraps a method twice.
    private static var hooked: Set<String> = []
    private static let log = Logger(subsystem: "me.oqto.sdk", category: "token")

    // The C signatures of the two callbacks: (self, _cmd, application, argument).
    private typealias TokenIMP = @convention(c) (AnyObject, Selector, AnyObject, NSData) -> Void
    private typealias FailureIMP = @convention(c) (AnyObject, Selector, AnyObject, NSError) -> Void

    /// Hooks both callbacks for `delegate`, each in the class that really handles it. Idempotent.
    /// - Returns: the classes newly hooked (empty if everything was hooked already).
    @discardableResult
    static func install(on delegate: AnyObject, onToken: @escaping TokenHandler, onFailure: @escaping FailureHandler) -> [AnyClass] {
        var installed: [AnyClass] = []

        let tokenClass: AnyClass = type(of: handler(for: delegate, selector: tokenSelector))
        if claim(tokenClass, tokenSelector) {
            let original = class_getInstanceMethod(tokenClass, tokenSelector).map(method_getImplementation)
            let block: @convention(block) (AnyObject, AnyObject, NSData) -> Void = { object, app, token in
                if let original { unsafeBitCast(original, to: TokenIMP.self)(object, tokenSelector, app, token) }
                onToken(token as Data)
            }
            class_replaceMethod(tokenClass, tokenSelector, imp_implementationWithBlock(block), "v@:@@")
            installed.append(tokenClass)
            log.info("token capture installed on \(NSStringFromClass(tokenClass), privacy: .public)")
        }

        let failureClass: AnyClass = type(of: handler(for: delegate, selector: failureSelector))
        if claim(failureClass, failureSelector) {
            let original = class_getInstanceMethod(failureClass, failureSelector).map(method_getImplementation)
            let block: @convention(block) (AnyObject, AnyObject, NSError) -> Void = { object, app, error in
                if let original { unsafeBitCast(original, to: FailureIMP.self)(object, failureSelector, app, error) }
                onFailure(error)
            }
            class_replaceMethod(failureClass, failureSelector, imp_implementationWithBlock(block), "v@:@@")
            installed.append(failureClass)
        }
        return installed
    }

    private static func claim(_ cls: AnyClass, _ selector: Selector) -> Bool {
        hooked.insert("\(NSStringFromClass(cls)) \(NSStringFromSelector(selector))").inserted
    }

    /// SwiftUI's own app delegate forwards callbacks to the `@UIApplicationDelegateAdaptor` object
    /// instead of implementing them. Hook the object that implements `selector`, so the app's own
    /// handler keeps running; if nobody implements it, the delegate itself (oqto adds the method).
    static func handler(for delegate: AnyObject, selector: Selector) -> AnyObject {
        if class_getInstanceMethod(type(of: delegate), selector) != nil { return delegate }
        if let object = delegate as? NSObject,
           let target = object.forwardingTarget(for: selector) as AnyObject?,
           target !== delegate,
           class_getInstanceMethod(type(of: target), selector) != nil {
            return target
        }
        return delegate
    }
}
