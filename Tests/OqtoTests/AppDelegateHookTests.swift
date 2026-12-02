import Foundation
import Testing
import os
@testable import Oqto

// Stand-ins for app delegates. `@objc dynamic` makes calls go through the Objective-C runtime,
// the way UIKit calls the real delegate, so the hook is exercised for real.
final class DelegateWithHandler: NSObject {
    let calls = Counter()
    @objc dynamic func application(_ application: AnyObject, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        calls.increment()
    }
}

final class DelegateWithoutHandler: NSObject {}

/// Like SwiftUI's app delegate: implements nothing itself, forwards to the adaptor object.
final class ForwardingDelegate: NSObject {
    let adaptor = AdaptorDelegate()
    override func forwardingTarget(for selector: Selector!) -> Any? { adaptor }
}
final class AdaptorDelegate: NSObject {
    let calls = Counter()
    @objc dynamic func application(_ application: AnyObject, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        calls.increment()
    }
}

/// An adaptor with only the failure handler (the demo app's shape after 0.2).
final class ForwardingToFailureOnly: NSObject {
    let adaptor = FailureOnlyAdaptor()
    override func forwardingTarget(for selector: Selector!) -> Any? {
        adaptor.responds(to: selector) ? adaptor : nil
    }
}
final class FailureOnlyAdaptor: NSObject {
    let failures = Counter()
    @objc dynamic func application(_ application: AnyObject, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        failures.increment()
    }
}

private typealias TokenIMP = @convention(c) (AnyObject, Selector, AnyObject, NSData) -> Void

/// Calls the delegate the way UIKit does: objc_msgSend with the selector.
private func deliver(_ token: Data, to object: NSObject) {
    let imp = object.method(for: AppDelegateHook.tokenSelector)!
    unsafeBitCast(imp, to: TokenIMP.self)(object, AppDelegateHook.tokenSelector, NSObject(), token as NSData)
}

@MainActor
@Suite(.serialized)
struct AppDelegateHookTests {
    final class Received: Sendable {
        private let tokens = OSAllocatedUnfairLock(initialState: [Data]())
        func add(_ token: Data) { tokens.withLock { $0.append(token) } }
        var all: [Data] { tokens.withLock { $0 } }
    }

    @Test("runs the app's own handler first, then oqto's") func runsTheAppSOwnHandlerFirstThenOqtoS() {
        let delegate = DelegateWithHandler()
        let received = Received()
        AppDelegateHook.install(on: delegate, onToken: received.add, onFailure: { _ in })

        delegate.application(NSObject(), didRegisterForRemoteNotificationsWithDeviceToken: Data([7]))

        #expect(delegate.calls.count == 1)
        #expect(received.all == [Data([7])])
    }

    @Test("adds the handler when the delegate has none") func addsTheHandlerWhenTheDelegateHasNone() {
        let delegate = DelegateWithoutHandler()
        #expect(!delegate.responds(to: AppDelegateHook.tokenSelector))
        let received = Received()
        AppDelegateHook.install(on: delegate, onToken: received.add, onFailure: { _ in })

        #expect(delegate.responds(to: AppDelegateHook.tokenSelector))
        deliver(Data([9]), to: delegate)
        #expect(received.all == [Data([9])])
    }

    @Test("hooks the SwiftUI adaptor instead of shadowing it") func hooksTheSwiftUIAdaptorInsteadOfShadowingIt() {
        let delegate = ForwardingDelegate()
        // ObjectIdentifier, not ===: `===` inside #expect crashes the Swift 6.3.3 compiler.
        let target = ObjectIdentifier(AppDelegateHook.handler(for: delegate, selector: AppDelegateHook.tokenSelector))
        #expect(target == ObjectIdentifier(delegate.adaptor))
        let received = Received()
        AppDelegateHook.install(on: delegate, onToken: received.add, onFailure: { _ in })

        delegate.adaptor.application(NSObject(), didRegisterForRemoteNotificationsWithDeviceToken: Data([5]))

        #expect(delegate.adaptor.calls.count == 1)
        #expect(received.all == [Data([5])])
    }

    @Test("keeps the app's failure handler when only the token method is added") func keepsTheAppSFailureHandlerWhenOnlyTheTokenMethodIsAdded() {
        let delegate = ForwardingToFailureOnly()
        let tokenTarget = ObjectIdentifier(AppDelegateHook.handler(for: delegate, selector: AppDelegateHook.tokenSelector))
        let failureTarget = ObjectIdentifier(AppDelegateHook.handler(for: delegate, selector: AppDelegateHook.failureSelector))
        #expect(tokenTarget == ObjectIdentifier(delegate))
        #expect(failureTarget == ObjectIdentifier(delegate.adaptor))

        let failures = Counter()
        AppDelegateHook.install(on: delegate, onToken: { _ in }, onFailure: { _ in failures.increment() })
        delegate.adaptor.application(NSObject(), didFailToRegisterForRemoteNotificationsWithError: NSError(domain: "t", code: 1))

        #expect(delegate.adaptor.failures.count == 1)
        #expect(failures.count == 1)
    }

    @Test("installs once per class") func installsOncePerClass() {
        final class Once: NSObject {}
        #expect(AppDelegateHook.install(on: Once(), onToken: { _ in }, onFailure: { _ in }).count == 2)
        #expect(AppDelegateHook.install(on: Once(), onToken: { _ in }, onFailure: { _ in }).isEmpty)
    }
}
