import SwiftUI
import AudioToolbox

struct InventoryDetailView: View {
    @AppStorage("workplaceHapticsEnabled") private var hapticsEnabled = true
    let pickingId: Int

    @EnvironmentObject private var apiProvider: APIClientProvider
    @EnvironmentObject private var networkMonitor: NetworkMonitor
    @EnvironmentObject private var syncEngine: SyncEngine

    @StateObject private var viewModel = InventoryDetailViewModel()
    @State private var barcodeInput: String = ""
    @State private var showScanner = false
    @State private var confirmCompletion = false
    @State private var selectedLine: PickingLine?
    @State private var selectedMove: PickingMove?
    @State private var showReturn = false
    @FocusState private var barcodeFocused: Bool

    var body: some View {
        Group {
            if let detail = viewModel.detail {
                List {
                    if !networkMonitor.isOnline || viewModel.needsRefresh {
                        Section {
                            if !networkMonitor.isOnline {
                                OfflineBanner(pendingCount: syncEngine.pendingOutboxCount)
                            } else if viewModel.needsRefresh {
                                RefreshBanner {
                                    Task {
                                        await viewModel.load(apiClient: apiProvider.client, pickingId: pickingId)
                                    }
                                }
                                .disabled(viewModel.isLoading || viewModel.isSubmitting)
                            }
                        }
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(detail.name).font(.headline).accessibilityAddTraits(.isHeader)
                            if let partner = detail.partnerName, !partner.isEmpty {
                                Text(partner).font(.subheadline).foregroundStyle(.secondary)
                            }
                            WorkStatusBadge(state: detail.state)
                            VStack(alignment: .leading, spacing: 8) {
                                Label("From: \(detail.sourceLocation.name)", systemImage: "mappin.and.ellipse")
                                Label("To: \(detail.destLocation.name)", systemImage: "arrow.down.right")
                            }.font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    Section("Items") {
                        ForEach(detail.lines) { line in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(line.productName).font(.headline)
                                Text("Done \(line.qtyDone.formatted()) / \(line.qtyDemanded.formatted()) \(line.uomName ?? "")")
                                    .font(.title3.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(WorkplaceTheme.accent)
                                if line.tracking == "lot" || line.tracking == "serial" {
                                    let value = line.lotName.flatMap { $0.isEmpty ? nil : $0 } ?? (line.lotId == nil ? "Not entered" : "Recorded")
                                    Label("\(line.tracking == "serial" ? "Serial" : "Lot"): \(value)", systemImage: "tag")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                if isEditable(detail), let issue = line.transferReviewIssue {
                                    Label(issue, systemImage: "exclamationmark.triangle")
                                        .font(.subheadline)
                                        .foregroundStyle(WorkplaceTheme.attention)
                                }
                                ProgressView(value: line.qtyDemanded == 0 ? 0 : min(1, max(0, line.qtyDone / line.qtyDemanded)))
                                    .accessibilityLabel("Progress for \(line.productName)")
                                    .accessibilityValue("\(line.qtyDone.formatted()) of \(line.qtyDemanded.formatted()) \(line.uomName ?? "") processed")
                                if detail.pickingTypeCode == "incoming" && !["done", "cancel"].contains(detail.state) {
                                    Button { selectedLine = line } label: {
                                        Label("Edit quantity", systemImage: "pencil")
                                    }
                                        .buttonStyle(.bordered)
                                        .frame(minHeight: 44)
                                        .accessibilityLabel("Edit received quantity for \(line.productName)")
                                        .accessibilityValue("\(line.qtyDone.formatted()) \(line.uomName ?? "")")
                                        .disabled(!canUpdate)
                                }
                            }.padding(.vertical, 8)
                        }
                    }

                    let remaining = detail.movesForReceiptEntry
                    if !remaining.isEmpty {
                        Section("Still to receive") {
                            ForEach(remaining) { move in
                                let nextSerial = move.tracking == "serial" && detail.lines.contains { $0.moveId == move.id }
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(move.productName).font(.headline)
                                    Text("Expected \(move.qtyDemanded.formatted()) \(move.uomName ?? "")")
                                        .font(.subheadline.weight(.medium)).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    Button { selectedMove = move } label: {
                                        Label(nextSerial ? "Receive next serial" : "Receive product", systemImage: "tray.and.arrow.down")
                                    }
                                        .buttonStyle(.bordered)
                                        .frame(minHeight: 44)
                                        .accessibilityLabel(nextSerial ? "Receive next serial for \(move.productName)" : "Receive \(move.productName)")
                                        .accessibilityValue("\(move.qtyDemanded.formatted()) \(move.uomName ?? "") expected")
                                        .disabled(!canUpdate)
                                }.padding(.vertical, 8)
                            }
                        }
                    }

                    if isEditable(detail) {
                        Section {
                            DisclosureGroup("Enter barcode manually") {
                                TextField("Barcode", text: $barcodeInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .frame(minHeight: 44)
                                    .focused($barcodeFocused)
                                    .accessibilityLabel("Product barcode")
                                    .submitLabel(.done)
                                    .onSubmit { submitScan() }
                                Button("Add barcode") { submitScan() }
                                    .buttonStyle(.bordered)
                                    .frame(minHeight: 44)
                                    .disabled(barcodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .disabled(!canUpdate)
                    }

                    if detail.state == "done" {
                        Section {
                            Button { showReturn = true } label: {
                                WorkplaceActionLabel(title: "Return goods", subtitle: "Review quantities and create a return transfer.", symbol: "arrow.uturn.backward")
                            }
                            .accessibilityLabel("Return goods from \(detail.name)")
                            .disabled(!canUpdate)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .workplaceScreen()
            } else if viewModel.isLoading {
                ProgressView("Loading transfer details…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 16) {
                    ContentUnavailableView(
                        "No transfer data",
                        systemImage: "shippingbox",
                        description: Text("The transfer could not be loaded.")
                    )
                    Button("Try again") {
                        Task { await viewModel.load(apiClient: apiProvider.client, pickingId: pickingId) }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .padding(.bottom, 24)
                }
            }
        }
        .navigationTitle(transferTitle)
        .navigationBarTitleDisplayMode(.inline)
        .background(WorkplaceTheme.canvas)
        .tint(WorkplaceTheme.accent)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { barcodeFocused = false }
            }
            if let detail = viewModel.detail, isEditable(detail) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan", systemImage: "barcode.viewfinder")
                    }
                    .accessibilityLabel("Scan barcode")
                    .disabled(!canUpdate)
                }
            }
        }
        .workplaceBottomBar(isPresented: viewModel.detail.map(isEditable) == true) {
            if let detail = viewModel.detail, isEditable(detail) {
                transferActions(for: detail)
            }
        }
        .confirmationDialog("Complete this transfer in Odoo?", isPresented: $confirmCompletion, titleVisibility: .visible) {
            Button("Complete transfer") { submitValidate() }
                .disabled(!canUpdate)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Odoo will verify quantities, lots and whether a backorder decision is needed.")
        }
        .task {
            await viewModel.load(apiClient: apiProvider.client, pickingId: pickingId)
        }
        .sheet(isPresented: $showReturn) { TransferReturnSheet(pickingId: pickingId) }
        .sheet(isPresented: $showScanner) {
            BarcodeScannerView { code in
                await submitScannedCode(code)
            }
        }
        .sheet(item: $selectedLine) { line in
            ReceiptLineEditor(
                line: line,
                permitsNewLot: viewModel.detail?.pickingTypeCode == "incoming"
            ) { quantity, lotId, lotName in
                await viewModel.updateLine(
                    apiClient: apiProvider.client,
                    pickingId: pickingId,
                    lineId: line.id,
                    quantity: quantity,
                    lotId: lotId,
                    lotName: lotName,
                    isOnline: networkMonitor.isOnline
                )
            }
        }
        .sheet(item: $selectedMove) { move in
            ReceiptMoveEditor(move: move) { quantity, lotName in
                await viewModel.createLine(
                    apiClient: apiProvider.client,
                    pickingId: pickingId,
                    moveId: move.id,
                    quantity: quantity,
                    lotId: nil,
                    lotName: lotName,
                    isOnline: networkMonitor.isOnline
                )
            }
        }
        .confirmationDialog(
            "Handle remaining quantities?",
            isPresented: Binding(
                get: { viewModel.needsBackorderDecision },
                set: { viewModel.needsBackorderDecision = $0 }
            ),
            titleVisibility: .visible
        ) {
            Button("Create backorder") { submitValidate(policy: .create) }
                .disabled(!canUpdate)
            Button("Finish without backorder", role: .destructive) { submitValidate(policy: .cancel) }
                .disabled(!canUpdate)
            Button("Keep reviewing", role: .cancel) {}
        } message: {
            Text(viewModel.backorderMessage ?? "Some requested quantities remain. Choose how Odoo should handle them.")
        }
        .alert(item: Binding(
            get: { viewModel.lastWarning.map { WarningMessage(text: $0) } },
            set: { _ in viewModel.lastWarning = nil }
        )) { message in
            Alert(title: Text("Notice"), message: Text(message.text), dismissButton: .default(Text("OK")))
        }
        .onChange(of: viewModel.lastScanStatus) { _, status in
            guard let status else { return }
            playFeedback(for: status)
            viewModel.lastScanStatus = nil
        }
    }

    private var canUpdate: Bool {
        networkMonitor.isOnline && !viewModel.isLoading && !viewModel.isSubmitting && !viewModel.needsRefresh
    }

    @ViewBuilder
    private func transferActions(for detail: PickingDetail) -> some View {
        if viewModel.isSubmitting || viewModel.isLoading {
            ProgressView(viewModel.isSubmitting ? "Saving…" : "Refreshing quantities…")
                .frame(maxWidth: .infinity, minHeight: 44)
        } else if !networkMonitor.isOnline {
            Label("Reconnect to scan or review this \(transferTitle.lowercased()).", systemImage: "wifi.slash")
                .font(.subheadline).foregroundStyle(WorkplaceTheme.attention)
        } else if viewModel.needsRefresh {
            Button {
                Task { await viewModel.load(apiClient: apiProvider.client, pickingId: pickingId) }
            } label: {
                Label("Refresh quantities", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .workplaceProminentControl()
        } else if let line = detail.lines.first(where: { $0.transferReviewIssue != nil }),
                  let issue = line.transferReviewIssue {
            VStack(spacing: 8) {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(WorkplaceTheme.attention)
                    .lineLimit(2)
                if detail.pickingTypeCode == "incoming" {
                    Button { selectedLine = line } label: {
                        Label("Edit item", systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .workplaceProminentControl()
                    .accessibilityLabel("Edit \(line.productName)")
                }
            }
        } else {
            Button { confirmCompletion = true } label: {
                Label("Review \(transferTitle.lowercased())", systemImage: "checklist")
                    .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 28)
            }
            .workplaceProminentControl()
        }
    }

    private func submitScan() {
        let entry = barcodeInput
        let code = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canUpdate, !code.isEmpty else { return }
        Task {
            if await submitScannedCode(code), barcodeInput == entry { barcodeInput = "" }
        }
    }

    private func submitScannedCode(_ code: String) async -> Bool {
        await viewModel.scan(
            apiClient: apiProvider.client,
            pickingId: pickingId,
            code: code,
            isOnline: networkMonitor.isOnline
        )
    }

    private func submitValidate(policy: BackorderPolicy = .ask) {
        guard canUpdate, let detail = viewModel.detail, isEditable(detail) else { return }
        if let issue = detail.lines.lazy.compactMap(\.transferReviewIssue).first {
            viewModel.lastWarning = issue
            return
        }
        Task {
            await viewModel.validate(
                apiClient: apiProvider.client,
                pickingId: pickingId,
                isOnline: networkMonitor.isOnline,
                backorderPolicy: policy
            )
        }
    }

    private var transferTitle: String {
        switch viewModel.detail?.pickingTypeCode {
        case "incoming": return "Receipt"
        case "outgoing": return "Delivery"
        default: return "Transfer"
        }
    }

    private func isEditable(_ detail: PickingDetail) -> Bool {
        !["done", "cancel"].contains(detail.state)
    }

    private func playFeedback(for status: String) {
        let generator = UINotificationFeedbackGenerator()
        switch status {
        case "success", "validated":
            if hapticsEnabled { generator.notificationOccurred(.success) }
            AudioServicesPlaySystemSound(1104)
        case "queued":
            if hapticsEnabled { generator.notificationOccurred(.warning) }
            AudioServicesPlaySystemSound(1054)
        default:
            if hapticsEnabled { generator.notificationOccurred(.error) }
            AudioServicesPlaySystemSound(1073)
        }
    }
}

extension PickingDetail {
    var movesForReceiptEntry: [PickingMove] {
        guard pickingTypeCode == "incoming", !["done", "cancel"].contains(state) else { return [] }
        // The create-line response updates lines immediately. The move total can stay
        // at its old value until refresh. Edit any incomplete line before adding more.
        let byMove = Dictionary(grouping: lines, by: \.moveId)
        return (moves ?? []).filter { move in
            guard let existing = byMove[move.id] else { return move.qtyDone == 0 }
            guard move.tracking == "serial", existing.allSatisfy({ $0.qtyDone == 1 && $0.transferReviewIssue == nil })
            else { return false }
            return max(Double(existing.count), move.qtyDone) < move.qtyDemanded
        }
    }
}

extension PickingLine {
    var transferReviewIssue: String? {
        guard qtyDone > 0 else { return nil }
        if (tracking == "lot" || tracking == "serial") && lotId == nil && lotName?.isEmpty != false {
            return "\(productName) needs a \(tracking == "serial" ? "serial number" : "lot")."
        }
        if tracking == "serial" && qtyDone != 1 {
            return "Use a quantity of 1 per serial number for \(productName)."
        }
        return nil
    }
}

private struct ReceiptMoveEditor: View {
    let move: PickingMove
    let onSave: (Double, String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var quantityText: String
    @State private var lotName = ""
    @State private var isSaving = false
    @State private var validationMessage: String?
    @State private var confirmDiscard = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case quantity, lot }
    private var initialQuantity: String {
        move.tracking == "serial" ? "1" : move.qtyDemanded.formatted(.number.precision(.fractionLength(0...3)))
    }
    private var hasUnsavedChanges: Bool { quantityText != initialQuantity || !lotName.isEmpty }

    init(move: PickingMove, onSave: @escaping (Double, String?) async -> Bool) {
        self.move = move
        self.onSave = onSave
        _quantityText = State(initialValue: move.tracking == "serial" ? "1" : move.qtyDemanded.formatted(.number.precision(.fractionLength(0...3))))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(move.productName).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Section("Received") {
                    TextField("Quantity", text: $quantityText).keyboardType(.decimalPad)
                        .font(.title2.weight(.semibold)).monospacedDigit().frame(minHeight: 44)
                        .focused($focusedField, equals: .quantity)
                        .accessibilityLabel("Received quantity for \(move.productName)")
                        .accessibilityValue("\(quantityText) \(move.uomName ?? "")")
                    Text("Demanded: \(move.qtyDemanded.formatted()) \(move.uomName ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if move.tracking == "lot" || move.tracking == "serial" {
                    Section(move.tracking == "serial" ? "Serial number" : "Lot") {
                        TextField(move.tracking == "serial" ? "Serial number" : "Lot name", text: $lotName)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled().frame(minHeight: 44)
                            .focused($focusedField, equals: .lot)
                            .accessibilityLabel("\(move.tracking == "serial" ? "Serial number" : "Lot") for \(move.productName)")
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                        if move.tracking == "serial" {
                            Text("Save one serial number at a time. If more are expected, choose Receive next serial.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if let validationMessage {
                    Section {
                        WorkplaceNotice(title: "Check the received quantity", message: validationMessage,
                            symbol: "exclamationmark.circle", tint: WorkplaceTheme.danger)
                    }
                }
                if isSaving { ProgressView("Saving received quantity…").frame(maxWidth: .infinity, minHeight: 44) }
            }
            .disabled(isSaving)
            .scrollDismissesKeyboard(.interactively)
            .workplaceScreen()
            .navigationTitle("Receive product")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(isSaving)
                        .accessibilityLabel("Save received quantity for \(move.productName)")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .quantity && (move.tracking == "lot" || move.tracking == "serial") {
                        Button("Next") { focusedField = .lot }
                    }
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("Your changes to \(move.productName) haven’t been saved.") }
        }
        .interactiveDismissDisabled(isSaving || hasUnsavedChanges)
    }

    private func cancel() {
        focusedField = nil
        if hasUnsavedChanges { confirmDiscard = true } else { dismiss() }
    }

    private func save() {
        let normalized = quantityText.replacingOccurrences(of: ",", with: "")
        guard let quantity = Double(normalized), quantity > 0 else {
            validationMessage = "Enter a quantity greater than zero."
            return
        }
        let trimmedLot = lotName.trimmingCharacters(in: .whitespacesAndNewlines)
        if (move.tracking == "lot" || move.tracking == "serial") && trimmedLot.isEmpty {
            validationMessage = "Enter the required \(move.tracking == "serial" ? "serial number" : "lot")."
            return
        }
        if move.tracking == "serial" && quantity != 1 {
            validationMessage = "Receive serial-numbered products one at a time with quantity 1."
            return
        }
        isSaving = true
        Task {
            let saved = await onSave(quantity, trimmedLot.isEmpty ? nil : trimmedLot)
            isSaving = false
            if saved { dismiss() }
        }
    }
}

private struct ReceiptLineEditor: View {
    let line: PickingLine
    let permitsNewLot: Bool
    let onSave: (Double, Int?, String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var quantityText: String
    @State private var lotName: String
    @State private var isSaving = false
    @State private var validationMessage: String?
    @State private var confirmDiscard = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case quantity, lot }
    private var hasUnsavedChanges: Bool {
        quantityText != line.qtyDone.formatted(.number.precision(.fractionLength(0...3))) || lotName != (line.lotName ?? "")
    }

    init(
        line: PickingLine,
        permitsNewLot: Bool,
        onSave: @escaping (Double, Int?, String?) async -> Bool
    ) {
        self.line = line
        self.permitsNewLot = permitsNewLot
        self.onSave = onSave
        _quantityText = State(initialValue: line.qtyDone.formatted(.number.precision(.fractionLength(0...3))))
        _lotName = State(initialValue: line.lotName ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(line.productName).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Section("Received") {
                    TextField("Quantity", text: $quantityText)
                        .keyboardType(.decimalPad)
                        .font(.title2.weight(.semibold)).monospacedDigit().frame(minHeight: 44)
                        .focused($focusedField, equals: .quantity)
                        .accessibilityLabel("Received quantity for \(line.productName)")
                        .accessibilityValue("\(quantityText) \(line.uomName ?? "")")
                    Text("Demanded: \(line.qtyDemanded.formatted()) \(line.uomName ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if line.tracking == "lot" || line.tracking == "serial" {
                    Section(line.tracking == "serial" ? "Serial number" : "Lot") {
                        TextField(line.tracking == "serial" ? "Serial number" : "Lot name", text: $lotName)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled().frame(minHeight: 44)
                            .focused($focusedField, equals: .lot)
                            .accessibilityLabel("\(line.tracking == "serial" ? "Serial number" : "Lot") for \(line.productName)")
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                        if line.lotId == nil && permitsNewLot {
                            Text("If this name does not exist, Odoo may create it for this receipt when the operation allows new lots.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let validationMessage {
                    Section {
                        WorkplaceNotice(title: "Check the received quantity", message: validationMessage,
                            symbol: "exclamationmark.circle", tint: WorkplaceTheme.danger)
                    }
                }
                if isSaving { ProgressView("Saving received quantity…").frame(maxWidth: .infinity, minHeight: 44) }
            }
            .disabled(isSaving)
            .scrollDismissesKeyboard(.interactively)
            .workplaceScreen()
            .navigationTitle("Received quantity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(isSaving)
                        .accessibilityLabel("Save received quantity for \(line.productName)")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .quantity && (line.tracking == "lot" || line.tracking == "serial") {
                        Button("Next") { focusedField = .lot }
                    }
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("Your changes to \(line.productName) haven’t been saved.") }
        }
        .interactiveDismissDisabled(isSaving || hasUnsavedChanges)
    }

    private func cancel() {
        focusedField = nil
        if hasUnsavedChanges { confirmDiscard = true } else { dismiss() }
    }

    private func save() {
        let normalized = quantityText.replacingOccurrences(of: ",", with: "")
        guard let quantity = Double(normalized), quantity >= 0 else {
            validationMessage = "Enter a quantity of zero or more."
            return
        }
        let trimmedLot = lotName.trimmingCharacters(in: .whitespacesAndNewlines)
        if quantity > 0 && (line.tracking == "lot" || line.tracking == "serial") && trimmedLot.isEmpty {
            validationMessage = "Enter the required \(line.tracking == "serial" ? "serial number" : "lot")."
            return
        }
        if line.tracking == "serial" && quantity != 0 && quantity != 1 {
            validationMessage = "A serial-numbered line must have quantity 0 or 1."
            return
        }
        isSaving = true
        Task {
            let saved = await onSave(quantity, line.lotId, trimmedLot.isEmpty ? nil : trimmedLot)
            isSaving = false
            if saved { dismiss() }
        }
    }
}

struct OfflineBanner: View {
    let pendingCount: Int

    var body: some View {
        WorkplaceNotice(title: "You’re offline",
            message: pendingCount > 0 ? "\(pendingCount) changes are waiting to sync. Connect before updating inventory." : "Connect before updating inventory.",
            symbol: "wifi.slash")
    }
}

struct RefreshBanner: View {
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkplaceNotice(title: "Refresh required",
                message: "Load the latest quantities before continuing.", symbol: "arrow.clockwise")
            Button("Refresh") {
                onRefresh()
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WarningMessage: Identifiable {
    let id = UUID()
    let text: String
}
