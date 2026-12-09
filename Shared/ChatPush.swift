import Foundation
import Intents
import UIKit

/// What a chat push carries, shared by the app and its notification extension.
struct ChatPush: Equatable {
    static let category = "CHAT_MESSAGE"
    static let replyAction = "CHAT_REPLY"
    static let markReadAction = "CHAT_MARK_READ"

    let conversationId: Int
    /// Empty for a direct message.
    let conversationName: String
    let kind: String
    let messageId: Int?
    let senderId: Int
    let senderName: String
    let senderIsBot: Bool
    let text: String
    let mention: Bool

    var isDirect: Bool { kind == "dm" }
    var threadIdentifier: String { Self.threadIdentifier(conversationId) }
    static func threadIdentifier(_ conversationId: Int) -> String { "chat-\(conversationId)" }

    /// The conversation a "chat-12" identifier points at.
    static func conversationId(fromIdentifier identifier: String?) -> Int? {
        guard let identifier, identifier.hasPrefix("chat-") else { return nil }
        return Int(identifier.dropFirst(5))
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let chat = userInfo["chat"] as? [String: Any],
              let conversationId = (chat["conversation_id"] as? NSNumber)?.intValue, conversationId > 0 else { return nil }
        self.conversationId = conversationId
        conversationName = chat["conversation_name"] as? String ?? ""
        kind = chat["kind"] as? String ?? "dm"
        messageId = (chat["message_id"] as? NSNumber)?.intValue
        senderId = (chat["sender_id"] as? NSNumber)?.intValue ?? 0
        senderName = (chat["sender_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Someone"
        senderIsBot = (chat["sender_is_bot"] as? NSNumber)?.boolValue ?? false
        text = chat["text"] as? String ?? ""
        mention = (chat["mention"] as? NSNumber)?.boolValue ?? false
    }

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }
}

/// Initials on a colored circle: the same face a person has inside the app.
enum ChatPushAvatar {
    private static let palette: [UIColor] = [.systemBlue, .systemTeal, .systemIndigo, .systemOrange, .systemPink, .systemGreen, .systemPurple, .systemBrown]

    static func color(for name: String) -> UIColor {
        // Stable per name, so a person keeps one color everywhere.
        let total = name.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 9973 }
        return palette[total % palette.count]
    }

    static func png(name: String, symbol: String? = nil, side: CGFloat = 120) -> Data? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let tint = color(for: name)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            tint.setFill()
            UIBezierPath(ovalIn: rect).fill()
            if let symbol, let glyph = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.42, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                glyph.draw(at: CGPoint(x: (side - glyph.size.width) / 2, y: (side - glyph.size.height) / 2))
                return
            }
            let text = initials(name) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: side * 0.4, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
        }.pngData()
    }

    private static func initials(_ name: String) -> String { ChatPush.initials(name) }
}

/// Describes chat messages to iOS the way a texting app does, so notifications show the
/// sender's face and Siri learns who this person talks to.
enum ChatMessagingIntent {
    static func person(id: Int, name: String, isBot: Bool = false, isMe: Bool = false) -> INPerson {
        let handle = INPersonHandle(value: "partner-\(id)", type: .unknown)
        let image = ChatPushAvatar.png(name: name, symbol: isBot ? "sparkles" : nil).map { INImage(imageData: $0) }
        return INPerson(personHandle: handle, nameComponents: nil, displayName: name, image: image,
                        contactIdentifier: nil, customIdentifier: "partner-\(id)", isMe: isMe)
    }

    static var me: INPerson {
        INPerson(personHandle: INPersonHandle(value: "me", type: .unknown), nameComponents: nil, displayName: nil,
                 image: nil, contactIdentifier: nil, customIdentifier: "me", isMe: true)
    }

    /// A message someone sent to this person.
    static func incoming(_ push: ChatPush) -> INSendMessageIntent {
        let sender = person(id: push.senderId, name: push.senderName, isBot: push.senderIsBot)
        let intent = INSendMessageIntent(
            recipients: push.isDirect ? [me] : [me, sender],
            outgoingMessageType: .outgoingMessageText,
            content: push.text,
            speakableGroupName: push.isDirect ? nil : INSpeakableString(spokenPhrase: push.conversationName),
            conversationIdentifier: push.threadIdentifier,
            serviceName: nil,
            sender: sender,
            attachments: nil
        )
        if !push.isDirect, let data = ChatPushAvatar.png(name: push.conversationName, symbol: push.kind == "channel" ? "number" : "person.2.fill") {
            intent.setImage(INImage(imageData: data), forParameterNamed: \.speakableGroupName)
        }
        return intent
    }

    /// A message this person sent, donated so Siri suggests the conversation again.
    static func outgoing(conversationId: Int, name: String, isDirect: Bool, otherPartnerId: Int?, isBot: Bool, text: String) -> INSendMessageIntent {
        let recipient = person(id: otherPartnerId ?? -conversationId, name: name, isBot: isBot)
        return INSendMessageIntent(
            recipients: [recipient],
            outgoingMessageType: .outgoingMessageText,
            content: text,
            speakableGroupName: isDirect ? nil : INSpeakableString(spokenPhrase: name),
            conversationIdentifier: ChatPush.threadIdentifier(conversationId),
            serviceName: nil,
            sender: nil,
            attachments: nil
        )
    }
}
