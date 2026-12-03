import SwiftUI

@MainActor
final class UnfulfilledOrdersModel: ObservableObject {
    @Published var snapshot: FulfillmentPulse?
    @Published var isLoading = false
    @Published var error: String?
    @Published var updatedAt: Date?
    @Published private(set) var nextOffset = 0
    var hasMore: Bool { nextOffset < (snapshot?.total ?? 0) }

    func load(client: APIClient, nextPage: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let offset = nextPage ? nextOffset : 0
            var value: FulfillmentPulse = try await client.send(Endpoint(path: "/api/v1/shopify/orders/unfulfilled", method: "GET", queryItems: [URLQueryItem(name: "offset", value: String(offset))]))
            try Task.checkCancellation()
            nextOffset = offset + value.orders.count
            if nextPage, let previous = snapshot {
                var seen = Set<Int>()
                value.orders = (previous.orders + value.orders).filter { seen.insert($0.id).inserted }
            }
            snapshot = value
            error = nil
            updatedAt = Date()
        } catch {
            guard !Task.isCancelled else { return }
            if HomePulseModel.isForbidden(error) { snapshot = nil; updatedAt = nil; nextOffset = 0 }
            self.error = HomePulseModel.message(error, feature: "Fulfillment")
        }
    }
}

struct UnfulfilledOrdersView: View {
    @EnvironmentObject private var api: APIClientProvider
    @EnvironmentObject private var network: NetworkMonitor
    @StateObject private var model = UnfulfilledOrdersModel()
    @State private var search = ""
    private var visible: [FulfillmentOrder] {
        (model.snapshot?.orders ?? []).filter { search.isEmpty || [$0.orderName, $0.customerName].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(search) } }
    }

    @State private var showRules = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var tileWidth: CGFloat = 96

    var body: some View {
        List {
            if let value = model.snapshot {
                Section {
                    summary(value)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if !network.isOnline { Label("Offline · showing the last update", systemImage: "wifi.slash").foregroundStyle(WorkplaceTheme.attention) }
            if let error = model.error { LoadFailureView(message: error) { Task { await reload() } } }
            if model.isLoading && model.snapshot == nil { Section { SkeletonRows(count: 5) } }
            if model.snapshot != nil && visible.isEmpty {
                ContentUnavailableView(search.isEmpty ? "All caught up" : "No matching orders", systemImage: search.isEmpty ? "checkmark.circle" : "magnifyingglass", description: Text(search.isEmpty ? "There are no unfulfilled orders in the synced queue." : "Search covers the orders loaded below."))
            }
            Section {
                ForEach(visible) { order in
                    NavigationLink {
                        OrderDetailView(orderId: order.id, summary: order)
                    } label: {
                        OrderRow(order: order)
                    }
                    .contextMenu {
                        if let name = order.orderName {
                            Button { UIPasteboard.general.string = name; Haptics.play(.success) } label: { Label("Copy order number", systemImage: "doc.on.doc") }
                        }
                    }
                }
                if model.snapshot != nil, model.hasMore, search.isEmpty {
                    // Loads the next page as the last row scrolls into view.
                    HStack(spacing: 10) { ProgressView(); Text("Loading more orders…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .task(id: model.snapshot?.orders.count) { await reload(nextPage: true) }
                }
            } footer: {
                if let value = model.snapshot, !value.orders.isEmpty {
                    Text(model.hasMore ? "Showing \(value.orders.count) of \(value.total). Search covers loaded orders." : "All \(value.total) orders shown.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .workplaceScreen()
        .navigationTitle("Unfulfilled orders")
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRules = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("How ship-by dates work")
                    .popover(isPresented: $showRules) {
                        Text("Ship by noon Central on the next business day. Weekends are skipped. Earliest deadlines come first; pickups follow shipping orders.")
                            .font(.subheadline).padding(20).frame(maxWidth: 320)
                            .presentationCompactAdaptation(.popover)
                    }
            }
        }
        .searchable(text: $search, prompt: "Order or customer")
        .refreshable { await reload(); Haptics.play(.tap) }
        .task { await reload() }
        .animation(.default, value: model.snapshot?.orders.count)
    }

    private func summary(_ value: FulfillmentPulse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tileWidth, 170)), spacing: 10)], alignment: .leading, spacing: 10) {
                tiles(value)
            }
            if let date = model.updatedAt {
                Text("Updated \(date.formatted(date: .omitted, time: .shortened))\(model.error != nil || !network.isOnline ? " · may be out of date" : "")")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
            }
        }
    }

    @ViewBuilder private func tiles(_ value: FulfillmentPulse) -> some View {
        if let overdue = value.overdue, overdue > 0 {
            SummaryTile(count: overdue, label: "Overdue", tint: WorkplaceTheme.danger)
        }
        if let due = value.dueToday, due > 0 {
            SummaryTile(count: due, label: "Due today", tint: WorkplaceTheme.attention)
        }
        SummaryTile(count: value.ready, label: "Ready", tint: WorkplaceTheme.success)
        if value.needsReview > 0 { SummaryTile(count: value.needsReview, label: "Review", tint: WorkplaceTheme.attention) }
        if value.pickup > 0 { SummaryTile(count: value.pickup, label: "Pickup", tint: WorkplaceTheme.accent) }
    }

    private func reload(nextPage: Bool = false) async {
        guard let client = api.client, network.isOnline else { return }
        await model.load(client: client, nextPage: nextPage)
    }
}

/// Always format dispatch deadlines in the mill's timezone, including on traveling phones.
struct ShippingDeadlineLabel: View {
    let order: FulfillmentOrder
    var body: some View {
        if order.deadlineStatus == "pickup" {
            Label("Pickup · no shipping deadline", systemImage: "bag")
                .font(.caption).foregroundStyle(.secondary)
        } else if let date = order.shipBy {
            VStack(alignment: .leading, spacing: 3) {
                if let urgency {
                    Label(urgency, systemImage: "clock.badge.exclamationmark")
                        .font(.caption.weight(.semibold)).foregroundStyle(WorkplaceTheme.attention)
                }
                Label("Ship by " + Self.formatted(date), systemImage: "calendar")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Label("Ship-by date unavailable", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var urgency: String? {
        switch order.deadlineStatus {
        case "overdue": return "Overdue"
        case "due_soon": return order.deadlineBasis == "amazon" ? "Due soon" : "Due soon · by noon Central"
        case "due_today": return order.deadlineBasis == "amazon" ? "Due today" : "Due today · by noon Central"
        default: return nil
        }
    }
    static func formatted(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(identifier: "America/Chicago")
        formatter.dateFormat = "EEE, MMM d 'at' h:mm a 'Central'"
        return formatter.string(from: date)
    }
}

/// One count in the queue summary. The number carries the color; the label stays readable.
struct SummaryTile: View {
    let count: Int
    let label: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(count.formatted()).font(.title2.weight(.bold)).monospacedDigit().foregroundStyle(tint)
                .rollingNumber(count)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label).accessibilityValue(count.formatted())
    }
}

/// A queue row: who and what first, then status and deadline.
struct OrderRow: View {
    let order: FulfillmentOrder
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { name; Spacer(minLength: 8); age }
                VStack(alignment: .leading, spacing: 4) { name; age }
            }
            if let customer = order.customerName { Text(customer).font(.subheadline) }
            Text("\(order.totalItems) \(order.totalItems == 1 ? "item" : "items")\(order.requestedShippingMethod.map { " · " + $0 } ?? "")")
                .font(.caption).foregroundStyle(.secondary)
            StatusChip(text: order.status, symbol: order.statusSymbol, tint: order.statusTint)
            ShippingDeadlineLabel(order: order)
        }
        .padding(.vertical, 6)
    }
    private var name: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(order.orderName ?? "Order \(order.id)").font(.headline).lineLimit(1).fixedSize()
            if order.isPriorityShipping {
                StatusChip(text: "Priority", symbol: "bolt.fill", tint: WorkplaceTheme.dangerFill, prominent: true)
            }
        }
    }
    @ViewBuilder private var age: some View {
        if let date = order.createdAt {
            Text(date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }
}
