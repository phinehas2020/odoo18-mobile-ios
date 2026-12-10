import XCTest
import SwiftUI
@testable import MobileOdoo

/// Draws the conversation screen from fixtures and saves pictures of it, to check by eye.
final class ChatRenderingTests: XCTestCase {
    private static let assistant = #"{"partner_id":90,"name":"Gristmill Assistant","is_bot":true,"title":""}"#

    private static func message(_ id: Int, _ text: String, author: Int, name: String, mine: Bool = false, bot: Bool = false,
                                date: String, reactions: String = "[]") -> String {
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\"", with: "\\\"")
        return #"""
        {"id":\#(id),"kind":"message","text":"\#(escaped)","date":"\#(date)",
         "author":{"partner_id":\#(author),"name":"\#(name)","is_bot":\#(bot),"title":""},
         "is_mine":\#(mine),"edited":false,"removed":false,"attachments":[],"reactions":\#(reactions)}
        """#
    }

    private static let reply = """
    Order **S1042** is waiting on a shipping label.

    | Item | Ordered | Packed |
    |---|---|---|
    | Whole wheat flour 5 lb | 2 | 2 |
    | Yellow grits 2 lb | 1 | 0 |

    1. Open **Packing** and scan the box
    2. Reprint the label with `Reprint`
    """

    private static func page(streaming: Bool) -> Data {
        let today = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
        let messages = [
            message(1, "Truck is here, dock 2", author: 8, name: "Ben Stone", date: today,
                    reactions: #"[{"emoji":"👍","count":3,"mine":true,"names":["Cara Field","Anna Miller","Dana Reed"]},{"emoji":"🚚","count":1,"mine":false,"names":["Anna Miller"]},{"emoji":"🎉","count":2,"mine":false,"names":["Anna Miller","Dana Reed"]},{"emoji":"👀","count":1,"mine":false,"names":["Dana Reed"]},{"emoji":"🌾","count":4,"mine":true,"names":["Cara Field"]},{"emoji":"✅","count":1,"mine":false,"names":["Dana Reed"]}]"#),
            message(2, "Pallet 4 goes first", author: 8, name: "Ben Stone", date: today),
            message(3, "On it. Why is 1042 stuck?", author: 7, name: "Cara Field", mine: true, date: today,
                    reactions: #"[{"emoji":"❤️","count":1,"mine":false,"names":["Ben Stone"]}]"#),
            message(4, reply, author: 90, name: "Gristmill Assistant", bot: true, date: today),
        ]
        let live = streaming
            ? #""working":["Gristmill Assistant"],"drafts":[{"name":"Gristmill Assistant","text":"The label printer is **offline**. Check that it"}],"#
            : #""working":[],"#
        return Data(#"{"items":[\#(messages.joined(separator: ","))],"has_more":false,\#(live)"seen_message_id":3,"unread_count":0,"first_unread_id":null}"#.utf8)
    }

    @MainActor
    private func capture<V: View>(_ view: V, name: String, wait: Duration = .milliseconds(1500)) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: wait)
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(name).png")
        try XCTUnwrap(image.pngData()).write(to: url)
        print("CHAT_SCREEN \(url.path)")
    }

    @MainActor
    private func provider() -> APIClientProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return APIClientProvider(client: APIClient(baseURL: URL(string: "https://example.com")!, authStore: AuthStore(), session: URLSession(configuration: config), errorStore: nil))
    }

    @MainActor
    func testConversationRenders() async throws {
        defer { MockURLProtocol.requestHandler = nil }
        for (name, scheme, size, streaming) in [("thread", ColorScheme.light, DynamicTypeSize.large, false),
                                                ("thread-streaming-dark", .dark, .large, true),
                                                ("thread-large", .light, .accessibility2, true)] {
            MockURLProtocol.requestHandler = { request in
                let path = request.url?.path ?? ""
                func ok(_ body: Data) -> (HTTPURLResponse, Data) {
                    (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
                }
                if path.hasSuffix("/messages") { return ok(Self.page(streaming: streaming)) }
                if path.hasSuffix("/read") { return ok(Data(#"{"unread_count":0}"#.utf8)) }
                return ok(Data(#"{"id":13,"kind":"channel","name":"shipping","member_count":6,"members":[]}"#.utf8))
            }
            let suite = "chat-render-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let view = NavigationStack { ChatThreadView(conversationId: 13, initial: ChatConversation(id: 13, kind: .channel, name: "shipping", memberCount: 6)) }
                .environmentObject(provider()).environmentObject(ChatStore(defaults: defaults)).environmentObject(NetworkMonitor())
                .environment(\.scenePhase, .active).environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
            try await capture(view, name: name, wait: .milliseconds(streaming ? 2600 : 1500))
        }
    }

    @MainActor
    func testSendingFailedAndWorkingRowsAndTheListRender() async throws {
        defer { MockURLProtocol.requestHandler = nil }
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        let upload = try XCTUnwrap(ChatImageEncoder.upload(from: photo))
        let now = Date()
        let rows = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ChatPendingRow(pending: ChatPendingMessage(token: "a", text: "Pallet 4 is ready", uploads: [], createdAt: now, failure: nil),
                               name: "Cara Field", showsHeader: true, retry: {}, discard: {})
                ChatPendingRow(pending: ChatPendingMessage(token: "b", text: "Label on the box", uploads: [upload, upload], createdAt: now, failure: nil),
                               name: "Cara Field", showsHeader: false, retry: {}, discard: {})
                ChatPendingRow(pending: ChatPendingMessage(token: "c", text: "This one did not go", uploads: [upload], createdAt: now,
                                                           failure: "Not sent. Check your connection and try again."),
                               name: "Cara Field", showsHeader: false, retry: {}, discard: {})
                ChatActivityRow(name: "Gristmill Assistant")
                ChatDivider(text: "New", tint: WorkplaceTheme.danger)
            }
        }
        try await capture(rows.environmentObject(provider()), name: "rows")

        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, ChatTests.listFixture)
        }
        let suite = "chat-render-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ChatStore(defaults: defaults)
        let api = provider()
        await store.load(client: try XCTUnwrap(api.client))
        try await capture(NavigationStack { ChatListView { _ in } }.environmentObject(api).environmentObject(store), name: "list")
    }

    @MainActor
    func testWhoReactedSheetRenders() async throws {
        let reactions = [
            ChatReaction(emoji: "👍", count: 3, mine: true, names: ["Ben Stone", "Cara Field", "Anna Miller"]),
            ChatReaction(emoji: "🚚", count: 1, names: ["Ben Stone"]),
            ChatReaction(emoji: "🎉", count: 2, names: ["Anna Miller", "Ben Stone"]),
        ]
        try await capture(ChatReactionSheet(reactions: reactions, myName: "Cara Field", emoji: .constant("👍")) { _ in }, name: "reactions")
    }

    @MainActor
    func testEmojiKeyboardFieldOpensOnEmojiAndComposerGrowsThenStops() async throws {
        let field = ChatEmojiKeyboard.EmojiField()
        // The simulator always has the emoji keyboard; on a phone without it the standard one opens.
        if UITextInputMode.activeInputModes.contains(where: { $0.primaryLanguage == "emoji" }) {
            XCTAssertEqual(field.textInputMode?.primaryLanguage, "emoji")
        }

        var text = ""
        let binding = Binding(get: { text }, set: { text = $0 })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: ChatComposerField(text: binding).frame(width: 280))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        func find(_ view: UIView) -> UITextView? {
            (view as? UITextView) ?? view.subviews.lazy.compactMap(find).first
        }
        let textView = try XCTUnwrap(find(host.view))
        let oneLine = textView.bounds.height
        XCTAssertGreaterThan(oneLine, 30)
        XCTAssertLessThan(oneLine, 50)

        textView.text = Array(repeating: "line", count: 12).joined(separator: "\n")
        textView.delegate?.textViewDidChange?(textView)
        XCTAssertEqual(text.components(separatedBy: "\n").count, 12, "Typing reaches the screen's draft")
        try await Task.sleep(for: .milliseconds(400))
        let line = try XCTUnwrap(textView.font).lineHeight
        XCTAssertEqual(textView.bounds.height, ceil(line * 6 + 18), accuracy: 1, "Grows to six lines, then scrolls")
        XCTAssertTrue(textView.isScrollEnabled)
    }
}
