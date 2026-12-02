import Foundation
import os

/// Where queued events survive app restarts. Tests use an in-memory store.
protocol EventStore: Sendable {
    func load() -> [QueuedEvent]
    func save(_ events: [QueuedEvent])
}

/// One JSON file in Application Support, rewritten atomically. At ≤1,000 small
/// events a full rewrite is cheap, and a crash mid-write leaves the previous file intact.
struct FileEventStore: EventStore {
    let url: URL
    private let log = Logger(subsystem: "me.oqto.sdk", category: "queue")

    init(url: URL = FileEventStore.defaultURL) { self.url = url }

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "oqto", directoryHint: .isDirectory).appending(path: "events.json")
    }

    func load() -> [QueuedEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try EventCoding.decoder().decode([QueuedEvent].self, from: data)
        } catch {
            // A file from an incompatible SDK version or a damaged disk: start over rather than crash.
            log.error("event queue unreadable, starting empty: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            return []
        }
    }

    func save(_ events: [QueuedEvent]) {
        do {
            if events.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return
            }
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true  // analytics backlog doesn't belong in iCloud backups
            var mutableDir = dir
            try? mutableDir.setResourceValues(excluded)

            let data = try EventCoding.encoder().encode(events)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.error("event queue not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}
