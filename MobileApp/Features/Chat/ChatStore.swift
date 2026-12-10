import Foundation
import SwiftUI
import UIKit

enum ChatAPI {
    static let base = "/api/v1/chat"
    static let conversations = "\(base)/conversations"
    static func conversation(_ id: Int) -> String { "\(conversations)/\(id)" }
    static func messages(_ id: Int) -> String { "\(conversations)/\(id)/messages" }
    static func message(_ id: Int, _ messageId: Int) -> String { "\(messages(id))/\(messageId)" }
    static func attachment(_ id: Int) -> String { "\(base)/attachments/\(id)" }

    static func post<Body: Encodable, Response: Decodable>(_ path: String, _ body: Body, client: APIClient) async throws -> Response {
        try await client.send(Endpoint(path: path, method: "POST", body: try DateCoding.encoder.encode(body)))
    }

    static func message(for error: Error, fallback: String) -> String {
        if case APIError.rejected(_, let message) = error { return message }
        if case APIError.httpStatus(404) = error { return "This conversation is no longer available." }
        return fallback + " " + APIClient.failureMessage(error)
    }
}

/// Which conversation is on screen, so a push for it does not also show a banner.
enum ChatPresence {
    @MainActor static var activeConversationId: Int?
}

extension Notification.Name {
    /// A chat push arrived while the app was open; lists and open conversations refresh right away.
    static let chatActivity = Notification.Name("chatActivity")
}

/// The conversation list, shared by the Chat tab, its badge and every open conversation.
@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var conversations: [ChatConversation] = []
    @Published private(set) var me: ChatPerson?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    /// False until this server has answered the chat API once. The tab stays hidden on servers without it.
    @Published private(set) var isAvailable: Bool
    /// Text typed but not sent, kept per conversation while the app is open.
    var drafts: [Int: String] = [:]

    private let defaults: UserDefaults
    private static let availableKey = "chatAvailableOnServer"
    private var generation = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isAvailable = defaults.bool(forKey: Self.availableKey)
    }

    var unreadTotal: Int { conversations.reduce(0) { $0 + ($1.muted ? 0 : $1.unreadCount) } }

    func load(client: APIClient) async {
        generation += 1
        let current = generation
        isLoading = true
        defer { if current == generation { isLoading = false } }
        do {
            let response: ChatConversationList = try await client.send(Endpoint(path: ChatAPI.conversations, method: "GET"))
            guard current == generation else { return }
            conversations = response.items
            me = response.me
            errorMessage = nil
            hasLoaded = true
            setAvailable(true)
            ChatNotifications.setBadge(unreadTotal)
            ChatIntentData.noteRecipients(response.items)
        } catch {
            guard current == generation else { return }
            if case APIError.httpStatus(404) = error {
                setAvailable(false)
                errorMessage = "Chat isn’t enabled on this Odoo server yet. Ask your administrator to install Mobile API Chat."
            } else if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                errorMessage = ChatAPI.message(for: error, fallback: "Couldn’t load your conversations.")
            }
        }
    }

    private func setAvailable(_ value: Bool) {
        guard isAvailable != value else { return }
        isAvailable = value
        defaults.set(value, forKey: Self.availableKey)
    }

    /// A chat notification can only come from a server that has chat, so show the tab right away.
    func noteChatPush() { setAvailable(true) }

    func reset() {
        generation += 1
        conversations = []
        me = nil
        hasLoaded = false
        errorMessage = nil
        drafts = [:]
        ChatNotifications.setBadge(0)
        ChatIntentData.clear()
    }

    func conversation(_ id: Int) -> ChatConversation? { conversations.first { $0.id == id } }

    /// Adds a conversation the user just opened, created or joined, or refreshes its row.
    func upsert(_ conversation: ChatConversation) {
        var row = conversation
        row.members = []
        if let index = conversations.firstIndex(where: { $0.id == row.id }) {
            if row.lastMessage == nil { row.lastMessage = conversations[index].lastMessage }
            conversations[index] = row
        } else if row.isMember {
            conversations.insert(row, at: 0)
        }
    }

    func remove(id: Int) { conversations.removeAll { $0.id == id } }

    func markRead(_ id: Int) {
        guard let index = conversations.firstIndex(where: { $0.id == id }), conversations[index].unreadCount != 0 else { return }
        conversations[index].unreadCount = 0
        ChatNotifications.setBadge(unreadTotal)
        ChatNotifications.clearDelivered(conversationId: id)
    }

    /// Keeps the list preview current for messages seen in an open conversation.
    func notePreview(_ id: Int, message: ChatMessage) {
        guard message.kind == .message, let index = conversations.firstIndex(where: { $0.id == id }),
              (conversations[index].lastMessage?.id ?? 0) <= message.id else { return }
        let text = message.text.isEmpty ? (message.attachments.contains { $0.isImage } ? "Photo" : (message.attachments.isEmpty ? "" : "File")) : message.text
        // Called on every refresh of an open conversation: only publish when something moved.
        var row = conversations[index]
        row.lastMessage = ChatPreview(id: message.id, text: text, date: message.date,
                                      authorName: message.author?.name ?? "", isMine: message.isMine)
        row.lastActivity = message.date ?? row.lastActivity
        if row != conversations[index] { conversations[index] = row }
    }

    // MARK: Sections

    struct ListSection: Identifiable, Equatable {
        let id: String
        let title: String
        var items: [ChatConversation]
    }

    func sections(matching search: String) -> [ListSection] {
        Self.sections(conversations, matching: search)
    }

    static func sections(_ conversations: [ChatConversation], matching search: String) -> [ListSection] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = needle.isEmpty ? conversations : conversations.filter { $0.name.localizedCaseInsensitiveContains(needle) }
        let groups: [(String, String, (ChatConversation) -> Bool)] = [
            ("assistant", "Assistant", { $0.isBot }),
            ("channels", "Channels", { !$0.isBot && $0.kind != .dm }),
            ("dms", "Direct messages", { !$0.isBot && $0.kind == .dm }),
        ]
        return groups.compactMap { (group) -> ListSection? in
            let (id, title, belongs) = group
            let items = visible.filter(belongs)
            return items.isEmpty ? nil : ListSection(id: id, title: title, items: items)
        }
    }
}

/// Downloads chat photos with the signed-in session and keeps thumbnails in memory.
@MainActor
final class ChatImageLoader {
    static let shared = ChatImageLoader()
    private let cache = NSCache<NSNumber, UIImage>()
    private var inFlight: [Int: Task<UIImage?, Never>] = [:]

    init() { cache.countLimit = 150 }

    func cached(_ id: Int) -> UIImage? { cache.object(forKey: NSNumber(value: id)) }

    func thumbnail(_ id: Int, client: APIClient) async -> UIImage? {
        if let image = cached(id) { return image }
        if let task = inFlight[id] { return await task.value }
        let task = Task<UIImage?, Never> {
            let endpoint = Endpoint(path: ChatAPI.attachment(id), method: "GET",
                                    queryItems: [URLQueryItem(name: "thumbnail", value: "true")])
            guard let data = try? await client.sendData(endpoint) else { return nil }
            return UIImage(data: data)
        }
        inFlight[id] = task
        let image = await task.value
        inFlight[id] = nil
        if let image { cache.setObject(image, forKey: NSNumber(value: id)) }
        return image
    }

    /// Full file in a temporary location, for Quick Look and sharing.
    func file(_ attachment: ChatAttachment, client: APIClient) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(attachment.id)", isDirectory: true)
        let safeName = attachment.name.replacingOccurrences(of: "/", with: "-")
        let url = folder.appendingPathComponent(safeName.isEmpty ? "file" : safeName)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let data = try await client.sendData(Endpoint(path: ChatAPI.attachment(attachment.id), method: "GET"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum ChatImageEncoder {
    static let maxDimension: CGFloat = 2048

    /// A JPEG small enough to send over warehouse Wi-Fi, large enough to read a label.
    static func jpeg(from image: UIImage, maxDimension: CGFloat = maxDimension, quality: CGFloat = 0.72) -> Data? {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, maxDimension / longest)
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: quality)
    }

    static func upload(from image: UIImage, index: Int = 1, now: Date = Date()) -> ChatUpload? {
        guard let data = jpeg(from: image) else { return nil }
        let stamp = Int(now.timeIntervalSince1970)
        return ChatUpload(name: "photo-\(stamp)-\(index).jpg", dataBase64: data.base64EncodedString())
    }
}
