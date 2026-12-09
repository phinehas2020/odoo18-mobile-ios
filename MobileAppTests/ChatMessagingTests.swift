import Intents
import UserNotifications
import XCTest
@testable import MobileOdoo

/// The pieces that make chat behave like a texting app: push payloads, notification buttons and Siri.
final class ChatMessagingTests: XCTestCase {
    private func payload(kind: String = "channel", name: String = "#shipping", mention: Bool = false) -> [AnyHashable: Any] {
        let json = """
        {"aps":{"alert":{"title":"#shipping","body":"Anna Miller: Truck is here"},"category":"CHAT_MESSAGE","mutable-content":1,"badge":3},
         "deeplink":{"module":"chat","id":12},
         "chat":{"conversation_id":12,"conversation_name":"\(name)","kind":"\(kind)","message_id":88,"sender_id":7,
                 "sender_name":"Anna Miller","sender_is_bot":false,"text":"Truck is here","mention":\(mention)}}
        """
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [AnyHashable: Any]) ?? [:]
    }

    func testChatPushReadsWhatTheServerSends() throws {
        let push = try XCTUnwrap(ChatPush(userInfo: payload()))
        XCTAssertEqual(push.conversationId, 12)
        XCTAssertEqual(push.conversationName, "#shipping")
        XCTAssertEqual(push.messageId, 88)
        XCTAssertEqual(push.senderId, 7)
        XCTAssertEqual(push.senderName, "Anna Miller")
        XCTAssertEqual(push.text, "Truck is here")
        XCTAssertFalse(push.isDirect)
        XCTAssertFalse(push.mention)
        XCTAssertEqual(push.threadIdentifier, "chat-12")
        XCTAssertEqual(ChatPush.conversationId(fromIdentifier: push.threadIdentifier), 12)
        XCTAssertNil(ChatPush.conversationId(fromIdentifier: "task"))
    }

    func testOtherNotificationsAreNotTreatedAsChat() {
        XCTAssertNil(ChatPush(userInfo: ["aps": ["alert": "x"], "deeplink": ["module": "todo", "id": 4]]))
        XCTAssertNil(ChatPush(userInfo: ["chat": ["conversation_id": 0]]))
    }

    func testIncomingChannelMessageIsDescribedAsAGroupConversationFromItsSender() throws {
        let intent = ChatMessagingIntent.incoming(try XCTUnwrap(ChatPush(userInfo: payload())))
        XCTAssertEqual(intent.sender?.displayName, "Anna Miller")
        XCTAssertNotNil(intent.sender?.image, "The sender gets the same initials avatar as in the app")
        XCTAssertEqual(intent.speakableGroupName?.spokenPhrase, "#shipping")
        XCTAssertEqual(intent.conversationIdentifier, "chat-12")
        XCTAssertEqual(intent.content, "Truck is here")
        XCTAssertEqual(intent.recipients?.count, 2)
    }

    func testIncomingDirectMessageHasNoGroupName() throws {
        let intent = ChatMessagingIntent.incoming(try XCTUnwrap(ChatPush(userInfo: payload(kind: "dm", name: ""))))
        XCTAssertNil(intent.speakableGroupName)
        XCTAssertEqual(intent.recipients?.count, 1)
    }

    func testAvatarIsDrawnForNamesAndSymbols() {
        XCTAssertNotNil(ChatPushAvatar.png(name: "Anna Miller"))
        XCTAssertNotNil(ChatPushAvatar.png(name: "#shipping", symbol: "number"))
        XCTAssertEqual(ChatPushAvatar.color(for: "Anna Miller"), ChatPushAvatar.color(for: "Anna Miller"))
        XCTAssertEqual(ChatPush.initials("anna miller"), "AM")
    }

    func testNotificationOffersReplyAndMarkAsRead() {
        let category = ChatNotifications.category
        XCTAssertEqual(category.identifier, "CHAT_MESSAGE", "Must match the category the server sends")
        XCTAssertEqual(category.actions.map(\.identifier), [ChatPush.replyAction, ChatPush.markReadAction])
        XCTAssertTrue(category.actions.first is UNTextInputNotificationAction)
        XCTAssertEqual(category.intentIdentifiers, ["INSendMessageIntent"])
    }

    func testNotificationButtonsMapToActions() {
        typealias Action = ChatNotifications.Action
        XCTAssertEqual(Action(actionIdentifier: ChatPush.replyAction, typedText: "  On my way \n"), .reply("On my way"))
        XCTAssertEqual(Action(actionIdentifier: ChatPush.replyAction, typedText: "   "), .open, "An empty reply just opens the conversation")
        XCTAssertEqual(Action(actionIdentifier: ChatPush.markReadAction, typedText: nil), .markRead)
        XCTAssertEqual(Action(actionIdentifier: UNNotificationDefaultActionIdentifier, typedText: nil), .open)
    }

    func testSiriRecipientsListConversationsThenCoworkersWithoutOne() {
        let conversations = [
            ChatConversation(id: 12, kind: .channel, name: "shipping"),
            ChatConversation(id: 21, kind: .dm, name: "Ben Stone", otherPartnerId: 8),
            ChatConversation(id: 30, kind: .channel, name: "not joined", isMember: false),
        ]
        let people = [ChatPerson(partnerId: 8, name: "Ben Stone"), ChatPerson(partnerId: 9, name: "Dana Reed", title: "Packing")]
        let all = ChatRecipientEntity.merge(conversations: conversations, people: people)
        XCTAssertEqual(all.map(\.id), ["c12", "c21", "p9"])
        XCTAssertEqual(all.map(\.detail), ["Channel", "Direct message", "Packing"])
        XCTAssertEqual(all[0].target, .conversation(12))
        XCTAssertEqual(all[2].target, .person(9))
        XCTAssertNil(ChatRecipientEntity.target(for: "x4"))
        XCTAssertNil(ChatRecipientEntity.target(for: "c"))
    }

    func testSiriFindsRecipientsByFirstNameChannelNameOrFragment() {
        let all = ChatRecipientEntity.merge(
            conversations: [ChatConversation(id: 12, kind: .channel, name: "shipping"),
                            ChatConversation(id: 21, kind: .dm, name: "Ben Stone", otherPartnerId: 8)],
            people: [ChatPerson(partnerId: 9, name: "Benjamin Ship"), ChatPerson(partnerId: 10, name: "Ruben Hall")])
        XCTAssertEqual(ChatRecipientEntity.search(all, for: "Ben").map(\.id), ["c21", "p9", "p10"])
        XCTAssertEqual(ChatRecipientEntity.search(all, for: " #Shipping ").map(\.id), ["c12"])
        XCTAssertEqual(ChatRecipientEntity.search(all, for: "ben stone").first?.id, "c21")
        XCTAssertTrue(ChatRecipientEntity.search(all, for: "nobody").isEmpty)
        XCTAssertEqual(ChatRecipientEntity.search(all, for: "").count, 4)
    }

    func testPhoneReportsItsBuildSoTheServerKnowsItHasChat() {
        XCTAssertEqual(DeviceRegistrationService.appVersion(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "16"]), "1.0 (16)")
        XCTAssertEqual(DeviceRegistrationService.appVersion(info: ["CFBundleShortVersionString": "1.0"]), "1.0")
        XCTAssertNil(DeviceRegistrationService.appVersion(info: [:]))
    }
}
