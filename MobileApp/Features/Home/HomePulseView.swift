import SwiftUI

/// Read-only overview. Shortcuts take staff into the same workspaces as the tabs.
struct HomePulseView: View {
    @ObservedObject var menu: MenuViewModel
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var api: APIClientProvider
    @EnvironmentObject private var network: NetworkMonitor
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = HomePulseModel()
    let open: (String) -> Void

    private var directory: WorkspaceDirectory { menu.directory }
    private var isAdmin: Bool { auth.user?.isAdmin == true }
    private struct RefreshKey: Hashable {
        let client: ObjectIdentifier?
        let online, active, fulfillment, manufacturing, todo, admin: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                overviewHeader
                if !network.isOnline {
                    Label("Offline · reconnect for the latest updates", systemImage: "wifi.slash")
                        .font(.subheadline).foregroundStyle(WorkplaceTheme.attention)
                }
                if let error = menu.errorMessage {
                    LoadFailureView(message: error) { Task { await refresh() } }
                }
                if menu.items.isEmpty {
                    if menu.isLoading || (!menu.hasLoaded && menu.errorMessage == nil) {
                        ProgressView("Loading your apps…").frame(maxWidth: .infinity, minHeight: 90)
                    } else if menu.errorMessage == nil {
                        ContentUnavailableView("No apps assigned", systemImage: "square.grid.2x2",
                            description: Text("Pull down to refresh, or ask your manager about access."))
                    }
                } else {
                    quickActions
                    if directory.hasFulfillment || directory.hasManufacturing { activity }
                    attention
                    if directory.hasManufacturing { productionSection }
                    if directory.hasTodo { todoSection }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: 660)
            .frame(maxWidth: .infinity)
        }
        .background(WorkplaceTheme.paper.ignoresSafeArea())
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            guard network.isOnline else { return }
            await refresh()
            Haptics.play(.tap)
        }
        .task(id: RefreshKey(client: api.client.map(ObjectIdentifier.init), online: network.isOnline,
                             active: scenePhase == .active, fulfillment: directory.hasFulfillment,
                             manufacturing: directory.hasManufacturing, todo: directory.hasTodo, admin: isAdmin)) {
            guard network.isOnline, scenePhase == .active, let client = api.client else { return }
            while !Task.isCancelled {
                await refreshSections(client: client)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private var overviewHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { open("settings") } label: {
                    Image(systemName: "person.crop.circle").font(.title2)
                        .foregroundStyle(WorkplaceTheme.accent)
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .accessibilityLabel("Account and settings")
            }
            let name = auth.user?.name.split(whereSeparator: \.isWhitespace).first
            Text(name.map { "\(greeting), \($0)" } ?? greeting)
                .font(.system(.title, design: .serif, weight: .bold))
                .foregroundStyle(WorkplaceTheme.accent)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var quickActions: some View {
        let entries = directory.shortcuts
        let stacked = typeSize.isAccessibilitySize || entries.count == 1
        let columns = stacked ? 1 : (typeSize >= .xxLarge ? min(2, entries.count) : entries.count)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 8) {
            ForEach(entries) { entry in
                Button {
                    Haptics.play(.selection)
                    open(entry.id)
                } label: {
                    if stacked {
                        WorkplaceActionLabel(title: entry.title, symbol: entry.symbol, tint: entry.tint)
                            .padding(.horizontal, 14).padding(.vertical, 5)
                            .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        VStack(spacing: 7) {
                            Image(systemName: entry.symbol)
                                .font(.title2.weight(.medium))
                                .foregroundStyle(entry.id == "packing" ? .white : entry.tint)
                                .frame(width: 52, height: 50)
                                .background(entry.id == "packing" ? WorkplaceTheme.buttonFill : entry.tint.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            Text(entry.shortTitle ?? entry.title)
                                .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                }
                .buttonStyle(PressableCardStyle())
                .accessibilityLabel(entry.title)
                .accessibilityIdentifier("home.\(entry.id)")
            }
        }
    }

    private var activity: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                if directory.hasFulfillment {
                    let section = model.fulfillment
                    activityTile("Unfulfilled", count: section.value?.total.formatted(),
                                 detail: section.value.map { "\($0.ready) ready to ship" },
                                 symbol: "shippingbox.fill", tint: WorkplaceTheme.information,
                                 loading: section.isLoading, destination: "unfulfilled")
                        .accessibilityIdentifier("home.unfulfilled")
                }
                if directory.hasManufacturing {
                    let section = model.production
                    activityTile(isAdmin ? "Production" : "My production",
                                 count: section.value.map { "\($0.total)\(!isAdmin && $0.limited ? "+" : "")" },
                                 detail: section.value.map { "\($0.running)\($0.limited ? "+" : "") in progress" },
                                 symbol: "gearshape.2.fill", tint: WorkplaceTheme.accent,
                                 loading: section.isLoading, destination: "work")
                        .accessibilityIdentifier("home.work")
                }
            }
            if directory.hasFulfillment {
                if let error = model.fulfillment.error { LoadFailureView(message: error) { Task { await refresh() } } }
                freshness("Orders", date: model.fulfillment.updatedAt, failed: model.fulfillment.error != nil)
            }
            if directory.hasManufacturing {
                if let error = model.production.error { LoadFailureView(message: error) { Task { await refresh() } } }
                freshness("Production", date: model.production.updatedAt, failed: model.production.error != nil)
            }
        }
    }

    private func activityTile(_ title: String, count: String?, detail: String?, symbol: String,
                              tint: Color, loading: Bool, destination: String) -> some View {
        let summary = [count, detail].compactMap { $0 }.joined(separator: ", ")
        return Button { open(destination) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    chevron
                }
                HStack(spacing: 4) {
                    Text(count ?? "—").font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .snappy, value: count)
                        .skeleton(loading && count == nil)
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: symbol).font(.title2).foregroundStyle(tint).accessibilityHidden(true)
                    }
                }
                Text(detail ?? (loading ? "Updating…" : "Unavailable"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel(destination == "unfulfilled" ? "Unfulfilled orders" : title)
        .accessibilityValue(summary.isEmpty ? (loading ? "Loading" : "Unavailable") : summary)
    }

    @ViewBuilder private var attention: some View {
        let shipping = directory.hasFulfillment ? model.fulfillment.value : nil
        let review = shipping?.needsReview ?? 0
        let overdue = shipping?.overdue ?? 0
        let dueToday = shipping?.dueToday ?? 0
        let production = directory.hasManufacturing ? model.production.value?.attention ?? 0 : 0
        if review > 0 || production > 0 || overdue > 0 || dueToday > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Needs attention").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    if overdue > 0 {
                        NavigationLink(value: FulfillmentFilter.overdue) {
                            attentionRow("\(overdue) \(overdue == 1 ? "order" : "orders") overdue to ship",
                                         symbol: "clock.badge.exclamationmark", tint: WorkplaceTheme.danger)
                        }.accessibilityIdentifier("home.overdue")
                    }
                    if dueToday > 0 {
                        if overdue > 0 { Divider() }
                        NavigationLink(value: FulfillmentFilter.dueToday) {
                            attentionRow("\(dueToday) \(dueToday == 1 ? "order" : "orders") to ship today", symbol: "calendar")
                        }.accessibilityIdentifier("home.dueToday")
                    }
                    if review > 0 {
                        if overdue + dueToday > 0 { Divider() }
                        NavigationLink(value: FulfillmentFilter.review) {
                            attentionRow("Review \(review) shipping \(review == 1 ? "order" : "orders")", symbol: "shippingbox")
                        }.accessibilityIdentifier("home.review")
                    }
                    if production > 0 {
                        if overdue + dueToday + review > 0 { Divider() }
                        Button { open("productionAttention") } label: {
                            attentionRow("Check \(production) production \(production == 1 ? "order" : "orders")", symbol: "gearshape.2")
                        }.accessibilityIdentifier("home.productionAttention")
                    }
                }
                .buttonStyle(PressableCardStyle())
                .padding(.horizontal, 14)
                .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private func attentionRow(_ title: String, symbol: String, tint: Color = WorkplaceTheme.attention) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 24).accessibilityHidden(true)
            Text(title).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
            chevron
        }.font(.subheadline.weight(.medium)).padding(.vertical, 12).frame(minHeight: 52).contentShape(Rectangle())
    }

    private var productionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading(isAdmin ? "Production" : "Your production", action: "View all", destination: "work")
            if let pulse = model.production.value {
                if pulse.rows.isEmpty {
                    Text("No open production orders").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                ForEach(pulse.rows.prefix(2)) { row in
                    NavigationLink { ManufacturingDetailView(orderId: row.id, workOrdersFirst: true) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                Text([row.reference, row.detail].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                if typeSize.isAccessibilitySize { productionStatus(row) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if !typeSize.isAccessibilitySize { productionStatus(row).padding(.top, 2) }
                            chevron.padding(.top, 4)
                        }.padding(.vertical, 14).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
                if pulse.limited { Text("Activity covers the first 200 orders.").font(.caption).foregroundStyle(.secondary).padding(.top, 8) }
            } else if model.production.isLoading { SkeletonRows(count: 2) }
        }
    }

    private func productionStatus(_ row: ProductionPulseRow) -> some View {
        StatusChip(text: row.overdue ? "Overdue" : row.statusLabel,
                   tint: row.overdue || ["blocked", "paused", "to_close"].contains(row.status) ? WorkplaceTheme.attention
                       : row.status == "running" ? WorkplaceTheme.accent : Color.secondary)
    }

    private var todoSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("Your to-dos", action: model.todos.value.map { "View all (\($0.items.count)\($0.truncated ? "+" : ""))" } ?? "View all", destination: "todo")
            if let tasks = model.todos.value {
                if tasks.items.isEmpty {
                    Label("All caught up", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(WorkplaceTheme.success).padding(.vertical, 12)
                }
                ForEach(tasks.items.prefix(3)) { task in
                    NavigationLink { TodoDetailView(taskId: task.id) } label: {
                        HStack(spacing: 12) {
                            if task.starred {
                                Image(systemName: "star.fill").foregroundStyle(WorkplaceTheme.attention).accessibilityLabel("Starred")
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(task.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                if let date = task.dateDeadline {
                                    let due = TodoFormat.deadline(date)
                                    Text(task.isOverdue ? "Overdue · \(due)" : "Due \(due)")
                                        .font(.caption).foregroundStyle(task.isOverdue ? WorkplaceTheme.danger : .secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            chevron
                        }.padding(.vertical, 12).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
            } else if model.todos.isLoading { SkeletonRows(count: 2) }
            if let error = model.todos.error { LoadFailureView(message: error) { Task { await refresh() } } }
            freshness("To-dos", date: model.todos.updatedAt, failed: model.todos.error != nil)
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let part: String = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        return part
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func sectionHeading(_ title: String, action: String, destination: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !typeSize.isAccessibilitySize { Spacer() }
            Button(action) { open(destination) }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func freshness(_ title: String, date: Date?, failed: Bool) -> some View {
        if let date, failed || !network.isOnline {
            Text("\(title) last updated \(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
        }
    }

    private func refresh() async {
        guard let client = api.client, network.isOnline else { return }
        await menu.load(apiClient: client)
        await refreshSections(client: client)
    }

    private func refreshSections(client: APIClient) async {
        let access = directory
        await model.refresh(client: client, fulfillment: access.hasFulfillment,
                            manufacturing: access.hasManufacturing, todo: access.hasTodo, admin: isAdmin)
    }
}
