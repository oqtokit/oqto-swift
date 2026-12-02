import CryptoKit
import Foundation

/// Facts from the app bundle for the structure snapshot. Read once; tests pass their own.
struct AppBundle: Sendable, Equatable {
    var name: String = ""
    var bundleID: String = ""
    var version: String = ""
    var build: String = ""
    var developmentRegion: String = ""
    var minimumOS: String = ""
    var backgroundModes: [String] = []
    var localizations: [String] = []
    /// The app's own UI strings (its `Localizable.strings`), written by the developer: the
    /// app's voice. Never text read off the screen.
    var strings: [String] = []

    static func current(_ bundle: Bundle = .main) -> AppBundle {
        let info = bundle.infoDictionary ?? [:]
        let region = bundle.developmentLocalization ?? (info["CFBundleDevelopmentRegion"] as? String) ?? "en"
        return AppBundle(
            name: (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? "",
            bundleID: bundle.bundleIdentifier ?? "",
            version: (info["CFBundleShortVersionString"] as? String) ?? "",
            build: (info["CFBundleVersion"] as? String) ?? "",
            developmentRegion: region,
            minimumOS: (info["MinimumOSVersion"] as? String) ?? "",
            backgroundModes: (info["UIBackgroundModes"] as? [String]) ?? [],
            localizations: bundle.localizations.filter { $0 != "Base" },
            strings: localizableStrings(bundle, region: region)
        )
    }

    /// The values of `Localizable.strings` in the development language (String Catalogs
    /// compile to the same file).
    static func localizableStrings(_ bundle: Bundle, region: String) -> [String] {
        let path = bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: region)
            ?? bundle.path(forResource: "Localizable", ofType: "strings")
        guard let path, let table = NSDictionary(contentsOfFile: path) as? [String: String] else { return [] }
        return Array(table.values)
    }
}

/// What the SDK has seen the app do, kept across launches for the snapshot: screen names,
/// moves between screens, control labels (only with tap capture on) and product IDs.
struct LearnedStructure: Codable, Equatable, Sendable {
    var screens: Set<String> = []
    var edges: Set<Edge> = []
    var labels: Set<String> = []
    var products: Set<String> = []

    struct Edge: Codable, Hashable, Sendable {
        var from: String
        var to: String
    }

    static let maxScreens = 500, maxEdges = 1000, maxLabels = 500, maxProducts = 200

    /// Inserts while under the cap. Returns whether anything changed.
    mutating func addScreen(_ name: String, from previous: String?) -> Bool {
        var changed = false
        if screens.count < Self.maxScreens, screens.insert(name).inserted { changed = true }
        if let previous, previous != name, edges.count < Self.maxEdges,
           edges.insert(Edge(from: previous, to: name)).inserted { changed = true }
        return changed
    }

    mutating func addLabel(_ label: String) -> Bool {
        labels.count < Self.maxLabels && labels.insert(label).inserted
    }

    mutating func addProduct(_ id: String) -> Bool {
        products.count < Self.maxProducts && products.insert(id).inserted
    }
}

/// `POST /v1/snapshot` body. Arrays are sorted so the same app always encodes the
/// same bytes, and the same hash.
struct StructureSnapshot: Encodable, Equatable, Sendable {
    struct BundleFacts: Encodable, Equatable, Sendable {
        var name, bundleID, version, build, developmentRegion, minimumOS: String
        var backgroundModes: [String]

        enum CodingKeys: String, CodingKey {
            case name
            case bundleID = "bundle_id"
            case version, build
            case developmentRegion = "development_region"
            case minimumOS = "minimum_os"
            case backgroundModes = "background_modes"
        }
    }

    var bundle: BundleFacts
    var localizations: [String]
    var strings: [String]
    var screens: [String]
    var edges: [[String]]
    var labels: [String]
    var products: [String]

    static let maxStrings = 500
    static let maxItemLength = 200

    init(bundle b: AppBundle, learned: LearnedStructure) {
        bundle = BundleFacts(
            name: Self.clip(b.name), bundleID: Self.clip(b.bundleID), version: Self.clip(b.version),
            build: Self.clip(b.build), developmentRegion: Self.clip(b.developmentRegion), minimumOS: Self.clip(b.minimumOS),
            backgroundModes: Self.clean(b.backgroundModes, max: 50)
        )
        localizations = Self.clean(b.localizations, max: 200)
        strings = Self.clean(b.strings, max: Self.maxStrings)
        screens = Self.clean(Array(learned.screens), max: LearnedStructure.maxScreens)
        edges = learned.edges
            .filter { Self.usable($0.from) && Self.usable($0.to) }
            .map { [$0.from, $0.to] }
            .sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
            .prefix(LearnedStructure.maxEdges).map { $0 }
        labels = Self.clean(Array(learned.labels), max: LearnedStructure.maxLabels)
        products = Self.clean(Array(learned.products), max: LearnedStructure.maxProducts)
    }

    /// Trimmed, de-duplicated, sorted, within the server's limits; empty and over-long items
    /// dropped (they would get the whole snapshot refused).
    static func clean(_ items: [String], max: Int) -> [String] {
        let usableItems = items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter(usable)
        return Array(Set(usableItems).sorted().prefix(max))
    }

    static func usable(_ s: String) -> Bool {
        !s.isEmpty && s.count <= maxItemLength && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func clip(_ s: String) -> String { usable(s) ? s : "" }

    var hash: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct SnapshotRequest: Encodable, Sendable {
    var snapshot: StructureSnapshot
    var sdkVersion: String
    var appVersion: String?

    enum CodingKeys: String, CodingKey {
        case snapshot
        case sdkVersion = "sdk_version"
        case appVersion = "app_version"
    }
}

struct SnapshotResponse: Decodable {
    var stored: Bool?  // informational; the SDK only needs the 2xx
}
