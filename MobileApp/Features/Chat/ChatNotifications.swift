import Foundation
import Intents
import UIKit
import UserNotifications

/// The parts of chat that live outside the app's screens: the Reply and Mark as Read
/// buttons on a notification, the number on the app icon, and what Siri learns.
enum ChatNotifications {
    static func registerCategories(center: UNUserNotificationCenter = .current()) {
        center.setNotificationCategories([category])
    }

    static var category: UNNotificationCategory {
        let reply = UNTextInputNotificationAction(
            identifier: ChatPush.replyAction, title: "Reply", options: [],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let read = UNNotificationAction(
            identifier: ChatPush.markReadAction, title: "Mark as Read", options: [],
            icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        return UNNotificationCategory(
            identifier: ChatPush.category, actions: [reply, read], intentIdentifiers: ["INSendMessageIntent"],
            hiddenPreviewsBodyPlaceholder: "New message", options: [])
    }

    /// What a tap on a chat notification asks for.
    enum Action: Equatable {
        case open
        case reply(String)
        case markRead

        init(actionIdentifier: String, typedText: String?) {
            switch actionIdentifier {
            case ChatPush.replyAction:
                let text = (typedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                self = text.isEmpty ? .open : .reply(text)
            case ChatPush.markReadAction: self = .markRead
            default: self = .open
            }
        }
    }

    /// True when the notification's button was dealt with here and the app should not open a screen.
    static func handle(_ response: UNNotificationResponse) async -> Bool {
        let content = response.notification.request.content
        guard let push = ChatPush(userInfo: content.userInfo) else { return false }
        let action = Action(actionIdentifier: response.actionIdentifier,
                            typedText: (response as? UNTextInputNotificationResponse)?.userText)
        if action == .open { return false }
        guard let client = await AppServices.signedInClient else {
            await notifyFailure(push, text: "Sign in to Gristmill to answer messages.", userInfo: content.userInfo)
            return true
        }
        switch action {
        case .reply(let text):
            do {
                try await send(text, toConversation: push.conversationId, client: client)
                await markRead(push, client: client)
            } catch {
                await notifyFailure(push, text: "Your reply wasn’t sent: “\(text)”. Tap to try again.", userInfo: content.userInfo)
            }
        case .markRead:
            await markRead(push, client: client)
        case .open:
            break
        }
        await refreshBadge(client: client)
        await MainActor.run { NotificationCenter.default.post(name: .chatActivity, object: push.conversationId) }
        return true
    }

    @discardableResult
    static func send(_ text: String, toConversation id: Int, client: APIClient) async throws -> ChatMessage {
        let request = ChatSendRequest(text: text, attachments: [], clientToken: UUID().uuidString)
        return try await ChatAPI.post(ChatAPI.messages(id), request, client: client)
    }

    private static func markRead(_ push: ChatPush, client: APIClient) async {
        let _: ChatReadResponse? = try? await ChatAPI.post(
            "\(ChatAPI.conversation(push.conversationId))/read", ChatReadRequest(lastMessageId: nil), client: client)
        clearDelivered(conversationId: push.conversationId)
    }

    private static func notifyFailure(_ push: ChatPush, text: String, userInfo: [AnyHashable: Any]) async {
        let content = UNMutableNotificationContent()
        content.title = push.isDirect ? push.senderName : push.conversationName
        content.body = text
        content.sound = .default
        content.threadIdentifier = push.threadIdentifier
        content.userInfo = ["deeplink": ["module": "chat", "id": push.conversationId]]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Badge and delivered notifications

    static func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count)) { _ in }
    }

    static func refreshBadge(client: APIClient) async {
        guard let list: ChatConversationList = try? await client.send(Endpoint(path: ChatAPI.conversations, method: "GET")) else { return }
        setBadge(list.items.reduce(0) { $0 + ($1.muted ? 0 : $1.unreadCount) })
    }

    /// Reading a conversation anywhere clears its notifications from the lock screen.
    static func clearDelivered(conversationId: Int, center: UNUserNotificationCenter = .current()) {
        let thread = ChatPush.threadIdentifier(conversationId)
        center.getDeliveredNotifications { delivered in
            let ids = delivered.filter { $0.request.content.threadIdentifier == thread }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: Siri suggestions

    /// Tells iOS who this person just wrote to, so the conversation is suggested later.
    static func donateSent(to conversation: ChatConversation, text: String) {
        let intent = ChatMessagingIntent.outgoing(
            conversationId: conversation.id, name: conversation.kind == .dm ? conversation.name : conversation.title,
            isDirect: conversation.kind == .dm, otherPartnerId: conversation.otherPartnerId, isBot: conversation.isBot, text: text)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        interaction.donate(completion: nil)
    }
}
