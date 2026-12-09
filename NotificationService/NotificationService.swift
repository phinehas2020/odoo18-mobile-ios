import Intents
import UserNotifications

/// Runs when a chat push arrives and turns it into a message-style notification:
/// the sender's name and face up top, the channel underneath, the text as the body.
final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        original = request.content
        guard let push = ChatPush(userInfo: request.content.userInfo) else {
            contentHandler(request.content)
            return
        }
        let intent = ChatMessagingIntent.incoming(push)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate { [weak self] _ in
            guard let self, let deliver = self.contentHandler else { return }
            self.contentHandler = nil
            do {
                let updated = try request.content.updating(from: intent)
                // iOS now shows who sent it, so the body is just what they wrote.
                if let styled = updated.mutableCopy() as? UNMutableNotificationContent, !push.text.isEmpty {
                    styled.body = push.mention ? "Mentioned you: \(push.text)" : push.text
                    deliver(styled)
                } else {
                    deliver(updated)
                }
            } catch {
                deliver(request.content)   // the plain notification the server wrote still reads fine
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        guard let contentHandler, let original else { return }
        self.contentHandler = nil
        contentHandler(original)
    }
}
