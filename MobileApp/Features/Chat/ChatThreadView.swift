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
    @FocusState private var composing: Bool

    static let quickReactions = ["👍", "✅", "❤️", "😂", "👀"]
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
                .onChange(of: model.working) { _, working in
                    if atBottom, !working.isEmpty { scrollToBottom(proxy) }
                }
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
        .confirmationDialog("Remove this message?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { message in
            Button("Remove for everyone", role: .destructive) { act { await model.delete(message, client: $0) } }
            Button("Cancel", role: .cancel) {}
        }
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
            store.drafts[conversationId] = draft.isEmpty ? nil : draft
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
                ForEach(model.rows) { row in
                    rowView(row).id(row.id)
                }
                if let streaming = model.streaming, !streaming.text.isEmpty {
                    // The reply as it is written. The finished message takes its place.
                    ChatMessageRow(
                        message: ChatMessage(id: -1, text: streaming.text,
                                             author: ChatPerson(partnerId: -1, name: streaming.name, isBot: true)),
                        showsHeader: true, markdown: true)
                    .id("streaming")
                    .accessibilityLabel("\(streaming.name) is writing a reply")
                } else if !model.working.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(ChatFormat.working(model.working)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                    .id("working")
                }
                Color.clear.frame(height: 8).id("bottom")
                    .onAppear { atBottom = true; newBelow = false }
                    .onDisappear { atBottom = false }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .onChange(of: model.streaming?.text) { _, _ in
            // Keep the newest words in view, but never pull someone back who scrolled up to read.
            if atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemBackground))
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
                    react: { emoji in Haptics.play(.selection); act { await model.toggleReaction(emoji, on: message, client: $0) } },
                    open: { attachment in openAttachment(attachment) }
                )
                .contextMenu { messageMenu(message) }
            }
        case .pending(let pending):
            ChatPendingRow(pending: pending,
                           retry: { act { await model.retry(pending, client: $0) } },
                           discard: { model.discard(pending) })
        }
    }

    @ViewBuilder private func messageMenu(_ message: ChatMessage) -> some View {
        if !message.removed {
            ControlGroup {
                ForEach(Self.quickReactions, id: \.self) { emoji in
                    Button(emoji) { act { await model.toggleReaction(emoji, on: message, client: $0) } }
                }
            }
            if !message.text.isEmpty {
                Button { UIPasteboard.general.string = message.text } label: { Label("Copy text", systemImage: "doc.on.doc") }
            }
            if message.isMine {
                Divider()
                Button(role: .destructive) { pendingDelete = message } label: { Label("Remove message", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        if newBelow && !atBottom {
            Button { scrollToBottom(proxy) } label: {
                Label("New messages", systemImage: "arrow.down").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .foregroundStyle(.white).background(WorkplaceTheme.buttonFill, in: Capsule())
            }
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        newBelow = false
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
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
                composer(proxy)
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
    }

    private func composer(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 8) {
            if !uploads.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(uploads) { photo in
                            Image(uiImage: photo.thumbnail)
                                .resizable().scaledToFill()
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(alignment: .topTrailing) {
                                    Button { uploads.removeAll { $0.id == photo.id } } label: {
                                        Image(systemName: "xmark.circle.fill").font(.title3)
                                            .symbolRenderingMode(.palette).foregroundStyle(Color.white, Color.black.opacity(0.6))
                                    }
                                    .offset(x: 6, y: -6)
                                    .accessibilityLabel("Remove photo")
                                }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 8)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showingCamera = true } label: { Label("Take photo", systemImage: "camera") }
                    }
                    Button { pickerItems = []; showingPicker = true } label: { Label("Choose photos", systemImage: "photo.on.rectangle") }
                } label: {
                    Image(systemName: "plus.circle.fill").font(.system(size: 28)).symbolRenderingMode(.hierarchical)
                        .frame(minWidth: 40, minHeight: 40)
                }
                .disabled(uploads.count >= Self.maxPhotos)
                .accessibilityLabel("Add a photo")

                TextField(conversation.map { "Message \($0.title)" } ?? "Message", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($composing)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .frame(minWidth: 40, minHeight: 40)
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private var canSend: Bool {
        apiProvider.client != nil && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !uploads.isEmpty)
    }

    private func send() {
        guard canSend, let client = apiProvider.client else { return }
        let text = draft
        let files = uploads.map(\.upload)
        draft = ""
        uploads = []
        store.drafts[conversationId] = nil
        Haptics.play(.tap)
        // Sending always returns to the newest message; the row change triggers the scroll.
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

struct ChatMessageRow: View {
    let message: ChatMessage
    let showsHeader: Bool
    var markdown = false
    var seen = false
    var opening: Int? = nil
    var react: (String) -> Void = { _ in }
    var open: (ChatAttachment) -> Void = { _ in }
    @ScaledMetric(relativeTo: .body) private var gutter: CGFloat = 36

    private var authorName: String { message.author?.name ?? "Unknown" }
    private var isBot: Bool { message.author?.isBot ?? false }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showsHeader {
                ChatAvatar(name: authorName, symbol: isBot ? "sparkles" : nil, isBot: isBot)
            } else {
                Color.clear.frame(width: gutter, height: 1)
            }
            VStack(alignment: .leading, spacing: 4) {
                if showsHeader {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(authorName).font(.subheadline.weight(.semibold))
                        if isBot { StatusChip(text: "Assistant") }
                        if let date = message.date {
                            Text(ChatFormat.time(date)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if message.removed {
                    Text("This message was removed.").font(.body).italic().foregroundStyle(.secondary)
                } else {
                    if !message.text.isEmpty {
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
                        HStack(spacing: 6) {
                            ForEach(message.reactions) { reaction in
                                Button { react(reaction.emoji) } label: {
                                    Text("\(reaction.emoji) \(reaction.count)")
                                        .font(.footnote.weight(.medium)).monospacedDigit()
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .foregroundStyle(reaction.mine ? WorkplaceTheme.accent : Color.primary)
                                        .background((reaction.mine ? WorkplaceTheme.accent : Color.secondary).opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(reaction.emoji), \(reaction.count), \(reaction.names.joined(separator: ", "))")
                                .accessibilityHint(reaction.mine ? "Removes your reaction" : "Adds your reaction")
                            }
                        }
                        .padding(.top, 2)
                    }
                    if seen { Text("Seen").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, showsHeader ? 10 : 2)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }
}

struct ChatPendingRow: View {
    let pending: ChatPendingMessage
    let retry: () -> Void
    let discard: () -> Void
    @ScaledMetric(relativeTo: .body) private var gutter: CGFloat = 36

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: gutter, height: 1)
            VStack(alignment: .leading, spacing: 4) {
                if !pending.text.isEmpty {
                    Text(pending.text).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !pending.uploads.isEmpty {
                    Label(pending.uploads.count == 1 ? "1 photo" : "\(pending.uploads.count) photos", systemImage: "photo")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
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
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Sending…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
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
