import Foundation
import UIKit

/// The assistant's reply while it is being written. Kept apart from the conversation so that a new
/// word redraws one row, not the whole screen.
@MainActor
final class ChatStreamModel: ObservableObject {
    /// What has been revealed so far.
    @Published fileprivate(set) var text = ""
}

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
    /// What the screen shows, rebuilt only when a message, a pending send or the unread mark changes.
    @Published private(set) var rows: [ChatDisplayRow] = []
    private(set) var messages: [ChatMessage] = [] { didSet { rebuildRows() } }
    private(set) var pending: [ChatPendingMessage] = [] { didSet { rebuildRows() } }
    private(set) var firstUnreadId: Int? { didSet { rebuildRows() } }
    @Published private(set) var hasMore = false
    @Published private(set) var working: [String] = [] { didSet { rebuildRows() } }
    /// The assistant whose reply is being written right now, shown as its own row. Nil once the
    /// finished message has arrived; that message then finishes the typing itself.
    @Published private(set) var streamingName: String? { didSet { rebuildRows() } }
    /// The finished reply that is still being typed out, so the hand-over is not a jump.
    @Published private(set) var revealingMessageId: Int?
    let stream = ChatStreamModel()
    @Published private(set) var seenMessageId: Int?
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
    private var streamTarget: String?
    private var streamIsFinal = false
    private var missedDrafts = 0
    private var pacer = ChatStreamPacer()
    private var revealTask: Task<Void, Never>?
    /// Reactions being saved, per message, so a refresh that started earlier cannot undo a tap.
    private var savingReactions: [Int: Int] = [:]
    /// The row identity each active assistant holds, and the messages that inherited one.
    private var activityIds: [String: String] = [:]
    private var inheritedIds: [Int: String] = [:]
    private var activityCount = 0

    init(conversationId: Int, conversation: ChatConversation? = nil) {
        self.conversationId = conversationId
        self.conversation = conversation
    }

    deinit { revealTask?.cancel() }

    /// The reply being written, as shown right now. Nil when nothing is streaming.
    var streaming: ChatDraft? { streamingName.map { ChatDraft(name: $0, text: stream.text) } }
    var lastMessageId: Int? { messages.last?.id }
    var canPost: Bool { conversation?.isMember ?? true }
    /// Assistant replies are formatted; staff text is shown exactly as typed.
    func rendersMarkdown(_ message: ChatMessage) -> Bool { message.author?.isBot == true }

    private func rebuildRows() {
        var next = ChatTimeline.rows(messages: messages, pending: pending, firstUnreadId: firstUnreadId).map { row -> ChatDisplayRow in
            if case .message(let message, _) = row, let inherited = inheritedIds[message.id] {
                return ChatDisplayRow(id: inherited, row: row)
            }
            return ChatDisplayRow(id: row.id, row: row)
        }
        var active = working
        if let writing = streamingName, !active.contains(writing) { active.append(writing) }
        for name in active {
            let id = activityIds[name] ?? {
                activityCount += 1
                let id = "activity-\(activityCount)"
                activityIds[name] = id
                return id
            }()
            next.append(ChatDisplayRow(id: id, row: .activity(name: name, writing: name == streamingName)))
        }
        for name in activityIds.keys where !active.contains(name) { activityIds[name] = nil }
        if next != rows { rows = next }
    }

    /// A reply from an assistant that was shown as working takes over that row.
    private func inheritActivityRows(_ arrived: [ChatMessage]) {
        for message in arrived where message.kind == .message && message.author?.isBot == true {
            guard let name = message.author?.name, let id = activityIds[name] else { continue }
            inheritedIds[message.id] = id
            activityIds[name] = nil
        }
    }

    /// Merges what the server sent, keeping any reaction that is still on its way there.
    private func merge(_ incoming: [ChatMessage]) {
        guard !incoming.isEmpty else { return }
        var incoming = incoming
        if !savingReactions.isEmpty {
            let local = Dictionary(messages.map { ($0.id, $0.reactions) }, uniquingKeysWith: { _, new in new })
            for index in incoming.indices where savingReactions[incoming[index].id] != nil {
                if let mine = local[incoming[index].id] { incoming[index].reactions = mine }
            }
        }
        let merged = ChatTimeline.merge(messages, with: incoming)
        if merged != messages { messages = merged }
    }

    // MARK: Loading

    func load(client: APIClient) async {
        do {
            let page: ChatMessagePage = try await client.send(Endpoint(
                path: ChatAPI.messages(conversationId), method: "GET",
                queryItems: [URLQueryItem(name: "limit", value: String(Self.pageSize))]))
            let firstLoad = !hasLoaded
            if firstLoad { messages = page.items } else { merge(page.items) }
            if firstLoad {
                hasMore = page.hasMore
                // Mark where the unread ones begin, but only when someone else wrote them.
                if page.unreadCount > 0, let marker = page.firstUnreadId,
                   let first = page.items.first(where: { $0.id >= marker && $0.kind == .message }), !first.isMine {
                    firstUnreadId = first.id
                }
            }
            apply(page, arrived: [])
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
            merge(page.items)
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
            noteArrivedSends(arrived)
            inheritActivityRows(arrived)
            merge(page.items)
            apply(page, arrived: arrived)
            failedPolls = 0
            if connectionTrouble { connectionTrouble = false }
            let fromOthers = arrived.contains { !$0.isMine && $0.kind == .message }
            if !arrived.isEmpty { await markRead(client: client) }
            return fromOthers
        } catch {
            if !Self.isCancellation(error) {
                failedPolls += 1
                if failedPolls >= 2, !connectionTrouble { connectionTrouble = true }
            }
            return false
        }
    }

    /// Ask often while a reply streams, a little slower before its first words.
    var pollInterval: Duration {
        if streamingName != nil { return .milliseconds(800) }
        return .seconds(working.isEmpty ? 4 : 2)
    }

    private func apply(_ page: ChatMessagePage, arrived: [ChatMessage]) {
        if working != page.working { working = page.working }
        if let draft = page.drafts.first {
            missedDrafts = 0
            if revealingMessageId == nil { streamDraft(draft) }
        } else if streamingName != nil {
            if let reply = arrived.last(where: { $0.author?.isBot == true && $0.kind == .message && !$0.removed }) {
                finishStream(with: reply)
            } else if page.working.isEmpty || missedDrafts >= 2 {
                endStream()   // the assistant stopped without posting
            } else {
                missedDrafts += 1   // between steps; keep what is written on screen
            }
        }
        if let seen = page.seenMessageId, seen > (seenMessageId ?? 0) { seenMessageId = seen }
        if let newest = messages.last(where: { $0.kind == .message }) { onActivity?(newest) }
    }

    // MARK: Streaming

    private func streamDraft(_ draft: ChatDraft) {
        if streamingName == nil, !stream.text.isEmpty { stream.text = "" }   // left over from the last reply
        if streamingName != draft.name { streamingName = draft.name }
        streamIsFinal = false
        guard draft.text != streamTarget else { return }
        streamTarget = draft.text
        pacer.arrived(backlog: max(0, draft.text.count - stream.text.count))
        startRevealing()
    }

    /// The finished message has arrived. It takes the draft's place at once and carries on typing
    /// from the same spot, so nothing jumps.
    private func finishStream(with message: ChatMessage) {
        let shown = stream.text.count
        guard shown > 0, shown < message.text.count, !UIAccessibility.isReduceMotionEnabled else {
            endStream()
            return
        }
        // Odoo stores the reply as HTML, so spacing can differ slightly from the draft.
        stream.text = String(message.text.prefix(shown))
        streamTarget = message.text
        streamIsFinal = true
        streamingName = nil
        revealingMessageId = message.id
        pacer.arrived(backlog: message.text.count - shown, final: true)
        startRevealing()
    }

    private func endStream() {
        revealTask?.cancel()
        revealTask = nil
        streamTarget = nil
        streamIsFinal = false
        missedDrafts = 0
        pacer = ChatStreamPacer()
        if streamingName != nil { streamingName = nil }
        if revealingMessageId != nil { revealingMessageId = nil }
        // The revealed text is left as it is: the row showing it switches to the finished message
        // on the next redraw, and emptying it first would collapse that row for a frame.
    }

    private func startRevealing() {
        guard revealTask == nil else { return }
        revealTask = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                let now = Date()
                self.reveal(elapsed: now.timeIntervalSince(last))
                last = now
            }
        }
    }

    private func reveal(elapsed: TimeInterval) {
        guard let target = streamTarget else { return }
        let shown = stream.text
        if UIAccessibility.isReduceMotionEnabled {
            if shown != target { stream.text = target }
        } else if !target.hasPrefix(shown) {
            // The assistant started over: drop back to what still stands, then carry on.
            stream.text = ChatStream.extend(shown, toward: target, by: 0)
        } else {
            let step = pacer.take(elapsed: elapsed, backlog: target.count - shown.count)
            if step > 0 { stream.text = ChatStream.extend(shown, toward: target, by: step) }
        }
        if streamIsFinal, stream.text.count >= target.count { endStream() }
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
            merge([message])
            lastReadId = max(lastReadId, message.id)
            if conversation?.isMember == false { conversation?.isMember = true }
            onActivity?(message)
            if let conversation { ChatNotifications.donateSent(to: conversation, text: item.text) }
        } catch {
            guard let index = pending.firstIndex(where: { $0.token == item.token }) else { return }
            // Shown again even if a look-alike arrived meanwhile: a retry carries the same token,
            // so the server never posts it twice, and a message is never dropped unseen.
            pending[index].arrivedId = nil
            pending[index].failure = ChatAPI.message(for: error, fallback: "Not sent.")
        }
    }

    /// A refresh can bring back my own message before its send call has answered. Match it to the
    /// send in flight so it is not shown twice in the meantime.
    private func noteArrivedSends(_ arrived: [ChatMessage]) {
        guard !pending.isEmpty else { return }
        for message in arrived where message.isMine && message.kind == .message {
            if let index = pending.firstIndex(where: {
                $0.arrivedId == nil && $0.failure == nil && $0.text == message.text && $0.uploads.count == message.attachments.count
            }) {
                pending[index].arrivedId = message.id
            }
        }
    }

    // MARK: Message actions

    /// Shows the reaction at once, then saves it. A failed save puts things back.
    func toggleReaction(_ emoji: String, on message: ChatMessage, client: APIClient) async {
        let current = messages.first { $0.id == message.id } ?? message
        let mine = current.reactions.first { $0.emoji == emoji }?.mine ?? false
        setReactions(ChatReaction.toggled(current.reactions, emoji: emoji), on: message.id)
        savingReactions[message.id, default: 0] += 1
        defer {
            if let left = savingReactions[message.id] { savingReactions[message.id] = left > 1 ? left - 1 : nil }
        }
        do {
            let updated: ChatMessage = try await ChatAPI.post(
                "\(ChatAPI.message(conversationId, message.id))/reactions", ChatReactionRequest(emoji: emoji, add: !mine), client: client)
            // With another tap still on its way, its answer is the one that is complete.
            if savingReactions[message.id] == 1 { messages = ChatTimeline.merge(messages, with: [updated]) }
        } catch {
            if let now = messages.first(where: { $0.id == message.id }),
               (now.reactions.first { $0.emoji == emoji }?.mine ?? false) != mine {
                setReactions(ChatReaction.toggled(now.reactions, emoji: emoji), on: message.id)
            }
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t save your reaction.")
        }
    }

    private func setReactions(_ reactions: [ChatReaction], on id: Int) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].reactions = reactions
    }

    /// Saves new text for one of my messages. False when it could not be saved.
    func edit(_ message: ChatMessage, text: String, client: APIClient) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard text != message.text else { return true }
        guard message.canEdit() else {
            actionMessage = "Messages can only be edited for 15 minutes after they are sent."
            return false
        }
        do {
            let updated: ChatMessage = try await client.send(Endpoint(
                path: ChatAPI.message(conversationId, message.id), method: "PATCH",
                body: try DateCoding.encoder.encode(ChatEditRequest(text: text))))
            merge([updated])
            return true
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t save your edit.")
            return false
        }
    }

    func delete(_ message: ChatMessage, client: APIClient) async {
        do {
            let updated: ChatMessage = try await client.send(Endpoint(path: ChatAPI.message(conversationId, message.id), method: "DELETE"))
            merge([updated])
        } catch {
            actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t unsend this message.")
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
