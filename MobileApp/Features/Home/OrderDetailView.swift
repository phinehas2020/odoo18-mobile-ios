import SwiftUI

struct OrderLine: Decodable, Identifiable {
    let id: Int
    let title: String?
    let variantTitle: String?
    let sku: String?
    let quantity: Int
    enum CodingKeys: String, CodingKey { case id, title, sku, quantity; case variantTitle = "variant_title" }
}

struct OrderShipment: Decodable, Identifiable {
    let id: Int
    let carrier, service, trackingNumber, trackingURL, purchaseState: String?
    let purchasedAt: Date?
    enum CodingKeys: String, CodingKey {
        case id, carrier, service
        case trackingNumber = "tracking_number", trackingURL = "tracking_url"
        case purchaseState = "purchase_state", purchasedAt = "purchased_at"
    }
}

/// Read-only order detail. Decodes the list fields through `FulfillmentOrder` so both screens agree.
struct OrderDetail: Decodable {
    let order: FulfillmentOrder
    let source, fulfillmentType, errorMessage, shippingPhone: String?
    let priorityShipping: Bool
    let addressLines: [String]
    let boxCount: Int
    let lines: [OrderLine]
    let shipments: [OrderShipment]

    enum CodingKeys: String, CodingKey {
        case source, lines, shipments
        case fulfillmentType = "fulfillment_type", errorMessage = "error_message"
        case shippingPhone = "shipping_phone", priorityShipping = "priority_shipping"
        case addressLines = "address_lines", boxCount = "box_count"
    }

    init(from decoder: Decoder) throws {
        order = try FulfillmentOrder(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        fulfillmentType = try values.decodeIfPresent(String.self, forKey: .fulfillmentType)
        errorMessage = try values.decodeIfPresent(String.self, forKey: .errorMessage)
        shippingPhone = try values.decodeIfPresent(String.self, forKey: .shippingPhone)
        priorityShipping = try values.decodeIfPresent(Bool.self, forKey: .priorityShipping) ?? false
        addressLines = try values.decodeIfPresent([String].self, forKey: .addressLines) ?? []
        boxCount = try values.decodeIfPresent(Int.self, forKey: .boxCount) ?? 0
        lines = try values.decodeIfPresent([OrderLine].self, forKey: .lines) ?? []
        shipments = try values.decodeIfPresent([OrderShipment].self, forKey: .shipments) ?? []
    }

    var isPriority: Bool { order.isPriorityShipping }
}

@MainActor
final class OrderDetailModel: ObservableObject {
    enum Phase: Equatable { case loading, loaded, needsServerUpdate, failed(String) }
    @Published var detail: OrderDetail?
    @Published var phase: Phase = .loading

    func load(client: APIClient, orderId: Int) async {
        if detail == nil { phase = .loading }
        do {
            let value: OrderDetail = try await client.send(Endpoint(path: "/api/v1/shopify/orders/\(orderId)", method: "GET"))
            try Task.checkCancellation()
            detail = value
            phase = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            if HomePulseModel.isForbidden(error) { detail = nil }
            // An older server has no detail route yet; the screen then offers the Odoo page instead.
            if case APIError.httpStatus(404) = error { phase = .needsServerUpdate; return }
            // A 404 with a message means the route exists and the order itself is gone.
            if case APIError.rejected(404, let message) = error { detail = nil; phase = .failed(message); return }
            if detail == nil { phase = .failed("Couldn’t load this order. " + APIClient.failureMessage(error)) }
        }
    }
}

/// Native order screen. Shipping pushes and the unfulfilled queue both land here.
struct OrderDetailView: View {
    let orderId: Int
    var summary: FulfillmentOrder? = nil

    @EnvironmentObject private var api: APIClientProvider
    @EnvironmentObject private var network: NetworkMonitor
    @StateObject private var model = OrderDetailModel()
    @State private var copied: String?
    @State private var showWeb = false

    private var order: FulfillmentOrder? { model.detail?.order ?? summary }
    private var webURL: String { "/web#model=shopify.order&id=\(orderId)&view_type=form" }

    var body: some View {
        List {
            if let order {
                header(order)
                if let message = model.detail?.errorMessage {
                    Section { WorkplaceNotice(title: "Needs review", message: message, symbol: "exclamationmark.triangle") }
                }
            }
            switch model.phase {
            case .loading:
                if order == nil { Section { SkeletonRows(count: 1) } }
                Section("Items") { SkeletonRows(count: 3) }
            case .loaded:
                if let detail = model.detail { loaded(detail) }
            case .needsServerUpdate:
                Section {
                    WorkplaceNotice(title: "Items and address aren’t available here yet", message: "This needs a server update. You can still open the full order in Odoo.", symbol: "arrow.down.circle", tint: WorkplaceTheme.information)
                    Button { showWeb = true } label: { Label("Open in Odoo", systemImage: "safari") }.frame(minHeight: 44)
                }
            case .failed(let message):
                Section { LoadFailureView(message: message) { Task { await reload() } } }
            }
            if !network.isOnline {
                Section { Label("Offline · showing the last update", systemImage: "wifi.slash").foregroundStyle(WorkplaceTheme.attention) }
            }
        }
        .listStyle(.insetGrouped)
        .workplaceScreen()
        .navigationTitle(order?.orderName ?? "Order")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let name = order?.orderName { Button { copy(name, label: "Order number") } label: { Label("Copy order number", systemImage: "doc.on.doc") } }
                    Button { showWeb = true } label: { Label("Open in Odoo", systemImage: "safari") }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More actions")
            }
        }
        .overlay(alignment: .bottom) {
            if let copied {
                Label("\(copied) copied", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.snappy, value: copied)
        .animation(.default, value: model.phase)
        .refreshable { await reload() }
        .task(id: orderId) { await reload() }
        .sheet(isPresented: $showWeb) {
            NavigationStack {
                OdooWebView(title: order?.orderName ?? "Order", targetURL: webURL)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showWeb = false } } }
            }
        }
    }

    private func header(_ order: FulfillmentOrder) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let customer = order.customerName { Text(customer).font(.title3.weight(.medium)) }
                HStack(spacing: 8) {
                    StatusChip(text: order.status, symbol: order.statusSymbol, tint: order.statusTint)
                    if model.detail?.isPriority ?? order.isPriorityShipping {
                        StatusChip(text: "Priority", symbol: "bolt.fill", tint: WorkplaceTheme.dangerFill, prominent: true)
                    }
                }
                ShippingDeadlineLabel(order: order)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }

    @ViewBuilder private func loaded(_ detail: OrderDetail) -> some View {
        Section {
            if detail.lines.isEmpty { Text("No items on this order").foregroundStyle(.secondary) }
            ForEach(detail.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(line.quantity)×").font(.body.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(line.quantity > 1 ? WorkplaceTheme.accent : .primary)
                        .frame(minWidth: 34, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.title ?? "Item").font(.body)
                        if let variant = line.variantTitle { Text(variant).font(.subheadline).foregroundStyle(.secondary) }
                        if let sku = line.sku { Text("SKU \(sku)").font(.caption.monospaced()).foregroundStyle(.secondary) }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Items")
        } footer: {
            let units = detail.lines.reduce(0) { $0 + $1.quantity }
            if units > 0 { Text("\(units) \(units == 1 ? "unit" : "units")\(detail.boxCount > 1 ? " · \(detail.boxCount) boxes" : "")") }
        }

        if detail.fulfillmentType == "pickup" {
            Section("Delivery") { Label("Customer pickup", systemImage: "bag") }
        } else if !detail.addressLines.isEmpty || detail.order.requestedShippingMethod != nil {
            Section("Ship to") {
                if !detail.addressLines.isEmpty {
                    Button { copy(([detail.order.customerName].compactMap { $0 } + detail.addressLines).joined(separator: "\n"), label: "Address") } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(detail.addressLines, id: \.self) { Text($0) }
                            }.foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "doc.on.doc").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    .accessibilityHint("Copies the address")
                }
                if let method = detail.order.requestedShippingMethod {
                    LabeledContent("Method", value: method)
                }
                if let phone = detail.shippingPhone, let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" }) {
                    Link(destination: url) { LabeledContent("Phone", value: phone) }
                }
            }
        }

        if !detail.shipments.isEmpty {
            Section("Shipments") {
                ForEach(detail.shipments) { shipment in
                    VStack(alignment: .leading, spacing: 6) {
                        Text([shipment.carrier, shipment.service].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? "Shipment")
                            .font(.body.weight(.medium))
                        if let tracking = shipment.trackingNumber {
                            Button { copy(tracking, label: "Tracking number") } label: {
                                Label(tracking, systemImage: "doc.on.doc").font(.subheadline.monospaced())
                            }
                        } else {
                            Text("No tracking number yet").font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let date = shipment.purchasedAt {
                            Text("Label bought " + date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 2)
                }
            }
        }

        if let date = detail.order.createdAt {
            Section { LabeledContent("Ordered", value: date.formatted(date: .abbreviated, time: .shortened)) }
        }
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        Haptics.play(.success)
        copied = label
        Task { try? await Task.sleep(for: .seconds(1.6)); if copied == label { copied = nil } }
    }

    private func reload() async {
        guard let client = api.client, network.isOnline else {
            if model.detail == nil && !network.isOnline { model.phase = .failed("You’re offline. Reconnect to load this order.") }
            return
        }
        await model.load(client: client, orderId: orderId)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
