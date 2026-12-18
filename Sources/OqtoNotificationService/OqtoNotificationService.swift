import Foundation
import OqtoShared
import UserNotifications

/// Confirms oqto deliveries from a Notification Service Extension, so the dashboard can tell a push
/// that reached the phone from one Apple only accepted.
///
/// Add a Notification Service Extension target to your app, link `OqtoNotificationService` to it,
/// and make its principal class a subclass:
///
/// ```swift
/// import OqtoNotificationService
///
/// final class NotificationService: OqtoNotificationServiceExtension {}
/// ```
///
/// Then add two keys to the **extension's** Info.plist: `OqtoPublishableKey` (the same `pk_…` key as
/// `Oqto.start`) and `OqtoBaseURL`. The notification is shown unchanged, after the confirmation or
/// when the system's time runs out, whichever comes first.
open class OqtoNotificationServiceExtension: UNNotificationServiceExtension {
    private var pending: PendingNotification<UNNotificationContent>?

    override open func didReceive(_ request: UNNotificationRequest,
                                  withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let pending = PendingNotification(content: request.content, handler: contentHandler)
        self.pending = pending
        // Read everything from the request now: only Sendable values go into the task.
        let deliveryID = DeliveryReceipt.deliveryID(in: request.content.userInfo)
        let confirmer = OqtoNotificationService.liveConfirmer()
        Task {
            if let deliveryID, let confirmer { await confirmer.confirm(deliveryID) }
            pending.finish()
        }
    }

    override open func serviceExtensionTimeWillExpire() {
        pending?.finish()
    }
}

/// For an app that already has its own Notification Service Extension.
public enum OqtoNotificationService {
    /// Confirms the delivery if `request` is an oqto push; does nothing for other pushes. Call it
    /// in `didReceive(_:withContentHandler:)` before calling the content handler. Never throws:
    /// failures are logged and the notification should be shown anyway.
    ///
    /// Reads `OqtoPublishableKey` and `OqtoBaseURL` from the extension's Info.plist.
    public static func confirmDelivery(of request: UNNotificationRequest) async {
        guard let deliveryID = DeliveryReceipt.deliveryID(in: request.content.userInfo),
              let confirmer = liveConfirmer()
        else { return }
        await confirmer.confirm(deliveryID)
    }

    /// The confirmer for this extension, or nil (logged) when its Info.plist settings are wrong.
    static func liveConfirmer(info: [String: Any]? = Bundle.main.infoDictionary) -> DeliveryConfirmer? {
        switch ExtensionSettings.configuration(from: info) {
        case let .success(config):
            return DeliveryConfirmer(config: config, transport: LiveTransport(timeout: DeliveryConfirmer.timeout))
        case let .failure(problem):
            logger.error("oqto delivery confirmation is off: \(problem.description, privacy: .public)")
            return nil
        }
    }
}
