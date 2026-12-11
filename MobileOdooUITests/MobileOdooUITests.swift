import XCTest

@MainActor
final class MobileOdooUITests: XCTestCase {
    func testLaunchShowsLogin() {
        let app = XCUIApplication()
        app.launchArguments = ["--test-login"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Homestead Gristmill"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["login.username"].exists)
        XCTAssertTrue(app.secureTextFields["login.password"].exists)
        XCTAssertFalse(app.buttons["login.submit"].isEnabled)
    }

    private func sampleApp() throws -> XCUIApplication {
        let app = XCUIApplication()
        let fixtures = [
            "/api/v1/menu": #"{"items":[{"key":"packing","label":"Packing","native":true},{"key":"inventory","label":"Inventory","native":true},{"key":"manufacturing","label":"Manufacturing","native":true},{"key":"project_todo","label":"To-do"}]}"#,
            "/api/v1/chat/conversations": #"{"items":[]}"#,
            "/api/v1/todo/tasks": #"{"items":[],"stages":[],"truncated":false}"#,
            "/api/v1/inventory/pickings": "[]",
            "/api/v1/shopify/packing/capabilities": #"{"enabled":true,"business_enabled":true,"can_pack":true,"can_supervise":false,"requires_online":true,"workflow_version":"packing_v1"}"#,
            "/api/v1/manufacturing/orders": #"[{"id":1,"name":"MO/10","product_name":"Cornmeal","state":"confirmed","attention_reason":"overdue"},{"id":2,"name":"MO/11","product_name":"Wheat","state":"confirmed"}]"#,
            "/api/v1/shopify/orders/unfulfilled": #"{"generated_at":"2026-12-10T14:30:00Z","total":2,"ready":1,"needs_review":1,"pickup":0,"overdue":1,"due_today":0,"orders":[{"id":1,"order_name":"Sample review","total_items":2,"state":"manual_required"},{"id":2,"order_name":"Sample ready","total_items":1,"state":"ready_to_ship","deadline_status":"overdue"}]}"#
        ]
        app.launchEnvironment["WORKSPACE_FIXTURES"] = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        app.launch()
        return app
    }

    func testReviewOpensMatchingOrdersAndCanBeCleared() throws {
        let app = try sampleApp()
        let review = app.buttons["home.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        let selected = app.buttons["orders.filter.review"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(app.staticTexts["Sample review"].exists)
        XCTAssertFalse(app.staticTexts["Sample ready"].exists)
        app.buttons["orders.filter.all"].tap()
        XCTAssertTrue(app.staticTexts["Sample ready"].waitForExistence(timeout: 4))
    }

    func testProductionAttentionShowsOnlyMatchingWork() throws {
        let app = try sampleApp()
        let button = app.buttons["home.productionAttention"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        XCTAssertTrue(app.staticTexts["Cornmeal"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Wheat"].exists)
        app.buttons["Clear search and filters"].tap()
        XCTAssertTrue(app.staticTexts["Wheat"].waitForExistence(timeout: 4))
    }

    func testShortcutsAndAppSearch() throws {
        let app = try sampleApp()
        let pack = app.buttons["home.packing"]
        XCTAssertTrue(pack.waitForExistence(timeout: 8))
        pack.tap()
        XCTAssertTrue(app.buttons["Scan shipping label"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let allApps = app.buttons["home.more"]
        XCTAssertTrue(allApps.waitForExistence(timeout: 4))
        allApps.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("receive")
        let receipts = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Receipts'")).firstMatch
        XCTAssertTrue(receipts.waitForExistence(timeout: 4))
        receipts.tap()
        XCTAssertTrue(app.staticTexts["No receipts"].waitForExistence(timeout: 4))
    }
}
