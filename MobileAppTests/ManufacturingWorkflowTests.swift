import XCTest
@testable import MobileOdoo

final class ManufacturingWorkflowTests: XCTestCase {
    func testProductionFiltersMatchHomeAttentionAndKeepScheduledOrder() throws {
        let data = Data(#"""
        [
          {"id":9,"name":"MO/009","state":"progress","product_name":"Rye flour","attention_reason":"planned_today"},
          {"id":8,"name":"MO/008","state":"progress","product_name":"Wheat flour"},
          {"id":7,"name":"MO/007","state":"to_close"},
          {"id":6,"name":"MO/006","state":"confirmed","product_name":"Rye flour","attention_reason":"overdue"}
        ]
        """#.utf8)
        let orders = try DateCoding.decoder.decode([ManufacturingOrder].self, from: data)
        var filters = ManufacturingFilters(status: .attention)
        XCTAssertTrue(filters.isActive)
        XCTAssertEqual(filters.matching(orders).map(\.id), [9, 7, 6])
        filters.search = "  FLOur "
        XCTAssertEqual(filters.matching(orders).map(\.id), [9, 6])
        filters.status = .state("progress")
        XCTAssertEqual(filters.matching(orders).map(\.id), [9, 8])
        filters.search = "mo/007"
        XCTAssertTrue(filters.matching(orders).isEmpty)
        XCTAssertEqual(filters.statuses(in: [orders[2]]), ["progress", "to_close"])
        filters.status = .all
        XCTAssertEqual(filters.matching(orders).map(\.id), [7])
        filters = ManufacturingFilters()
        XCTAssertFalse(filters.isActive)
        XCTAssertEqual(filters.matching(orders).map(\.id), [9, 8, 7, 6])
    }

    @MainActor
    func testFailedDateFilterKeepsPreviousOrdersInTheirOriginalScope() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(baseURL: URL(string: "https://example.com")!, authStore: AuthStore(),
                               session: URLSession(configuration: config), errorStore: nil)
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/api/v1/manufacturing/orders")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(items.contains(URLQueryItem(name: "limit", value: "200")))
            if items.contains(URLQueryItem(name: "attention", value: "due_or_late")) {
                throw URLError(.notConnectedToInternet)
            }
            XCTAssertTrue(items.contains(URLQueryItem(name: "attention", value: "all")))
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"[{"id":1,"name":"MO/001","state":"confirmed"}]"#.utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }
        let model = ManufacturingViewModel()
        await model.load(client: client, dueOnly: false)
        XCTAssertEqual(model.loadedDueOnly, false)
        await model.load(client: client, dueOnly: true)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.loadedDueOnly, false)
        XCTAssertEqual(model.orders.map(\.id), [1])
    }

    func testCompletionPayloadIncludesReviewedQuantitiesAndLots() throws {
        let payload = ManufacturingCompletionPayload(quantity: 4, disposition: "backorder", finishedLotName: "BATCH-A", components: [.init(moveId: 12, quantity: 2.5, lotId: 19)])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(json["reviewed"] as? Bool, true)
        XCTAssertEqual(json["quantity"] as? Double, 4)
        XCTAssertEqual(json["disposition"] as? String, "backorder")
        XCTAssertEqual(json["finished_lot_name"] as? String, "BATCH-A")
        let row = try XCTUnwrap((json["components"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["move_id"] as? Int, 12)
        XCTAssertEqual(row["lot_id"] as? Int, 19)
        XCTAssertEqual(row["quantity"] as? Double, 2.5)
    }

    func testManufacturingDetailDecodesQualityAndTracking() throws {
        let data = Data(#"{"id":1,"name":"MO/1","state":"progress","is_planned":true,"components":[{"id":3,"product_id":6,"product_name":"Flour","quantity":4,"tracking":"lot"}],"workorders":[],"quality_checks":[{"id":7,"name":"Weight check","state":"pending","control_type":"pass_fail","instructions":"Weigh the bag."}]}"#.utf8)
        let result = try DateCoding.decoder.decode(ManufacturingDetail.self, from: data)
        XCTAssertEqual(result.qualityChecks?.first?.instructions, "Weigh the bag.")
        XCTAssertEqual(result.components.first?.tracking, "lot")
        XCTAssertEqual(result.components.first?.productId, 6)
    }

    func testQuantityInputRejectsPartialParseAndInvalidNumbers() {
        XCTAssertEqual(warehouseQuantity("12"), 12)
        XCTAssertEqual(warehouseQuantity("0"), 0)
        for text in ["-1", "12 bags", "NaN", "Infinity", "", "1e9"] {
            XCTAssertNil(warehouseQuantity(text), text)
        }
    }
}
