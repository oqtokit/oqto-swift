import Foundation
import OqtoShared
import UIKit
import UserNotifications
import os

/// The entry point to the oqto SDK.
///
/// Call ``start(_:baseURL:)`` once at launch with your app's publishable key (`pk_…`). The SDK then
/// captures the APNs device token by itself and keeps it current on every launch. Ask for
/// notification permission with ``requestPermission(provisional:)`` when it makes sense to your user.
/// Secret keys (`sk_…`) never belong in an app; the SDK refuses them.
public final class Oqto: Sendable {
    /// The SDK version. Matches the release tag of the Swift package.
    public static let version = "0.3.0"

    /// The shared instance, for ``onDeviceRegistered``.
    public static let shared = Oqto(env: .live)

    let core: Core
    let env: Environment
    /// Screen views; `.oqtoScreen` reports here.
    let screens: ScreenTracker
    private let log = Logger(subsystem: "me.oqto.sdk", category: "Oqto")
    private let registeredHandler = OSAllocatedUnfairLock<(@MainActor @Sendable (DeviceRegistration) -> Void)?>(initialState: nil)
    /// Set by `onNotificationOpen`; touched only on the main actor.
    @MainActor private static var openHandler: (@MainActor (String) -> Void)?
    /// A route that arrived before the app set its handler (a cold start from a notification).
    @MainActor private static var pendingRoute: String?

    init(env: Environment) {
        self.env = env
        self.core = Core(env: env)
        self.screens = ScreenTracker(now: env.now)
    }

    /// Called on the main thread after oqto stored the device. Pass
    /// ``DeviceRegistration/endUserID`` to your backend to send to this person from your server.
    public var onDeviceRegistered: (@MainActor @Sendable (DeviceRegistration) -> Void)? {
        get { registeredHandler.withLock { $0 } }
        set { registeredHandler.withLock { $0 = newValue } }
    }

    // MARK: - Public API

    /// Starts the SDK. Call once at launch: in your `App`'s `init()` or in
    /// `application(_:didFinishLaunchingWithOptions:)`.
    ///
    /// - Parameters:
    ///   - publishableKey: the app's publishable key (`pk_live_…` or `pk_test_…`) from the oqto dashboard.
    ///   - baseURL: the oqto API origin, e.g. `https://api.example.com` (`http` only for a development
    ///     server on localhost or the local network).
    @MainActor
    public static func start(_ publishableKey: String, baseURL: URL) {
        shared.start(publishableKey, baseURL: baseURL, info: Bundle.main.infoDictionary)
    }

    /// Asks for permission to show notifications and, if allowed, registers with APNs.
    ///
    /// - Parameter provisional: `true` skips the system prompt; notifications are then delivered
    ///   quietly to Notification Center until the person chooses to keep them. A good default for a
    ///   first launch: ask for full permission later, when the value is obvious.
    /// - Returns: whether notifications are allowed (provisional counts as allowed).
    @MainActor
    @discardableResult
    public static func requestPermission(provisional: Bool = false) async -> Bool {
        await shared.requestPermission(provisional: provisional)
    }

    /// The current notification permission.
    public static func permissionStatus() async -> PermissionStatus {
        await shared.env.notifications.status()
    }

    /// Sends the APNs device token to oqto. **Not needed** with ``start(_:baseURL:)``, which captures
    /// the token automatically; call it from
    /// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` only if you set
    /// `OqtoAutomaticTokenCapture` to `NO` in Info.plist. Calling it anyway is harmless.
    public static func registerDeviceToken(_ token: Data) {
        shared.handleToken(token)
    }

    // MARK: - Semantic hooks (optional)

    /// Tells oqto who is using the app, after login. Use your own opaque user ID (your database
    /// or auth ID), never an email address. The person's other devices are linked to this one,
    /// so a notification from your server reaches all of them.
    ///
    /// - Parameters:
    ///   - userID: your own opaque ID for the person (1–256 characters, not an email address).
    ///   - traits: facts about the person that help choose what to send, e.g.
    ///     `["plan": "pro"]`. Personal details such as an email are dropped on the device.
    public static func identify(_ userID: String, traits: [String: OqtoValue] = [:]) {
        shared.identify(userID, traits: traits)
    }

    /// Logout: forgets the user, so the next person on this phone starts fresh and the
    /// previous person's notifications stop arriving here.
    public static func reset() {
        Task { await shared.core.reset() }
    }

    /// Records one of your app's core actions, such as `"meal_logged"`. Use stable names
    /// (letters, digits, spaces, `_ . : -`, up to 64 characters).
    ///
    /// - Parameters:
    ///   - name: the action, e.g. `"meal_logged"`; names starting with `oqto_` are reserved.
    ///   - properties: details of the action, e.g. `["calories": 420]`.
    ///   - entity: what the action is about, if it has a lifecycle, e.g. an appointment
    ///     with its start time.
    public static func track(_ name: String, _ properties: [String: OqtoValue] = [:], entity: OqtoEntity? = nil) {
        let props = properties.properties
        Task { await shared.core.track(name, properties: props, entity: entity) }
    }

    /// Sets a fact about the person, e.g. `setUserProperty("plan", "pro")`. `nil` clears it.
    public static func setUserProperty(_ key: String, _ value: OqtoValue?) {
        let property = value?.property ?? .null
        Task { await shared.core.setUserProperty(key, property) }
    }

    /// Records whether the person agreed to promotional notifications. Without `true`, oqto
    /// sends them only transactional ones. Kept and retried until oqto's server has it.
    public static func setMarketingConsent(_ granted: Bool) {
        Task { await shared.core.setMarketingConsent(granted) }
    }

    /// Called on the main thread when someone opens an oqto notification that carries a
    /// route, e.g. `"/meals/today"`: navigate there. If the app was launched by the tap, the
    /// route arrives as soon as you set this.
    @MainActor
    public static func onNotificationOpen(_ handler: @escaping @MainActor (_ route: String) -> Void) {
        openHandler = handler
        if let route = pendingRoute {
            pendingRoute = nil
            handler(route)
        }
    }

    @MainActor
    static func deliverRoute(_ route: String) {
        if let openHandler { openHandler(route) } else { pendingRoute = route }
    }

    /// Configures the SDK without automatic token capture (the 0.1 API).
    @available(*, deprecated, message: "Use Oqto.start(_:baseURL:), which also captures the device token automatically")
    public static func configure(apiKey: String, baseURL: URL) {
        guard let config = shared.validated(apiKey, baseURL) else { return }
        Task { await shared.core.configure(config) }
    }

    // MARK: - Internals (instance methods, so tests use their own Environment)

    @MainActor
    func start(_ key: String, baseURL: URL, info: [String: Any]?) {
        guard let config = validated(key, baseURL) else { return }
        let capture = InfoPlistSettings.automaticTokenCapture(info)
        if capture { installTokenCapture() } else { log.info("automatic token capture is off (Info.plist)") }
        installScreenTracking(automatic: InfoPlistSettings.automaticScreenTracking(info))
        if InfoPlistSettings.tapCapture(info) { installTapCapture() }
        if InfoPlistSettings.notificationOpenCapture(info) { installNotificationOpenCapture() }
        let purchases = InfoPlistSettings.automaticPurchaseTracking(info)
        if purchases { watchPurchaseUpdates() }
        AppLifecycle.shared.install(
            background: { [self] in await handleBackground() },
            foreground: { [self] in await handleForeground() },
            active: { [self] in if purchases { await core.scanPurchases() } }
        )
        let inForeground = UIApplication.shared.applicationState != .background
        Task { await launch(config, capture: capture, inForeground: inForeground) }
    }

    /// Configures the core, reads the permission, and refreshes the token when notifications can
    /// arrive: APNs then hands the app delegate the current token, which may have changed.
    func launch(_ config: Configuration, capture: Bool, inForeground: Bool = true) async {
        await core.configure(config)
        await core.appLaunched(inForeground: inForeground)
        let status = await env.notifications.status()
        await core.setPermission(status)
        if status.canReceive { await refreshToken(capture: capture) }
        await core.reportInstall()
        await core.sendSnapshotIfNeeded()
        await core.pipeline.flush()  // events queued in earlier launches
    }

    /// Records the end of foreground time, then saves and uploads the queue while iOS gives the
    /// app a little background time.
    func handleBackground() async {
        await core.appDidEnterBackground()
        await core.sendSnapshotIfNeeded()  // screens learned this session
        await core.pipeline.flushForBackground()
    }

    func handleForeground() async {
        await MainActor.run { screens.appWillEnterForeground() }
        await core.appWillEnterForeground()
    }

    @MainActor
    private func installTapCapture() {
        SendActionHook.install { [core, screens, env] sender in
            guard let info = ControlInfo(sender: sender), let tap = TapCapture.describe(info) else { return }
            let screen = screens.current?.name
            let ts = env.now()
            Task { await core.recordTap(tap, screen: screen, ts: ts) }
        }
        log.info("tap capture is on (Info.plist)")
    }

    @MainActor
    private func installNotificationOpenCapture() {
        NotificationDelegateHook.install { [core] response in
            guard let response = response as? UNNotificationResponse else { return }
            let content = response.notification.request.content
            guard let open = NotificationOpen.parse(userInfo: content.userInfo, actionIdentifier: response.actionIdentifier) else { return }
            Task { await core.recordOpen(open) }
            if open.action == "open", let route = open.route { Oqto.deliverRoute(route) }
        }
    }

    /// Renewals, Ask to Buy approvals and purchases on other devices arrive while the app runs.
    private func watchPurchaseUpdates() {
        let stream = env.purchases.updates()
        Task { [core] in
            for await record in stream { await core.recordPurchases([record]) }
        }
    }

    @MainActor
    func installScreenTracking(automatic: Bool) {
        screens.sink = { [core] view in Task { await core.recordScreen(view) } }
        guard automatic else {
            log.info("automatic screen tracking is off (Info.plist); .oqtoScreen still works")
            return
        }
        ViewControllerHook.install { [screens] vc, appeared in
            switch (ScreenClassifier.classify(ControllerInfo(vc)), appeared) {
            case let (.named(name), true): screens.uikitAppeared(name)
            case let (.named(name), false): screens.uikitDisappeared(name)
            case let (.structural(path), true): screens.structuralAppeared(path)
            default: break
            }
        }
    }

    @MainActor
    func requestPermission(provisional: Bool) async -> Bool {
        let granted: Bool
        do {
            granted = try await env.notifications.request(provisional: provisional)
        } catch {
            log.error("permission request failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        let status = await env.notifications.status()
        await core.setPermission(status)
        Task { [core] in await core.reportInstall() }
        if status.canReceive { refreshToken(capture: InfoPlistSettings.automaticTokenCapture(Bundle.main.infoDictionary)) }
        return status.canReceive || granted
    }

    func identify(_ userID: String, traits: [String: OqtoValue]) {
        let props = traits.properties
        Task {
            guard let registration = await core.identify(userID, traits: props) else { return }
            let handler = onDeviceRegistered
            await MainActor.run { handler?(registration) }
        }
    }

    func handleToken(_ token: Data) {
        let hex = Core.hex(token)
        Task {
            let registration = await core.register(tokenHex: hex)
            await core.reportInstall()  // the token proves the Push capability is there
            guard let registration else { return }
            let handler = onDeviceRegistered
            await MainActor.run { handler?(registration) }
        }
    }

    @MainActor
    private func refreshToken(capture: Bool) {
        if capture { installTokenCapture() }
        env.registerForRemoteNotifications()
    }

    /// Hooks the app delegate now, or as soon as UIKit has one: in a SwiftUI `App.init()` the
    /// delegate isn't set yet.
    @MainActor
    private func installTokenCapture() {
        guard let delegate = UIApplication.shared.delegate else {
            TokenCaptureWaiter.shared.waitForDelegate { [self] in installTokenCapture() }
            return
        }
        AppDelegateHook.install(
            on: delegate,
            onToken: { [self] token in handleToken(token) },
            onFailure: { [log, core] error in
                Task { await core.registrationFailed(error) }
                log.error("APNs registration failed: \(error.localizedDescription, privacy: .public). Is the Push Notifications capability added?")
            }
        )
    }

    private func validated(_ key: String, _ baseURL: URL) -> Configuration? {
        do {
            return try Configuration.validate(apiKey: key, baseURL: baseURL)
        } catch {
            log.fault("oqto not started: \(error.description, privacy: .public)")
            return nil
        }
    }
}

/// Runs a closure once, on the main actor, when the app finished launching.
@MainActor
final class TokenCaptureWaiter {
    static let shared = TokenCaptureWaiter()
    private var observer: (any NSObjectProtocol)?
    private var pending: [@MainActor () -> Void] = []

    func waitForDelegate(_ action: @escaping @MainActor () -> Void) {
        pending.append(action)
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didFinishLaunchingNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { TokenCaptureWaiter.shared.fire() }
        }
    }

    private func fire() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let actions = pending
        pending = []
        actions.forEach { $0() }
    }
}

/// App lifecycle notifications. Background work runs inside a background task so iOS doesn't
/// suspend the app halfway through an upload.
@MainActor
final class AppLifecycle {
    static let shared = AppLifecycle()
    private var observers: [any NSObjectProtocol] = []

    func install(background: @escaping @Sendable () async -> Void, foreground: @escaping @Sendable () async -> Void,
                 active: @escaping @Sendable () async -> Void) {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // Also after the App Store payment sheet closes: that's when a new purchase shows up.
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { await active() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppLifecycle.runInBackgroundTask(background) }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            Task { await foreground() }
        })
    }

    private static func runInBackgroundTask(_ work: @escaping @Sendable () async -> Void) {
        let task = BackgroundTask()
        task.begin()
        Task { @MainActor in
            await work()
            task.end()
        }
    }
}

/// One `UIApplication` background task; ending twice (done and expired) is safe.
@MainActor
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "oqto.events") { [self] in
            MainActor.assumeIsolated { end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
