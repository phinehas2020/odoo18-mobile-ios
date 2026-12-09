import AppIntents
import Foundation

/// Someone or somewhere a message can go: an existing conversation, or a coworker
/// this person has not written to yet.
struct ChatRecipientEntity: AppEntity, Identifiable, Hashable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Conversation")
    static let defaultQuery = ChatRecipientQuery()

    enum Target: Equatable {
        case conversation(Int)
        case person(Int)
    }

    /// "c12" for conversation 12, "p7" for the coworker with partner id 7.
    let id: String
    let name: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }

    var target: Target? { Self.target(for: id) }

    static func target(for id: String) -> Target? {
        guard let number = Int(id.dropFirst()), number > 0 else { return nil }
        switch id.first {
        case "c": return .conversation(number)
        case "p": return .person(number)
        default: return nil
        }
    }

    init(conversation: ChatConversation) {
        id = "c\(conversation.id)"
        name = conversation.name
        switch conversation.kind {
        case .channel: detail = "Channel"
        case .group: detail = "Private group"
        case .dm: detail = conversation.isBot ? "Assistant" : "Direct message"
        }
    }

    init(person: ChatPerson) {
        id = "p\(person.partnerId)"
        name = person.name
        detail = person.isBot ? "Assistant" : (person.title.isEmpty ? "Coworker" : person.title)
    }

    /// Conversations first, then coworkers who do not have a direct message yet.
    static func merge(conversations: [ChatConversation], people: [ChatPerson]) -> [ChatRecipientEntity] {
        let joined = conversations.filter(\.isMember)
        let alreadyTalking = Set(joined.filter { $0.kind == .dm }.compactMap(\.otherPartnerId))
        return joined.map(ChatRecipientEntity.init(conversation:))
            + people.filter { !alreadyTalking.contains($0.partnerId) }.map(ChatRecipientEntity.init(person:))
    }

    /// Best matches for what Siri heard: exact name, then a word that starts with it, then anywhere.
    static func search(_ all: [ChatRecipientEntity], for spoken: String) -> [ChatRecipientEntity] {
        let needle = spoken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        guard !needle.isEmpty else { return all }
        func rank(_ entity: ChatRecipientEntity) -> Int? {
            let name = entity.name.lowercased()
            if name == needle { return 0 }
            if name.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { return 1 }
            if name.contains(needle) { return 2 }
            return nil
        }
        return all.compactMap { entity in rank(entity).map { ($0, entity) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }
}

enum ChatIntentError: Error, CustomLocalizedStringResourceConvertible {
    case signedOut
    case notFound
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .signedOut: return "Open Gristmill and sign in first."
        case .notFound: return "That conversation is no longer available."
        case .failed(let message): return "\(message)"
        }
    }
}

/// What Siri and Shortcuts can pick from. Kept briefly so one request does not load the list twice.
@MainActor
enum ChatIntentData {
    private static var cached: (at: Date, conversations: [ChatConversation], people: [ChatPerson])?
    private static var announcedNames: [String] = []

    static func client() throws -> APIClient {
        guard let client = AppServices.signedInClient else { throw ChatIntentError.signedOut }
        return client
    }

    static func load(maxAge: TimeInterval = 60) async throws -> (conversations: [ChatConversation], people: [ChatPerson]) {
        if let cached, Date().timeIntervalSince(cached.at) < maxAge { return (cached.conversations, cached.people) }
        let client = try client()
        do {
            let list: ChatConversationList = try await client.send(Endpoint(path: ChatAPI.conversations, method: "GET"))
            let people: ChatPeopleResponse = try await client.send(Endpoint(path: "\(ChatAPI.base)/people", method: "GET"))
            cached = (Date(), list.items, people.items)
            return (list.items, people.items)
        } catch {
            throw ChatIntentError.failed(ChatAPI.message(for: error, fallback: "Couldn’t reach Gristmill chat."))
        }
    }

    static func recipients() async throws -> [ChatRecipientEntity] {
        let data = try await load()
        return ChatRecipientEntity.merge(conversations: data.conversations, people: data.people)
    }

    /// Every recipient, including coworkers who already have a direct message, so saved shortcuts keep working.
    static func everyRecipient() async throws -> [ChatRecipientEntity] {
        let data = try await load()
        return data.conversations.map(ChatRecipientEntity.init(conversation:)) + data.people.map(ChatRecipientEntity.init(person:))
    }

    /// Siri is told the names again whenever the conversation list changes.
    static func noteRecipients(_ conversations: [ChatConversation]) {
        let names = conversations.map(\.name).sorted()
        guard names != announcedNames else { return }
        announcedNames = names
        cached = nil
        ChatShortcuts.updateAppShortcutParameters()
    }

    static func clear() {
        cached = nil
        announcedNames = []
    }

    /// The conversation to post in, opening a direct message first when needed.
    static func conversationId(for recipient: ChatRecipientEntity) async throws -> Int {
        switch recipient.target {
        case .conversation(let id):
            return id
        case .person(let partnerId):
            do {
                let conversation: ChatConversation = try await ChatAPI.post(
                    "\(ChatAPI.base)/dms", ChatOpenDMRequest(partnerIds: [partnerId]), client: try client())
                cached = nil
                return conversation.id
            } catch let error as ChatIntentError {
                throw error
            } catch {
                throw ChatIntentError.failed(ChatAPI.message(for: error, fallback: "Couldn’t start that conversation."))
            }
        case nil:
            throw ChatIntentError.notFound
        }
    }
}

struct ChatRecipientQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ChatRecipientEntity] {
        let all = try await ChatIntentData.everyRecipient()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [ChatRecipientEntity] {
        ChatRecipientEntity.search(try await ChatIntentData.recipients(), for: string)
    }

    func suggestedEntities() async throws -> [ChatRecipientEntity] {
        try await ChatIntentData.recipients()
    }
}

/// "Message Ben in Gristmill": sends without opening the app.
struct SendChatMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Message"
    static let description = IntentDescription("Send a message to a coworker or a channel in Gristmill chat.")
    static let openAppWhenRun = false

    @Parameter(title: "To", requestValueDialog: "Who do you want to message?")
    var recipient: ChatRecipientEntity

    @Parameter(title: "Message", requestValueDialog: "What do you want to say?")
    var message: String

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$recipient)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw $message.needsValueError("What do you want to say?") }
        let client = try ChatIntentData.client()
        let conversationId = try await ChatIntentData.conversationId(for: recipient)
        do {
            try await ChatNotifications.send(text, toConversation: conversationId, client: client)
        } catch {
            throw ChatIntentError.failed(ChatAPI.message(for: error, fallback: "Your message wasn’t sent."))
        }
        NotificationCenter.default.post(name: .chatActivity, object: conversationId)
        return .result(dialog: "Sent to \(recipient.name).")
    }
}

/// "Open Ben in Gristmill": jumps straight to a conversation.
struct OpenChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Conversation"
    static let description = IntentDescription("Open a conversation in Gristmill chat.")
    static let openAppWhenRun = true

    @Parameter(title: "Conversation", requestValueDialog: "Which conversation?")
    var recipient: ChatRecipientEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let conversationId = try await ChatIntentData.conversationId(for: recipient)
        AppServices.appState.deepLink = .chat(id: conversationId)
        return .result()
    }
}

struct ChatShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendChatMessageIntent(),
            phrases: [
                "Send a message in \(.applicationName)",
                "Send a \(.applicationName) message",
                "Message \(\.$recipient) in \(.applicationName)",
                "Message \(\.$recipient) on \(.applicationName)",
                "Text \(\.$recipient) in \(.applicationName)",
                "Send a message to \(\.$recipient) in \(.applicationName)",
            ],
            shortTitle: "Send Message",
            systemImageName: "bubble.left.and.bubble.right.fill"
        )
        AppShortcut(
            intent: OpenChatIntent(),
            phrases: [
                "Open chat in \(.applicationName)",
                "Open \(\.$recipient) in \(.applicationName)",
            ],
            shortTitle: "Open Conversation",
            systemImageName: "bubble.left"
        )
    }
}
