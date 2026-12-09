import Foundation

/// One open conversation: its messages, what is being sent, and polling for what is new.
///
/// The app signs in with a token and cannot use Odoo's live bus, so while a conversation is
/// on screen it asks the server for anything newer every few seconds. Push covers the rest.
@MainActor
final class ChatThreadModel: ObservableObject {
    static let pageSize = 50
    /// Every Nth poll reloads the newest page, which also picks up edits, removals and reactions.
    static let fullRefreshEvery = 5

    let conversationId: Int
    @Published private(set) var conversation: ChatConversation?
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var pending: [ChatPendingMessage] = []
    @Published private(set) var hasMore = false
    @Published private(set) var working: [String] = []
    /// The assistant's reply while it is being written, revealed a little at a time. Nil when
    /// nothing is streaming; the finished reply arrives as an ordinary message and replaces it.
    @Published private(set) var streaming: ChatDraft?
    @Published private(set) var seenMessageId: Int?
    @Published private(set) var firstUnreadId: Int?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var connectionTrouble = false
    @Published private(set) var busy = false
    @Published var errorMessage: String?
    @Published var actionMessage: String?

    /// Called with the newest message whenever the conversation moves, so the list stays current.
    var onActivity: (@MainActor (ChatMessage) -> Void)?
    var onRead: (@MainActor () -> Void)?

    private var pollCount = 0
    private var isPolling = false
    private var failedPolls = 0
    private var lastReadId = 0
    private var streamTarget: ChatDraft?
    private var revealTask: Task<Void, Never>?

    init(conversationId: Int, conversation: ChatConversation? = nil) {
        self.conversationId = conversationId
        self.conversation = conversation
    }

    var rows: [ChatRow] { ChatTimeline.rows(messages: messages, pending: pending, firstUnreadId: firstUnreadId) }
    var lastMessageId: Int? { messages.last?.id }
    var canPost: Bool { conversation?.isMember ?? true }
    /// Assistant replies are formatted; staff text is shown exactly as typed.
    func rendersMarkdown(_ message: ChatMessage) -> Bool { message.author?.isBot == true }

    // MARK: Loading

    func load(client: APIClient) async {
        do {
            let page: ChatMessagePage = try await client.send(Endpoint(
                path: ChatAPI.messages(conversationId), method: "GET",
                queryItems: [URLQueryItem(name: "limit", value: String(Self.pageSize))]))
            let firstLoad = !hasLoaded
            messages = firstLoad ? page.items : ChatTimeline.merge(messages, with: page.items)
            if firstLoad {
                hasMore = page.hasMore
                // Mark where the unread ones begin, but only when someone else wrote them.
                if page.unreadCount > 0, let marker = page.firstUnreadId,
                   let first = page.items.first(where: { $0.id >= marker && $0.kind == .message }), !first.isMine {
                    firstUnreadId = first.id
                }
            }
            apply(page)
            hasLoaded = true
            errorMessage = nil
        } catch {
            if !Self.isCancellation(error) {
                errorMessage = ChatAPI.message(for: error, fallback: "Couldn’t load this conversation.")
            }
        }
        await markRead(client: client)
        await loadConversation(client: client)
    }

    /// Members, mute state and whether I have joined. The list row is enough to start with.
    func loadConversation(client: APIClient) async {
        let detail: ChatConversation? = try? await client.send(Endpoint(path: ChatAPI.conversation(conversationId), method: "GET"))
        if let detail { conversation = detail }
    }

    func loadOlder(client: APIClient) async {
        guard hasMore, !isLoadingOlder, let first = messages.first else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page: ChatMessagePage = try await client.send(Endpoint(
                path: ChatAPI.messages(conversationId), method: "GET",
                queryItems: [URLQueryItem(name: "before", value: String(first.id)),
                             URLQueryItem(name: "limit", value: String(Self.pageSize))]))
            messages = ChatTimeline.merge(messages, with: page.items)
            hasMore = page.hasMore
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t load earlier messages.")
        }
    }

    /// Returns true when someone else's message arrived.
    @discardableResult
    func poll(client: APIClient) async -> Bool {
        guard hasLoaded, !isPolling else { return false }
        isPolling = true
        defer { isPolling = false }
        pollCount += 1
        let full = pollCount % Self.fullRefreshEvery == 0 || messages.isEmpty
        var query = [URLQueryItem(name: "limit", value: String(Self.pageSize))]
        if !full, let last = lastMessageId { query.append(URLQueryItem(name: "after", value: String(last))) }
        do {
            let page: ChatMessagePage = try await client.send(Endpoint(path: ChatAPI.messages(conversationId), method: "GET", queryItems: query))
            let known = Set(messages.map(\.id))
            let arrived = page.items.filter { !known.contains($0.id) }
            messages = ChatTimeline.merge(messages, with: page.items)
            apply(page)
            failedPolls = 0
            connectionTrouble = false
            let fromOthers = arrived.contains { !$0.isMine && $0.kind == .message }
            if !arrived.isEmpty { await markRead(client: client) }
            return fromOthers
        } catch {
            if !Self.isCancellation(error) {
                failedPolls += 1
                connectionTrouble = failedPolls >= 2
            }
            return false
        }
    }

    /// Poll about once a second while a reply streams, a little slower before its first words.
    var pollInterval: Duration {
        if streamTarget != nil { return .milliseconds(900) }
        return .seconds(working.isEmpty ? 4 : 2)
    }

    private func stream(_ draft: ChatDraft?) {
        streamTarget = draft
        guard let draft else {
            revealTask?.cancel()
            revealTask = nil
            if streaming != nil { streaming = nil }
            return
        }
        guard revealTask == nil else { return }
        revealTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let target = self.streamTarget else { return }
                let next = ChatStream.advance(shown: self.streaming?.text ?? "", target: target.text)
                if next != self.streaming?.text { self.streaming = ChatDraft(name: target.name, text: next) }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func apply(_ page: ChatMessagePage) {
        working = page.working
        stream(page.drafts.first)
        if let seen = page.seenMessageId { seenMessageId = max(seen, seenMessageId ?? 0) }
        if let newest = messages.last(where: { $0.kind == .message }) { onActivity?(newest) }
    }

    func markRead(client: APIClient) async {
        guard let last = lastMessageId, last > lastReadId, conversation?.isMember ?? true else { return }
        do {
            let _: ChatReadResponse = try await ChatAPI.post(
                "\(ChatAPI.conversation(conversationId))/read", ChatReadRequest(lastMessageId: last), client: client)
            lastReadId = last
            onRead?()
        } catch {
            // Unread state corrects itself on the next successful poll.
        }
    }

    // MARK: Sending

    func send(text: String, uploads: [ChatUpload] = [], client: APIClient) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !uploads.isEmpty else { return }
        let item = ChatPendingMessage(token: UUID().uuidString, text: trimmed, uploads: uploads, createdAt: Date(), failure: nil)
        pending.append(item)
        firstUnreadId = nil
        await deliver(item, client: client)
    }

    func retry(_ item: ChatPendingMessage, client: APIClient) async {
        guard let index = pending.firstIndex(where: { $0.token == item.token }) else { return }
        pending[index].failure = nil
        await deliver(pending[index], client: client)
    }

    func discard(_ item: ChatPendingMessage) { pending.removeAll { $0.token == item.token } }

    private func deliver(_ item: ChatPendingMessage, client: APIClient) async {
        do {
            let request = ChatSendRequest(text: item.text.isEmpty ? nil : item.text, attachments: item.uploads, clientToken: item.token)
            let message: ChatMessage = try await ChatAPI.post(ChatAPI.messages(conversationId), request, client: client)
            pending.removeAll { $0.token == item.token }
            messages = ChatTimeline.merge(messages, with: [message])
            lastReadId = max(lastReadId, message.id)
            if conversation?.isMember == false { conversation?.isMember = true }
            onActivity?(message)
            if let conversation { ChatNotifications.donateSent(to: conversation, text: item.text) }
        } catch {
            guard let index = pending.firstIndex(where: { $0.token == item.token }) else { return }
            pending[index].failure = ChatAPI.message(for: error, fallback: "Not sent.")
        }
    }

    // MARK: Message actions

    func toggleReaction(_ emoji: String, on message: ChatMessage, client: APIClient) async {
        let mine = message.reactions.first { $0.emoji == emoji }?.mine ?? false
        do {
            let updated: ChatMessage = try await ChatAPI.post(
                "\(ChatAPI.message(conversationId, message.id))/reactions", ChatReactionRequest(emoji: emoji, add: !mine), client: client)
            messages = ChatTimeline.merge(messages, with: [updated])
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t save your reaction.")
        }
    }

    func delete(_ message: ChatMessage, client: APIClient) async {
        do {
            let updated: ChatMessage = try await client.send(Endpoint(path: ChatAPI.message(conversationId, message.id), method: "DELETE"))
            messages = ChatTimeline.merge(messages, with: [updated])
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t remove this message.")
        }
    }

    // MARK: Conversation actions

    func join(client: APIClient) async {
        await conversationAction(client: client, failure: "Couldn’t join this channel.") {
            try await client.send(Endpoint(path: "\(ChatAPI.conversation(self.conversationId))/join", method: "POST"))
        }
    }

    func setMuted(_ muted: Bool, client: APIClient) async {
        await conversationAction(client: client, failure: "Couldn’t change notifications.") {
            try await ChatAPI.post("\(ChatAPI.conversation(self.conversationId))/mute", ChatMuteRequest(muted: muted), client: client)
        }
    }

    func addMembers(_ partnerIds: [Int], client: APIClient) async {
        await conversationAction(client: client, failure: "Couldn’t add people.") {
            try await ChatAPI.post("\(ChatAPI.conversation(self.conversationId))/members", ChatAddMembersRequest(partnerIds: partnerIds), client: client)
        }
    }

    /// Returns true when the user has left, so the screen can close.
    func leave(client: APIClient) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            try await client.sendNoResponse(Endpoint(path: "\(ChatAPI.conversation(conversationId))/leave", method: "POST"))
            return true
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t leave this conversation.")
            return false
        }
    }

    private func conversationAction(client: APIClient, failure: String, _ work: () async throws -> ChatConversation) async {
        busy = true
        defer { busy = false }
        do {
            conversation = try await work()
            actionMessage = nil
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: failure)
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
