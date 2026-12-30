import SwiftUI
import AppKit
import Domain
import Persistence
import Application

/// VM library: searchable/filterable list and cards with an optional inspector
/// and dedicated workspace windows (plan §5, §6.1, Fase 2–4).
///
/// Rendering never loads a VM runtime: only `CatalogVMRecord` values and
/// `LifecycleStore` snapshots are read. Selecting a VM does not start it;
/// double-click, Return or Open launches its workspace window.
struct VirtualMachinesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var presentation = LibraryPresentationState()
    @State private var deleteTarget: (record: CatalogVMRecord, deleteFiles: Bool)?
    @State private var operationError: String?
    @AppStorage("dev.thisvirt.library.viewMode") private var storedViewMode = LibraryPresentationState.ViewMode.list.rawValue
    @AppStorage("dev.thisvirt.library.sortOrder") private var storedSortOrder = LibraryPresentationState.SortOrder.name.rawValue

    private var results: [CatalogVMRecord] {
        presentation.results(
            from: environment.vms,
            snapshots: environment.lifecycleStore.snapshots
        )
    }

    private var selectedRecord: CatalogVMRecord? {
        environment.vms.first { $0.id == environment.selectedVMID }
    }

    private var selectedDescriptors: [VMActionDescriptor] {
        guard let selectedRecord else { return [] }
        return VMActionDescriptor.descriptors(
            for: selectedRecord,
            snapshot: environment.lifecycleStore.snapshots[selectedRecord.id],
            ownsBundle: environment.isOwnedBundle(for: selectedRecord)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Virtual Machines").font(.largeTitle).fontWeight(.semibold)
                Text("\(results.count) of \(environment.vms.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            filterBar

            if environment.vms.isEmpty {
                EmptyState(
                    title: "No Virtual Machines",
                    message: "Create a virtual machine or import an existing .thisvirt bundle to get started.",
                    systemImage: "desktopcomputer",
                    primaryTitle: "Create Virtual Machine",
                    primaryAction: { environment.showCreationWizard = true },
                    secondaryTitle: "Import…",
                    secondaryAction: { environment.importBundleFromPanel() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                EmptyState(
                    title: "No Matching Virtual Machines",
                    message: "No virtual machine matches the current search and state filter.",
                    systemImage: "magnifyingglass",
                    primaryTitle: "Clear Filters",
                    primaryAction: clearFilters
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    Group {
                        switch presentation.viewMode {
                        case .list: inventoryList
                        case .cards: inventoryCards
                        }
                    }
                    .frame(minWidth: 440, maxHeight: .infinity)
                    if presentation.inspectorVisible {
                        inspector
                            .frame(width: DesignTokens.inspectorWidth)
                            .frame(maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .searchable(text: $presentation.search, prompt: "Search virtual machines")
        .navigationTitle("Virtual Machines")
        .toolbar { libraryToolbar }
        .onAppear {
            presentation.viewMode = LibraryPresentationState.ViewMode(rawValue: storedViewMode) ?? .list
            presentation.sortOrder = LibraryPresentationState.SortOrder(rawValue: storedSortOrder) ?? .name
        }
        .onChange(of: presentation.viewMode) { _, mode in storedViewMode = mode.rawValue }
        .onChange(of: presentation.sortOrder) { _, order in storedSortOrder = order.rawValue }
        .onChange(of: environment.vms) { _, vms in
            // Clear only when the VM disappears from the library, not when a
            // filter hides it (plan §Anexo A).
            if let id = environment.selectedVMID, !vms.contains(where: { $0.id == id }) {
                environment.selectedVMID = nil
            }
        }
        .onKeyPress(.return) {
            if let id = environment.selectedVMID, results.contains(where: { $0.id == id }) {
                environment.openWorkspace(vmID: id)
                return .handled
            }
            return .ignored
        }
        .alert("Virtual Machine Operation Failed", isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button("OK") { operationError = nil }
        } message: {
            Text(operationError ?? "")
        }
        .confirmationDialog(
            deleteTarget.map { $0.deleteFiles ? "Delete \($0.record.name) and its files?" : "Remove \($0.record.name) from Library?" } ?? "",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let deleteTarget {
                Button("Cancel", role: .cancel) { self.deleteTarget = nil }
                if deleteTarget.deleteFiles {
                    Button("Delete Bundle & Disks", role: .destructive) {
                        delete(deleteTarget.record, files: true)
                        self.deleteTarget = nil
                    }
                } else {
                    Button("Remove from Library", role: .destructive) {
                        delete(deleteTarget.record, files: false)
                        self.deleteTarget = nil
                    }
                }
            }
        } message: {
            if let deleteTarget {
                Text(deleteTarget.deleteFiles
                     ? "This permanently erases the bundle and all its disks. Other VMs are unaffected."
                     : "The bundle and disk files stay on disk and can be imported again.")
            }
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    environment.showCreationWizard = true
                } label: {
                    Label("New Virtual Machine", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            ToolbarItemGroup(placement: .automatic) {
                Button("Open") { if let id = environment.selectedVMID { environment.openWorkspace(vmID: id) } }
                    .disabled(environment.selectedVMID == nil)
                Button("Settings…") { perform(.settings, for: selectedRecord) }
                    .disabled(selectedRecord == nil)
                modePicker
                Toggle(isOn: $presentation.inspectorVisible) {
                    Label("Inspector", systemImage: "sidebar.right")
                }
            }
        }

    private var modePicker: some View {
        Picker("View", selection: $presentation.viewMode) {
            ForEach(LibraryPresentationState.ViewMode.allCases, id: \.self) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Library view mode")
    }

    private var filterBar: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Picker("State", selection: $presentation.statusFilter) {
                ForEach(LibraryPresentationState.StatusFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 170)
            .accessibilityLabel("Filter by state")
            Picker("Sort", selection: $presentation.sortOrder) {
                ForEach(LibraryPresentationState.SortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 130)
            .accessibilityLabel("Sort virtual machines")
            if presentation.hasActiveFilters {
                Button("Clear Filters") { clearFilters() }
                    .buttonStyle(.borderless)
            }
            Spacer()
        }
    }

    private var inventoryCards: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: DesignTokens.cardMinWidth), spacing: DesignTokens.cardSpacing)],
                spacing: DesignTokens.cardSpacing
            ) {
                ForEach(results) { record in
                    VMCard(record: record) { action in perform(action, for: record) }
                        .environment(environment)
                        .onTapGesture(count: 2) { environment.openWorkspace(vmID: record.id) }
                        .onTapGesture { environment.selectedVMID = record.id }
                        .contextMenu { contextMenu(for: record) }
                }
            }
            .padding(.bottom, DesignTokens.contentMargin)
        }
    }

    private var inventoryList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.s8) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                Text("State").frame(width: 120, alignment: .leading)
                Text("System").frame(width: 190, alignment: .leading)
                Text("CPU").frame(width: 56, alignment: .trailing)
                Text("Memory").frame(width: 76, alignment: .trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.rowPadding)
            .padding(.vertical, DesignTokens.Spacing.s8)
            Divider()
            ScrollViewReader { proxy in
                List(results, selection: Binding(
                    get: { environment.selectedVMID },
                    set: { environment.selectedVMID = $0 }
                )) { record in
                    VMLibraryRow(record: record)
                        .environment(environment)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { environment.openWorkspace(vmID: record.id) }
                        .contextMenu { contextMenu(for: record) }
                        .id(record.id)
                }
                .listStyle(.inset)
                .task {
                    await Task.yield()
                    if let first = results.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    @ViewBuilder
    private var inspector: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
            Text("Inspector").font(.headline)
            if let selectedRecord {
                DetailSection(title: "Identity") {
                    VMIdentityView(name: selectedRecord.name, guestLabel: selectedRecord.guestLabel, compact: true)
                    VMStateLabel(state: environment.lifecycleStore.snapshots[selectedRecord.id]?.state)
                    VMResourceSummary(
                        cpuCount: selectedRecord.cpuCount,
                        memoryBytes: selectedRecord.memoryBytes,
                        compact: true
                    )
                }
                DetailSection(title: "Actions") {
                    ForEach(Array(selectedDescriptors.prefix(5))) { descriptor in
                        Button {
                            if descriptor.isEnabled { perform(descriptor.action, for: selectedRecord) }
                        } label: {
                            Label(descriptor.title, systemImage: descriptor.symbol)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!descriptor.isEnabled)
                        .help(descriptor.disabledReason ?? descriptor.title)
                    }
                }
                DetailSection(title: "Details") {
                    LabeledContent("Revision", value: "\(selectedRecord.revision)")
                    LabeledContent("Manifest", value: environment.bundleRoot(for: selectedRecord)
                        .appendingPathComponent("manifest.json").path)
                        .textSelection(.enabled)
                }
                Spacer()
            } else {
                Text("Select a virtual machine to inspect its details.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(DesignTokens.contentMargin)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func contextMenu(for record: CatalogVMRecord) -> some View {
        let descriptors = VMActionDescriptor.descriptors(
            for: record,
            snapshot: environment.lifecycleStore.snapshots[record.id],
            ownsBundle: environment.isOwnedBundle(for: record)
        )
        ForEach(descriptors) { descriptor in
            if descriptor.action == .open || descriptor.action == .settings || descriptor.action == .export {
                Button {
                    perform(descriptor.action, for: record)
                } label: {
                    Label(descriptor.title, systemImage: descriptor.symbol)
                }
                .disabled(!descriptor.isEnabled)
            }
        }
        Divider()
        Menu("Power") {
            ForEach(descriptors.filter { [.start, .pause, .resume, .shutDown, .restart, .forceShutDown].contains($0.action) }) { descriptor in
                Button {
                    perform(descriptor.action, for: record)
                } label: {
                    Label(descriptor.title, systemImage: descriptor.symbol)
                }
                .disabled(!descriptor.isEnabled)
                .help(descriptor.disabledReason ?? "")
            }
        }
        Divider()
        ForEach(descriptors.filter { $0.action == .remove || $0.action == .deleteFiles }) { descriptor in
            Button(role: .destructive) {
                perform(descriptor.action, for: record)
            } label: {
                Label(descriptor.title, systemImage: descriptor.symbol)
            }
            .disabled(!descriptor.isEnabled)
        }
    }

    private func delete(_ record: CatalogVMRecord, files: Bool) {
        Task { @MainActor in
            do {
                try await environment.deleteVM(record: record, deleteFiles: files)
            } catch {
                operationError = error.localizedDescription
            }
        }
    }

    private func clearFilters() {
        presentation.search = ""
        presentation.statusFilter = .all
    }

    private func perform(_ action: VMActionDescriptor.Action, for record: CatalogVMRecord?) {
        guard let record else { return }
        switch action {
        case .open:
            environment.openWorkspace(vmID: record.id)
        case .start:
            Task { await environment.send(.start, vmID: record.id) }
        case .pause:
            Task { await environment.send(.pause, vmID: record.id) }
        case .resume:
            Task { await environment.send(.resume, vmID: record.id) }
        case .shutDown:
            Task { await environment.send(.requestStop(timeout: 30), vmID: record.id) }
        case .restart:
            Task { await environment.send(.restart(shutdownTimeout: 30), vmID: record.id) }
        case .forceShutDown:
            Task { await environment.send(.forceStop, vmID: record.id) }
        case .fullScreen:
            Task { await environment.openConsoleFullScreen(vmID: record.id) }
        case .settings:
            environment.selectedVMID = record.id
            environment.showConsoleDevices(vmID: record.id)
        case .export:
            chooseExportDestination(for: record)
        case .remove:
            deleteTarget = (record, false)
        case .deleteFiles:
            deleteTarget = (record, true)
        }
    }

    private func chooseExportDestination(for record: CatalogVMRecord) {
        let panel = NSOpenPanel()
        panel.title = "Export Virtual Machine"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await environment.exportVM(
                vmID: record.id,
                to: url.appendingPathComponent("\(record.name).thisvirt")
            )
        }
    }
}

/// Selectable VM card with identity, observed state, resources and contextual
/// actions (plan §6.1 item 3).
private struct VMCard: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord
    let onAction: (VMActionDescriptor.Action) -> Void
    @State private var isSelected = false

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[record.id]
    }

    private var descriptors: [VMActionDescriptor] {
        VMActionDescriptor.descriptors(
            for: record,
            snapshot: snapshot,
            ownsBundle: environment.isOwnedBundle(for: record)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .top) {
                VMIdentityView(name: record.name, guestLabel: record.guestLabel, compact: true)
                Spacer()
                Menu {
                    ForEach(descriptors) { descriptor in
                        Button {
                            onAction(descriptor.action)
                        } label: {
                            Label(descriptor.title, systemImage: descriptor.symbol)
                        }
                        .disabled(!descriptor.isEnabled)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("More actions for \(record.name)")
            }
            HStack {
                VMStateLabel(state: snapshot?.state, compact: true)
                Spacer()
            }
            Divider()
            HStack {
                VMResourceSummary(
                    cpuCount: record.cpuCount,
                    memoryBytes: record.memoryBytes,
                    compact: true
                )
                Spacer()
                if snapshot?.capabilities.canStart == true || snapshot == nil {
                    Button("Start") {
                        Task { await environment.send(.start, vmID: record.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("Open") { environment.openWorkspace(vmID: record.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(DesignTokens.rowPadding)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius)
                .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.5), lineWidth: isSelected ? 2 : 1)
        )
        .onChange(of: environment.selectedVMID) { _, id in isSelected = id == record.id }
        .onAppear { isSelected = environment.selectedVMID == record.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(record.name), \(record.guestLabel), \(DesignTokens.stateText(snapshot?.state))")
    }
}

/// Library row matching the table column layout (plan §6.1 item 4).
private struct VMLibraryRow: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[record.id]
    }

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            VMIdentityView(name: record.name, guestLabel: "", compact: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            VMStateLabel(state: snapshot?.state, compact: true)
                .frame(width: 120, alignment: .leading)
            Text(record.guestLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 190, alignment: .leading)
            Text("\(record.cpuCount)")
                .font(.subheadline)
                .monospacedDigit()
                .frame(width: 56, alignment: .trailing)
            Text(DesignTokens.memoryText(record.memoryBytes))
                .font(.subheadline)
                .monospacedDigit()
                .frame(width: 76, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(record.name), \(record.guestLabel), \(DesignTokens.stateText(snapshot?.state)), \(record.cpuCount) vCPU, \(DesignTokens.memoryText(record.memoryBytes))")
    }
}
