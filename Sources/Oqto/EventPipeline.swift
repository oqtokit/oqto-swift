import Foundation
import os

/// Queues events on disk and uploads them in batches.
///
/// An actor: events arrive from the app, timers and lifecycle callbacks at once. One upload
/// is in flight at a time; a second `flush()` waits for it instead of sending the same batch twice.
actor EventPipeline {
    struct Settings: Sendable {
        var flushAt = 20
        var flushInterval: Duration? = .seconds(30)
        var maxQueued = 1_000
        var maxAge: TimeInterval = 7 * 24 * 3600
        var saveDelay: Duration = .seconds(1)
    }

    private let env: Environment
    private let settings: Settings
    private let log = Logger(subsystem: "me.oqto.sdk", category: "events")

    private var client: APIClient?
    private var queue: [QueuedEvent]
    private var context: EventContext?
    private var inFlight: Task<Void, Never>?
    /// Consecutive failed uploads; drives the backoff.
    private(set) var failures = 0
    /// No upload before this time (backoff or the server's `Retry-After`).
    private(set) var retryAt: Date?
    private var retryTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var saveScheduled = false

    init(env: Environment, settings: Settings = Settings()) {
        self.env = env
        self.settings = settings
        // A static helper, because an actor's synchronous init can't call its isolated methods.
        self.queue = Self.pruned(env.events.load(), now: env.now(), settings: settings)
    }

    var queued: [QueuedEvent] { queue }

    /// Enables uploads and starts the periodic timer. The launch flushes events from earlier
    /// launches after the device token is handled, so registration never waits for an upload.
    func configure(_ client: APIClient) {
        self.client = client
        startTimer()
    }

    /// Validates, redacts and queues an event; flushes once enough have piled up.
    func enqueue(_ event: Event) async {
        guard EventValidator.isValidName(event.name, kind: event.kind) else {
            log.error("event dropped: invalid name \(event.name, privacy: .public)")
            return
        }
        var event = event
        let (kept, dropped) = EventValidator.sanitize(event.properties)
        for (key, reason) in dropped.sorted(by: { $0.key < $1.key }) {
            log.warning("event \(event.name, privacy: .public): property \(key, privacy: .public) dropped (\(String(describing: reason), privacy: .public))")
        }
        event.properties = kept
        if let screen = event.screen, !(1...EventLimits.maxNameLength).contains(screen.count) { event.screen = nil }

        queue.append(QueuedEvent(event: event, context: currentContext()))
        queue = Self.pruned(queue, now: env.now(), settings: settings)
        scheduleSave()
        if queue.count >= settings.flushAt { await flush() }
    }

    /// Uploads everything queued, batch by batch, unless backing off. Waits for an upload
    /// that is already running instead of starting a second one.
    func flush() async {
        if let inFlight {
            await inFlight.value
            return
        }
        guard client != nil, !queue.isEmpty else { return }
        if let retryAt, env.now() < retryAt { return }
        let task = Task { await drain() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Saves the queue now and uploads what it can; called when the app goes to the background.
    func flushForBackground() async {
        persist()
        await flush()
    }

    /// Forgets the cached context, after `reset()` changed the anonymous ID. Queued events keep
    /// the context they were recorded in.
    func resetContext() {
        context = nil
    }

    /// Writes the queue to disk immediately.
    func persist() {
        saveScheduled = false
        env.events.save(queue)
    }

    // MARK: - Upload

    enum Outcome: Equatable {
        case accepted
        /// The server refused the batch; sending it again can't succeed.
        case rejected(status: Int)
        case retry(after: TimeInterval?)
    }

    static func outcome(for http: HTTPURLResponse) -> Outcome {
        switch http.statusCode {
        case 200..<300: return .accepted
        case 408, 429, 500...: return .retry(after: Backoff.retryAfter(http))
        default: return .rejected(status: http.statusCode)
        }
    }

    private func drain() async {
        guard let client else { return }
        while true {
            queue = Self.pruned(queue, now: env.now(), settings: settings)
            guard let (batch, body) = nextBatch() else { break }
            let ids = Set(batch.map(\.event.id))

            let outcome: Outcome
            do {
                let (_, http) = try await client.send("/v1/events", json: body)
                outcome = Self.outcome(for: http)
            } catch {
                log.info("event upload failed, will retry: \(error.localizedDescription, privacy: .public)")
                outcome = .retry(after: nil)
            }

            switch outcome {
            case .accepted:
                remove(ids)
                failures = 0
                retryAt = nil
            case let .rejected(status):
                remove(ids)
                failures = 0
                log.error("event batch of \(batch.count) rejected by the server (\(status)); dropped")
            case let .retry(after):
                failures += 1
                let delay = Backoff.delay(failures: failures, retryAfter: after, random: Double.random(in: 0.5...1))
                retryAt = env.now().addingTimeInterval(delay)
                scheduleRetry(in: delay)
                return
            }
        }
    }

    /// The oldest events that share one context, up to the count and size limits, encoded.
    private func nextBatch() -> ([QueuedEvent], Data)? {
        guard let first = queue.first else { return nil }
        var batch = Array(queue.prefix { $0.context == first.context }.prefix(EventLimits.maxEventsPerBatch))
        let encoder = EventCoding.encoder()
        while true {
            let payload = EventBatch(sentAt: env.now(), context: first.context, events: batch.map(\.event))
            guard let body = try? encoder.encode(payload) else {
                // Can't happen with validated events; drop rather than block the queue forever.
                log.fault("event batch could not be encoded; dropped")
                remove(Set(batch.map(\.event.id)))
                return nextBatch()
            }
            if body.count <= EventLimits.maxBatchBytes || batch.count == 1 { return (batch, body) }
            batch.removeLast(batch.count / 2)
        }
    }

    /// Removes by ID, not position: events queued during the upload stay.
    private func remove(_ ids: Set<UUID>) {
        queue.removeAll { ids.contains($0.event.id) }
        persist()
    }

    // MARK: - Timers and helpers

    private func scheduleRetry(in delay: TimeInterval) {
        retryTask?.cancel()
        retryTask = Task { [weak self, env] in
            do { try await env.sleep(.seconds(delay)) } catch { return }
            await self?.flush()
        }
    }

    private func startTimer() {
        guard timerTask == nil, let interval = settings.flushInterval else { return }
        timerTask = Task { [weak self, env] in
            while true {
                do { try await env.sleep(interval) } catch { return }
                guard let self else { return }
                await self.flush()
            }
        }
    }

    /// Coalesces writes: a burst of events costs one file write.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task { [weak self, env, delay = settings.saveDelay] in
            try? await env.sleep(delay)
            await self?.persist()
        }
    }

    private func currentContext() -> EventContext {
        if let context { return context }
        let device = env.device()
        let made = EventContext(
            anonymousID: AnonymousID.current(in: env.store),
            appVersion: device.appVersion,
            osVersion: device.osVersion,
            locale: device.locale,
            timezone: device.timezone,
            sdk: "oqto-swift/\(Oqto.version)"
        )
        context = made
        return made
    }

    /// Drops events older than `maxAge`, then the oldest beyond `maxQueued`.
    static func pruned(_ events: [QueuedEvent], now: Date, settings: Settings) -> [QueuedEvent] {
        let cutoff = now.addingTimeInterval(-settings.maxAge)
        let fresh = events.filter { $0.event.ts >= cutoff }
        return Array(fresh.suffix(settings.maxQueued))
    }
}

/// Exponential backoff with jitter: 2 s, 4 s, 8 s … capped at 5 minutes, each scaled by a random
/// factor in 0.5…1 so many phones that lost the network together don't retry in lockstep.
enum Backoff {
    static let base: TimeInterval = 2
    static let cap: TimeInterval = 300
    /// A `Retry-After` longer than this is treated as this.
    static let maxRetryAfter: TimeInterval = 3600

    static func delay(failures: Int, retryAfter: TimeInterval?, random: Double) -> TimeInterval {
        let exponent = Double(min(max(failures - 1, 0), 16))
        let backoff = min(cap, base * pow(2, exponent)) * random
        guard let retryAfter else { return backoff }
        return max(backoff, min(retryAfter, maxRetryAfter))
    }

    /// `Retry-After` in seconds. The HTTP-date form isn't used by oqto's API and is ignored.
    static func retryAfter(_ http: HTTPURLResponse) -> TimeInterval? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)), seconds >= 0
        else { return nil }
        return seconds
    }
}
