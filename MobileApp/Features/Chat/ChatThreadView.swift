import SwiftUI
import PhotosUI
import QuickLook

/// One conversation: Slack-style rows, newest at the bottom, with a composer.
struct ChatThreadView: View {
    let conversationId: Int
    @EnvironmentObject private var apiProvider: APIClientProvider
    @EnvironmentObject private var store: ChatStore
    @EnvironmentObject private var network: NetworkMonitor
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ChatThreadModel
    @State private var draft = ""
    @State private var uploads: [ChatDraftPhoto] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showingPicker = false
    @State private var showingCamera = false
    @State private var showingDetails = false
    @State private var atBottom = true
    @State private var newBelow = false
    @State private var preview: URL?
    @State private var openingAttachment: Int?
    @State private var pendingDelete: ChatMessage?
    @State private var tracker = ChatScrollTracker()
    @State private var reactionTargetId: Int?
    @State private var pickingEmoji = false
    /// The message being edited; the message box holds its text until it is saved or cancelled.
    @State private var editing: ChatMessage?
    @State private var draftBeforeEditing = ""
    @State private var savingEdit = false
    @State private var composerFocus = 0
    /// The message whose reactions are listed, and the emoji shown first.
    @State private var reactionListId: Int?
    @State private var reactionListEmoji = ""

    static let quickReactions = ["👍", "❤️", "😂", "🎉", "✅", "👀"]
    static let maxPhotos = 4

    init(conversationId: Int, initial: ChatConversation? = nil) {
        self.conversationId = conversationId
        _model = StateObject(wrappedValue: ChatThreadModel(conversationId: conversationId, conversation: initial))
    }

    private var conversation: ChatConversation? { model.conversation ?? store.conversation(conversationId) }
    private var title: String { conversation?.title ?? "Chat" }
    private struct PollKey: Hashable { let client: ObjectIdentifier?; let active, online: Bool }

    var body: some View {
        ScrollViewReader { proxy in
            messageList(proxy)
                .overlay(alignment: .bottom) { jumpButton(proxy) }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar(proxy) }
                .onChange(of: model.rows.last?.id) { _, _ in
                    if atBottom { scrollToBottom(proxy) }
                }
                .onReceive(model.stream.$text) { _ in
                    // Keep the newest words in view, but never pull someone back who scrolled up to read.
                    if atBottom { follow(proxy) }
                }
        }
        .background {
            ChatEmojiKeyboard(isActive: $pickingEmoji) { emoji in
                if let message = model.messages.first(where: { $0.id == reactionTargetId }) { react(emoji, to: message, addOnly: true) }
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .workplaceScreen()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)   // the composer takes the tab bar's place, as in Messages
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showingDetails = true } label: {
                    VStack(spacing: 0) {
                        Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                        if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                .accessibilityLabel("\(title), conversation details")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showingDetails = true } label: { Label("Details", systemImage: "info.circle") }
            }
        }
        .sheet(isPresented: $showingDetails) {
            ChatDetailsSheet(model: model) {
                store.remove(id: conversationId)
                dismiss()
            }
        }
        .photosPicker(isPresented: $showingPicker, selection: $pickerItems,
                      maxSelectionCount: max(1, Self.maxPhotos - uploads.count), matching: .images)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            ChatCameraPicker { image in addPhoto(image) }.ignoresSafeArea()
        }
        .quickLookPreview($preview)
        .sheet(isPresented: Binding(get: { reactionListId != nil }, set: { if !$0 { reactionListId = nil } })) {
            let message = model.messages.first { $0.id == reactionListId }
            ChatReactionSheet(reactions: message?.reactions ?? [], myName: store.me?.name, emoji: $reactionListEmoji) { emoji in
                if let message { react(emoji, to: message) }
            }
        }
        .confirmationDialog("Unsend this message?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { message in
            Button("Unsend for everyone", role: .destructive) {
                if editing?.id == message.id { cancelEditing() }
                act { await model.delete(message, client: $0) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("It is removed for everyone in this conversation.") }
        .alert("Something went wrong", isPresented: Binding(get: { model.actionMessage != nil }, set: { if !$0 { model.actionMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.actionMessage ?? "") }
        .task(id: PollKey(client: apiProvider.client.map { ObjectIdentifier($0) }, active: scenePhase == .active, online: network.isOnline)) {
            guard let client = apiProvider.client, scenePhase == .active else { return }
            model.onActivity = { [weak store] message in store?.notePreview(conversationId, message: message) }
            model.onRead = { [weak store] in store?.markRead(conversationId) }
            if !model.hasLoaded { await model.load(client: client) } else { await model.poll(client: client) }
            while !Task.isCancelled {
                // Faster while an assistant is preparing a reply, faster still while it streams.
                do { try await Task.sleep(for: model.pollInterval) } catch { return }
                guard network.isOnline else { continue }
                if await model.poll(client: client), !atBottom { newBelow = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatActivity)) { _ in
            act { client in if await model.poll(client: client), !atBottom { newBelow = true } }
        }
        .onAppear {
            ChatPresence.activeConversationId = conversationId
            if draft.isEmpty { draft = store.drafts[conversationId] ?? "" }
        }
        .onDisappear {
            if ChatPresence.activeConversationId == conversationId { ChatPresence.activeConversationId = nil }
            // Half-made edits are not kept as a draft; what was being written before is.
            let unsent = editing == nil ? draft : draftBeforeEditing
            store.drafts[conversationId] = unsent.isEmpty ? nil : unsent
        }
    }

    private var subtitle: String? {
        guard let conversation else { return nil }
        switch conversation.kind {
        case .dm: return conversation.isBot ? "Assistant" : nil
        default: return conversation.memberCount == 1 ? "1 member" : "\(conversation.memberCount) members"
        }
    }

    // MARK: Messages

    private func messageList(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header(proxy)
                ForEach(model.rows) { item in
                    rowView(item.row).id(item.id)
                }
                Color.clear.frame(height: 10).id("bottom")
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom in
                        tracker.contentBottom = bottom
                        refreshAtBottom()
                    }
                    .onDisappear {
                        tracker.contentBottom = .infinity
                        refreshAtBottom()
                    }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .modifier(ChatEndScrolling(tracker: tracker))
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemBackground))
    }

    /// Whether the end of the conversation is in view, measured against the top of the composer.
    private func refreshAtBottom() {
        let now = tracker.isAtBottom
        if now != atBottom { atBottom = now }
        if now, newBelow { newBelow = false }
    }

    @ViewBuilder private func header(_ proxy: ScrollViewProxy) -> some View {
        if let message = model.errorMessage, model.messages.isEmpty {
            LoadFailureView(message: message) { act { await model.load(client: $0) } }.padding(16)
        } else if !model.hasLoaded {
            ProgressView("Loading messages…").frame(maxWidth: .infinity, minHeight: 160)
        } else if model.hasMore {
            Group {
                if model.isLoadingOlder { ProgressView() } else {
                    Button("Load earlier messages") {
                        let anchor = model.rows.first?.id
                        act { client in
                            await model.loadOlder(client: client)
                            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                        }
                    }
                    .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        } else if model.messages.isEmpty && model.pending.isEmpty {
            VStack(spacing: 8) {
                ChatAvatar(name: conversation?.name ?? "", symbol: conversation?.kind == .dm && conversation?.isBot != true ? nil : conversation?.symbol,
                           isBot: conversation?.isBot ?? false)
                Text(emptyTitle).font(.headline)
                Text(emptyMessage).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 32).padding(.vertical, 48)
        } else {
            Color.clear.frame(height: 8)
        }
    }

    private var emptyTitle: String {
        guard let conversation else { return "No messages yet" }
        return conversation.kind == .channel ? "Welcome to \(conversation.title)" : conversation.name
    }

    private var emptyMessage: String {
        guard let conversation else { return "" }
        if conversation.isBot { return "Ask about an order, a product, stock, or anything that looks wrong in Odoo or Shopify." }
        switch conversation.kind {
        case .channel: return conversation.description.isEmpty ? "This is the start of the channel." : conversation.description
        case .group: return "This is the start of your group conversation."
        case .dm: return "This is the start of your conversation. Messages also appear in Odoo Discuss."
        }
    }

    @ViewBuilder private func rowView(_ row: ChatRow) -> some View {
        switch row {
        case .day(let date):
            ChatDivider(text: ChatFormat.day(date), tint: .secondary)
        case .unreadMarker:
            ChatDivider(text: "New", tint: WorkplaceTheme.danger)
        case .message(let message, let showsHeader):
            if message.kind == .system {
                Text(message.text)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24).padding(.vertical, 6)
            } else {
                ChatMessageRow(
                    message: message, showsHeader: showsHeader, markdown: model.rendersMarkdown(message),
                    seen: message.isMine && message.id == model.lastMessageId && (model.seenMessageId ?? 0) >= message.id,
                    opening: openingAttachment,
                    stream: message.id == model.revealingMessageId ? model.stream : nil,
                    showReaction: { emoji in reactionListEmoji = emoji; reactionListId = message.id },
                    addReaction: { pickEmoji(for: message) },
                    open: { attachment in openAttachment(attachment) }
                )
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contextMenu { messageMenu(message) }
            }
        case .activity(let name, let writing):
            // Dots while the assistant prepares, then the reply as it is written. The finished
            // message takes over this same row.
            ChatActivityRow(name: name, stream: writing ? model.stream : nil)
        case .pending(let pending, let showsHeader):
            ChatPendingRow(pending: pending, name: store.me?.name ?? "You", showsHeader: showsHeader,
                           retry: { act { await model.retry(pending, client: $0) } },
                           discard: { model.discard(pending) })
        }
    }

    @ViewBuilder private func messageMenu(_ message: ChatMessage) -> some View {
        if !message.removed {
            // A row of quick reactions, as pictures so the menu shows them in color.
            ControlGroup {
                ForEach(Self.quickReactions, id: \.self) { emoji in
                    Button { react(emoji, to: message) } label: {
                        Label { Text(emoji) } icon: { Image(uiImage: ChatEmojiImage.image(emoji)) }
                    }
                }
            }
            .controlGroupStyle(.palette)
            Button { pickEmoji(for: message, after: .milliseconds(450)) } label: { Label("More reactions…", systemImage: "face.smiling") }
            if !message.text.isEmpty {
                Button { UIPasteboard.general.string = message.text } label: { Label("Copy text", systemImage: "doc.on.doc") }
            }
            if message.canEdit() {
                Button { startEditing(message) } label: { Label("Edit", systemImage: "pencil") }
            }
            if message.canUnsend {
                Divider()
                Button(role: .destructive) { pendingDelete = message } label: { Label("Unsend", systemImage: "arrow.uturn.backward.circle") }
            }
        }
    }

    private func react(_ emoji: String, to message: ChatMessage, addOnly: Bool = false) {
        // Choosing an emoji I already used, from the keyboard, should not take it away.
        if addOnly, message.reactions.contains(where: { $0.emoji == emoji && $0.mine }) { return }
        Haptics.play(.selection)
        act { await model.toggleReaction(emoji, on: message, client: $0) }
    }

    private func startEditing(_ message: ChatMessage) {
        if editing == nil { draftBeforeEditing = draft }
        editing = message
        draft = message.text
        composerFocus += 1
    }

    private func cancelEditing() {
        editing = nil
        draft = draftBeforeEditing
        draftBeforeEditing = ""
    }

    private func saveEdit() {
        guard let message = editing, canSend, !savingEdit, let client = apiProvider.client else { return }
        let text = draft
        savingEdit = true
        Haptics.play(.tap)
        Task {
            let saved = await model.edit(message, text: text, client: client)
            savingEdit = false
            // If it could not be saved the text stays in the box, unless its time has run out.
            if saved || !message.canEdit() { cancelEditing() }
        }
    }

    /// Opens the emoji keyboard to react with any emoji. From a menu, wait for the menu to close first.
    private func pickEmoji(for message: ChatMessage, after delay: Duration = .zero) {
        reactionTargetId = message.id
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            pickingEmoji = true
        }
    }

    @ViewBuilder private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        ZStack {
            if !atBottom {
                Button { scrollToBottom(proxy) } label: {
                    if newBelow {
                        Label("New messages", systemImage: "arrow.down").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .foregroundStyle(.white).background(WorkplaceTheme.buttonFill, in: Capsule())
                    } else {
                        Image(systemName: "chevron.down").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, height: 38)
                            .background(.regularMaterial, in: Circle())
                            .overlay { Circle().strokeBorder(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5) }
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .frame(maxWidth: .infinity, alignment: newBelow ? .center : .trailing)
                .padding(.horizontal, 14).padding(.bottom, 10)
                .accessibilityLabel(newBelow ? "New messages, go to the latest" : "Go to the latest message")
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: atBottom)
        .animation(.snappy(duration: 0.2), value: newBelow)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        newBelow = false
        if let toEnd = tracker.scrollToEnd {
            toEnd(true)
        } else {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// Stays with the newest line without animating, once the new text has been laid out.
    private func follow(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            if let toEnd = tracker.scrollToEnd { toEnd(false) } else { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    // MARK: Composer

    @ViewBuilder private func bottomBar(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            if model.connectionTrouble || !network.isOnline {
                Label(network.isOnline ? "Reconnecting…" : "You’re offline. Messages send when you reconnect and tap retry.",
                      systemImage: "wifi.exclamationmark")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 6)
            }
            Divider()
            if model.canPost {
                composer
            } else {
                Button { act { await model.join(client: $0) } } label: {
                    if model.busy { ProgressView().frame(maxWidth: .infinity) } else { Text("Join \(title)").frame(maxWidth: .infinity) }
                }
                .workplaceProminentControl()
                .disabled(model.busy)
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .background(.bar)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
            // The keyboard opened or the message box grew a line: stay with the newest message.
            let wasAtBottom = atBottom
            tracker.barTop = top
            if wasAtBottom { follow(proxy) } else { refreshAtBottom() }
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if editing != nil {
                HStack(spacing: 8) {
                    Image(systemName: "pencil").font(.footnote.weight(.semibold)).foregroundStyle(WorkplaceTheme.accent)
                    Text("Editing message").font(.footnote.weight(.semibold))
                    Spacer(minLength: 0)
                    Button { cancelEditing() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3)
                            .symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                            .frame(minWidth: 40, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Cancel editing")
                }
                .padding(.leading, 16).padding(.trailing, 8).padding(.top, 6)
                .transition(.opacity)
            }
            if !uploads.isEmpty, editing == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(uploads) { photo in
                            Image(uiImage: photo.thumbnail)
                                .resizable().scaledToFill()
                                .frame(width: 68, height: 68)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5) }
                                .overlay(alignment: .topTrailing) {
                                    Button { withAnimation(.snappy(duration: 0.2)) { uploads.removeAll { $0.id == photo.id } } } label: {
                                        Image(systemName: "xmark.circle.fill").font(.title3)
                                            .symbolRenderingMode(.palette).foregroundStyle(Color.white, Color.black.opacity(0.6))
                                            .frame(width: 32, height: 32, alignment: .topTrailing)
                                            .contentShape(Rectangle())
                                    }
                                    .offset(x: 7, y: -7)
                                    .accessibilityLabel("Remove photo")
                                }
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if editing == nil {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showingCamera = true } label: { Label("Take photo", systemImage: "camera") }
                    }
                    Button { pickerItems = []; showingPicker = true } label: { Label("Choose photos", systemImage: "photo.on.rectangle") }
                } label: {
                    Image(systemName: "plus").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(uploads.count >= Self.maxPhotos ? Color.secondary.opacity(0.5) : Color.secondary)
                        .frame(width: 34, height: 34)
                        .background(Color(uiColor: .secondarySystemFill), in: Circle())
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .disabled(uploads.count >= Self.maxPhotos)
                .accessibilityLabel("Add a photo")
                }

                ChatComposerField(text: $draft, focusRequest: composerFocus)
                    .accessibilityLabel(placeholder)
                    .background(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text(placeholder)
                                .foregroundStyle(Color(uiColor: .placeholderText))
                                .lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .accessibilityHidden(true)
                        }
                    }
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5) }

                Button { if editing != nil { saveEdit() } else { send() } } label: {
                    Image(systemName: editing != nil ? "checkmark" : "arrow.up").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(canSend ? WorkplaceTheme.buttonFill : Color(uiColor: .systemGray3), in: Circle())
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ChatChipStyle())
                .disabled(!canSend || savingEdit)
                .animation(.snappy(duration: 0.15), value: canSend)
                .accessibilityLabel(editing != nil ? "Save edit" : "Send")
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .animation(.snappy(duration: 0.2), value: uploads.isEmpty)
        .animation(.snappy(duration: 0.2), value: editing?.id)
    }

    private var placeholder: String { conversation.map { "Message \($0.title)" } ?? "Message" }

    private var canSend: Bool {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if editing != nil { return apiProvider.client != nil && hasText }
        return apiProvider.client != nil && (hasText || !uploads.isEmpty)
    }

    private func send() {
        guard editing == nil, canSend, let client = apiProvider.client else { return }
        let text = draft
        let files = uploads.map(\.upload)
        draft = ""
        uploads = []
        store.drafts[conversationId] = nil
        Haptics.play(.tap)
        // Sending always returns to the newest message; the row change triggers the scroll.
        tracker.contentBottom = 0
        atBottom = true
        newBelow = false
        Task { await model.send(text: text, uploads: files, client: client) }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard uploads.count < Self.maxPhotos else { break }
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                addPhoto(image)
            } else {
                model.actionMessage = "One of those photos couldn’t be read."
            }
        }
        pickerItems = []
    }

    private func addPhoto(_ image: UIImage) {
        guard uploads.count < Self.maxPhotos,
              let upload = ChatImageEncoder.upload(from: image, index: uploads.count + 1) else { return }
        let thumbnail = image.preparingThumbnail(of: CGSize(width: 192, height: 192)) ?? image
        uploads.append(ChatDraftPhoto(upload: upload, thumbnail: thumbnail))
    }

    private func openAttachment(_ attachment: ChatAttachment) {
        guard let client = apiProvider.client, openingAttachment == nil else { return }
        openingAttachment = attachment.id
        Task {
            defer { openingAttachment = nil }
            do { preview = try await ChatImageLoader.shared.file(attachment, client: client) }
            catch { model.actionMessage = ChatAPI.message(for: error, fallback: "Couldn’t open \(attachment.name).") }
        }
    }

    private func act(_ work: @escaping @MainActor (APIClient) async -> Void) {
        guard let client = apiProvider.client else { return }
        Task { await work(client) }
    }
}

/// A photo chosen in the composer, already encoded for sending.
struct ChatDraftPhoto: Identifiable {
    let id = UUID()
    let upload: ChatUpload
    let thumbnail: UIImage
}

struct ChatDivider: View {
    let text: String
    let tint: Color
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(tint.opacity(0.35)).frame(height: 1)
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(tint).fixedSize()
            Rectangle().fill(tint.opacity(0.35)).frame(height: 1)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Where the end of the conversation and the top of the composer are on screen. Updated while
/// scrolling without redrawing anything; the screen only hears about it when the answer flips.
final class ChatScrollTracker {
    var contentBottom: CGFloat = 0
    var barTop: CGFloat = .infinity
    /// A little slack, so a line of new text arriving does not count as having scrolled away.
    var isAtBottom: Bool { contentBottom <= barTop + 44 }
    /// Scrolls to the very end, animated or not. Set on iOS 18 and later, where the scroll view can
    /// be sent to its edge directly; that also works across a long reply that is not laid out yet,
    /// where scrolling to a row can stop short.
    var scrollToEnd: ((Bool) -> Void)?
}

struct ChatEndScrolling: ViewModifier {
    let tracker: ChatScrollTracker

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.modifier(Edge(tracker: tracker)) } else { content }
    }

    @available(iOS 18.0, *)
    private struct Edge: ViewModifier {
        let tracker: ChatScrollTracker
        @State private var position = ScrollPosition(edge: .bottom)

        func body(content: Content) -> some View {
            content
                .scrollPosition($position)
                .onAppear {
                    tracker.scrollToEnd = { animated in
                        if animated {
                            withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .bottom) }
                        } else {
                            position.scrollTo(edge: .bottom)
                        }
                    }
                }
        }
    }
}

/// The shape every line of a conversation shares: avatar or gutter, name line, then the content.
struct ChatRowFrame<Content: View>: View {
    let name: String
    var isBot = false
    var date: Date? = nil
    var showsHeader = true
    @ViewBuilder var content: Content
    @ScaledMetric(relativeTo: .body) private var gutter: CGFloat = 36

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showsHeader {
                ChatAvatar(name: name, symbol: isBot ? "sparkles" : nil, isBot: isBot)
            } else {
                Color.clear.frame(width: gutter, height: 1)
            }
            VStack(alignment: .leading, spacing: 5) {
                if showsHeader {
                    // With very large text there is not room for everything: the time goes first,
                    // then the Assistant tag. The name is never squeezed out by them.
                    ViewThatFits(in: .horizontal) {
                        header(tag: true, time: true)
                        header(tag: true, time: false)
                        header(tag: false, time: false)
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, showsHeader ? 10 : 3)
        .padding(.bottom, 3)
    }

    private func header(tag: Bool, time: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                .fixedSize(horizontal: tag, vertical: false)
            if isBot, tag { StatusChip(text: "Assistant").fixedSize() }
            if let date, time {
                Text(ChatFormat.time(date)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
    }
}

struct ChatMessageRow: View {
    let message: ChatMessage
    let showsHeader: Bool
    var markdown = false
    var seen = false
    var opening: Int? = nil
    /// Set while this reply is still being typed out: the text comes from here until it is complete.
    var stream: ChatStreamModel? = nil
    var showReaction: (String) -> Void = { _ in }
    var addReaction: () -> Void = {}
    var open: (ChatAttachment) -> Void = { _ in }

    private var authorName: String { message.author?.name ?? "Unknown" }

    var body: some View {
        ChatRowFrame(name: authorName, isBot: message.author?.isBot ?? false, date: message.date, showsHeader: showsHeader) {
            if message.removed {
                Text(message.isMine ? "You unsent a message." : "This message was unsent.").font(.body).italic().foregroundStyle(.secondary)
            } else {
                if let stream {
                    ChatStreamText(stream: stream)
                } else if !message.text.isEmpty {
                    if markdown {
                        ChatMarkdownView(message.text)
                    } else {
                        Text(ChatFormat.attributed(message.text, markdown: false))
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(message.attachments) { attachment in
                    ChatAttachmentView(attachment: attachment, opening: opening == attachment.id) { open(attachment) }
                }
                if message.edited { Text("Edited").font(.caption2).foregroundStyle(.secondary) }
                if !message.reactions.isEmpty {
                    ChatReactionBar(reactions: message.reactions, show: showReaction, addReaction: addReaction)
                        .padding(.top, 2)
                }
                if seen { Text("Seen").font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }
}

/// An assistant that is preparing a reply (dots) or writing one (the words so far).
struct ChatActivityRow: View {
    let name: String
    var stream: ChatStreamModel? = nil

    var body: some View {
        ChatRowFrame(name: name, isBot: true) {
            if let stream {
                ChatStreamText(stream: stream)
            } else {
                ChatTypingDots()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stream == nil ? "\(name) is working on it" : "\(name) is writing a reply")
    }
}

/// The part of a reply revealed so far. Only this view redraws as the words arrive.
struct ChatStreamText: View {
    @ObservedObject var stream: ChatStreamModel

    var body: some View {
        let text = ChatMarkdown.settled(stream.text)
        if text.isEmpty {
            ChatTypingDots()
        } else {
            ChatMarkdownView(text, remembered: false)
        }
    }
}

/// A message on its way to the server, shown where and how it will appear once it is there.
struct ChatPendingRow: View {
    let pending: ChatPendingMessage
    var name = "You"
    var showsHeader = false
    let retry: () -> Void
    let discard: () -> Void

    var body: some View {
        ChatRowFrame(name: name, date: pending.createdAt, showsHeader: showsHeader) {
            Group {
                if !pending.text.isEmpty {
                    Text(ChatFormat.attributed(pending.text, markdown: false))
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                }
                if !pending.uploads.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(pending.uploads.enumerated()), id: \.offset) { _, upload in
                            ChatPendingPhoto(upload: upload, sending: !pending.isFailed)
                        }
                    }
                }
            }
            .opacity(pending.isFailed ? 0.5 : 0.6)
            if let failure = pending.failure {
                Label(failure, systemImage: "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(WorkplaceTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    Button("Try again", action: retry).font(.subheadline.weight(.semibold))
                    Button("Discard", role: .destructive, action: discard).font(.subheadline)
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pending.isFailed ? "Not sent" : "Sending")
    }
}

/// A photo that is being sent, shown from the copy already prepared for upload.
struct ChatPendingPhoto: View {
    let upload: ChatUpload
    var sending = true
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            if sending { ProgressView().padding(8).background(.regularMaterial, in: Circle()) }
        }
        .frame(width: 96, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel("Photo")
        .task(id: upload.name) {
            let encoded = upload.dataBase64
            image = await Task.detached(priority: .userInitiated) {
                guard let data = Data(base64Encoded: encoded), let full = UIImage(data: data) else { return nil as UIImage? }
                return full.preparingThumbnail(of: CGSize(width: 288, height: 288)) ?? full
            }.value
        }
    }
}

struct ChatAttachmentView: View {
    let attachment: ChatAttachment
    var opening = false
    let open: () -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Button(action: open) {
            if attachment.isImage {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemBackground))
                            .frame(width: 200, height: 150)
                            .overlay { if failed { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView() } }
                    }
                    if opening { ProgressView().padding(10).background(.regularMaterial, in: Circle()) }
                }
                .frame(maxWidth: 260, maxHeight: 260, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "doc").font(.title3).foregroundStyle(WorkplaceTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(attachment.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if opening { ProgressView().controlSize(.small) }
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(attachment.isImage ? "Photo, \(attachment.name)" : "File, \(attachment.name)")
        .accessibilityHint("Opens it")
        .task(id: attachment.id) {
            guard attachment.isImage, image == nil, let client = apiProvider.client else { return }
            image = await ChatImageLoader.shared.thumbnail(attachment.id, client: client)
            failed = image == nil
        }
    }
}

/// Members, notifications and leaving.
struct ChatDetailsSheet: View {
    @ObservedObject var model: ChatThreadModel
    let onLeave: () -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @Environment(\.dismiss) private var dismiss
    @State private var addingPeople = false
    @State private var confirmLeave = false

    var body: some View {
        NavigationStack {
            List {
                if let conversation = model.conversation {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(conversation.title).font(.title3.weight(.semibold))
                            Text(kindText(conversation)).font(.subheadline).foregroundStyle(.secondary)
                            if !conversation.description.isEmpty { Text(conversation.description).font(.subheadline) }
                        }
                        .padding(.vertical, 4)
                    }
                    if conversation.isMember {
                        Section {
                            Toggle(isOn: Binding(get: { conversation.muted }, set: { muted in act { await model.setMuted(muted, client: $0) } })) {
                                Label("Mute notifications", systemImage: "bell.slash")
                            }
                            .disabled(model.busy)
                        } footer: {
                            Text("You are still notified when someone mentions you with @ and your name.")
                        }
                    }
                    Section(conversation.members.isEmpty ? "Members" : "Members (\(conversation.members.count))") {
                        if conversation.members.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                        ForEach(conversation.members) { ChatPersonRow(person: $0) }
                        if conversation.kind != .dm && conversation.isMember {
                            Button { addingPeople = true } label: { Label("Add people", systemImage: "person.badge.plus") }
                                .frame(minHeight: 44)
                        }
                    }
                    if conversation.isMember {
                        Section {
                            Button(role: .destructive) { confirmLeave = true } label: {
                                Label(conversation.kind == .dm ? "Hide conversation" : "Leave \(conversation.title)", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                            .frame(minHeight: 44)
                            .disabled(model.busy)
                        } footer: {
                            if conversation.kind == .dm { Text("It comes back when either of you sends a message.") }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                }
            }
            .workplaceScreen()
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $addingPeople) {
                ChatAddPeopleSheet(existing: Set(model.conversation?.members.map(\.partnerId) ?? [])) { ids in
                    act { await model.addMembers(ids, client: $0) }
                }
            }
            .confirmationDialog(model.conversation?.kind == .dm ? "Hide this conversation?" : "Leave this conversation?",
                                isPresented: $confirmLeave, titleVisibility: .visible) {
                Button(model.conversation?.kind == .dm ? "Hide" : "Leave", role: .destructive) {
                    act { client in
                        if await model.leave(client: client) {
                            dismiss()
                            onLeave()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .task {
                if model.conversation?.members.isEmpty ?? true, let client = apiProvider.client { await model.loadConversation(client: client) }
            }
        }
    }

    private func kindText(_ conversation: ChatConversation) -> String {
        switch conversation.kind {
        case .channel: return "Channel · anyone on staff can join"
        case .group: return "Private · only members can see it"
        case .dm: return conversation.isBot ? "Assistant" : "Direct message"
        }
    }

    private func act(_ work: @escaping @MainActor (APIClient) async -> Void) {
        guard let client = apiProvider.client else { return }
        Task { await work(client) }
    }
}

struct ChatAddPeopleSheet: View {
    let existing: Set<Int>
    let onAdd: ([Int]) -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @Environment(\.dismiss) private var dismiss
    @StateObject private var people = ChatPeopleModel()
    @State private var search = ""
    @State private var selected: Set<Int> = []

    var body: some View {
        NavigationStack {
            List {
                if let message = people.errorMessage, people.people.isEmpty {
                    LoadFailureView(message: message) { Task { await load() } }
                } else if !people.hasLoaded {
                    ProgressView("Loading staff…").frame(maxWidth: .infinity, minHeight: 80)
                }
                ForEach(people.matching(search, excluding: existing).filter { !$0.isBot }) { person in
                    Button {
                        if selected.contains(person.partnerId) { selected.remove(person.partnerId) } else { selected.insert(person.partnerId) }
                    } label: { ChatPersonRow(person: person, selected: selected.contains(person.partnerId)) }
                        .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .workplaceScreen()
            .navigationTitle("Add people")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search staff")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { onAdd(selected.sorted()); dismiss() }.disabled(selected.isEmpty)
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard let client = apiProvider.client else { return }
        await people.load(client: client)
    }
}

/// The system camera, for a quick photo of a label, pallet or screen.
struct ChatCameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ChatCameraPicker
        init(_ parent: ChatCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
