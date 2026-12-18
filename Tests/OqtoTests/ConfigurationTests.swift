import Foundation
import OqtoShared
import Testing
@testable import Oqto

struct ConfigurationTests {
    @Test("validates key and base URL", arguments: [
        ("pk_test_abc123", "https://api.example.com", nil),
        ("pk_live_abc123", "https://api.example.com/", nil),
        (" pk_live_abc123\n", "https://api.example.com", nil),
        ("pk_test_abc123", "http://localhost:8080", nil),
        ("pk_test_abc123", "http://127.0.0.1:8080", nil),
        ("pk_test_abc123", "http://192.168.1.10:8080", nil),
        ("pk_test_abc123", "http://172.20.0.5:8080", nil),
        ("pk_test_abc123", "http://10.0.0.5:8080", nil),
        ("pk_test_abc123", "http://dev-mac.local:8080", nil),
        ("pk_test_abc123", "http://172.32.0.1:8080", .insecureURL),
        ("pk_test_abc123", "http://8.8.8.8", .insecureURL),
        ("pk_test_abc123", "http://192.168.1.300", .insecureURL),
        ("pk_test_abc123", "http://localhost.example.com", .insecureURL),
        ("sk_live_abc123", "https://api.example.com", Configuration.Problem.secretKey),
        ("sk_test_abc123", "http://localhost:8080", .secretKey),
        ("", "https://api.example.com", .notAPublishableKey),
        ("pk_live_", "https://api.example.com", .notAPublishableKey),
        ("abc", "https://api.example.com", .notAPublishableKey),
        ("pk_test_abc123", "http://api.example.com", .insecureURL),
        ("pk_test_abc123", "ftp://api.example.com", .insecureURL),
        ("pk_test_abc123", "https://api.example.com/v1", .notAnOrigin),
        ("pk_test_abc123", "https://api.example.com?x=1", .notAnOrigin),
        ("pk_test_abc123", "https://user@api.example.com", .notAnOrigin),
    ] as [(String, String, Configuration.Problem?)])
    func validatesKeyAndBaseURL(key: String, url: String, problem: Configuration.Problem?) {
        let result = Result { () throws(Configuration.Problem) in try Configuration.validate(apiKey: key, baseURL: URL(string: url)!) }
        switch (result, problem) {
        case let (.success(config), nil): #expect(config.apiKey == key.trimmingCharacters(in: .whitespacesAndNewlines))
        case let (.failure(got), want?): #expect(got == want)
        default: Issue.record("\(key) \(url): got \(result), want \(String(describing: problem))")
        }
    }

    /// Info.plist values arrive as `Any`; a Sendable stand-in keeps the test arguments checkable.
    enum PlistValue: Sendable, CustomTestStringConvertible {
        case missingDictionary, missingKey, bool(Bool), string(String), number(Int)
        var info: [String: Any]? {
            switch self {
            case .missingDictionary: nil
            case .missingKey: [:]
            case let .bool(v): ["OqtoAutomaticTokenCapture": v]
            case let .string(v): ["OqtoAutomaticTokenCapture": v]
            case let .number(v): ["OqtoAutomaticTokenCapture": NSNumber(value: v)]
            }
        }
        var testDescription: String { String(describing: self) }
    }

    @Test("reads the Info.plist opt-out", arguments: [
        (PlistValue.missingDictionary, true),
        (.missingKey, true),
        (.bool(false), false),
        (.bool(true), true),
        (.string("NO"), false),
        (.string("YES"), true),
        (.number(0), false),
    ])
    func readsTheInfoPlistOptOut(value: PlistValue, enabled: Bool) {
        #expect(InfoPlistSettings.automaticTokenCapture(value.info) == enabled)
    }

    @Test("version is semver") func versionIsSemver() {
        #expect(Oqto.version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
    }
}

struct VersionTests {
    @Test("the public version and the shared User-Agent version agree")
    func versionsAgree() {
        #expect(Oqto.version == sdkVersion)
    }
}
