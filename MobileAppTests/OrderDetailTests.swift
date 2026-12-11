import XCTest
import SwiftUI
@testable import MobileOdoo

final class OrderDetailTests: XCTestCase {
    static let detail = Data(##"{"id":7,"shopify_id":"900","order_name":"#49210","customer_name":"Sample Customer","created_at":"2026-12-03T15:10:00Z","state":"ready_to_ship","total_items":5,"requested_shipping_method":"Priority Mail Express","ship_by":"2026-12-04T18:00:00Z","deadline_status":"due_today","deadline_basis":"next_business_day","source":"shopify","fulfillment_type":"shipping","priority_shipping":true,"address_lines":["1 Sample Mill Road","Waco, TX 76701","US"],"shipping_phone":"254-555-0100","box_count":2,"lines":[{"id":1,"title":"Stoneground Whole Wheat Flour","variant_title":"5 lb","sku":"1001","quantity":3},{"id":2,"title":"Yellow Corn Grits","variant_title":"2 lb","sku":"2004","quantity":1},{"id":3,"title":"Gingerbread Mix","sku":"1401","quantity":1}],"shipments":[{"id":4,"carrier":"USPS","service":"Priority Mail Express","tracking_number":"9400100000000000000000","purchase_state":"purchased","purchased_at":"2026-12-03T16:00:00Z"}]}"##.utf8)
    static let review = Data(##"{"id":8,"order_name":"#49211","customer_name":"Sample Review","state":"manual_required","total_items":1,"error_message":"Address could not be validated. Check the street number.","address_lines":[],"lines":[{"id":9,"title":"White Cornmeal","quantity":1}],"shipments":[]}"##.utf8)

    @MainActor private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://example.com")!, authStore: AuthStore(), session: URLSession(configuration: config), errorStore: nil)
    }
    private func stub(_ data: Data, status: Int = 200) {
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "GET", "The order screen must never write")
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
    }
    override func tearDown() { MockURLProtocol.requestHandler = nil; super.tearDown() }

    func testQueueFiltersFollowServerStatusesAndSearchWithinSelectedGroup() throws {
        let data = Data(##"""
        {"generated_at":"2026-12-03T16:00:00Z","total":60,"ready":23,"needs_review":4,"pickup":8,"due_today":14,"overdue":6,"orders":[
          {"id":1,"order_name":"#101","total_items":2,"state":"ready_to_ship","deadline_status":"overdue"},
          {"id":2,"order_name":"#102","total_items":1,"state":"manual_required","deadline_status":"due_soon"},
          {"id":3,"customer_name":"Maple Farm","total_items":3,"state":"error","deadline_status":"due_today"},
          {"id":4,"customer_name":"Maple Mill","total_items":1,"state":"pickup_pending","deadline_status":"pickup"},
          {"id":5,"total_items":1,"state":"processing","deadline_status":"scheduled"}
        ]}
        """##.utf8)
        let queue = try DateCoding.decoder.decode(FulfillmentPulse.self, from: data)
        XCTAssertEqual(FulfillmentFilter.all.count(in: queue), 60)
        XCTAssertEqual(FulfillmentFilter.dueToday.count(in: queue), 14)
        XCTAssertEqual(FulfillmentFilter.overdue.matching(queue.orders).map(\.id), [1])
        XCTAssertEqual(FulfillmentFilter.dueToday.matching(queue.orders).map(\.id), [2, 3])
        XCTAssertEqual(FulfillmentFilter.ready.matching(queue.orders).map(\.id), [1])
        XCTAssertEqual(FulfillmentFilter.pickup.matching(queue.orders).map(\.id), [4])
        XCTAssertEqual(FulfillmentFilter.review.matching(queue.orders).map(\.id), [2, 3])
        XCTAssertEqual(FulfillmentFilter.review.matching(queue.orders, search: "  MAPLE ").map(\.id), [3])
        XCTAssertEqual(FulfillmentFilter.dueToday.matching(queue.orders, search: "#102").map(\.id), [2])
        let old = try DateCoding.decoder.decode(FulfillmentPulse.self, from: HomePulseTests.fulfillment)
        XCTAssertNil(FulfillmentFilter.dueToday.count(in: old))
        XCTAssertNil(FulfillmentFilter.overdue.count(in: old))
        XCTAssertEqual(FulfillmentFilter.ready.count(in: old), 12)
    }

    @MainActor func testFilteredQueueLimitsLookaheadAndFindsLaterOrders() async {
        let model = UnfulfilledOrdersModel()
        var offsets: [Int] = []
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }?.value
            let offset = try XCTUnwrap(value.flatMap(Int.init))
            offsets.append(offset)
            let state = offset == 3 ? "manual_required" : "processing"
            let page = #"{"generated_at":"2026-12-03T16:00:00Z","total":7,"ready":0,"needs_review":1,"pickup":0,"orders":[{"id":\#(offset + 1),"total_items":1,"state":"\#(state)"}]}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(page.utf8))
        }
        await model.load(client: client(), filter: .review)
        XCTAssertEqual(offsets, [0, 1, 2])
        XCTAssertTrue(model.hasMore)
        await model.load(client: client(), nextPage: true, filter: .review)
        XCTAssertEqual(offsets, [0, 1, 2, 3])
        XCTAssertEqual(FulfillmentFilter.review.matching(model.snapshot?.orders ?? []).map(\.id), [4])
    }

    @MainActor func testQueueNextPageFailureCanRetryAndEmptyPageStopsPaging() async {
        let model = UnfulfilledOrdersModel()
        stub(HomePulseTests.fulfillment)
        await model.load(client: client())
        stub(Data(), status: 503)
        await model.load(client: client(), nextPage: true, filter: .review)
        XCTAssertTrue(model.nextPageFailed)
        XCTAssertEqual(model.nextOffset, 1)
        XCTAssertEqual(model.snapshot?.orders.count, 1)
        stub(Data(#"{"generated_at":"2026-12-03T16:00:00Z","total":18,"ready":12,"needs_review":2,"pickup":4,"orders":[]}"#.utf8))
        await model.load(client: client(), nextPage: true, filter: .review)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.nextPageFailed)
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.snapshot?.orders.count, 1)
        MockURLProtocol.requestHandler = { _ in XCTFail("A stalled page needs an explicit refresh"); throw URLError(.badURL) }
        await model.load(client: client(), nextPage: true)
        stub(HomePulseTests.fulfillment)
        await model.load(client: client())
        XCTAssertTrue(model.hasMore)
    }

    func testDetailDecodesListFieldsLinesAndShipments() throws {
        let value = try DateCoding.decoder.decode(OrderDetail.self, from: Self.detail)
        XCTAssertEqual(value.order.orderName, "#49210")
        XCTAssertEqual(value.order.deadlineStatus, "due_today")
        XCTAssertEqual(value.lines.map(\.quantity), [3, 1, 1])
        XCTAssertEqual(value.lines.first?.variantTitle, "5 lb")
        XCTAssertEqual(value.shipments.first?.trackingNumber, "9400100000000000000000")
        XCTAssertEqual(value.addressLines.count, 3)
        XCTAssertTrue(value.isPriority)
    }

    func testOptionalDetailFieldsDefaultSafely() throws {
        let value = try DateCoding.decoder.decode(OrderDetail.self, from: Data(#"{"id":1,"total_items":0}"#.utf8))
        XCTAssertTrue(value.lines.isEmpty)
        XCTAssertTrue(value.shipments.isEmpty)
        XCTAssertFalse(value.isPriority)
    }

    func testPriorityMatchesWholeWordsLikeTheServer() throws {
        func order(_ method: String?) throws -> FulfillmentOrder {
            let json = method.map { #"{"id":1,"total_items":1,"requested_shipping_method":"\#($0)"}"# } ?? #"{"id":1,"total_items":1}"#
            return try DateCoding.decoder.decode(FulfillmentOrder.self, from: Data(json.utf8))
        }
        for method in ["Priority Mail", "Priority Mail Express", "Priority Mail International", "UPS 2-Day Air", "Next Day"] {
            XCTAssertTrue(try order(method).isPriorityShipping, method)
        }
        for method in ["Free Standard Shipping", "Ground Advantage", "Gristmill Retail", "Expression Freight"] {
            XCTAssertFalse(try order(method).isPriorityShipping, method)
        }
        XCTAssertFalse(try order(nil).isPriorityShipping)
    }

    @MainActor func testLoadSucceedsThenKeepsLastDetailWhenARefreshFails() async {
        let model = OrderDetailModel()
        stub(Self.detail)
        await model.load(client: client(), orderId: 7)
        XCTAssertEqual(model.phase, .loaded)
        stub(Data(), status: 500)
        await model.load(client: client(), orderId: 7)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.detail?.order.orderName, "#49210")
    }

    @MainActor func testOlderServerOffersOdooInsteadOfAnError() async {
        let model = OrderDetailModel()
        stub(Data(#"{"detail":"Not Found"}"#.utf8), status: 404)
        await model.load(client: client(), orderId: 7)
        XCTAssertEqual(model.phase, .needsServerUpdate)
        XCTAssertNil(model.detail)
    }

    @MainActor func testDeletedOrderSaysSoInsteadOfAskingForAServerUpdate() async {
        let model = OrderDetailModel()
        stub(Data(#"{"detail":{"code":"order_not_found","message":"This order no longer exists."}}"#.utf8), status: 404)
        await model.load(client: client(), orderId: 7)
        XCTAssertEqual(model.phase, .failed("This order no longer exists."))
    }

    func testServerPriorityVerdictWinsOverTheKeywordGuess() throws {
        let order = try DateCoding.decoder.decode(FulfillmentOrder.self, from: Data(#"{"id":1,"total_items":1,"requested_shipping_method":"Priority Mail","priority_shipping":false}"#.utf8))
        XCTAssertFalse(order.isPriorityShipping)
    }

    @MainActor func testPermissionLossClearsTheOrder() async {
        let model = OrderDetailModel()
        stub(Self.detail)
        await model.load(client: client(), orderId: 7)
        stub(Data(#"{"detail":"You do not have access to this order."}"#.utf8), status: 403)
        await model.load(client: client(), orderId: 7)
        XCTAssertNil(model.detail)
    }

    @MainActor func testOrderScreenRenders() async throws {
        func screen() -> some View {
            NavigationStack { OrderDetailView(orderId: 7) }
                .environmentObject(APIClientProvider(client: client())).environmentObject(NetworkMonitor())
                .environmentObject(AuthStore())
        }
        stub(Self.detail)
        try await capture(screen(), name: "order-detail")
        try await capture(screen().environment(\.colorScheme, .dark), name: "order-detail-dark")
        try await capture(screen().environment(\.dynamicTypeSize, .accessibility3), name: "order-detail-large")
        stub(Self.review)
        try await capture(screen().id("review"), name: "order-detail-review")
        stub(Data(#"{"detail":"Not Found"}"#.utf8), status: 404)
        let summary = try DateCoding.decoder.decode(FulfillmentOrder.self, from: Data(##"{"id":7,"order_name":"#49210","customer_name":"Sample Customer","state":"ready_to_ship","total_items":5,"requested_shipping_method":"Priority Mail"}"##.utf8))
        let fallback = NavigationStack { OrderDetailView(orderId: 7, summary: summary) }
            .environmentObject(APIClientProvider(client: client())).environmentObject(NetworkMonitor()).environmentObject(AuthStore())
        try await capture(fallback, name: "order-detail-older-server")
    }

    @MainActor func testQueueRendersPriorityAndStatus() async throws {
        let json = ##"{"generated_at":"2026-12-03T16:00:00Z","total":4,"ready":2,"needs_review":1,"pickup":1,"due_today":1,"overdue":1,"orders":[{"id":1,"order_name":"#49201","customer_name":"Sample overdue order","created_at":"2026-12-01T15:00:00Z","total_items":3,"state":"ready_to_ship","requested_shipping_method":"Free Standard Shipping","ship_by":"2026-12-02T18:00:00Z","deadline_status":"overdue"},{"id":7,"order_name":"#49210","customer_name":"Sample Customer","created_at":"2026-12-03T15:10:00Z","total_items":5,"state":"ready_to_ship","requested_shipping_method":"Priority Mail Express","ship_by":"2026-12-04T18:00:00Z","deadline_status":"due_today"},{"id":8,"order_name":"#49211","customer_name":"Sample Review","created_at":"2026-12-03T14:00:00Z","total_items":1,"state":"manual_required","requested_shipping_method":"Ground Advantage","ship_by":"2026-12-04T18:00:00Z","deadline_status":"scheduled"},{"id":9,"order_name":"#49212","customer_name":"Sample Pickup","created_at":"2026-12-03T13:00:00Z","total_items":2,"state":"pickup_pending","deadline_status":"pickup"}]}"##
        stub(Data(json.utf8))
        let view = NavigationStack { UnfulfilledOrdersView() }
            .environmentObject(APIClientProvider(client: client())).environmentObject(NetworkMonitor())
        try await capture(view, name: "queue-native")
        let filtered = NavigationStack { UnfulfilledOrdersView(initialFilter: .review) }
            .environmentObject(APIClientProvider(client: client())).environmentObject(NetworkMonitor())
        try await capture(filtered, name: "queue-review")
        try await capture(view.environment(\.colorScheme, .dark), name: "queue-native-dark")
        try await capture(view.environment(\.dynamicTypeSize, .accessibility3), name: "queue-native-large")
    }

    @MainActor private func capture<V: View>(_ view: V, name: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
        try XCTUnwrap(image.pngData()).write(to: url)
        print("HOME_SCREEN \(url.path)")
    }
}
