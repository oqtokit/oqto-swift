import Foundation
import OqtoShared
import Testing
import os
@testable import OqtoNotificationService

/// Records requests and answers with a scripted status, or fails like a phone without network.
final class FakeTransport: HTTPTransport {
    private let state = OSAllocatedUnfairLock(initialState: [URLRequest]())
    let status: Int
    let offline: Bool

    init(status: Int = 204, offline: Bool = false) {
        self.status = status
        self.offline = offline
    }

    var requests: [URLRequest] { state.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        state.withLock { $0.append(request) }
        if offline { throw URLError(.notConnectedToInternet) }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

let deliveryID = "01900000-0000-7000-8000-000000000001"
// Fake keys are joined from parts so secret scanners don't flag the test file (as in OqtoTests).
let testKey = ["pk", "test", "abc123"].joined(separator: "_")
let liveKey = ["pk", "live", "abc123"].joined(separator: "_")
let secretKey = ["sk", "live", "abc123"].joined(separator: "_")
let keyName = ExtensionSettings.keyName
let urlName = ExtensionSettings.urlName
let testConfig = try! Configuration.validate(apiKey: testKey, baseURL: URL(string: "https://api.example.com")!)

struct DeliveryReceiptTests {
    @Test("reads oqto.delivery and nothing else")
    func parses() {
        // Payloads are [AnyHashable: Any], not Sendable, so the cases live in the test, not in arguments.
        let cases: [([AnyHashable: Any], String?)] = [
            (["oqto": ["id": "n1", "delivery": deliveryID]], deliveryID),
            (["oqto": ["id": "n1"]], nil),
            (["oqto": ["delivery": "not-a-uuid"]], nil),
            (["oqto": ["delivery": "0190000000007000800000000000000a"]], nil), // no dashes: not what the server sends
            (["oqto": ["delivery": 42]], nil),
            (["delivery": deliveryID], nil), // another provider's push
            ([:], nil),
        ]
        for (userInfo, expected) in cases {
            #expect(DeliveryReceipt.deliveryID(in: userInfo) == expected)
        }
    }
}

struct ExtensionSettingsTests {
    @Test("needs a publishable key and a valid base URL in the extension's Info.plist")
    func settings() throws {
        let ok = ExtensionSettings.configuration(from: [keyName: " \(liveKey) ", urlName: "https://api.example.com"])
        #expect(try ok.get().apiKey == liveKey)

        let cases: [([String: Any]?, ExtensionSettings.Problem)] = [
            (nil, .missingKey),
            ([urlName: "https://api.example.com"], .missingKey),
            ([keyName: liveKey], .missingBaseURL),
            ([keyName: secretKey, urlName: "https://api.example.com"], .invalid(.secretKey)),
            ([keyName: liveKey, urlName: "http://api.example.com"], .invalid(.insecureURL)),
        ]
        for (info, problem) in cases {
            #expect(ExtensionSettings.configuration(from: info) == .failure(problem))
        }
        #expect(OqtoNotificationService.liveConfirmer(info: nil) == nil, "no settings: confirmation is off, nothing crashes")
    }
}

struct DeliveryConfirmerTests {
    @Test("posts the delivery ID with the publishable key")
    func request() async throws {
        let transport = FakeTransport()
        let ok = await DeliveryConfirmer(config: testConfig, transport: transport).confirm(deliveryID)
        #expect(ok)

        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.example.com/v1/deliveries/confirm")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testKey)")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "oqto-swift/\(sdkVersion) notification-service")
        #expect(request.timeoutInterval == DeliveryConfirmer.timeout)
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body == ["delivery_id": deliveryID])
    }

    @Test("reports a refused or failed confirmation without throwing")
    func failures() async {
        #expect(await DeliveryConfirmer(config: testConfig, transport: FakeTransport(status: 429)).confirm(deliveryID) == false)
        #expect(await DeliveryConfirmer(config: testConfig, transport: FakeTransport(status: 500)).confirm(deliveryID) == false)
        let offline = FakeTransport(offline: true)
        #expect(await DeliveryConfirmer(config: testConfig, transport: offline).confirm(deliveryID) == false)
        #expect(offline.requests.count == 1, "one attempt: the extension's time is short")
    }
}

struct PendingNotificationTests {
    @Test("shows the notification exactly once, whichever path finishes first")
    func once() async {
        let shown = OSAllocatedUnfairLock(initialState: [String]())
        let pending = PendingNotification(content: "content") { content in shown.withLock { $0.append(content) } }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 { group.addTask { pending.finish() } } // confirmation and expiry racing
        }
        pending.finish()
        #expect(shown.withLock { $0 } == ["content"])
    }
}
