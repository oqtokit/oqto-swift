import Foundation

/// Sessions and app lifecycle. A session starts at launch and again when the app comes back
/// after more than 30 minutes in the background. The server adds up `foreground_ms` for session
/// length, so there is no end event to lose when iOS kills a backgrounded app.
///
/// A value type with no I/O except `Preferences`: `Core` owns one, feeds it lifecycle moments and
/// records the events it returns, stamped with the session ID.
struct SessionTracker {
    static let timeout: TimeInterval = 30 * 60

    struct Record: Equatable, Sendable {
        var name: String
        var properties: [String: PropertyValue] = [:]
    }

    /// Persisted, so a quick relaunch continues the session.
    struct Stored: Codable, Equatable {
        var id: UUID
        /// When the app last left the foreground (or the session started).
        var lastActiveAt: Date
    }

    enum Key {
        static let session = "session"
        /// The app version seen on the last launch; absent before the first open.
        static let appVersion = "app_version"
    }

    private let preferences: any Preferences
    private(set) var session: Stored?
    private(set) var foregroundSince: Date?
    /// The first foreground of a launch is the cold start.
    private var foregroundedThisLaunch = false
    /// first_open / app_updated wait for the first foreground, so they belong to its session.
    private var pendingLaunchRecords: [Record] = []

    init(preferences: any Preferences) {
        self.preferences = preferences
        self.session = preferences.value(Stored.self, for: Key.session)
    }

    var sessionID: UUID? { session?.id }

    /// Once per launch, from `Oqto.start`. `inForeground` is false when iOS launched the app in
    /// the background (a push or a background fetch), and also while a SwiftUI app is still
    /// launching: the session then starts at the first `willEnterForeground`.
    mutating func launched(appVersion: String?, now: Date, inForeground: Bool) -> [Record] {
        var records: [Record] = []
        let version = appVersion ?? ""
        switch preferences.value(String.self, for: Key.appVersion) {
        case nil:
            records.append(Record(name: "oqto_first_open"))
        case let previous? where previous != version:
            records.append(Record(name: "oqto_app_updated", properties: ["previous_version": .string(previous)]))
        default:
            break
        }
        preferences.setValue(version, for: Key.appVersion)
        if foregroundSince != nil { return records }  // willEnterForeground won the race: already in a session
        pendingLaunchRecords = records
        return inForeground ? enteredForeground(now: now) : []
    }

    mutating func enteredForeground(now: Date) -> [Record] {
        guard foregroundSince == nil else { return [] }  // already counted (start after willEnterForeground)
        foregroundSince = now
        let cold = !foregroundedThisLaunch
        foregroundedThisLaunch = true
        var records = pendingLaunchRecords
        pendingLaunchRecords = []
        if let session, now.timeIntervalSince(session.lastActiveAt) <= Self.timeout {
            // Same session continues.
        } else {
            session = Stored(id: UUID(), lastActiveAt: now)
            save()
            // First, so first_open and app_updated follow it into the new session.
            records.insert(Record(name: "oqto_session_start", properties: ["cold_start": .bool(cold)]), at: 0)
        }
        if !cold { records.append(Record(name: "oqto_app_foreground")) }
        return records
    }

    /// A new session right away, for `Oqto.reset()`: the next person's activity never
    /// continues the previous person's session.
    /// The old session's foreground time goes out as `oqto_session_end`, since the app never
    /// went to the background (the server adds it up like `oqto_app_background`).
    mutating func restart(now: Date) -> [Record] {
        session = nil
        save()
        guard let since = foregroundSince else { return [] }
        foregroundSince = nil
        let ms = max(0, Int((now.timeIntervalSince(since) * 1000).rounded()))
        var records = [Record(name: "oqto_session_end", properties: ["foreground_ms": .int(ms), "reason": .string("reset")])]
        records += enteredForeground(now: now).filter { $0.name != "oqto_app_foreground" }  // cold_start: false
        return records
    }

    mutating func enteredBackground(now: Date) -> [Record] {
        guard let since = foregroundSince else { return [] }
        foregroundSince = nil
        session?.lastActiveAt = now
        save()
        let ms = max(0, Int((now.timeIntervalSince(since) * 1000).rounded()))
        return [Record(name: "oqto_app_background", properties: ["foreground_ms": .int(ms)])]
    }

    private func save() {
        preferences.setValue(session, for: Key.session)
    }
}
