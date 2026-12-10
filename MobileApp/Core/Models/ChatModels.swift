import Foundation

/// Someone you can chat with: a colleague or an assistant. Identified by Odoo partner id.
struct ChatPerson: Codable, Identifiable, Hashable {
    let partnerId: Int
    let name: String
    let isBot: Bool
    let title: String

    var id: Int { partnerId }

    enum CodingKeys: String, CodingKey {
        case name, title
        case partnerId = "partner_id"
        case isBot = "is_bot"
    }

    init(partnerId: Int, name: String, isBot: Bool = false, title: String = "") {
        self.partnerId = partnerId; self.name = name; self.isBot = isBot; self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        partnerId = try c.decode(Int.self, forKey: .partnerId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        isBot = try c.decodeIfPresent(Bool.self, forKey: .isBot) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    }

    /// Up to two letters for the avatar circle.
    var initials: String { ChatFormat.initials(name) }
}

enum ChatKind: String, Codable {
    case channel, group, dm

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChatKind(rawValue: raw) ?? .group   // a newer server's kinds still open as a plain thread
    }
}

struct ChatPreview: Codable, Hashable {
    let id: Int
    var text: String
    var date: Date?
    var authorName: String
    var isMine: Bool

    enum CodingKeys: String, CodingKey {
        case id, text, date
        case authorName = "author_name"
        case isMine = "is_mine"
    }

    init(id: Int, text: String, date: Date? = nil, authorName: String = "", isMine: Bool = false) {
        self.id = id; self.text = text; self.date = date; self.authorName = authorName; self.isMine = isMine
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        authorName = try c.decodeIfPresent(String.self, forKey: .authorName) ?? ""
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine) ?? false
    }
}

/// A channel, private group or direct message. Backed by an Odoo Discuss channel.
struct ChatConversation: Codable, Identifiable, Hashable {
    let id: Int
    var kind: ChatKind
    var name: String
    var description: String
    var isMember: Bool
    var isBot: Bool
    var otherPartnerId: Int?
    var memberCount: Int
    var unreadCount: Int
    var muted: Bool
    var lastMessage: ChatPreview?
    var lastActivity: Date?
    /// Only present on the detail response.
    var members: [ChatPerson]

    enum CodingKeys: String, CodingKey {
        case id, kind, name, description, muted, members
        case isMember = "is_member"
        case isBot = "is_bot"
        case otherPartnerId = "other_partner_id"
        case memberCount = "member_count"
        case unreadCount = "unread_count"
        case lastMessage = "last_message"
        case lastActivity = "last_activity"
    }

    init(id: Int, kind: ChatKind, name: String, description: String = "", isMember: Bool = true, isBot: Bool = false,
         otherPartnerId: Int? = nil, memberCount: Int = 0, unreadCount: Int = 0, muted: Bool = false,
         lastMessage: ChatPreview? = nil, lastActivity: Date? = nil, members: [ChatPerson] = []) {
        self.id = id; self.kind = kind; self.name = name; self.description = description; self.isMember = isMember
        self.isBot = isBot; self.otherPartnerId = otherPartnerId; self.memberCount = memberCount
        self.unreadCount = unreadCount; self.muted = muted; self.lastMessage = lastMessage
        self.lastActivity = lastActivity; self.members = members
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = try c.decode(ChatKind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Conversation"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        isMember = try c.decodeIfPresent(Bool.self, forKey: .isMember) ?? true
        isBot = try c.decodeIfPresent(Bool.self, forKey: .isBot) ?? false
        otherPartnerId = try c.decodeIfPresent(Int.self, forKey: .otherPartnerId)
        memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        lastMessage = try c.decodeIfPresent(ChatPreview.self, forKey: .lastMessage)
        lastActivity = try c.decodeIfPresent(Date.self, forKey: .lastActivity)
        members = try c.decodeIfPresent([ChatPerson].self, forKey: .members) ?? []
    }

    /// "#shipping" for channels, the plain name otherwise.
    var title: String { kind == .channel ? "#\(name)" : name }

    var symbol: String {
        switch kind {
        case .channel: return "number"
        case .group: return "lock"
        case .dm: return isBot ? "sparkles" : "person"
        }
    }
}

struct ChatConversationList: Decodable {
    let items: [ChatConversation]
    let unreadTotal: Int
    let me: ChatPerson?

    enum CodingKeys: String, CodingKey {
        case items, me
        case unreadTotal = "unread_total"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([ChatConversation].self, forKey: .items) ?? []
        unreadTotal = try c.decodeIfPresent(Int.self, forKey: .unreadTotal) ?? 0
        me = try c.decodeIfPresent(ChatPerson.self, forKey: .me)
    }
}

struct ChatBrowseResponse: Decodable { let items: [ChatConversation] }

struct ChatPeopleResponse: Decodable {
    let items: [ChatPerson]
    let me: ChatPerson?
}

struct ChatAttachment: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let mimetype: String
    let size: Int
    let isImage: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, mimetype, size
        case isImage = "is_image"
    }

    init(id: Int, name: String, mimetype: String = "application/octet-stream", size: Int = 0, isImage: Bool = false) {
        self.id = id; self.name = name; self.mimetype = mimetype; self.size = size; self.isImage = isImage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "file"
        mimetype = try c.decodeIfPresent(String.self, forKey: .mimetype) ?? "application/octet-stream"
        size = try c.decodeIfPresent(Int.self, forKey: .size) ?? 0
        isImage = try c.decodeIfPresent(Bool.self, forKey: .isImage) ?? mimetype.hasPrefix("image/")
    }
}

struct ChatReaction: Codable, Hashable, Identifiable {
    let emoji: String
    var count: Int
    var mine: Bool
    var names: [String]

    var id: String { emoji }

    init(emoji: String, count: Int, mine: Bool = false, names: [String] = []) {
        self.emoji = emoji; self.count = count; self.mine = mine; self.names = names
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decode(String.self, forKey: .emoji)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
    }

    /// The reactions after I tap `emoji`: mine is added, or taken back if it was already there.
    static func toggled(_ reactions: [ChatReaction], emoji: String, myName: String = "You") -> [ChatReaction] {
        var result = reactions
        if let index = result.firstIndex(where: { $0.emoji == emoji }) {
            if result[index].mine {
                result[index].mine = false
                result[index].count -= 1
                if let mine = result[index].names.firstIndex(of: myName) { result[index].names.remove(at: mine) }
                if result[index].count <= 0 { result.remove(at: index) }
            } else {
                result[index].mine = true
                result[index].count += 1
                result[index].names.append(myName)
            }
        } else {
            result.append(ChatReaction(emoji: emoji, count: 1, mine: true, names: [myName]))
        }
        return result
    }

    /// The first emoji in what the keyboard produced, or nil for letters, digits and blanks.
    /// The server stores up to 16 code points, which covers every emoji including family sequences.
    static func emoji(in typed: String) -> String? {
        for character in typed {
            let scalars = character.unicodeScalars
            guard scalars.count <= 16, let first = scalars.first else { continue }
            let pictured = scalars.contains { $0.properties.isEmojiPresentation }
                || (first.properties.isEmoji && scalars.count > 1)
            if pictured { return String(character) }
        }
        return nil
    }
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case message, system
        init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .message
        }
    }

    let id: Int
    var kind: Kind
    var text: String
    var date: Date?
    var author: ChatPerson?
    var isMine: Bool
    var edited: Bool
    var removed: Bool
    var attachments: [ChatAttachment]
    var reactions: [ChatReaction]

    enum CodingKeys: String, CodingKey {
        case id, kind, text, date, author, edited, removed, attachments, reactions
        case isMine = "is_mine"
    }

    init(id: Int, kind: Kind = .message, text: String, date: Date? = nil, author: ChatPerson? = nil, isMine: Bool = false,
         edited: Bool = false, removed: Bool = false, attachments: [ChatAttachment] = [], reactions: [ChatReaction] = []) {
        self.id = id; self.kind = kind; self.text = text; self.date = date; self.author = author; self.isMine = isMine
        self.edited = edited; self.removed = removed; self.attachments = attachments; self.reactions = reactions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .message
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        author = try c.decodeIfPresent(ChatPerson.self, forKey: .author)
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine) ?? false
        edited = try c.decodeIfPresent(Bool.self, forKey: .edited) ?? false
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        attachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        reactions = try c.decodeIfPresent([ChatReaction].self, forKey: .reactions) ?? []
    }
}

/// The reply an assistant is writing right now: all of its text so far.
struct ChatDraft: Decodable, Equatable {
    let name: String
    let text: String

    init(name: String, text: String) { self.name = name; self.text = text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    enum CodingKeys: String, CodingKey { case name, text }
}

/// Reveals a streamed reply a little at a time, so text that arrives in bursts reads as typing.
enum ChatStream {
    /// `shown` extended by up to `count` characters of `target`. Only ever a prefix of `target`:
    /// if the server's text is not a continuation, it falls back to what both agree on first.
    static func extend(_ shown: String, toward target: String, by count: Int) -> String {
        var kept = shown
        if !target.hasPrefix(kept) { kept = kept.commonPrefix(with: target) }
        let have = kept.count
        guard count > 0, have < target.count else { return kept }
        return String(target.prefix(have + count))
    }
}

/// Sets the typing speed for a streamed reply. Text arrives in a chunk each time the phone asks,
/// so each chunk is spread evenly over the time until the next one is expected. The result is a
/// steady pace that follows the assistant's own speed, with no sprint-and-stall.
struct ChatStreamPacer {
    /// Characters a second. A short tail never drags.
    static let minimumRate = 45.0
    /// Once the whole reply is known, the rest is shown within about this long.
    static let finishWithin = 0.8

    private(set) var rate = ChatStreamPacer.minimumRate
    private var lastArrival: Date?
    private var interval = 1.0
    private var carry = 0.0

    /// More text arrived. `backlog` is how many characters are known but not yet shown.
    mutating func arrived(backlog: Int, at now: Date = Date(), final: Bool = false) {
        if let lastArrival {
            let gap = min(max(now.timeIntervalSince(lastArrival), 0.3), 3)
            interval = interval * 0.5 + gap * 0.5
        }
        lastArrival = now
        if final {
            rate = max(rate, Double(backlog) / Self.finishWithin)
        } else {
            // A little longer than the expected gap, so there is still something to type when
            // the next chunk is slightly late.
            rate = max(Self.minimumRate, Double(backlog) / (interval * 1.15))
        }
    }

    /// How many characters to reveal now, `elapsed` seconds after the last call.
    mutating func take(elapsed: TimeInterval, backlog: Int) -> Int {
        guard backlog > 0 else {
            carry = 0
            return 0
        }
        carry += rate * max(0, elapsed)
        let whole = min(backlog, Int(carry))
        carry -= Double(whole)
        return whole
    }
}

struct ChatMessagePage: Decodable {
    let items: [ChatMessage]
    let hasMore: Bool
    /// Assistants currently preparing a reply.
    let working: [String]
    /// What they have written so far, from servers that stream replies. Empty otherwise.
    let drafts: [ChatDraft]
    /// Direct messages: the newest message the other person has seen.
    let seenMessageId: Int?
    let unreadCount: Int
    let firstUnreadId: Int?

    enum CodingKeys: String, CodingKey {
        case items, working, drafts
        case hasMore = "has_more"
        case seenMessageId = "seen_message_id"
        case unreadCount = "unread_count"
        case firstUnreadId = "first_unread_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([ChatMessage].self, forKey: .items) ?? []
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        working = try c.decodeIfPresent([String].self, forKey: .working) ?? []
        drafts = (try c.decodeIfPresent([ChatDraft].self, forKey: .drafts) ?? []).filter { !$0.text.isEmpty }
        seenMessageId = try c.decodeIfPresent(Int.self, forKey: .seenMessageId)
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        firstUnreadId = try c.decodeIfPresent(Int.self, forKey: .firstUnreadId)
    }
}

// MARK: - Requests

struct ChatUpload: Encodable, Hashable {
    let name: String
    let dataBase64: String

    enum CodingKeys: String, CodingKey {
        case name
        case dataBase64 = "data_base64"
    }
}

struct ChatSendRequest: Encodable {
    let text: String?
    let attachments: [ChatUpload]
    /// The same token is sent again on a retry, so the server never posts a message twice.
    let clientToken: String

    enum CodingKeys: String, CodingKey {
        case text, attachments
        case clientToken = "client_token"
    }
}

struct ChatEditRequest: Encodable {
    let text: String
}

extension ChatMessage {
    /// How long after sending a message its text can still be changed.
    static let editWindow: TimeInterval = 15 * 60

    /// My own written messages can be edited for a while after they are sent.
    func canEdit(at now: Date = Date()) -> Bool {
        guard isMine, kind == .message, !removed, !text.isEmpty, let date else { return false }
        return now.timeIntervalSince(date) < Self.editWindow
    }

    /// My own messages can be unsent at any time.
    var canUnsend: Bool { isMine && kind == .message && !removed }
}

extension ChatReaction {
    /// Who reacted, with me first as "You". `myName` is how the server lists me.
    func people(myName: String?) -> [String] {
        var others = names
        if mine {
            if let index = others.firstIndex(of: "You") { others.remove(at: index) }
            else if let myName, let index = others.firstIndex(of: myName) { others.remove(at: index) }
        }
        return (mine ? ["You"] : []) + others
    }
}

struct ChatReactionRequest: Encodable {
    let emoji: String
    let add: Bool
}

struct ChatReadRequest: Encodable {
    let lastMessageId: Int?
    enum CodingKeys: String, CodingKey { case lastMessageId = "last_message_id" }
}

struct ChatReadResponse: Decodable {
    let unreadCount: Int
    enum CodingKeys: String, CodingKey { case unreadCount = "unread_count" }
}

struct ChatOpenDMRequest: Encodable {
    let partnerIds: [Int]
    enum CodingKeys: String, CodingKey { case partnerIds = "partner_ids" }
}

struct ChatCreateChannelRequest: Encodable {
    let name: String
    let description: String?
    let isPrivate: Bool
    let partnerIds: [Int]

    enum CodingKeys: String, CodingKey {
        case name, description
        case isPrivate = "private"
        case partnerIds = "partner_ids"
    }
}

struct ChatAddMembersRequest: Encodable {
    let partnerIds: [Int]
    enum CodingKeys: String, CodingKey { case partnerIds = "partner_ids" }
}

struct ChatMuteRequest: Encodable { let muted: Bool }

// MARK: - Local state

/// A message typed on this phone that the server has not confirmed yet.
struct ChatPendingMessage: Identifiable, Hashable {
    let token: String
    let text: String
    let uploads: [ChatUpload]
    let createdAt: Date
    var failure: String?
    /// Set when the server's copy showed up in a refresh before the send call returned, so the
    /// message is not shown twice in the meantime.
    var arrivedId: Int? = nil

    var id: String { token }
    var isFailed: Bool { failure != nil }
}

/// One line in a conversation.
enum ChatRow: Identifiable, Hashable {
    case day(Date)
    case unreadMarker
    case message(ChatMessage, showsHeader: Bool)
    case pending(ChatPendingMessage, showsHeader: Bool)
    /// An assistant preparing a reply, or writing one.
    case activity(name: String, writing: Bool)

    var id: String {
        switch self {
        case .day(let date): return "day-\(Int(date.timeIntervalSince1970))"
        case .unreadMarker: return "unread"
        case .message(let message, _): return "m-\(message.id)"
        case .activity(let name, _): return "activity-\(name)"
        case .pending(let pending, _): return "p-\(pending.token)"
        }
    }
}

/// A row with the identity the screen keeps for it. An assistant's "working" dots, the reply as
/// it is written and the finished message are one row to the screen: it changes in place and is
/// never taken out and put back, which is what made the conversation jump at the end of a reply.
struct ChatDisplayRow: Identifiable, Hashable {
    let id: String
    let row: ChatRow
}

enum ChatTimeline {
    /// Consecutive messages from one person within this window share one name line, like Slack.
    static let groupingWindow: TimeInterval = 5 * 60

    static func rows(messages: [ChatMessage], pending: [ChatPendingMessage], firstUnreadId: Int? = nil,
                     calendar: Calendar = .current) -> [ChatRow] {
        var rows: [ChatRow] = []
        var previous: ChatMessage?
        var lastDay: Date?
        for message in messages {
            var broke = false
            if let date = message.date {
                let day = calendar.startOfDay(for: date)
                if day != lastDay {
                    rows.append(.day(day))
                    lastDay = day
                    broke = true
                }
            }
            if let firstUnreadId, message.id == firstUnreadId, previous != nil {
                rows.append(.unreadMarker)
                broke = true
            }
            let continues: Bool = {
                guard !broke, let previous, message.kind == .message, previous.kind == .message,
                      let author = message.author, author.partnerId == previous.author?.partnerId,
                      let date = message.date, let previousDate = previous.date else { return false }
                return date.timeIntervalSince(previousDate) < groupingWindow
            }()
            rows.append(.message(message, showsHeader: message.kind == .message && !continues))
            previous = message
        }
        // Messages still being sent sit where they will land: under today's date, and under my
        // own name unless they continue what I just wrote.
        var mineBefore: Date? = previous.flatMap { $0.isMine && $0.kind == .message ? $0.date : nil }
        for item in pending where item.arrivedId == nil {
            let day = calendar.startOfDay(for: item.createdAt)
            var broke = false
            if day != lastDay {
                rows.append(.day(day))
                lastDay = day
                broke = true
            }
            let continues = !broke && (mineBefore.map { item.createdAt.timeIntervalSince($0) < groupingWindow } ?? false)
            rows.append(.pending(item, showsHeader: !continues))
            mineBefore = item.createdAt
        }
        return rows
    }

    /// Adds or replaces by id and keeps the conversation in server order.
    static func merge(_ existing: [ChatMessage], with incoming: [ChatMessage]) -> [ChatMessage] {
        guard !incoming.isEmpty else { return existing }
        var byId = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for message in incoming { byId[message.id] = message }
        return byId.values.sorted { $0.id < $1.id }
    }
}

enum ChatFormat {
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }

    static func day(_ date: Date, calendar: Calendar = .current, now: Date = Date()) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// Compact stamp for the conversation list: a time today, otherwise a short day.
    static func listStamp(_ date: Date, calendar: Calendar = .current, now: Date = Date()) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func working(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return "\(names[0]) is working on it…"
        default: return "\(names.joined(separator: " and ")) are working on it…"
        }
    }

    /// Message text with tappable links. Assistant replies also get light Markdown (bold, italics, code).
    /// Staff messages are never parsed as Markdown: a SKU like `HG_5LB_WW` must stay exactly as typed.
    static func attributed(_ text: String, markdown: Bool) -> AttributedString {
        var result: AttributedString
        if markdown, let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            result = parsed
        } else {
            result = AttributedString(text)
        }
        let plain = String(result.characters)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        let whole = NSRange(plain.startIndex..<plain.endIndex, in: plain)
        for match in detector.matches(in: plain, options: [], range: whole) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let range = Range(match.range, in: plain) else { continue }
            let offset = plain.distance(from: plain.startIndex, to: range.lowerBound)
            let length = plain.distance(from: range.lowerBound, to: range.upperBound)
            let start = result.characters.index(result.startIndex, offsetBy: offset)
            let end = result.characters.index(start, offsetBy: length)
            if result[start..<end].link == nil { result[start..<end].link = url }
        }
        return result
    }
}
