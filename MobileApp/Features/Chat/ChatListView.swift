import SwiftUI

/// The Chat tab: assistants, channels and direct messages, most recent first.
struct ChatListView: View {
    @EnvironmentObject private var apiProvider: APIClientProvider
    @EnvironmentObject private var store: ChatStore
    @State private var search = ""
    @State private var sheet: ChatListSheet?
    let open: (Int) -> Void

    var body: some View {
        let sections = store.sections(matching: search)
        List {
            if let message = store.errorMessage, !store.conversations.isEmpty {
                Section { WorkplaceNotice(title: "Showing your last update", message: message, symbol: "wifi.exclamationmark") }
            }
            status(isEmpty: sections.isEmpty)
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.items) { conversation in
                        NavigationLink(value: DeepLink.chat(id: conversation.id)) { ChatConversationRow(conversation: conversation) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .workplaceScreen()
        .navigationTitle("Chat")
        .searchable(text: $search, prompt: "Search conversations")
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { sheet = .newMessage } label: { Label("New message", systemImage: "square.and.pencil") }
                    Button { sheet = .newChannel } label: { Label("New channel", systemImage: "number") }
                    Button { sheet = .browse } label: { Label("Browse channels", systemImage: "list.bullet") }
                } label: {
                    Label("New conversation", systemImage: "square.and.pencil")
                }
                .disabled(apiProvider.client == nil)
            }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .newMessage: ChatNewMessageSheet { opened($0) }
            case .newChannel: ChatNewChannelSheet { opened($0) }
            case .browse: ChatBrowseChannelsSheet { opened($0) }
            }
        }
    }

    @ViewBuilder private func status(isEmpty: Bool) -> some View {
        if let message = store.errorMessage, store.conversations.isEmpty {
            Section { LoadFailureView(message: message) { Task { await reload() } } }
        } else if !store.hasLoaded {
            Section { SkeletonRows(count: 5) }.accessibilityLabel("Loading your conversations")
        } else if isEmpty && !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if isEmpty {
            Section {
                ContentUnavailableView {
                    Label("No conversations yet", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Message a colleague or start a channel for your team.")
                } actions: {
                    Button("New message") { sheet = .newMessage }.buttonStyle(.borderedProminent).tint(WorkplaceTheme.buttonFill)
                    Button("Browse channels") { sheet = .browse }
                }
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    private func opened(_ conversation: ChatConversation) {
        store.upsert(conversation)
        open(conversation.id)
    }

    private func reload() async {
        guard let client = apiProvider.client else { return }
        await store.load(client: client)
    }
}

enum ChatListSheet: String, Identifiable {
    case newMessage, newChannel, browse
    var id: String { rawValue }
}

struct ChatConversationRow: View {
    let conversation: ChatConversation
    @Environment(\.dynamicTypeSize) private var textSize

    private var unread: Bool { conversation.unreadCount > 0 }

    private var preview: String {
        guard let last = conversation.lastMessage else {
            return conversation.description.isEmpty ? "No messages yet" : conversation.description
        }
        if last.isMine { return "You: \(last.text)" }
        if conversation.kind != .dm, !last.authorName.isEmpty {
            return "\(last.authorName.split(separator: " ").first.map(String.init) ?? last.authorName): \(last.text)"
        }
        return last.text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !textSize.isAccessibilitySize {
                ChatAvatar(name: conversation.name, symbol: conversation.kind == .dm && !conversation.isBot ? nil : conversation.symbol,
                           isBot: conversation.isBot)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(conversation.title)
                        .font(.body.weight(unread ? .semibold : .regular))
                        .lineLimit(1)
                    if conversation.muted {
                        Image(systemName: "bell.slash").imageScale(.small).foregroundStyle(.secondary).accessibilityLabel("Muted")
                    }
                    Spacer(minLength: 4)
                    if let date = conversation.lastMessage?.date {
                        Text(ChatFormat.listStamp(date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(unread ? .primary : .secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if unread {
                        Text(conversation.unreadCount > 99 ? "99+" : "\(conversation.unreadCount)")
                            .font(.caption.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .foregroundStyle(.white)
                            .background(conversation.muted ? Color.secondary : WorkplaceTheme.buttonFill, in: Capsule())
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [conversation.kind == .channel ? "Channel \(conversation.name)" : conversation.name]
        if unread { parts.append("\(conversation.unreadCount) unread") }
        parts.append(preview)
        return parts.joined(separator: ", ")
    }
}

/// Initials on a tinted circle, or a symbol for channels and assistants.
struct ChatAvatar: View {
    let name: String
    var symbol: String? = nil
    var isBot = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 36

    private static let palette: [Color] = [.blue, .teal, .indigo, .orange, .pink, .green, .purple, .brown]
    private var tint: Color {
        if isBot { return WorkplaceTheme.accent }
        if symbol != nil { return .secondary }
        // Stable per name, so a person keeps one color everywhere.
        let total = name.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 9973 }
        return Self.palette[total % Self.palette.count]
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(tint.opacity(0.16))
            if let symbol {
                Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(tint)
            } else {
                Text(ChatFormat.initials(name)).font(.system(size: size * 0.38, weight: .semibold, design: .rounded)).foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - New conversation sheets

/// Loads the staff directory once for the sheets that pick people.
@MainActor
final class ChatPeopleModel: ObservableObject {
    @Published private(set) var people: [ChatPerson] = []
    @Published private(set) var hasLoaded = false
    @Published var errorMessage: String?

    func load(client: APIClient) async {
        do {
            let response: ChatPeopleResponse = try await client.send(Endpoint(path: "\(ChatAPI.base)/people", method: "GET"))
            people = response.items
            hasLoaded = true
            errorMessage = nil
        } catch {
            errorMessage = ChatAPI.message(for: error, fallback: "Couldn’t load the staff list.")
        }
    }

    func matching(_ search: String, excluding: Set<Int> = []) -> [ChatPerson] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.filter { !excluding.contains($0.partnerId) && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle)) }
    }
}

struct ChatPersonRow: View {
    let person: ChatPerson
    var selected: Bool? = nil

    var body: some View {
        HStack(spacing: 12) {
            ChatAvatar(name: person.name, symbol: person.isBot ? "sparkles" : nil, isBot: person.isBot)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).font(.body).foregroundStyle(.primary)
                if !person.title.isEmpty { Text(person.title).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? WorkplaceTheme.accent : Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }
}

/// Pick one person for a direct message, or several for a group message.
struct ChatNewMessageSheet: View {
    let onOpen: (ChatConversation) -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @Environment(\.dismiss) private var dismiss
    @StateObject private var people = ChatPeopleModel()
    @State private var search = ""
    @State private var selected: Set<Int> = []
    @State private var opening = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { Section { WorkplaceNotice(title: "Couldn’t start the conversation", message: error, symbol: "exclamationmark.triangle", tint: WorkplaceTheme.danger) } }
                if let message = people.errorMessage, people.people.isEmpty {
                    Section { LoadFailureView(message: message) { Task { await load() } } }
                } else if !people.hasLoaded {
                    Section { ProgressView("Loading staff…").frame(maxWidth: .infinity, minHeight: 80) }
                } else {
                    let matches = people.matching(search)
                    if matches.isEmpty { ContentUnavailableView.search(text: search) }
                    Section {
                        ForEach(matches) { person in
                            Button { toggle(person) } label: { ChatPersonRow(person: person, selected: selected.contains(person.partnerId)) }
                                .buttonStyle(.plain)
                        }
                    } footer: {
                        if !matches.isEmpty { Text("Choose one person for a direct message, or several for a group.") }
                    }
                }
            }
            .listStyle(.plain)
            .workplaceScreen()
            .navigationTitle("New message")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search staff")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if opening { ProgressView() } else {
                        Button(selected.count > 1 ? "Start group" : "Start") { Task { await start() } }.disabled(selected.isEmpty)
                    }
                }
            }
            .task { await load() }
        }
    }

    private func toggle(_ person: ChatPerson) {
        Haptics.play(.selection)
        if selected.contains(person.partnerId) { selected.remove(person.partnerId) } else { selected.insert(person.partnerId) }
    }

    private func load() async {
        guard let client = apiProvider.client else { return }
        await people.load(client: client)
    }

    private func start() async {
        guard let client = apiProvider.client, !selected.isEmpty, !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let conversation: ChatConversation = try await ChatAPI.post(
                "\(ChatAPI.base)/dms", ChatOpenDMRequest(partnerIds: selected.sorted()), client: client)
            dismiss()
            onOpen(conversation)
        } catch {
            self.error = ChatAPI.message(for: error, fallback: "Try again.")
        }
    }
}

struct ChatNewChannelSheet: View {
    let onOpen: (ChatConversation) -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @Environment(\.dismiss) private var dismiss
    @StateObject private var people = ChatPeopleModel()
    @State private var name = ""
    @State private var purpose = ""
    @State private var isPrivate = false
    @State private var selected: Set<Int> = []
    @State private var saving = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private var cleanName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 6) {
                        Image(systemName: isPrivate ? "lock" : "number").foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField("Name, for example shipping", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($nameFocused)
                    }
                    TextField("What is it for? (optional)", text: $purpose, axis: .vertical).lineLimit(1...3)
                }
                Section {
                    Toggle(isOn: $isPrivate) { Label("Private", systemImage: "lock") }
                } footer: {
                    Text(isPrivate ? "Only people you add can see it." : "Anyone on staff can find and join it.")
                }
                if let error {
                    Section { WorkplaceNotice(title: "Channel not created", message: error, symbol: "exclamationmark.triangle", tint: WorkplaceTheme.danger) }
                }
                Section(isPrivate ? "Add people" : "Add people (optional)") {
                    if let message = people.errorMessage, people.people.isEmpty {
                        LoadFailureView(message: message) { Task { await load() } }
                    } else if !people.hasLoaded {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    ForEach(people.people.filter { !$0.isBot }) { person in
                        Button {
                            if selected.contains(person.partnerId) { selected.remove(person.partnerId) } else { selected.insert(person.partnerId) }
                        } label: { ChatPersonRow(person: person, selected: selected.contains(person.partnerId)) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .workplaceScreen()
            .navigationTitle("New channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Create") { Task { await create() } }.disabled(cleanName.isEmpty) }
                }
            }
            .interactiveDismissDisabled(saving)
            .task { await load() }
            .onAppear { nameFocused = true }
        }
    }

    private func load() async {
        guard let client = apiProvider.client else { return }
        await people.load(client: client)
    }

    private func create() async {
        guard let client = apiProvider.client, !cleanName.isEmpty, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        let text = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let request = ChatCreateChannelRequest(name: cleanName, description: text.isEmpty ? nil : text,
                                                   isPrivate: isPrivate, partnerIds: selected.sorted())
            let conversation: ChatConversation = try await ChatAPI.post("\(ChatAPI.base)/channels", request, client: client)
            dismiss()
            onOpen(conversation)
        } catch {
            self.error = ChatAPI.message(for: error, fallback: "Try again.")
        }
    }
}

struct ChatBrowseChannelsSheet: View {
    let onOpen: (ChatConversation) -> Void
    @EnvironmentObject private var apiProvider: APIClientProvider
    @Environment(\.dismiss) private var dismiss
    @State private var channels: [ChatConversation] = []
    @State private var hasLoaded = false
    @State private var error: String?
    @State private var joining: Int?

    var body: some View {
        NavigationStack {
            List {
                if let error { Section { LoadFailureView(message: error) { Task { await load() } } } }
                if !hasLoaded && error == nil {
                    ProgressView("Loading channels…").frame(maxWidth: .infinity, minHeight: 80)
                } else if hasLoaded && channels.isEmpty {
                    ContentUnavailableView("You’re in every channel", systemImage: "number",
                                           description: Text("New channels that anyone can join appear here."))
                }
                ForEach(channels) { channel in
                    HStack(spacing: 12) {
                        ChatAvatar(name: channel.name, symbol: "number")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.title).font(.body)
                            Text(channel.description.isEmpty ? "\(channel.memberCount) members" : channel.description)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if joining == channel.id { ProgressView() } else {
                            Button("Join") { Task { await join(channel) } }
                                .buttonStyle(.bordered).disabled(joining != nil)
                                .accessibilityLabel("Join \(channel.name)")
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
            .listStyle(.plain)
            .workplaceScreen()
            .navigationTitle("Browse channels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        guard let client = apiProvider.client else { return }
        do {
            let response: ChatBrowseResponse = try await client.send(Endpoint(path: "\(ChatAPI.base)/channels/browse", method: "GET"))
            channels = response.items
            hasLoaded = true
            error = nil
        } catch {
            self.error = ChatAPI.message(for: error, fallback: "Couldn’t load channels.")
        }
    }

    private func join(_ channel: ChatConversation) async {
        guard let client = apiProvider.client, joining == nil else { return }
        joining = channel.id
        defer { joining = nil }
        do {
            let joined: ChatConversation = try await client.send(Endpoint(path: "\(ChatAPI.conversation(channel.id))/join", method: "POST"))
            dismiss()
            onOpen(joined)
        } catch {
            self.error = ChatAPI.message(for: error, fallback: "Couldn’t join \(channel.title).")
        }
    }
}
