import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain
import Persistence
import Devices
import Application
import Installation

/// Categorized VM settings sheet with an explicit draft, change preview and
/// Cancel/Apply contract (plan §6.4, Fase 6). Reuses `DevicePlanner` and
/// `AppEnvironment` commit paths; no unsupported field is made editable.
///
/// While a VM is running, the sheet distinguishes immediate ("Now") actions
/// from configuration staged for the next boot ("Next Boot"), and groups all
/// live media connections in one place.
struct DeviceManagerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let record: CatalogVMRecord
    var onClose: (() -> Void)?

    enum Category: String, CaseIterable, Identifiable {
        case general = "General"
        case storage = "Storage"
        case network = "Network"
        case folders = "Shared Folders"
        case devices = "Live Devices"
        case windowsTools = "Windows Tools"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "info.circle"
            case .storage: "internaldrive"
            case .network: "network"
            case .folders: "folder"
            case .devices: "bolt.horizontal.circle"
            case .windowsTools: "windows"
            }
        }
    }

    @State private var desired: VMDefinition
    @State private var category: Category = .general
    @State private var readOnlyUSB = true
    @State private var newDisks: [UUID: UInt64] = [:]
    @State private var diskSizeGB = 64
    @State private var isSaving = false
    @State private var isAddingAdapter = false
    @State private var isChangingLiveMedia = false
    @State private var showDiscardConfirmation = false

    init(record: CatalogVMRecord, onClose: (() -> Void)? = nil) {
        self.record = record
        self.onClose = onClose
        _desired = State(initialValue: VMDefinition(
            name: record.name,
            guest: GuestProfile(kind: record.guestKind, label: record.guestLabel),
            cpuCount: record.cpuCount,
            memoryBytes: record.memoryBytes
        ))
    }

    private var visibleCategories: [Category] {
        record.guestKind == .windows ? Category.allCases : Category.allCases.filter { $0 != .windowsTools }
    }

    private var windowsPlan: WindowsInstallationPlan? {
        environment.windowsPlans[record.id]
    }

    private var state: RuntimeState? {
        environment.lifecycleStore.snapshots[record.id]?.state
    }

    private var isRunning: Bool { state == .running }

    private var current: VMDefinition? {
        environment.definition(for: record)
    }

    private var changes: [DeviceChange] {
        guard let current else { return [] }
        let capabilities = DeviceCapabilities(
            liveDirectoryShareUpdate: record.guestKind != .windows,
            liveNetworkUpdate: true,
            liveNetworkHotPlug: false
        )
        return environment.devicePlanner.plan(desired: desired, current: current, capabilities: capabilities)
    }

    private var liveChangeCount: Int {
        changes.filter { $0.decision == .liveUpdate }.count
    }

    private var nextBootChangeCount: Int {
        changes.filter { $0.decision == .restartRequired || $0.decision == .unavailable }.count
    }

    private var allLive: Bool {
        !changes.isEmpty && changes.allSatisfy { $0.decision == .liveUpdate }
            && Set(changes.map(\.category)).count == 1
    }

    private var primaryTitle: String {
        guard !changes.isEmpty else { return "Apply" }
        return "Apply \(changes.count) \(changes.count == 1 ? "Change" : "Changes")"
    }

    private var footerSummary: String {
        guard !changes.isEmpty else { return "No configuration changes" }
        var parts: [String] = []
        if liveChangeCount > 0 { parts.append("\(liveChangeCount) now") }
        if nextBootChangeCount > 0 { parts.append("\(nextBootChangeCount) next boot") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            runtimeContextBanner
                .padding(.horizontal, DesignTokens.sheetPadding)
                .padding(.top, DesignTokens.sheetPadding)

            if let message = environment.deviceMessage {
                InlineFeedback(level: .info, message: message)
                    .padding(.horizontal, DesignTokens.sheetPadding)
                    .padding(.top, DesignTokens.Spacing.s8)
            }

            GeometryReader { geometry in
                if geometry.size.width >= 640 {
                    HSplitView {
                        List(visibleCategories, id: \.self, selection: $category) { item in
                            sidebarRow(item)
                                .tag(item)
                        }
                        .listStyle(.sidebar)
                        .frame(minWidth: 170, idealWidth: 190, maxWidth: 220)
                        categoryForm
                            .frame(minWidth: 380)
                    }
                } else {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
                        Picker("Category", selection: $category) {
                            ForEach(visibleCategories) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        categoryForm
                    }
                    .padding(.horizontal, DesignTokens.sheetPadding)
                }
            }

            Divider()
            pendingChangesSummary
            Divider()
            WizardFooter(
                onCancel: requestCancel,
                primaryTitle: primaryTitle,
                primaryEnabled: !changes.isEmpty && desired.adapters.allSatisfy { validMAC($0.macAddress) },
                isBusy: isSaving,
                onPrimary: { Task { await saveAndClose() } }
            )
        }
        .frame(width: 760, height: 560)
        .interactiveDismissDisabled(!changes.isEmpty)
        .confirmationDialog(
            "Discard pending changes for \(record.name)?",
            isPresented: $showDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard Changes", role: .destructive) { close() }
        }
        .task {
            if let loaded = environment.definition(for: record) { desired = loaded }
            if isRunning { category = .devices }
            await environment.refreshAttachedUSB(vmID: record.id)
        }
    }

    // MARK: - Runtime context

    private var runtimeContextBanner: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.s8) {
            Image(systemName: isRunning ? "bolt.circle.fill" : "info.circle")
                .foregroundStyle(isRunning ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s4) {
                Text(isRunning
                     ? "Running — see what applies now"
                     : "Stopped — changes take effect at next start")
                    .font(.subheadline)
                    .fontWeight(.medium)
                if isRunning {
                    HStack(spacing: DesignTokens.Spacing.s12) {
                        TimingPill(decision: .liveUpdate)
                        Text("applied immediately").font(.caption).foregroundStyle(.secondary)
                        TimingPill(decision: .restartRequired)
                        Text("after restart").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Start the VM to connect live media.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            VMStateLabel(state: state)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(DesignTokens.stateColor(state).opacity(0.10))
                .clipShape(Capsule())
        }
        .padding(DesignTokens.Spacing.s8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.surfaceRadius))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.surfaceRadius)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
        )
    }

    private func sidebarRow(_ item: Category) -> some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Label(item.rawValue, systemImage: item.symbol)
            Spacer(minLength: 4)
            if item == .devices && isRunning {
                Image(systemName: "bolt.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.green)
                    .accessibilityLabel("Available now")
            }
            let count = pendingCount(for: item)
            if count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18))
                    .clipShape(Capsule())
                    .accessibilityLabel("\(count) pending changes")
            }
        }
    }

    private func pendingCount(for target: Category) -> Int {
        changes.filter { settingsCategory(for: $0) == target }.count
    }

    private func settingsCategory(for change: DeviceChange) -> Category {
        switch change.category {
        case .directoryShare, .clipboard: return .folders
        case .disk: return .storage
        case .usbMassStorage: return .devices
        case .compute: return .general
        case .network: return .network
        }
    }

    private func sectionHeader(_ title: String, decision: DeviceChangeDecision? = nil) -> some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Text(title)
            Spacer(minLength: 4)
            if let decision {
                TimingPill(decision: decision)
            }
        }
    }

    private func decision(for category: DeviceCategory) -> DeviceChangeDecision? {
        changes.first(where: { $0.category == category })?.decision
    }

    // MARK: - Categories

    private var categoryForm: some View {
        List {
            switch category {
            case .general: generalSection
            case .storage: storageSections
            case .network: networkAdaptersSection
            case .folders: sharedFoldersSection
            case .devices: liveDevicesSection
            case .windowsTools: windowsToolsSection
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private var generalSection: some View {
        Section {
            LabeledContent("Name", value: desired.name)
            LabeledContent("Guest", value: desired.guest.label)
            LabeledContent("Bundle", value: environment.bundleRoot(for: record).path)
                .textSelection(.enabled)
            LabeledContent("CPU", value: "\(desired.cpuCount) vCPU")
            LabeledContent("Memory", value: DesignTokens.memoryText(desired.memoryBytes))
            Text("CPU and memory are configured during creation. Editing them later requires a supported persistence path.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            sectionHeader("General", decision: isRunning ? decision(for: .compute) : nil)
        }
    }

    @ViewBuilder
    private var storageSections: some View {
        Section {
            ForEach(desired.disks) { disk in
                HStack {
                    Image(systemName: "internaldrive")
                    Text(disk.diskID.uuidString.prefix(8).description)
                    if let size = newDisks[disk.diskID] {
                        Text("\(size / 1_073_741_824) GB · new").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Detach") {
                        desired.disks.removeAll { $0.id == disk.id }
                        newDisks.removeValue(forKey: disk.diskID)
                    }
                    .buttonStyle(.borderless)
                }
            }
            Stepper("New disk: \(diskSizeGB) GB", value: $diskSizeGB, in: 1...4096)
            Button("Add Disk…") {
                let id = UUID()
                newDisks[id] = UInt64(diskSizeGB) * 1_073_741_824
                desired.disks.append(DiskAttachment(diskID: id, controller: record.guestKind == .windows ? .nvme : .virtioBlock))
            }
            Text("Detaching a disk keeps its image on disk. Disk changes apply at next boot.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            sectionHeader("Disks", decision: isRunning ? .restartRequired : nil)
        }

        Section {
            ForEach(desired.additionalISOs ?? [], id: \.self) { id in
                HStack {
                    Label(isoName(for: id), systemImage: "opticaldisc")
                    Spacer()
                    Button("Detach") { desired.additionalISOs?.removeAll { $0 == id } }
                        .buttonStyle(.borderless)
                }
            }
            Menu("Attach Catalog ISO") {
                ForEach(environment.isos) { iso in
                    Button(iso.name) {
                        if isRunning {
                            changeLiveMedia {
                                await environment.attachUSB(vmID: record.id, diskURL: URL(fileURLWithPath: iso.path), readOnly: true)
                            }
                        } else {
                            attachISO(iso.id)
                        }
                    }
                        .disabled((desired.additionalISOs ?? []).contains(iso.id) || isBootISO(iso.id))
                }
            }
            Button("Add ISO File…") { chooseISO() }
            Text(isRunning
                 ? "New ISOs connect immediately as temporary read-only USB media. Manage them in Live Devices."
                 : "Additional ISOs are read-only and attach at next boot.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            sectionHeader("ISO Images", decision: isRunning ? .liveUpdate : nil)
        }

        windowsStorageSection
    }

    @ViewBuilder
    private var windowsStorageSection: some View {
        if record.guestKind == .windows {
            Section("Windows storage controllers") {
                ForEach($desired.disks) { $disk in
                    Picker("Disk \(disk.diskID.uuidString.prefix(8))", selection: $disk.controller) {
                        Text("NVMe (Windows inbox driver)").tag(StorageController.nvme)
                        Text("Virtio Block (requires driver)").tag(StorageController.virtioBlock)
                    }
                }
                Text("Changing a boot disk controller can prevent Windows from starting. Shut down the VM and back up the disk before changing it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var networkAdaptersSection: some View {
        Section {
            ForEach(desired.adapters) { adapter in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Network Adapter", systemImage: "network")
                        Text(String(adapter.id.uuidString.prefix(8)))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") { desired.adapters.removeAll { $0.id == adapter.id } }
                            .buttonStyle(.borderless)
                    }
                    Menu("Connection: \(networkLabel(adapter))") {
                        Button("NAT (Share with Mac)") { updateAdapter(adapter.id, mode: .nat) }
                        Button("Disconnected") { updateAdapter(adapter.id, mode: .none) }
                        if record.guestKind != .windows {
                            ForEach(environment.networks.filter { ["bridged", "hostOnly", "shared"].contains($0.mode) }) { network in
                                Button(network.name) {
                                    updateAdapter(adapter.id, mode: network.mode == "bridged" ? .bridged : .vmnet, networkID: network.id)
                                }
                            }
                        }
                    }
                    if record.guestKind == .windows {
                        Picker("NIC model", selection: Binding(
                            get: { adapter.effectiveNICModel },
                            set: { updateAdapterModel(adapter.id, model: $0) }
                        )) {
                            ForEach(NICModel.allCases) { Text($0.displayName).tag($0) }
                        }
                        .accessibilityLabel("Network adapter hardware model")
                        Text("PCI \(adapter.effectiveNICModel.expectedPCIID) · \(adapter.effectiveNICModel.windowsARM64Status == .requiresDriver ? "requiere NetKVM ARM64" : "emulado, compatibilidad ARM64 sin validar")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("MAC address (automatic if empty)", text: macAddressBinding(adapter.id))
                        .textFieldStyle(.roundedBorder)
                    if !validMAC(adapter.macAddress) {
                        Text("Use six hexadecimal pairs, for example 02:11:22:33:44:55.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 4)
            }
            Button(isAddingAdapter ? "Connecting…" : "Add Network Adapter") { addNetworkAdapter() }
            Text(record.guestKind == .windows
                 ? "Cambiar el modelo de NIC crea un nuevo dispositivo PCI en Windows y requiere reinicio; puede alterar la configuración de red del invitado."
                 : "Changes are saved with Apply. Some changes require a restart.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            sectionHeader("Network Adapters", decision: isRunning ? decision(for: .network) : nil)
        }
        .disabled(isAddingAdapter || isSaving)
    }

    private var sharedFoldersSection: some View {
        Section {
            ForEach(desired.shares) { share in
                HStack {
                    Image(systemName: "folder")
                    VStack(alignment: .leading) {
                        Text(share.name)
                        Text(share.path).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if share.readOnly { Text("read-only").font(.caption) }
                    Button("Remove") { desired.shares.removeAll { $0.id == share.id } }
                        .buttonStyle(.borderless)
                }
            }
            Button("Add Shared Folder…") { chooseShare() }
            if isRunning {
                Text("A single primary folder can update now; multiple folders apply at next boot.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            sectionHeader("Shared Folders", decision: isRunning ? decision(for: .directoryShare) : nil)
        }
    }

    private var liveDevicesSection: some View {
        Section {
            if let devices = environment.attachedUSBDevices[record.id], !devices.isEmpty {
                ForEach(devices, id: \.self) { uuid in
                    let name = environment.liveMediaNames[uuid] ?? "Media \(uuid.uuidString.prefix(8))"
                    HStack {
                        Label(name, systemImage: name.lowercased().hasSuffix(".iso") ? "opticaldisc" : "externaldrive")
                        Spacer()
                        Button("Detach") {
                            changeLiveMedia { await environment.detachUSB(vmID: record.id, uuid: uuid) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } else if isRunning {
                Text("No live media connected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Menu("Connect Catalog ISO") {
                ForEach(environment.isos) { iso in
                    Button(iso.name) {
                        changeLiveMedia {
                            await environment.attachUSB(vmID: record.id, diskURL: URL(fileURLWithPath: iso.path), readOnly: true)
                        }
                    }
                }
            }
            .disabled(environment.isos.isEmpty)
            Button("Connect ISO File…") { chooseLiveISO() }
            Toggle("Connect USB disks read-only", isOn: $readOnlyUSB)
            Button("Connect USB Disk…") { chooseUSBDisk() }
            Text("Connections apply immediately and are temporary. Eject media in the guest before detaching.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !isRunning {
                Text("Start the VM to connect live media.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            sectionHeader("Connected Now", decision: .liveUpdate)
        }
        .disabled(!isRunning || isChangingLiveMedia)
    }

    @ViewBuilder
    private var windowsToolsSection: some View {
        let plan = windowsPlan
        Section {
            if let plan {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.s8) {
                    Image(systemName: plan.guestToolsStatus == .pendingVerification || plan.guestToolsStatus == .unknown
                          ? "questionmark.circle" : "checkmark.circle")
                        .foregroundStyle(plan.guestToolsStatus == .pendingVerification || plan.guestToolsStatus == .unknown
                                         ? Color.orange : Color.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Estado del invitado: \(plan.guestToolsStatus.displayText)")
                            .font(.subheadline.weight(.medium))
                        Text("Montar una ISO no demuestra que Windows haya instalado los controladores. QMP describe QEMU, no el estado de Windows.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Añadir ISO VirtIO…") { chooseDriverISO() }
                    Button("Marcar herramientas como comprobadas") {
                        environment.confirmWindowsTools(vmID: record.id)
                    }
                    .disabled(plan.guestToolsStatus == .observed(version: nil))
                }
            }

            ForEach(plan?.expectedDevices ?? []) { device in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(device.label)
                        Spacer()
                        Text(statusLabel(device.status))
                            .font(.caption2)
                            .foregroundStyle(device.status == .requiresDriver || device.status == .unverified ? .orange : .secondary)
                    }
                    if let family = device.requiredDriverFamily {
                        Text("Controlador: \(family.displayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !device.note.isEmpty {
                        Text(device.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            ForEach(plan?.steps ?? []) { step in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).font(.callout)
                        Text(step.detail).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: step.isAutomatic ? "checkmark.circle" : "hand.tap")
                        .foregroundStyle(step.isAutomatic ? .green : .orange)
                }
            }
        } header: {
            sectionHeader("Herramientas de Windows")
        } footer: {
            Text("Medios de controladores registrados: \(environment.driverRecords.count). " +
                 "Las opciones de instalación automatizada y el canal de invitado (Fase 5) aún no están activos.")
        }
    }

    private func statusLabel(_ status: HardwareValidationStatus) -> String {
        switch status {
        case .inboxDriver, .validated: "Incluido"
        case .requiresDriver: "Requiere driver"
        case .unverified: "Sin validar"
        case .incompatible: "No compatible"
        }
    }

    private func updateAdapterModel(_ id: UUID, model: NICModel) {
        guard let index = desired.adapters.firstIndex(where: { $0.id == id }) else { return }
        desired.adapters[index].model = model
        desired.adapters[index].selectionPolicy = .manual
    }

    // MARK: - Always-visible change preview

    private var pendingChangesSummary: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
            HStack(spacing: DesignTokens.Spacing.s8) {
                Text("Pending Changes").font(.headline)
                Text(footerSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if isRunning && nextBootChangeCount > 0 {
                    Label("Restart to apply staged changes", systemImage: "arrow.clockwise")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                }
            }
            if changes.isEmpty {
                Text("No configuration changes. Live media actions take effect immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
                        ForEach(changes) { change in
                            HStack(alignment: .top, spacing: DesignTokens.Spacing.s8) {
                                TimingPill(decision: change.decision)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(change.label).font(.callout)
                                    Text(change.reason).font(.caption).foregroundStyle(.secondary)
                                    if let guestAction = change.guestAction {
                                        Text("Guest: \(guestAction)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
            }
        }
        .padding(.horizontal, DesignTokens.sheetPadding)
        .padding(.vertical, DesignTokens.Spacing.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func requestCancel() {
        if changes.isEmpty { close() } else { showDiscardConfirmation = true }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    @MainActor
    private func saveAndClose() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        if !changes.isEmpty {
            let root = environment.bundleRoot(for: record)
            let running = environment.lifecycleStore.snapshots[record.id]?.state == .running
            let saved: Bool
            if running && allLive && newDisks.isEmpty {
                saved = await environment.applyDeviceChanges(desired: desired, bundleRoot: root, live: true)
            } else {
                saved = environment.stageDevices(desired, bundleRoot: root, newDisks: newDisks)
            }
            guard saved else { return }
            newDisks = [:]
        }
        close()
    }

    private func changeLiveMedia(_ operation: @escaping @MainActor () async -> Void) {
        guard !isChangingLiveMedia else { return }
        isChangingLiveMedia = true
        Task { @MainActor in
            defer { isChangingLiveMedia = false }
            await operation()
        }
    }

    private func macAddressBinding(_ id: UUID) -> Binding<String> {
        Binding {
            desired.adapters.first(where: { $0.id == id })?.macAddress ?? ""
        } set: { value in
            guard let index = desired.adapters.firstIndex(where: { $0.id == id }) else { return }
            desired.adapters[index].macAddress = value.isEmpty ? nil : value
        }
    }

    private func validMAC(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return true }
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 6 && parts.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isHexDigit) }
    }

    private func addNetworkAdapter() {
        guard !isAddingAdapter else { return }
        desired.adapters.append(NetworkAdapter())
    }

    private func updateAdapter(_ id: UUID, mode: AttachmentMode, networkID: UUID? = nil) {
        guard let index = desired.adapters.firstIndex(where: { $0.id == id }) else { return }
        desired.adapters[index].mode = mode
        desired.adapters[index].networkID = networkID
    }

    private func networkLabel(_ adapter: NetworkAdapter) -> String {
        if let id = adapter.networkID, let network = environment.networks.first(where: { $0.id == id }) {
            return network.name
        }
        return adapter.mode == .none ? "Disconnected" : adapter.mode.rawValue.uppercased()
    }

    private func chooseLiveISO() {
        let panel = NSOpenPanel()
        panel.title = "Connect ISO"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        changeLiveMedia {
            for url in urls { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: true) }
        }
    }

    private func isoName(for id: UUID) -> String {
        environment.isos.first(where: { $0.id == id })?.name ?? id.uuidString
    }

    private func isBootISO(_ id: UUID) -> Bool {
        if case .iso(let bootID) = desired.boot.source { return id == bootID }
        return false
    }

    private func attachISO(_ id: UUID) {
        guard !isBootISO(id), !(desired.additionalISOs ?? []).contains(id) else { return }
        desired.additionalISOs = (desired.additionalISOs ?? []) + [id]
    }

    private func chooseISO() {
        let panel = NSOpenPanel()
        panel.title = "Attach ISO Images"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK else { return }
        if isRunning {
            let urls = panel.urls
            changeLiveMedia {
                for url in urls { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: true) }
            }
            return
        }
        do {
            for url in panel.urls { attachISO(try environment.addISO(at: url).id) }
        } catch { environment.deviceMessage = error.localizedDescription }
    }

    private func chooseShare() {
        let panel = NSOpenPanel()
        panel.title = "Add Shared Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        desired.shares.append(DirectoryShare(name: url.lastPathComponent, path: url.path, readOnly: false))
    }

    private func chooseDriverISO() {
        let panel = NSOpenPanel()
        panel.title = "Add VirtIO Driver ISO"
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try environment.registerDriverISO(at: url)
        } catch {
            environment.deviceMessage = error.localizedDescription
        }
    }

    private func chooseUSBDisk() {
        let panel = NSOpenPanel()
        panel.title = "Attach USB Mass Storage Image"
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        changeLiveMedia { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: readOnlyUSB) }
    }
}

/// Compact visual indicator of when a change takes effect.
private struct TimingPill: View {
    let decision: DeviceChangeDecision

    private var title: String {
        switch decision {
        case .liveUpdate: "Now"
        case .restartRequired: "Next Boot"
        case .unavailable: "Unavailable"
        }
    }

    private var symbol: String {
        switch decision {
        case .liveUpdate: "bolt.fill"
        case .restartRequired: "arrow.clockwise"
        case .unavailable: "xmark.circle"
        }
    }

    private var tint: Color {
        switch decision {
        case .liveUpdate: .green
        case .restartRequired: .orange
        case .unavailable: .red
        }
    }

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12))
            .clipShape(Capsule())
            .accessibilityElement(children: .combine)
    }
}
