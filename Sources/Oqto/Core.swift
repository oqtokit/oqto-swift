import Foundation
import OqtoShared
import os

/// The single owner of SDK state. An actor, so the app delegate, the permission flow and
/// manual calls can all reach it from any thread without data races.
actor Core {
    private let env: Environment
    /// Owned here, used directly: the pipeline is an actor of its own, so uploads don't block registration.
    let pipeline: EventPipeline
    private let log = Logger(subsystem: "me.oqto.sdk", category: "core")

    private var client: APIClient?
    /// A token that arrived before `start`/`configure`; sent once configured.
    private var pendingToken: String?
    /// The token registered (or being registered) in this launch, so repeated callbacks send it once.
    private var registeredToken: String?
    private(set) var permission: PermissionStatus?
    private(set) var sessions: SessionTracker
    private var purchaseTracker: PurchaseTracker
    /// The route of the last opened oqto notification, for `onNotificationOpen`.
    private(set) var lastOpenedRoute: String?
    private(set) var lastRegistration: DeviceRegistration?
    /// The app's own user ID after `identify`, persisted; stamped on every event.
    private(set) var userID: String?
    /// The last APNs token seen, so `reset` can register the device for the next person.
    private var lastTokenHex: String?
    private(set) var pushCapability: PushCapability
    private(set) var learned: LearnedStructure
    /// The snapshot goes out at most once a day.
    static let snapshotInterval: TimeInterval = 24 * 3600

    enum Key {
        static let userID = "user_id"
        /// The user ID not yet confirmed by the server (`identify` while offline).
        static let pendingIdentify = "pending_identify"
        /// "granted" / "denied" not yet confirmed by the server.
        static let pendingConsent = "pending_consent"
        static let pushCapability = "push_capability"
        /// The last install report the server accepted, so an unchanged one isn't sent again.
        static let lastInstallReport = "last_install_report"
        static let learned = "snapshot_learned"
        static let lastSnapshotHash = "last_snapshot_hash"
        static let lastSnapshotAt = "last_snapshot_at"
    }

    init(env: Environment, pipeline: EventPipeline.Settings = .init()) {
        self.env = env
        self.pipeline = EventPipeline(env: env, settings: pipeline)
        self.sessions = SessionTracker(preferences: env.preferences)
        self.purchaseTracker = PurchaseTracker(preferences: env.preferences)
        self.userID = env.preferences.value(String.self, for: Key.userID)
        self.pushCapability = env.preferences.value(PushCapability.self, for: Key.pushCapability) ?? .unknown
        self.learned = env.preferences.value(LearnedStructure.self, for: Key.learned) ?? LearnedStructure()
    }

    var isConfigured: Bool { client != nil }

    /// Applies a validated configuration (see `Configuration.validate`) and
    /// sends a token that arrived earlier.
    func configure(_ config: Configuration) async {
        if let client, client.apiKey == config.apiKey, client.baseURL == config.baseURL { return }
        client = APIClient(baseURL: config.baseURL, apiKey: config.apiKey, transport: env.transport)
        registeredToken = nil
        log.info("started for \(config.baseURL.absoluteString, privacy: .public)")
        if let client { await pipeline.configure(client) }  // enables uploads; Oqto.launch flushes
        if let token = pendingToken {
            pendingToken = nil
            await register(tokenHex: token)
        }
        await sendPending()
    }

    /// Identify and consent calls that couldn't reach the server earlier (offline, or before
    /// `start`). Consent must never be lost, so it waits until the server confirms it.
    func sendPending() async {
        if env.preferences.value(String.self, for: Key.pendingIdentify) != nil { await sendIdentify() }
        if let marketing = env.preferences.value(String.self, for: Key.pendingConsent) { await sendConsent(marketing) }
    }

    /// Records an event, stamped with the current session. Internal: automatic capture and
    /// `track` call it. `ts` is when it happened, if that was before this call.
    func record(_ name: String, kind: EventKind, ts: Date? = nil, screen: String? = nil, properties: [String: PropertyValue] = [:],
                sessionID: UUID? = nil) async {
        let event = Event(name: name, kind: kind, ts: ts ?? env.now(), sessionID: sessionID ?? sessions.sessionID,
                          userID: userID, screen: screen, properties: properties)
        await pipeline.enqueue(event)
    }

    // MARK: - Lifecycle

    func appLaunched(inForeground: Bool) async {
        let records = sessions.launched(appVersion: env.device().appVersion, now: env.now(), inForeground: inForeground)
        await recordLifecycle(records)
    }

    func appWillEnterForeground() async {
        await recordLifecycle(sessions.enteredForeground(now: env.now()))
    }

    func appDidEnterBackground() async {
        await recordLifecycle(sessions.enteredBackground(now: env.now()))
    }

    func recordScreen(_ view: ScreenView) async {
        learn { $0.addScreen(view.name, from: view.previous) }
        var properties: [String: PropertyValue] = ["source": .string(view.source.rawValue)]
        if let previous = view.previous { properties["previous"] = .string(previous) }
        if let ms = view.previousMs { properties["previous_ms"] = .int(ms) }
        await record("oqto_screen_view", kind: .screen, ts: view.ts, screen: view.name, properties: properties)
    }

    // MARK: - Semantic hooks

    /// Links this install to the app's own user ID; `traits` become user properties.
    /// Identifying a different user than before starts fresh first (like `reset`), so two
    /// people's histories never mix. Returns the registration with the known end user, if
    /// the server answered.
    @discardableResult
    func identify(_ id: String, traits: [String: PropertyValue]) async -> DeviceRegistration? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = UserIDRule.problem(id) {
            log.error("identify skipped: the user ID \(problem, privacy: .public)")
            return nil
        }
        if let current = userID, current != id { await reset() }
        if userID != id {
            userID = id
            env.preferences.setValue(id, for: Key.userID)
            env.preferences.setValue(id, for: Key.pendingIdentify)
        }
        if !traits.isEmpty { await record("oqto_user_properties", kind: .auto, properties: traits) }
        return await sendIdentify()
    }

    /// Sends the pending identify. On success the device's end user may have changed (merged
    /// into the person's other installs).
    @discardableResult
    private func sendIdentify() async -> DeviceRegistration? {
        guard let client, let id = env.preferences.value(String.self, for: Key.pendingIdentify) else { return nil }
        let request = IdentifyRequest(anonymousID: AnonymousID.current(in: env.store), userID: id)
        do {
            let response: IdentifyResponse = try await client.post("/v1/identify", body: request)
            env.preferences.setValue(String?.none, for: Key.pendingIdentify)
            log.info("identified; end user \(response.endUserID, privacy: .public)")
            guard let device = lastRegistration else { return nil }
            let updated = DeviceRegistration(deviceID: device.deviceID, endUserID: response.endUserID)
            lastRegistration = updated
            return updated == device ? nil : updated
        } catch OqtoError.server(status: 409, _, _) {
            // The server still links this install to someone else (a reset that never reached
            // it): start fresh and try once more.
            env.preferences.setValue(String?.none, for: Key.pendingIdentify)
            await reset(keepingUserID: id)
            env.preferences.setValue(id, for: Key.pendingIdentify)
            guard let client = self.client else { return nil }
            let retry = IdentifyRequest(anonymousID: AnonymousID.current(in: env.store), userID: id)
            if (try? await client.post("/v1/identify", body: retry) as IdentifyResponse) != nil {
                env.preferences.setValue(String?.none, for: Key.pendingIdentify)
            }
            return nil
        } catch OqtoError.server(status: let status, _, _) where (400..<500).contains(status) && status != 429 {
            env.preferences.setValue(String?.none, for: Key.pendingIdentify)  // sending again can't help
            log.error("identify refused by the server (\(status))")
            return nil
        } catch {
            log.info("identify will be retried: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Logout: forgets the user ID, starts a new anonymous ID and session, and registers the
    /// device again so the previous person's notifications stop arriving on this phone.
    func reset(keepingUserID kept: String? = nil) async {
        let now = env.now()
        let oldSession = sessions.sessionID
        let records = sessions.restart(now: now)
        // The old session's end still belongs to the old person and session.
        for r in records where r.name == "oqto_session_end" {
            await record(r.name, kind: .auto, ts: now, properties: r.properties, sessionID: oldSession)
        }
        userID = kept
        env.preferences.setValue(kept, for: Key.userID)
        env.preferences.setValue(String?.none, for: Key.pendingIdentify)
        AnonymousID.rotate(in: env.store)
        await pipeline.resetContext()
        for r in records where r.name != "oqto_session_end" {
            await record(r.name, kind: .auto, ts: now, properties: r.properties)
        }
        registeredToken = nil
        if let token = lastTokenHex { await register(tokenHex: token) }
    }

    func track(_ name: String, properties: [String: PropertyValue], entity: OqtoEntity?) async {
        var properties = properties
        if let entity { properties.merge(entity.properties) { _, entityValue in entityValue } }
        await record(name, kind: .track, properties: properties)
    }

    func setUserProperty(_ key: String, _ value: PropertyValue) async {
        guard !EventValidator.sanitize([key: value]).kept.isEmpty else {
            log.warning("user property \(key, privacy: .public) not recorded (personal or invalid)")
            return
        }
        await record("oqto_user_properties", kind: .auto, properties: [key: value])
    }

    /// Records the marketing answer; kept and retried until the server confirms it.
    func setMarketingConsent(_ granted: Bool) async {
        let marketing = granted ? "granted" : "denied"
        env.preferences.setValue(marketing, for: Key.pendingConsent)
        await sendConsent(marketing)
    }

    private func sendConsent(_ marketing: String) async {
        guard let client else { return }
        do {
            let _: ConsentResponse = try await client.post("/v1/consent", body: ConsentRequest(anonymousID: AnonymousID.current(in: env.store), marketing: marketing))
            // A newer answer may have been given meanwhile; only clear this one.
            if env.preferences.value(String.self, for: Key.pendingConsent) == marketing {
                env.preferences.setValue(String?.none, for: Key.pendingConsent)
            }
        } catch OqtoError.server(status: let status, _, _) where (400..<500).contains(status) && status != 429 {
            env.preferences.setValue(String?.none, for: Key.pendingConsent)
            log.error("consent refused by the server (\(status))")
        } catch {
            log.info("consent will be retried: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Taps, purchases, notification opens

    func recordTap(_ tap: TapCapture.Tap, screen: String?, ts: Date) async {
        if let label = tap.label { learn { $0.addLabel(label) } }
        var properties: [String: PropertyValue] = ["element": .string(tap.element)]
        if let label = tap.label { properties["label"] = .string(label) }
        await record("oqto_tap", kind: .tap, ts: ts, screen: screen, properties: properties)
    }

    /// Records the transactions in `records` that weren't reported before.
    func recordPurchases(_ records: [PurchaseRecord]) async {
        for record in records { learn { $0.addProduct(record.productID) } }
        for purchase in purchaseTracker.newPurchases(in: records, now: env.now()) {
            await record("oqto_purchase", kind: .purchase, ts: purchase.purchaseDate, properties: purchase.properties)
        }
    }

    /// Scans StoreKit for transactions made since the last scan.
    func scanPurchases() async {
        await recordPurchases(await env.purchases.all())
    }

    func recordOpen(_ open: NotificationOpen) async {
        var properties: [String: PropertyValue] = ["notification_id": .string(open.notificationID), "action": .string(open.action)]
        if let route = open.route { properties["route"] = .string(route) }
        if open.action == "open" { lastOpenedRoute = open.route }
        await record("oqto_notification_open", kind: .auto, properties: properties)
    }

    private func recordLifecycle(_ records: [SessionTracker.Record]) async {
        let now = env.now()
        for r in records { await record(r.name, kind: .auto, ts: now, properties: r.properties) }
    }

    func setPermission(_ status: PermissionStatus) {
        if status != permission { log.info("notification permission: \(status.rawValue, privacy: .public)") }
        permission = status
    }

    // MARK: - Install report and snapshot

    func setPushCapability(_ capability: PushCapability) {
        guard capability != pushCapability else { return }
        pushCapability = capability
        env.preferences.setValue(capability, for: Key.pushCapability)
    }

    /// APNs refused to register. Only the missing-entitlement error says something about the build.
    func registrationFailed(_ error: NSError) async {
        guard let capability = PushCapability.from(registrationError: error) else { return }
        setPushCapability(capability)
        await reportInstall()
    }

    /// Sends the install's push setup if it changed since the server last accepted it.
    func reportInstall() async {
        guard let client else { return }
        let report = InstallReport(
            anonymousID: AnonymousID.current(in: env.store),
            permission: (permission ?? .notDetermined).rawValue,
            pushCapability: pushCapability.rawValue,
            apsEnvironment: env.apsEnvironment(),
            sdkVersion: Oqto.version,
            appVersion: env.device().appVersion
        )
        guard env.preferences.value(InstallReport.self, for: Key.lastInstallReport) != report else { return }
        do {
            let _: ConsentResponse = try await client.post("/v1/install", body: report)
            env.preferences.setValue(report, for: Key.lastInstallReport)
        } catch {
            log.info("install report will be sent again: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sends the structure snapshot when it changed, at most once a day.
    func sendSnapshotIfNeeded() async {
        guard let client else { return }
        let now = env.now()
        if let last = env.preferences.value(Date.self, for: Key.lastSnapshotAt), now.timeIntervalSince(last) < Self.snapshotInterval {
            return
        }
        let snapshot = StructureSnapshot(bundle: env.appBundle(), learned: learned)
        let hash = snapshot.hash
        guard env.preferences.value(String.self, for: Key.lastSnapshotHash) != hash else { return }
        do {
            let _: SnapshotResponse = try await client.post(
                "/v1/snapshot", body: SnapshotRequest(snapshot: snapshot, sdkVersion: Oqto.version, appVersion: env.device().appVersion))
            env.preferences.setValue(hash, for: Key.lastSnapshotHash)
            env.preferences.setValue(now, for: Key.lastSnapshotAt)
        } catch {
            log.info("snapshot will be sent again: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func learn(_ change: (inout LearnedStructure) -> Bool) {
        if change(&learned) { env.preferences.setValue(learned, for: Key.learned) }
    }

    /// Registers the APNs token with oqto, once per token per launch.
    /// Returns the registration, or nil when skipped or failed (failures are logged, never thrown).
    @discardableResult
    func register(tokenHex: String) async -> DeviceRegistration? {
        guard let client else {
            pendingToken = tokenHex
            log.info("device token held until Oqto.start")
            return nil
        }
        lastTokenHex = tokenHex
        setPushCapability(.present)  // APNs handed out a token: the entitlement is there
        guard tokenHex != registeredToken else { return nil }
        // Claim the token before the await: a second callback during the request is a no-op.
        registeredToken = tokenHex

        let device = env.device()
        let payload = DeviceRegistrationRequest(
            anonymousID: AnonymousID.current(in: env.store),
            token: tokenHex,
            platform: "ios",
            appVersion: device.appVersion,
            osVersion: device.osVersion,
            timezone: device.timezone,
            locale: device.locale
        )
        do {
            let registration: DeviceRegistration = try await client.post("/v1/devices", body: payload)
            lastRegistration = registration
            log.info("device registered: \(registration.deviceID, privacy: .public)")
            return registration
        } catch {
            // Release the claim (unless a newer token replaced it) so the next callback retries.
            if registeredToken == tokenHex { registeredToken = nil }
            log.error("device registration failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }
}
