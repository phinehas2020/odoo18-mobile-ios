import XCTest
import SwiftUI
@testable import MobileOdoo

final class ChatTests: XCTestCase {
    static let listFixture = Data(#"""
    {"items":[
      {"id":40,"kind":"dm","name":"Gristmill Assistant","description":"","is_member":true,"is_bot":true,"other_partner_id":90,
       "member_count":2,"unread_count":1,"muted":false,
       "last_message":{"id":900,"text":"It is waiting on a label.","date":"2026-12-09 20:15:00","author_name":"Gristmill Assistant","is_mine":false},
       "last_activity":"2026-12-09 20:15:00"},
      {"id":13,"kind":"channel","name":"shipping","description":"Trucks and labels","is_member":true,"is_bot":false,"other_partner_id":null,
       "member_count":6,"unread_count":3,"muted":false,
       "last_message":{"id":880,"text":"Truck is here","date":"2026-12-09 19:02:00","author_name":"Anna Miller","is_mine":false},
       "last_activity":"2026-12-09 19:02:00"},
      {"id":17,"kind":"group","name":"owners","description":"","is_member":true,"is_bot":false,"other_partner_id":null,
       "member_count":2,"unread_count":4,"muted":true,"last_message":null,"last_activity":"2026-12-01 10:00:00"},
      {"id":21,"kind":"dm","name":"Ben Stone","description":"","is_member":true,"is_bot":false,"other_partner_id":8,
       "member_count":2,"unread_count":0,"muted":false,
       "last_message":{"id":870,"text":"Got a minute?","date":"2026-12-08 15:00:00","author_name":"Me","is_mine":true},
       "last_activity":"2026-12-08 15:00:00"}
    ],
    "unread_total":4,
    "me":{"partner_id":7,"name":"Cara Field","is_bot":false,"title":"Packing lead"}}
    """#.utf8)

    static func message(_ id: Int, _ text: String, author: Int = 8, name: String = "Ben Stone", mine: Bool = false,
                        date: String = "2026-12-09 19:00:00", bot: Bool = false) -> String {
        #"""
        {"id":\#(id),"kind":"message","text":"\#(text)","date":"\#(date)",
         "author":{"partner_id":\#(author),"name":"\#(name)","is_bot":\#(bot),"title":""},
         "is_mine":\#(mine),"edited":false,"removed":false,"attachments":[],"reactions":[]}
        """#
    }

    static func page(_ messages: [String], hasMore: Bool = false, working: [String] = [], seen: Int? = nil,
                     unread: Int = 0, firstUnread: Int? = nil, draft: String? = nil) -> Data {
        let names = working.map { "\"\($0)\"" }.joined(separator: ",")
        let drafts = draft.map { #""drafts":[{"name":"Gristmill Assistant","text":"\#($0)"}],"# } ?? ""
        return Data(#"""
        {"items":[\#(messages.joined(separator: ","))],"has_more":\#(hasMore),"working":[\#(names)],\#(drafts)
         "seen_message_id":\#(seen.map(String.init) ?? "null"),"unread_count":\#(unread),
         "first_unread_id":\#(firstUnread.map(String.init) ?? "null")}
        """#.utf8)
    }

    @MainActor
    private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://example.com")!, authStore: AuthStore(), session: URLSession(configuration: config), errorStore: nil)
    }

    private func respond(_ status: Int, _ body: Data, for request: URLRequest) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
    }

    private func body(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: 4096)
                if read <= 0 { break }
                collected.append(buffer, count: read)
            }
            data = collected
        }
        return (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    private func makeDefaults() -> UserDefaults {
        let name = "chat-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    // MARK: Models

    @MainActor
    func testConversationListDecodesAndGroupsAssistantChannelsAndDirectMessages() throws {
        let list = try DateCoding.decoder.decode(ChatConversationList.self, from: Self.listFixture)
        XCTAssertEqual(list.items.count, 4)
        XCTAssertEqual(list.me?.name, "Cara Field")
        XCTAssertEqual(list.items[0].lastMessage?.date, ISO8601DateFormatter().date(from: "2026-12-09T20:15:00Z"), "Odoo's naive datetimes are UTC")
        XCTAssertEqual(list.items[1].title, "#shipping")
        XCTAssertEqual(list.items[3].title, "Ben Stone")
        let sections = ChatStore.sections(list.items, matching: "")
        XCTAssertEqual(sections.map(\.title), ["Assistant", "Channels", "Direct messages"])
        XCTAssertEqual(sections[1].items.map(\.name), ["shipping", "owners"], "Private groups sit with channels")
        XCTAssertEqual(ChatStore.sections(list.items, matching: "ben").flatMap(\.items).map(\.id), [21])
        XCTAssertTrue(ChatStore.sections(list.items, matching: "nothing").isEmpty)
    }

    func testUnknownKindsAndMissingFieldsFromANewerServerStillDecode() throws {
        let data = Data(#"{"items":[{"id":5,"kind":"thread","name":"later"}],"me":{"partner_id":7}}"#.utf8)
        let list = try DateCoding.decoder.decode(ChatConversationList.self, from: data)
        XCTAssertEqual(list.items.first?.kind, .group)
        XCTAssertEqual(list.items.first?.unreadCount, 0)
        XCTAssertEqual(list.me?.name, "Unknown")
        let message = try DateCoding.decoder.decode(ChatMessage.self, from: Data(#"{"id":1,"kind":"poll"}"#.utf8))
        XCTAssertEqual(message.kind, .message)
        XCTAssertEqual(message.text, "")
    }

    func testSendRequestUsesServerFieldNames() throws {
        let request = ChatSendRequest(text: "Hi", attachments: [ChatUpload(name: "a.jpg", dataBase64: "QUJD")], clientToken: "tok")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: DateCoding.encoder.encode(request)) as? [String: Any])
        XCTAssertEqual(json["text"] as? String, "Hi")
        XCTAssertEqual(json["client_token"] as? String, "tok")
        let attachment = try XCTUnwrap((json["attachments"] as? [[String: Any]])?.first)
        XCTAssertEqual(attachment["data_base64"] as? String, "QUJD")
        let channel = ChatCreateChannelRequest(name: "milling", description: nil, isPrivate: true, partnerIds: [8])
        let channelJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: DateCoding.encoder.encode(channel)) as? [String: Any])
        XCTAssertEqual(channelJSON["private"] as? Bool, true)
        XCTAssertEqual(channelJSON["partner_ids"] as? [Int], [8])
    }

    // MARK: Timeline

    private func decode(_ json: String) throws -> ChatMessage {
        try DateCoding.decoder.decode(ChatMessage.self, from: Data(json.utf8))
    }

    func testTimelineGroupsByDayAndCollapsesRunsFromOnePerson() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let messages = try [
            decode(Self.message(1, "Morning", date: "2026-12-08 14:00:00")),
            decode(Self.message(2, "Second thought", date: "2026-12-08 14:02:00")),
            decode(Self.message(3, "Much later", date: "2026-12-08 14:20:00")),
            decode(Self.message(4, "Reply", author: 9, name: "Anna Miller", date: "2026-12-08 14:21:00")),
            decode(Self.message(5, "Next day", author: 9, name: "Anna Miller", date: "2026-12-09 14:21:30")),
        ]
        let pending = ChatPendingMessage(token: "t1", text: "On my way", uploads: [], createdAt: Date(), failure: nil)
        let rows = ChatTimeline.rows(messages: messages, pending: [pending], firstUnreadId: 4, calendar: utc)
        let shape: [String] = rows.map { row in
            switch row {
            case .day: return "day"
            case .unreadMarker: return "new"
            case .message(let message, let header): return "\(message.id)\(header ? "H" : "")"
            case .pending(_, let header): return "pending\(header ? "H" : "")"
            case .activity: return "activity"
            }
        }
        XCTAssertEqual(shape, ["day", "1H", "2", "3H", "new", "4H", "day", "5H", "day", "pendingH"],
                       "A message being sent sits under today's date and my name, where it will land")
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "Row ids must be unique for scrolling")
    }

    func testMergeReplacesEditedMessagesAndKeepsServerOrder() throws {
        let existing = try [decode(Self.message(1, "one")), decode(Self.message(3, "three"))]
        let incoming = try [decode(Self.message(3, "three edited")), decode(Self.message(2, "two"))]
        let merged = ChatTimeline.merge(existing, with: incoming)
        XCTAssertEqual(merged.map(\.id), [1, 2, 3])
        XCTAssertEqual(merged.last?.text, "three edited")
    }

    func testStaffTextIsNeverParsedAsMarkdownButAssistantRepliesAre() {
        let staff = ChatFormat.attributed("SKU HG_5LB_WW *urgent* see https://example.com/orders/1042", markdown: false)
        XCTAssertEqual(String(staff.characters), "SKU HG_5LB_WW *urgent* see https://example.com/orders/1042")
        let links = staff.runs.compactMap { $0.link }
        XCTAssertEqual(links, [URL(string: "https://example.com/orders/1042")!], "Links are tappable")
        let bot = ChatFormat.attributed("It is waiting on a **label**.\n- Reprint it", markdown: true)
        XCTAssertEqual(String(bot.characters), "It is waiting on a label.\n- Reprint it", "Bold markers are applied, line breaks kept")
        XCTAssertTrue(bot.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @MainActor
    func testStreamedReplyShowsWhileWrittenThenTheMessageFinishesTyping() async throws {
        let final = "It is waiting on a label. Reprint it from the packing screen and scan the box again."
        var polls = 0
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path.hasSuffix("/messages") {
                polls += 1
                switch polls {
                case 1: return self.respond(200, Self.page([Self.message(5, "Why is 1042 stuck?", mine: true)]), for: request)
                case 2: return self.respond(200, Self.page([], working: ["Gristmill Assistant"]), for: request)
                case 3: return self.respond(200, Self.page([], working: ["Gristmill Assistant"], draft: "It is waiting"), for: request)
                case 4: return self.respond(200, Self.page([], working: ["Gristmill Assistant"]), for: request)
                default:
                    return self.respond(200, Self.page([Self.message(6, final, author: 90, name: "Gristmill Assistant", bot: true)]), for: request)
                }
            }
            if path.hasSuffix("/read") { return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request) }
            return self.respond(200, Data(#"{"id":40,"kind":"dm","name":"Gristmill Assistant","is_bot":true}"#.utf8), for: request)
        }
        let model = ChatThreadModel(conversationId: 40)
        let client = client()
        await model.load(client: client)
        await model.poll(client: client)
        XCTAssertNil(model.streaming, "Working, but nothing written yet")
        let rowId = try XCTUnwrap(model.rows.last?.id)
        XCTAssertEqual(model.rows.last?.row, .activity(name: "Gristmill Assistant", writing: false))
        XCTAssertEqual(model.pollInterval, .seconds(2))
        await model.poll(client: client)
        XCTAssertEqual(model.pollInterval, .milliseconds(800))
        let whole = ChatDraft(name: "Gristmill Assistant", text: "It is waiting")
        for _ in 0..<200 where model.streaming != whole { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.streaming, whole)
        XCTAssertEqual(model.rows.last, ChatDisplayRow(id: rowId, row: .activity(name: "Gristmill Assistant", writing: true)))

        await model.poll(client: client)
        XCTAssertEqual(model.streaming, whole, "A refresh between two steps keeps what is written on screen")

        await model.poll(client: client)
        XCTAssertNil(model.streaming, "The finished message takes the draft's place at once")
        XCTAssertEqual(model.messages.last?.text, final)
        XCTAssertEqual(model.revealingMessageId, 6, "and carries on typing from the same spot")
        XCTAssertEqual(model.rows.last?.id, rowId, "Dots, draft and finished message are one row: nothing is removed and re-added")
        XCTAssertEqual(model.rows.filter { $0.id == rowId }.count, 1)
        XCTAssertTrue(final.hasPrefix(model.stream.text) && model.stream.text.count >= whole.text.count, "No jump back, no jump ahead")
        XCTAssertEqual(model.pollInterval, .seconds(4))
        for _ in 0..<200 where model.revealingMessageId != nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNil(model.revealingMessageId, "Typing ends and the message stands on its own")
        XCTAssertNil(model.streaming)
    }

    @MainActor
    func testReplyThatWasNeverStreamedAppearsWhole() async throws {
        var polls = 0
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path.hasSuffix("/messages") {
                polls += 1
                if polls == 1 { return self.respond(200, Self.page([Self.message(5, "Hi", mine: true)]), for: request) }
                return self.respond(200, Self.page([Self.message(6, "Hello there", author: 90, name: "Gristmill Assistant", bot: true)]), for: request)
            }
            if path.hasSuffix("/read") { return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request) }
            return self.respond(200, Data(#"{"id":40,"kind":"dm","name":"Gristmill Assistant","is_bot":true}"#.utf8), for: request)
        }
        let model = ChatThreadModel(conversationId: 40)
        let client = client()
        await model.load(client: client)
        await model.poll(client: client)
        XCTAssertNil(model.revealingMessageId)
        XCTAssertNil(model.streaming)
        XCTAssertEqual(model.rows.count, 3, "The date and both messages")
    }

    func testStreamedReplyIsRevealedByExtendingOnly() {
        let target = "Order **S1042** is waiting on a label. Reprint it from the packing screen."
        var shown = ""
        while shown != target {
            let next = ChatStream.extend(shown, toward: target, by: 7)
            XCTAssertTrue(next.hasPrefix(shown) && next.count > shown.count && target.hasPrefix(next))
            shown = next
        }
        XCTAssertEqual(ChatStream.extend(target, toward: target, by: 5), target)
        XCTAssertEqual(ChatStream.extend("Order", toward: target, by: 0), "Order")
        // If the server's text is not a continuation, fall back to what both agree on.
        XCTAssertEqual(ChatStream.extend("Order S9", toward: "Order", by: 3), "Order")
    }

    func testStreamedReplyIsTypedAtASteadyPaceThatFollowsTheServer() {
        // 120 characters arrive every 0.8 seconds; the screen redraws 30 times a second.
        var pacer = ChatStreamPacer()
        let start = Date(timeIntervalSince1970: 0)
        var known = 0, shown = 0
        var perSecond: [Int] = []
        var longestStall = 0, stall = 0
        for tick in 0..<(30 * 8) {
            let now = start.addingTimeInterval(Double(tick) / 30)
            if tick % 24 == 0 {
                known += 120
                pacer.arrived(backlog: known - shown, at: now)
            }
            let step = pacer.take(elapsed: 1.0 / 30, backlog: known - shown)
            shown += step
            stall = step == 0 ? stall + 1 : 0
            longestStall = max(longestStall, stall)
            if tick % 30 == 29 { perSecond.append(shown - perSecond.reduce(0, +)) }
        }
        let settled = perSecond.dropFirst(2)
        XCTAssertLessThan(longestStall, 6, "Never sits still for a visible moment while text keeps arriving")
        XCTAssertGreaterThan(settled.min() ?? 0, 110, "Keeps up with 150 characters a second")
        XCTAssertLessThan(settled.max() ?? 999, 190, "without sprinting")
        XCTAssertLessThan(known - shown, 200, "and never falls far behind")

        // Once the whole reply is known, what is left is shown within about a second.
        pacer.arrived(backlog: 400, at: start.addingTimeInterval(9), final: true)
        var left = 400, ticks = 0
        while left > 0, ticks < 100 { left -= pacer.take(elapsed: 1.0 / 30, backlog: left); ticks += 1 }
        XCTAssertLessThanOrEqual(ticks, 30)
    }

    func testHalfWrittenMarkdownNeverShowsAsRawSymbols() {
        XCTAssertEqual(ChatMarkdown.settled("Order **S10"), "Order **S10**", "Bold is closed for now")
        XCTAssertEqual(ChatMarkdown.settled("Order **"), "Order", "An opener with nothing after it waits")
        XCTAssertEqual(ChatMarkdown.settled("Order **S1042** is *wait"), "Order **S1042** is *wait*")
        XCTAssertEqual(ChatMarkdown.settled("Order **S1042** is ready"), "Order **S1042** is ready", "Finished text is left alone")
        XCTAssertEqual(ChatMarkdown.settled("Run `odoo-bin -u"), "Run `odoo-bin -u`")
        XCTAssertEqual(ChatMarkdown.settled("SKU HG_5LB_WW is low"), "SKU HG_5LB_WW is low", "Underscores in a SKU are not italics")
        XCTAssertEqual(ChatMarkdown.settled("See [the order](https://example.com/or"), "See the order")
        XCTAssertEqual(ChatMarkdown.settled("Steps:\n\n#"), "Steps:", "A lone marker waits for its text")
        XCTAssertEqual(ChatMarkdown.settled("Steps:\n- Print\n-"), "Steps:\n- Print")
        XCTAssertEqual(ChatMarkdown.settled("Steps:\n1."), "Steps:")
        XCTAssertEqual(ChatMarkdown.settled("* Print the **label"), "* Print the **label**", "A bullet's star is not italics")

        let header = "Here:\n\n| SKU | On hand |"
        XCTAssertEqual(ChatMarkdown.settled(header), "Here:", "A table waits until it can be drawn as one")
        XCTAssertEqual(ChatMarkdown.settled(header + "\n|--"), header + "\n|--")
        XCTAssertEqual(ChatMarkdown.parse(ChatMarkdown.settled(header + "\n|---|---|\n| HG_5LB | 4")).last,
                       .table([["SKU", "On hand"], ["HG_5LB", "4"]]))

        let code = "Run:\n```\nodoo-bin **not bold"
        XCTAssertEqual(ChatMarkdown.settled(code), code, "Inside a code block everything is literal")
        XCTAssertEqual(ChatMarkdown.parse(ChatMarkdown.settled(code)).last, .code("odoo-bin **not bold"))
    }

    func testPageDecodesDraftsAndToleratesServersWithoutThem() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(ChatMessagePage.self, from: Self.page([], working: ["Gristmill Assistant"]))
        XCTAssertEqual(old.drafts, [])
        let live = try decoder.decode(ChatMessagePage.self,
                                      from: Self.page([], working: ["Gristmill Assistant"], draft: "It is waiting"))
        XCTAssertEqual(live.drafts, [ChatDraft(name: "Gristmill Assistant", text: "It is waiting")])
        let empty = try decoder.decode(ChatMessagePage.self, from: Self.page([], working: ["Gristmill Assistant"], draft: ""))
        XCTAssertEqual(empty.drafts, [], "Nothing written yet is not a draft")
    }

    func testAssistantRepliesAreSplitIntoMarkdownBlocks() {
        let reply = """
        ## Order 1042
        It is waiting on a **label**.
        1. Reprint it
           - from Packing
        2. Scan it

        ```
        HG_5LB_WW x 2
        ```

        | Step | Command |
        | --- | --- |
        | Find | `a | b` |

        > Ask Batyah if it fails.
        ---
        """
        XCTAssertEqual(ChatMarkdown.parse(reply), [
            .heading(2, "Order 1042"),
            .paragraph("It is waiting on a **label**."),
            .list([
                ChatMarkdownItem(level: 0, marker: "1.", text: "Reprint it"),
                ChatMarkdownItem(level: 1, marker: "◦", text: "from Packing"),
                ChatMarkdownItem(level: 0, marker: "2.", text: "Scan it"),
            ]),
            .code("HG_5LB_WW x 2"),
            .table([["Step", "Command"], ["Find", "`a | b`"]]),
            .quote("Ask Batyah if it fails."),
            .rule,
        ])
        XCTAssertEqual(ChatMarkdown.parse("Plain reply with 2 * 3 and #1042."), [.paragraph("Plain reply with 2 * 3 and #1042.")])
        XCTAssertEqual(ChatMarkdown.parse("```\nnever closed"), [.code("never closed")], "A reply cut off mid-block still shows")
        let inline = ChatMarkdown.inline("Run `fleet doctor`, see https://example.com/a")
        XCTAssertEqual(String(inline.characters), "Run fleet doctor, see https://example.com/a")
        XCTAssertEqual(inline.runs.compactMap { $0.link }, [URL(string: "https://example.com/a")!])
    }

    func testInitialsAndWorkingText() {
        XCTAssertEqual(ChatFormat.initials("Anna Miller"), "AM")
        XCTAssertEqual(ChatFormat.initials("shipping"), "S")
        XCTAssertEqual(ChatFormat.initials("  "), "?")
        XCTAssertEqual(ChatFormat.working(["Gristmill Assistant"]), "Gristmill Assistant is working on it…")
        XCTAssertEqual(ChatFormat.working([]), "")
    }

    func testPhotosAreShrunkBeforeSending() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500))
        }
        let data = try XCTUnwrap(ChatImageEncoder.jpeg(from: big))
        let image = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThanOrEqual(max(image.size.width * image.scale, image.size.height * image.scale), 2048)
        let upload = try XCTUnwrap(ChatImageEncoder.upload(from: big, index: 2, now: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(upload.name, "photo-100-2.jpg")
        XCTAssertNotNil(Data(base64Encoded: upload.dataBase64))
    }

    // MARK: Deep links

    func testChatPushOpensTheConversation() {
        XCTAssertEqual(DeepLinkParser.parse(userInfo: ["deeplink": ["module": "chat", "id": 13]]), .chat(id: 13))
        XCTAssertEqual(DeepLinkParser.parse(userInfo: ["deeplink": ["module": "chat"]]), .chatHome)
    }

    // MARK: Store

    @MainActor
    func testStoreLoadsBadgeIgnoresMutedAndRemembersTheServerHasChat() async {
        let defaults = makeDefaults()
        let store = ChatStore(defaults: defaults)
        XCTAssertFalse(store.isAvailable, "The tab stays hidden until the server answers")
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/chat/conversations")
            return self.respond(200, Self.listFixture, for: request)
        }
        await store.load(client: client())
        XCTAssertTrue(store.hasLoaded)
        XCTAssertTrue(store.isAvailable)
        XCTAssertEqual(store.unreadTotal, 4, "Muted conversations do not count toward the badge")
        store.markRead(13)
        XCTAssertEqual(store.unreadTotal, 1)
        XCTAssertTrue(ChatStore(defaults: defaults).isAvailable, "Remembered for the next launch")
    }

    @MainActor
    func testStoreHidesChatOnServersWithoutTheModule() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: "chatAvailableOnServer")
        let store = ChatStore(defaults: defaults)
        MockURLProtocol.requestHandler = { request in self.respond(404, Data(#"{"detail":"Not Found"}"#.utf8), for: request) }
        await store.load(client: client())
        XCTAssertFalse(store.isAvailable)
        XCTAssertNotNil(store.errorMessage)
    }

    @MainActor
    func testStoreKeepsPreviewCurrentFromAnOpenConversation() async throws {
        let store = ChatStore(defaults: makeDefaults())
        MockURLProtocol.requestHandler = { request in self.respond(200, Self.listFixture, for: request) }
        await store.load(client: client())
        store.notePreview(13, message: try decode(Self.message(990, "Unloaded", mine: true)))
        XCTAssertEqual(store.conversation(13)?.lastMessage?.text, "Unloaded")
        store.notePreview(13, message: try decode(Self.message(100, "Old news")))
        XCTAssertEqual(store.conversation(13)?.lastMessage?.text, "Unloaded", "Older messages never replace the preview")
    }

    // MARK: Conversation

    @MainActor
    func testLoadMarksReadAndShowsWhereUnreadBegins() async {
        var readBody: [String: Any] = [:]
        MockURLProtocol.requestHandler = { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/api/v1/chat/conversations/13/messages"):
                return self.respond(200, Self.page([Self.message(1, "old", mine: true), Self.message(2, "new one"), Self.message(3, "new two")],
                                                   hasMore: true, unread: 2, firstUnread: 2), for: request)
            case ("POST", "/api/v1/chat/conversations/13/read"):
                readBody = self.body(of: request)
                return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request)
            case ("GET", "/api/v1/chat/conversations/13"):
                return self.respond(200, Data(#"{"id":13,"kind":"channel","name":"shipping","is_member":true,"member_count":6,"members":[{"partner_id":8,"name":"Ben Stone"}]}"#.utf8), for: request)
            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                return self.respond(500, Data(), for: request)
            }
        }
        let model = ChatThreadModel(conversationId: 13)
        var read = false
        model.onRead = { read = true }
        await model.load(client: client())
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.messages.map(\.id), [1, 2, 3])
        XCTAssertTrue(model.hasMore)
        XCTAssertEqual(model.firstUnreadId, 2)
        XCTAssertEqual(readBody["last_message_id"] as? Int, 3)
        XCTAssertTrue(read)
        XCTAssertEqual(model.conversation?.members.map(\.name), ["Ben Stone"])
    }

    @MainActor
    func testPollAsksOnlyForNewerMessagesAndReportsOthersReplies() async {
        var queries: [String] = []
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path.hasSuffix("/messages") {
                queries.append(request.url?.query ?? "")
                if queries.count == 1 { return self.respond(200, Self.page([Self.message(5, "first", mine: true)]), for: request) }
                return self.respond(200, Self.page([Self.message(6, "Why is order 1042 stuck?", author: 90, name: "Gristmill Assistant", bot: true)],
                                                   working: ["Gristmill Assistant"], seen: 5), for: request)
            }
            if path.hasSuffix("/read") { return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request) }
            return self.respond(200, Data(#"{"id":40,"kind":"dm","name":"Gristmill Assistant","is_bot":true}"#.utf8), for: request)
        }
        let model = ChatThreadModel(conversationId: 40)
        let client = client()
        await model.load(client: client)
        let arrived = await model.poll(client: client)
        XCTAssertTrue(arrived)
        XCTAssertTrue(queries[1].contains("after=5"), "Polling only asks for what is new")
        XCTAssertEqual(model.messages.map(\.id), [5, 6])
        XCTAssertEqual(model.working, ["Gristmill Assistant"])
        XCTAssertEqual(model.seenMessageId, 5)
        XCTAssertTrue(model.rendersMarkdown(model.messages[1]))
        XCTAssertFalse(model.rendersMarkdown(model.messages[0]))
    }

    @MainActor
    func testFailedSendStaysVisibleAndRetryReusesTheSameToken() async {
        var tokens: [String] = []
        var attempts = 0
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST", path.hasSuffix("/messages") {
                attempts += 1
                tokens.append(self.body(of: request)["client_token"] as? String ?? "")
                if attempts == 1 { throw URLError(.timedOut) }
                return self.respond(201, Data(Self.message(77, "Pallet 4 is ready", author: 7, name: "Cara Field", mine: true).utf8), for: request)
            }
            return self.respond(200, Self.page([]), for: request)
        }
        let model = ChatThreadModel(conversationId: 13)
        let client = client()
        var activity: [Int] = []
        model.onActivity = { activity.append($0.id) }
        await model.send(text: "  Pallet 4 is ready  ", client: client)
        XCTAssertEqual(model.pending.count, 1)
        XCTAssertEqual(model.pending.first?.text, "Pallet 4 is ready")
        XCTAssertTrue(model.pending.first?.isFailed == true, "A failed message is kept with a retry, never dropped")
        XCTAssertTrue(model.messages.isEmpty)
        await model.retry(model.pending[0], client: client)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.messages.map(\.id), [77])
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens[0], tokens[1], "The server uses the token to avoid posting twice")
        XCTAssertFalse(tokens[0].isEmpty)
        XCTAssertEqual(activity, [77])
    }

    @MainActor
    func testEmptyMessagesAreNotSent() async {
        MockURLProtocol.requestHandler = { request in
            XCTFail("Nothing should be sent")
            return self.respond(500, Data(), for: request)
        }
        let model = ChatThreadModel(conversationId: 13)
        await model.send(text: "   \n ", client: client())
        XCTAssertTrue(model.pending.isEmpty)
    }

    @MainActor
    func testServerRejectionIsShownInItsOwnWords() async {
        MockURLProtocol.requestHandler = { request in
            self.respond(422, Data(#"{"detail":"That file is too large. Photos and files must be under 12 MB."}"#.utf8), for: request)
        }
        let model = ChatThreadModel(conversationId: 13)
        await model.send(text: "", uploads: [ChatUpload(name: "a.jpg", dataBase64: "QUJD")], client: client())
        XCTAssertEqual(model.pending.first?.failure, "That file is too large. Photos and files must be under 12 MB.")
    }

    @MainActor
    func testReactionTogglesAgainstWhatIAlreadyChose() async throws {
        var sent: [[String: Any]] = []
        MockURLProtocol.requestHandler = { request in
            sent.append(self.body(of: request))
            return self.respond(200, Data(#"{"id":9,"kind":"message","text":"ok","reactions":[]}"#.utf8), for: request)
        }
        let model = ChatThreadModel(conversationId: 13)
        var message = try decode(Self.message(9, "ok"))
        message.reactions = [ChatReaction(emoji: "👍", count: 2, mine: true, names: ["Me", "Ben"])]
        let client = client()
        await model.toggleReaction("👍", on: message, client: client)
        await model.toggleReaction("✅", on: message, client: client)
        XCTAssertEqual(sent.map { $0["add"] as? Bool }, [false, true])
        XCTAssertEqual(sent.map { $0["emoji"] as? String }, ["👍", "✅"])
    }

    @MainActor
    func testMyMessageCanBeEditedForFifteenMinutesAndUnsentAnyTime() async throws {
        var calls: [(String, String, [String: Any])] = []
        MockURLProtocol.requestHandler = { request in
            calls.append((request.httpMethod ?? "", request.url?.path ?? "", request.httpMethod == "PATCH" ? self.body(of: request) : [:]))
            let removed = request.httpMethod == "DELETE"
            let json = #"{"id":9,"kind":"message","text":"\#(removed ? "" : "Dock 3")","is_mine":true,"edited":\#(!removed),"removed":\#(removed)}"#
            return self.respond(200, Data(json.utf8), for: request)
        }
        let sent = Date()
        var mine = try decode(Self.message(9, "Dock 2", mine: true))
        mine.date = sent
        XCTAssertTrue(mine.canEdit(at: sent.addingTimeInterval(14 * 60 + 59)))
        XCTAssertFalse(mine.canEdit(at: sent.addingTimeInterval(15 * 60)), "The window closes at fifteen minutes")
        XCTAssertTrue(mine.canUnsend)
        var theirs = try decode(Self.message(10, "Hello"))
        theirs.date = sent
        XCTAssertFalse(theirs.canEdit(at: sent))
        XCTAssertFalse(theirs.canUnsend)

        let model = ChatThreadModel(conversationId: 13)
        let client = client()
        let unchanged = await model.edit(mine, text: " Dock 2 ", client: client)
        XCTAssertTrue(unchanged)
        XCTAssertTrue(calls.isEmpty, "Saving the same text asks the server for nothing")
        let saved = await model.edit(mine, text: " Dock 3 ", client: client)
        XCTAssertTrue(saved)
        XCTAssertEqual(calls.last?.0, "PATCH")
        XCTAssertEqual(calls.last?.1, "/api/v1/chat/conversations/13/messages/9")
        XCTAssertEqual(calls.last?.2["text"] as? String, "Dock 3")

        var old = mine
        old.date = Date().addingTimeInterval(-16 * 60)
        let late = await model.edit(old, text: "Too late", client: client)
        XCTAssertFalse(late)
        XCTAssertEqual(calls.count, 1, "An edit after the window is not sent")
        XCTAssertEqual(model.actionMessage, "Messages can only be edited for 15 minutes after they are sent.")

        await model.delete(old, client: client)
        XCTAssertEqual(calls.last?.0, "DELETE", "Unsending has no time limit")
    }

    func testReactionListNamesMeFirstAsYou() {
        let fromServer = ChatReaction(emoji: "👍", count: 3, mine: true, names: ["Ben Stone", "Cara Field", "Anna Miller"])
        XCTAssertEqual(fromServer.people(myName: "Cara Field"), ["You", "Ben Stone", "Anna Miller"])
        let justTapped = ChatReaction.toggled([ChatReaction(emoji: "👍", count: 1, names: ["Ben Stone"])], emoji: "👍")[0]
        XCTAssertEqual(justTapped.people(myName: "Cara Field"), ["You", "Ben Stone"])
        XCTAssertEqual(ChatReaction(emoji: "🎉", count: 1, names: ["Ben Stone"]).people(myName: "Cara Field"), ["Ben Stone"])
    }

    func testReactionsToggleLocallyAndAnyEmojiIsAccepted() {
        var reactions = [ChatReaction(emoji: "👍", count: 2, mine: false, names: ["Ben", "Anna"])]
        reactions = ChatReaction.toggled(reactions, emoji: "👍")
        XCTAssertEqual(reactions, [ChatReaction(emoji: "👍", count: 3, mine: true, names: ["Ben", "Anna", "You"])])
        reactions = ChatReaction.toggled(reactions, emoji: "🫡")
        XCTAssertEqual(reactions.map(\.emoji), ["👍", "🫡"])
        reactions = ChatReaction.toggled(reactions, emoji: "👍")
        XCTAssertEqual(reactions.first, ChatReaction(emoji: "👍", count: 2, mine: false, names: ["Ben", "Anna"]))
        reactions = ChatReaction.toggled(reactions, emoji: "🫡")
        XCTAssertEqual(reactions.map(\.emoji), ["👍"], "Taking back the only one removes the chip")

        XCTAssertEqual(ChatReaction.emoji(in: "🌾"), "🌾")
        XCTAssertEqual(ChatReaction.emoji(in: "👍🏽"), "👍🏽", "Skin tones stay attached")
        XCTAssertEqual(ChatReaction.emoji(in: "👨‍👩‍👧‍👦"), "👨‍👩‍👧‍👦", "Family sequences fit the server's 16 code points")
        XCTAssertEqual(ChatReaction.emoji(in: "🇺🇸"), "🇺🇸")
        XCTAssertEqual(ChatReaction.emoji(in: "1️⃣"), "1️⃣")
        XCTAssertEqual(ChatReaction.emoji(in: "ok 🎉🎉"), "🎉", "The first emoji typed is the choice")
        XCTAssertNil(ChatReaction.emoji(in: "ok"))
        XCTAssertNil(ChatReaction.emoji(in: "7"))
        XCTAssertNil(ChatReaction.emoji(in: " \n"))
    }

    @MainActor
    func testReactionShowsAtOnceSurvivesARefreshAndIsUndoneWhenItCannotBeSaved() async throws {
        var reactionCalls = 0
        var failReactions = false
        var duringSave: [String] = []
        let model = ChatThreadModel(conversationId: 13)
        let client = client()
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/reactions") {
                reactionCalls += 1
                if failReactions { throw URLError(.timedOut) }
                return self.respond(200, Data(#"{"id":9,"kind":"message","text":"ok","reactions":[{"emoji":"🌾","count":1,"mine":true,"names":["Cara Field"]}]}"#.utf8), for: request)
            }
            if path.hasSuffix("/read") { return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request) }
            if path.hasSuffix("/messages") { return self.respond(200, Self.page([Self.message(9, "ok")]), for: request) }
            return self.respond(200, Data(#"{"id":13,"kind":"channel","name":"shipping"}"#.utf8), for: request)
        }
        await model.load(client: client)
        let message = try XCTUnwrap(model.messages.first)

        async let saving: Void = model.toggleReaction("🌾", on: message, client: client)
        await Task.yield()
        duringSave = model.messages.first?.reactions.map(\.emoji) ?? []
        await saving
        XCTAssertEqual(duringSave, ["🌾"], "Shown before the server answers")
        XCTAssertEqual(model.messages.first?.reactions.first?.names, ["Cara Field"], "Then replaced by the server's version")

        failReactions = true
        await model.toggleReaction("🎉", on: try XCTUnwrap(model.messages.first), client: client)
        XCTAssertEqual(model.messages.first?.reactions.map(\.emoji), ["🌾"], "A reaction that was not saved is taken back")
        XCTAssertNotNil(model.actionMessage)
        XCTAssertEqual(reactionCalls, 2)
    }

    @MainActor
    func testMyMessageIsNotShownTwiceWhenARefreshBringsItBackFirst() async throws {
        let model = ChatThreadModel(conversationId: 13)
        let client = client()
        let mine = Self.message(77, "Pallet 4 is ready", author: 7, name: "Cara Field", mine: true)
        var posted = false
        var failPost = false
        var rowsWhileSending: [String] = []
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/read") { return self.respond(200, Data(#"{"unread_count":0}"#.utf8), for: request) }
            if request.httpMethod == "GET", path.hasSuffix("/messages") {
                return self.respond(200, Self.page(posted ? [mine] : []), for: request)
            }
            if request.httpMethod == "POST", path.hasSuffix("/messages") {
                posted = true
                // The server has the message, but its answer is slow: a refresh gets there first.
                let done = self.expectation(description: "refresh during send")
                Task { @MainActor in
                    await model.poll(client: client)
                    rowsWhileSending = model.rows.map(\.id)
                    done.fulfill()
                }
                self.wait(for: [done], timeout: 5)
                if failPost { throw URLError(.timedOut) }
                return self.respond(201, Data(mine.utf8), for: request)
            }
            return self.respond(200, Data(#"{"id":13,"kind":"channel","name":"shipping"}"#.utf8), for: request)
        }
        await model.load(client: client)
        await model.send(text: "Pallet 4 is ready", client: client)
        XCTAssertEqual(rowsWhileSending.filter { $0.hasPrefix("m-") }, ["m-77"])
        XCTAssertTrue(rowsWhileSending.allSatisfy { !$0.hasPrefix("p-") }, "Shown once, not as a sent and a sending copy")
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.messages.map(\.id), [77])

        // If the answer never comes, the send is shown as not sent rather than dropped.
        failPost = true
        await model.send(text: "Pallet 4 is ready", client: client)
        XCTAssertEqual(model.pending.first?.isFailed, true)
        XCTAssertTrue(model.rows.contains { $0.id.hasPrefix("p-") })
    }
}
