import ObjectiveC
import UIKit

/// The facts about a tapped control that decide what is recorded. A plain value, so the rules
/// are unit-tested without UIKit.
struct ControlInfo: Equatable {
    enum Element: String { case button, `switch`, segmented, slider, stepper, control }

    var element: Element
    var accessibilityLabel: String?
    var title: String?
    /// Text fields, text views, search bars and secure entry: never recorded.
    var isTextInput = false
}

extension ControlInfo {
    @MainActor
    init?(sender: AnyObject?) {
        guard let control = sender as? UIControl else { return nil }
        let element: Element = switch control {
        case is UIButton: .button
        case is UISwitch: .switch
        case is UISegmentedControl: .segmented
        case is UISlider: .slider
        case is UIStepper: .stepper
        default: .control
        }
        self.init(
            element: element,
            accessibilityLabel: control.accessibilityLabel,
            title: (control as? UIButton)?.currentTitle,
            isTextInput: control is UITextField || control is UISearchTextField
        )
    }
}

/// Taps on UIKit controls (opt-in, `OqtoTapCapture = YES`). Labels only, never values or typed text.
enum TapCapture {
    struct Tap: Equatable, Sendable {
        var element: String
        var label: String?
    }

    static let maxLabelLength = 64

    static func describe(_ info: ControlInfo) -> Tap? {
        guard !info.isTextInput else { return nil }
        let raw = [info.accessibilityLabel, info.title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        // A label that is long or looks like an email address is content, not a control name.
        let label = raw.flatMap { $0.count <= maxLabelLength && !EventValidator.looksLikeEmail($0) ? $0 : nil }
        // An unlabeled generic control (UIKit's own tab bar buttons, for one) says nothing.
        if label == nil, info.element == .control { return nil }
        return Tap(element: info.element.rawValue, label: label)
    }
}

/// Hooks the two paths a UIControl action takes: `UIApplication.sendAction(_:to:from:for:)` for
/// target-action, and `UIControl.sendAction(_: UIAction)` for `UIAction` handlers
/// (`UIButton(primaryAction:)`), which never reach the application. SwiftUI buttons use
/// neither, so taps are captured for UIKit controls only.
@MainActor
enum SendActionHook {
    private static var handler: (@MainActor (AnyObject?) -> Void)?

    static func install(_ handler: @escaping @MainActor (AnyObject?) -> Void) {
        guard self.handler == nil else { return }
        self.handler = handler
        hookTargetAction()
        hookUIAction()
    }

    private static func hookUIAction() {
        let selector = #selector(UIControl.sendAction(_:) as (UIControl) -> (UIAction) -> Void)
        guard let method = class_getInstanceMethod(UIControl.self, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, UIAction) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, UIAction) -> Void = { control, action in
            original(control, selector, action)
            MainActor.assumeIsolated { SendActionHook.handler?(control) }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func hookTargetAction() {
        let selector = #selector(UIApplication.sendAction(_:to:from:for:))
        guard let method = class_getInstanceMethod(UIApplication.self, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, Selector, AnyObject?, AnyObject?, UIEvent?) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, Selector, AnyObject?, AnyObject?, UIEvent?) -> Bool = { app, action, target, sender, event in
            let handled = original(app, selector, action, target, sender, event)
            // Only touches: menus and keyboard shortcuts also send actions.
            if event?.type == .touches {
                MainActor.assumeIsolated { SendActionHook.handler?(sender) }
            }
            return handled
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
