import SwiftUI

enum FulfillmentFilter: String, CaseIterable {
    case all, overdue, dueToday, review, ready, pickup

    var title: String {
        switch self {
        case .all: return "All"
        case .overdue: return "Overdue"
        case .dueToday: return "Due today"
        case .review: return "Review"
        case .ready: return "Ready"
        case .pickup: return "Pickup"
        }
    }

    var tint: Color {
        switch self {
        case .overdue: return WorkplaceTheme.danger
        case .dueToday, .review: return WorkplaceTheme.attention
        case .ready: return WorkplaceTheme.success
        case .all, .pickup: return WorkplaceTheme.accent
        }
    }

    // These are whole-queue counts. Older servers omit the two deadline counts.
    func count(in value: FulfillmentPulse) -> Int? {
        switch self {
        case .all: return value.total
        case .overdue: return value.overdue
        case .dueToday: return value.dueToday
        case .review: return value.needsReview
        case .ready: return value.ready
        case .pickup: return value.pickup
        }
    }

    private func includes(_ order: FulfillmentOrder) -> Bool {
        switch self {
        case .all: return true
        case .overdue: return order.deadlineStatus == "overdue"
        case .dueToday: return order.deadlineStatus == "due_today" || order.deadlineStatus == "due_soon"
        case .review: return order.needsReview
        case .ready: return order.state == "ready_to_ship"
        case .pickup: return order.state == "pickup_pending" || (order.state == nil && order.deadlineStatus == "pickup")
        }
    }

    func matching(_ orders: [FulfillmentOrder], search: String = "") -> [FulfillmentOrder] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return orders.filter { order in
            includes(order) && (query.isEmpty || order.orderName?.localizedCaseInsensitiveContains(query) == true
                                || order.customerName?.localizedCaseInsensitiveContains(query) == true)
        }
    }
}

@MainActor
final class UnfulfilledOrdersModel: ObservableObject {
    @Published var snapshot: FulfillmentPulse?
    @Published var isLoading = false
    @Published var error: String?
    @Published var updatedAt: Date?
    @Published private(set) var nextOffset = 0
    @Published private(set) var nextPageFailed = false
    private var stalled = false
    var hasMore: Bool { !stalled && nextOffset < (snapshot?.total ?? 0) }

    func load(client: APIClient, nextPage: Bool = false, filter: FulfillmentFilter = .all) async {
        guard !isLoading, !nextPage || hasMore else { return }
        isLoading = true
        defer { isLoading = false }
        var offset = nextPage ? nextOffset : 0
        do {
            // The endpoint only pages by offset. Look ahead for a selected group (pickups
            // are last), but cap each request from the UI at three sequential pages.
            for _ in 0..<(filter == .all ? 1 : 3) {
                try Task.checkCancellation()
                var value: FulfillmentPulse = try await client.send(Endpoint(path: "/api/v1/shopify/orders/unfulfilled", method: "GET", queryItems: [URLQueryItem(name: "offset", value: String(offset))]))
                try Task.checkCancellation()
                nextOffset = offset + value.orders.count
                let previous = offset > 0 ? snapshot?.orders ?? [] : []
                var seen = Set<Int>()
                value.orders = (previous + value.orders).filter { seen.insert($0.id).inserted }
                stalled = value.orders.count == previous.count
                snapshot = value
                error = nil
                nextPageFailed = false
                updatedAt = Date()
                guard filter != .all, hasMore, let count = filter.count(in: value),
                      filter.matching(value.orders).count < count else { break }
                offset = nextOffset
            }
        } catch {
            guard !Task.isCancelled else { return }
            if HomePulseModel.isForbidden(error) { snapshot = nil; updatedAt = nil; nextOffset = 0 }
            nextPageFailed = offset > 0 && snapshot != nil
            self.error = HomePulseModel.message(error, feature: "Fulfillment")
        }
    }
}

struct UnfulfilledOrdersView: View {
    @EnvironmentObject private var api: APIClientProvider
    @EnvironmentObject private var network: NetworkMonitor
    @StateObject private var model = UnfulfilledOrdersModel()
    @State private var search = ""
    @State private var filter: FulfillmentFilter
    @State private var showRules = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var tileWidth: CGFloat = 88

    init(initialFilter: FulfillmentFilter = .all) {
        _filter = State(initialValue: initialFilter)
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if !network.isOnline {
                Label(model.snapshot == nil ? "Reconnect to load orders" : "Offline · showing the last update", systemImage: "wifi.slash")
                    .foregroundStyle(WorkplaceTheme.attention)
            }
            if let error = model.error, !model.nextPageFailed {
                LoadFailureView(message: error) { Task { await reload() } }.disabled(!network.isOnline || model.isLoading)
            }
            if let value = model.snapshot {
                queue(value)
            } else if model.isLoading {
                Section { SkeletonRows(count: 5) }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .workplaceScreen()
        .navigationTitle("Unfulfilled orders")
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRules = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("How ship-by dates work")
                    .popover(isPresented: $showRules) {
                        Text("Most orders ship by noon Central on the next business day. Check each order for its deadline. Pickups follow shipping orders and have no ship-by date.")
                            .font(.subheadline).padding(20).frame(maxWidth: 320)
                            .presentationCompactAdaptation(.popover)
                    }
            }
        }
        .searchable(text: $search, prompt: "Order or customer")
        .refreshable { await reload(); Haptics.play(.tap) }
        .task(id: network.isOnline) { await reload() }
        .animation(reduceMotion ? nil : .default, value: model.snapshot?.orders.count)
    }

    @ViewBuilder private func queue(_ value: FulfillmentPulse) -> some View {
        let active: FulfillmentFilter = filter.count(in: value) == nil ? .all : filter
        let group = active.matching(value.orders)
        let visible = query.isEmpty ? group : FulfillmentFilter.all.matching(group, search: query)
        let partial = group.count < (active.count(in: value) ?? value.total)
        Section {
            summary(value, active: active, shown: visible.count)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

        if visible.isEmpty && !model.isLoading && model.error == nil {
            if value.total == 0 {
                ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                    description: Text("There are no unfulfilled orders."))
            } else if !partial {
                ContentUnavailableView("No matching orders", systemImage: "magnifyingglass",
                    description: Text("Try another group or search for a different order or customer."))
            } else if model.hasMore {
                Text("No matches in the orders loaded so far.").foregroundStyle(.secondary)
            }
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
            if let error = model.error, model.nextPageFailed {
                LoadFailureView(message: error) { Task { await reload(nextPage: true) } }
                    .disabled(!network.isOnline || model.isLoading)
            } else if partial && model.error == nil && network.isOnline {
                pagination(active: active)
            }
        }
    }

    @ViewBuilder private func pagination(active: FulfillmentFilter) -> some View {
        if !model.hasMore {
            VStack(alignment: .leading, spacing: 4) {
                Text("The queue changed. Some orders may be missing.").font(.subheadline)
                Button("Refresh orders") { Task { await reload() } }.frame(minHeight: 44)
            }
        } else if active == .all && query.isEmpty {
            loadingMore.task(id: model.nextOffset) { await reload(nextPage: true) }
        } else if model.isLoading {
            loadingMore
        } else {
            Button { Task { await reload(nextPage: true) } } label: {
                Label("Load more orders", systemImage: "arrow.down.circle").frame(minHeight: 44)
            }
        }
    }

    private var loadingMore: some View {
        HStack(spacing: 10) { ProgressView(); Text("Loading more orders…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func summary(_ value: FulfillmentPulse, active: FulfillmentFilter, shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tileWidth, 168)), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(FulfillmentFilter.allCases, id: \.self) { option in
                    if let count = option.count(in: value) {
                        Button {
                            guard filter != option else { return }
                            filter = option
                            Haptics.play(.selection)
                            if option != .all, model.hasMore, model.error == nil, option.matching(value.orders).count < count {
                                Task { await reload(nextPage: true) }
                            }
                        } label: {
                            SummaryTile(count: count, option: option, selected: active == option)
                        }
                        .buttonStyle(PressableCardStyle())
                        .accessibilityLabel(option.title)
                        .accessibilityValue(count.formatted())
                        .accessibilityAddTraits(active == option ? .isSelected : [])
                        .accessibilityIdentifier("orders.filter.\(option.rawValue)")
                    }
                }
            }
            if filter != active {
                Text("This server doesn’t support ship-by filters.").font(.subheadline)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    if shown != value.total || value.orders.count != value.total {
                        Text("\(shown) shown · \(value.orders.count) of \(value.total) loaded").font(.subheadline)
                    }
                    if let date = model.updatedAt {
                        Text("Updated \(date.formatted(date: .omitted, time: .shortened))\(model.error != nil || !network.isOnline ? " · may be out of date" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if filter != .all || !query.isEmpty {
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button { filter = .all; search = "" } label: {
                        Text("Clear filters").font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear search and filters")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
    }

    private func reload(nextPage: Bool = false) async {
        guard let client = api.client, network.isOnline else { return }
        await model.load(client: client, nextPage: nextPage, filter: filter)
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

private struct SummaryTile: View {
    let count: Int
    let option: FulfillmentFilter
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(count.formatted()).font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit().foregroundStyle(selected ? .white : option.tint)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .lineLimit(1).minimumScaleFactor(0.65)
                if selected {
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill").font(.caption).accessibilityHidden(true)
                }
            }
            Text(option.title).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(selected ? WorkplaceTheme.buttonFill : WorkplaceTheme.surface, in: shape)
        .contentShape(shape)
    }
}

/// A queue row: who and what first, then status and deadline.
struct OrderRow: View {
    let order: FulfillmentOrder
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    name.fixedSize()
                    priority.fixedSize()
                    Spacer(minLength: 8)
                    age.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) { name; priority; age }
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
        Text(order.orderName ?? "Order \(order.id)").font(.headline).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var priority: some View {
        if order.isPriorityShipping {
            StatusChip(text: "Priority", symbol: "bolt.fill", tint: WorkplaceTheme.dangerFill, prominent: true)
        }
    }
    @ViewBuilder private var age: some View {
        if let date = order.createdAt {
            Text(date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
        }
    }
}
