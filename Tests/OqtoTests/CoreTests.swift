import Foundation
import Testing
@testable import Oqto

struct CoreTests {
    @Test("registers a token with the wire format") func registersATokenWithTheWireFormat() async throws {
        let transport = MockTransport()
        let core = Core(env: makeEnvironment(transport: transport))
        await core.configure(testConfig)

        let registration = await core.register(tokenHex: "abcd")

        #expect(registration == DeviceRegistration(deviceID: "d1", endUserID: "e1"))
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.example.com/v1/devices")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testKey)")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "oqto-swift/\(Oqto.version)")
        let body = try jsonBody(request)
        #expect(Set(body.keys) == ["anonymous_id", "token", "platform", "app_version", "os_version", "timezone", "locale"])
        #expect(body["token"] as? String == "abcd")
        #expect(body["platform"] as? String == "ios")
        #expect(body["timezone"] as? String == "Europe/Belgrade")
    }

    @Test("sends each token once per launch") func sendsEachTokenOncePerLaunch() async {
        let transport = MockTransport()
        let core = Core(env: makeEnvironment(transport: transport))
        await core.configure(testConfig)

        await core.register(tokenHex: "aa")
        await core.register(tokenHex: "aa")   // APNs and a manual call both delivered it
        await core.register(tokenHex: "bb")   // the token changed

        #expect(transport.requests.count == 2)
    }

    @Test("retries a token after a failed registration") func retriesATokenAfterAFailedRegistration() async throws {
        let transport = MockTransport([.init(status: 503, body: #"{"error":{"code":"unavailable","message":"try later"}}"#)])
        let core = Core(env: makeEnvironment(transport: transport))
        await core.configure(testConfig)

        #expect(await core.register(tokenHex: "aa") == nil)
        #expect(await core.register(tokenHex: "aa") != nil)
        #expect(transport.requests.count == 2)
    }

    @Test("holds a token that arrives before start") func holdsATokenThatArrivesBeforeStart() async {
        let transport = MockTransport()
        let core = Core(env: makeEnvironment(transport: transport))

        #expect(await core.register(tokenHex: "early") == nil)
        #expect(transport.requests.isEmpty)

        await core.configure(testConfig)
        #expect(transport.requests.count == 1)
        #expect(await core.lastRegistration?.deviceID == "d1")
    }

    @Test("keeps one anonymous ID per install") func keepsOneAnonymousIDPerInstall() async throws {
        let transport = MockTransport()
        let store = MockStore()
        let core = Core(env: makeEnvironment(transport: transport, store: store))
        await core.configure(testConfig)
        await core.register(tokenHex: "aa")
        await core.register(tokenHex: "bb")

        let ids = try transport.requests.map { try jsonBody($0)["anonymous_id"] as? String }
        #expect(ids[0] != nil)
        #expect(ids[0] == ids[1])
        #expect(store.read(AnonymousID.account) == ids[0])
    }

    @Test("decodes server errors") func decodesServerErrors() async throws {
        let api = APIClient(
            baseURL: URL(string: "https://api.example.com")!, apiKey: "pk_test_x",
            transport: MockTransport([.init(status: 401, body: #"{"error":{"code":"unauthorized","message":"invalid or revoked api key"}}"#)])
        )
        await #expect {
            let _: DeviceRegistration = try await api.post("/v1/devices", body: ["a": "b"])
        } throws: { error in
            guard case let OqtoError.server(status, code, _) = error else { return false }
            return status == 401 && code == "unauthorized"
        }
    }

    @Test("hex-encodes tokens") func hexEncodesTokens() {
        #expect(Core.hex(Data([0x00, 0x0f, 0xab, 0xff])) == "000fabff")
    }
}
