import Foundation
import Testing
@testable import Oqto

@MainActor
struct LaunchTests {
    @Test("refreshes the token on launch only when notifications can arrive", arguments: [
        (PermissionStatus.notDetermined, 0),
        (.denied, 0),
        (.authorized, 1),
        (.provisional, 1),
        (.ephemeral, 1),
    ])
    func refreshesTheTokenOnLaunchOnlyWhenNotificationsCanArrive(status: PermissionStatus, refreshes: Int) async {
        let counter = Counter()
        let oqto = Oqto(env: makeEnvironment(notifications: MockNotifications(status), remoteRegistrations: counter))

        await oqto.launch(testConfig, capture: false)

        #expect(counter.count == refreshes)
        #expect(await oqto.core.permission == status)
    }

    @Test("asks for permission, provisional or not", arguments: [false, true])
    func asksForPermissionProvisionalOrNot(provisional: Bool) async {
        let notifications = MockNotifications(.notDetermined)
        let counter = Counter()
        let oqto = Oqto(env: makeEnvironment(notifications: notifications, remoteRegistrations: counter))

        let allowed = await oqto.requestPermission(provisional: provisional)

        #expect(allowed)
        #expect(notifications.askedProvisional == provisional)
        #expect(await oqto.core.permission == (provisional ? .provisional : .authorized))
        #expect(counter.count == 1)
    }

    @Test("reports registrations on the main actor") func reportsRegistrationsOnTheMainActor() async throws {
        let oqto = Oqto(env: makeEnvironment())
        await oqto.core.configure(testConfig)
        let registration = await withCheckedContinuation { continuation in
            oqto.onDeviceRegistered = { registration in
                MainActor.preconditionIsolated()
                continuation.resume(returning: registration)
            }
            oqto.handleToken(Data([1, 2, 3]))
        }
        #expect(registration.endUserID == "e1")
    }
}
