import Foundation

@MainActor
final class MenuViewModel: ObservableObject {
    @Published var items: [MenuItem] = [] {
        didSet { directory = WorkspaceDirectory(items: items) }
    }
    private(set) var directory = WorkspaceDirectory(items: [])
    @Published var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published var errorMessage: String?

    func load(apiClient: APIClient) async {
        guard !isLoading else { return }
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let endpoint = Endpoint(path: "/api/v1/menu", method: "GET")
            let response: MenuResponse = try await apiClient.send(endpoint)
            var seen = Set<String>()
            items = response.items.filter { $0.enabled && seen.insert($0.id).inserted }
            hasLoaded = true
        } catch {
            errorMessage = "Couldn’t refresh. " + APIClient.failureMessage(error)
        }
    }
}

/// Use the same set of permitted destinations for Home, Warehouse and app search.
struct WorkspaceDirectory {
    struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        var shortTitle: String? = nil
        var keywords = ""

        func matches(_ query: String) -> Bool {
            query.isEmpty || [title, subtitle, shortTitle ?? "", keywords].contains {
                $0.localizedCaseInsensitiveContains(query)
            }
        }
    }

    let hasManufacturing: Bool
    let hasInventory: Bool
    let hasPacking: Bool
    let hasFulfillment: Bool
    let hasTodo: Bool
    let apps: [Entry]
    let warehouse: [Entry]
    let web: [MenuItem]

    static let settings = Entry(id: "settings", title: "Settings", subtitle: "Account, connection and help", symbol: "gearshape")
    static let chat = Entry(id: "chat", title: "Chat", subtitle: "Team messages and channels", symbol: "bubble.left.and.bubble.right")
    static let allApps = Entry(id: "more", title: "All apps", subtitle: "", symbol: "square.grid.2x2.fill")

    init(items: [MenuItem]) {
        let items = items.filter(\.enabled)
        let keys = Set(items.map(\.key))
        hasManufacturing = keys.contains("manufacturing")
        hasInventory = keys.contains("inventory")
        hasPacking = items.contains { $0.key == "packing" && $0.native }
        hasFulfillment = !keys.isDisjoint(with: ["packing", "shopify_fulfillment", "shopify"])
        hasTodo = items.contains(where: \.isTodo)
        var apps: [Entry] = []
        if hasTodo {
            apps.append(Entry(id: "todo", title: "To-do", subtitle: "Your personal tasks", symbol: "checklist", keywords: "todo reminders"))
        }
        if hasFulfillment {
            apps.append(Entry(id: "unfulfilled", title: "Unfulfilled orders", subtitle: "Shipping deadlines and pickups", symbol: "shippingbox", keywords: "shopify fulfillment"))
        }
        if hasManufacturing {
            apps.append(Entry(id: "manufacturing", title: "Manufacturing", subtitle: "Plan and create production orders", symbol: "gearshape.2", keywords: "work"))
        }
        if let sales = items.first(where: { $0.key == "sales" && $0.native }) {
            apps.append(Entry(id: "sales", title: sales.label, subtitle: "Customers and sales orders", symbol: "cart", shortTitle: "Sales"))
        }
        self.apps = apps

        var warehouse: [Entry] = []
        if hasPacking {
            warehouse.append(Entry(id: "packing", title: "Pack orders", subtitle: "Scan a shipping label", symbol: "barcode.viewfinder", shortTitle: "Pack", keywords: "packing barcode"))
        }
        if hasInventory {
            warehouse += [
                Entry(id: "receipts", title: "Receipts", subtitle: "Receive incoming goods", symbol: "tray.and.arrow.down", shortTitle: "Receive"),
                Entry(id: "deliveries", title: "Deliveries", subtitle: "Pick and ship orders", symbol: "shippingbox"),
                Entry(id: "internal", title: "Internal transfers", subtitle: "Move stock between locations", symbol: "arrow.left.arrow.right"),
                Entry(id: "stock", title: "On hand", subtitle: "Availability, counts and scrap", symbol: "square.stack.3d.up", shortTitle: "Stock", keywords: "stock inventory barcode"),
                Entry(id: "history", title: "History & returns", subtitle: "Completed transfers", symbol: "clock.arrow.circlepath"),
                Entry(id: "inventory", title: "My transfers", subtitle: "Ready and assigned to you", symbol: "person.crop.rectangle", shortTitle: "Transfers", keywords: "inventory")
            ]
        }
        self.warehouse = warehouse
        web = items.filter {
            $0.webURL != nil && !$0.isTodo && !["inventory", "manufacturing", "settings"].contains($0.key)
                && !($0.native && ["sales", "packing"].contains($0.key))
        }
    }

    var shortcuts: [Entry] {
        let entries = warehouse + apps
        let choices = ["packing", "receipts", "todo", "sales", "stock", "inventory"]
            .compactMap { key in entries.first { $0.id == key } }
        return Array(choices.prefix(3)) + [Self.allApps]
    }
}

extension MenuItem {
    var isTodo: Bool { ["project_todo", "todo"].contains(key) }
}
