import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain
import Persistence
import Storage
import AppleBackend
import Application
import Installation
import Networking

/// Native creation wizard (plan §3 VM-01, VM-02; §15 wizard; §12 installation
/// workflows). Steps are keyboard-navigable and every control has an
/// accessibility label; validation issues bind to stable field keys.
struct CreationWizardView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .guest
    @State private var guestKind: GuestKind = .linux
    @State private var guestLabel = "Ubuntu 24.04 LTS (ARM64)"
    @State private var name = ""
    @State private var notes = ""
    @State private var bootMode: BootMode = .iso
    @State private var selectedISOID: UUID?
    @State private var restoreImagePath = ""
    @State private var restoreInfo: RestoreImageInfo?
    @State private var cpuCount = 2
    @State private var memoryGB = 4
    @State private var diskSizeGB = 32
    @State private var diskCount = 1
    @State private var networkMode: AttachmentMode = .nat
    @State private var networkID: UUID?
    @State private var nicSelection: NICSelectionPolicy = .automatic
    @State private var nicModel: NICModel = .virtio
    @State private var attachDriverMedia = true
    @State private var shares: [DirectoryShare] = []
    @State private var issues: [ValidationIssue] = []
    @State private var isValidating = false
    @State private var isCreating = false
    @State private var creationProgress = 0.0
    @State private var errorMessage: String?
    @State private var createdName: String?
    @State private var createdVMID: UUID?
    @State private var stepErrors: [String] = []

    private let cancelFlag = CancellationFlag()

    enum Step: String, CaseIterable, Identifiable {
        case guest = "Guest & Name"
        case boot = "Boot Media"
        case hardware = "CPU & Memory"
        case storage = "Disk & Network"
        case review = "Review"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .guest: "person.2"
            case .boot: "opticaldisc"
            case .hardware: "cpu"
            case .storage: "internaldrive"
            case .review: "checklist"
            }
        }

        var helpText: String {
            switch self {
            case .guest: "Choose the guest system and give this virtual machine a name."
            case .boot: "Select compatible installation media for the chosen guest."
            case .hardware: "Allocate virtual CPUs and memory from host resources."
            case .storage: "Configure disks, networking and optional shared folders."
            case .review: "Review your choices and fix any validation issues before creating."
            }
        }
    }

    enum BootMode: String, CaseIterable, Identifiable {
        case iso = "Linux ARM64 ISO"
        case disk = "Boot from existing disk"
        case none = "Empty VM (no media)"
        case restoreImage = "macOS restore image (IPSW)"

        var id: String { rawValue }
    }

    private var selectedISO: ISOCatalogRecord? {
        environment.isos.first { $0.id == selectedISOID } ?? environment.isos.first
    }

    private var request: CreationRequest {
        let bootSource: BootSource
        var isoURL: URL?
        var restoreURL: URL?
        switch bootMode {
        case .iso:
            let id = selectedISO?.id ?? UUID()
            bootSource = .iso(id)
            isoURL = selectedISO.map { URL(fileURLWithPath: $0.path) }
        case .disk:
            bootSource = .disk
        case .none:
            bootSource = .none
        case .restoreImage:
            bootSource = .restoreImage(restoreImagePath)
            restoreURL = URL(fileURLWithPath: restoreImagePath)
        }
        let profile = GuestProfile(kind: guestKind, label: guestLabel)
        let adapter = NetworkAdapter(
            mode: networkMode,
            networkID: networkID,
            model: guestKind == .windows ? (nicSelection == .automatic ? windowsProfile.nicModel : nicModel) : nil,
            selectionPolicy: guestKind == .windows ? nicSelection : nil
        )
        return CreationRequest(
            name: name,
            notes: notes,
            guest: profile,
            cpuCount: cpuCount,
            memoryBytes: UInt64(memoryGB) * 1024 * 1024 * 1024,
            bootSource: bootSource,
            isoURL: isoURL,
            restoreImageURL: restoreURL,
            diskSizeBytes: UInt64(diskSizeGB) * 1024 * 1024 * 1024,
            diskCount: diskCount,
            adapters: [adapter],
            shares: shares,
            libraryRoot: environment.libraryRoot,
            attachDriverMedia: attachDriverMedia
        )
    }

    private var windowsProfile: HardwareProfile {
        environment.hardwareCompatibility.profile(
            for: GuestProfile(kind: guestKind, label: guestLabel)
        )
    }

    private var windowsDriverReadiness: DriverReadiness? {
        guard guestKind == .windows, let manager = environment.driverManager else { return nil }
        return manager.readiness(
            for: draftDefinitionForAttachments(),
            architecture: .arm64
        )
    }

    var body: some View {
        Group {
            if let createdVMID, let createdName {
                EmptyState(
                    title: "Virtual Machine Created",
                    message: "\(createdName) is ready in your library.",
                    systemImage: "checkmark.circle.fill",
                    primaryTitle: "Open Virtual Machine",
                    primaryAction: {
                        environment.openWorkspace(vmID: createdVMID)
                        dismiss()
                    },
                    secondaryTitle: "Back to Library",
                    secondaryAction: { dismiss() }
                )
                .frame(width: 760, height: 560)
            } else {
                HSplitView {
                    List(Step.allCases, id: \.self, selection: $step) { item in
                        Label(item.rawValue, systemImage: item.symbol)
                            .tag(item)
                            .accessibilityLabel(item.rawValue)
                    }
                    .frame(minWidth: 190, idealWidth: 210)
                    .navigationTitle("New Virtual Machine")

                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s4) {
                            Text(step.rawValue).font(.title2).fontWeight(.semibold)
                            Text(step.helpText).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, DesignTokens.sheetPadding)
                        .padding(.top, DesignTokens.sheetPadding)

                        if !stepErrors.isEmpty {
                            ForEach(stepErrors, id: \.self) { message in
                                InlineFeedback(level: .error, message: message)
                                    .padding(.horizontal, DesignTokens.sheetPadding)
                                    .padding(.top, DesignTokens.Spacing.s8)
                            }
                        }
                        if let errorMessage {
                            InlineFeedback(level: .error, message: errorMessage)
                                .padding(.horizontal, DesignTokens.sheetPadding)
                                .padding(.top, DesignTokens.Spacing.s8)
                        }

                        Form {
                            switch step {
                            case .guest: guestStep
                            case .boot: bootStep
                            case .hardware: hardwareStep
                            case .storage: storageStep
                            case .review: reviewStep
                            }
                        }
                        .formStyle(.grouped)

                        Divider()
                        WizardFooter(
                            onCancel: { dismiss() },
                            onBack: step == .guest ? nil : {
                                stepErrors = []
                                if let index = Step.allCases.firstIndex(of: step), index > 0 {
                                    step = Step.allCases[index - 1]
                                }
                            },
                            primaryTitle: step == .review ? "Create Virtual Machine" : "Continue",
                            primaryEnabled: step == .review
                                ? !issues.contains { $0.severity == .error }
                                : stepErrors.isEmpty,
                            isBusy: isCreating,
                            progress: isCreating ? creationProgress : nil,
                            onPrimary: advance
                        )
                    }
                    .frame(minWidth: 460)
                }
                .frame(width: 800, height: 580)
            }
        }
        .task(id: environment.selectedPreset?.id) {
            guard let preset = environment.selectedPreset else { return }
            guestKind = preset.guest.kind
            guestLabel = preset.guest.label
            name = preset.name
            notes = preset.notes
            cpuCount = preset.cpuCount
            memoryGB = Int(preset.memoryBytes / (1024 * 1024 * 1024))
            diskSizeGB = Int(preset.diskSizeBytes / (1024 * 1024 * 1024))
            bootMode = preset.guest.kind == .macos ? .restoreImage : .iso
        }
        .task(id: step) {
            stepErrors = validateCurrentStep()
            if step == .review { await runValidation() }
        }
        .onChange(of: selectedISOID) { if step == .review { Task { await runValidation() } } }
    }

    // MARK: - Steps

    @ViewBuilder
    private var guestStep: some View {
        Section("Guest Profile") {
            Picker("Guest system", selection: $guestKind) {
                Text("Linux").tag(GuestKind.linux)
                Text("macOS").tag(GuestKind.macos)
                Text("Windows (experimental)").tag(GuestKind.windows)
                Text("Other").tag(GuestKind.other)
            }
            .accessibilityLabel("Guest system")
            .onChange(of: guestKind) { _, kind in updatePreset(for: kind) }

            Picker("Profile", selection: $guestLabel) {
                ForEach(presets(for: guestKind), id: \.self) { Text($0) }
            }
            .accessibilityLabel("Guest profile")

            Text("Only ARM64 guests are supported on Apple Silicon hosts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if guestKind == .windows {
            Section("Windows Compatibility") {
                Label("Compatibilidad automática", systemImage: "sparkles.circle")
                    .font(.subheadline.weight(.medium))
                Text(windowsProfile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Preparar medio de controladores automáticamente", isOn: $attachDriverMedia)
                    .accessibilityLabel("Prepare driver media automatically")
                if let readiness = windowsDriverReadiness {
                    if readiness.isReady, let id = readiness.preferredISOID,
                       let record = environment.driverRecords.first(where: { $0.id == id }) {
                        Label("Medio ARM64 disponible sin conexión: \(record.name)\(record.version.map { " (\($0))" } ?? "")",
                              systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Label("Sin medio ARM64 local: añada una ISO VirtIO-Win para NetKVM.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Button("Añadir ISO de controladores…") { chooseDriverISO() }
                    .accessibilityLabel("Add VirtIO driver ISO from disk")
            }
        }

        Section("Identity") {
            TextField("Virtual machine name", text: $name)
                .accessibilityLabel("Virtual machine name")
            TextField("Notes (optional)", text: $notes, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityLabel("Notes")
        }
    }

    @ViewBuilder
    private var bootStep: some View {
        Section("Boot Source") {
            Picker("Installation method", selection: $bootMode) {
                ForEach(BootMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .accessibilityLabel("Installation method")
            .onChange(of: bootMode) { _, mode in
                if mode == .restoreImage, guestKind != .macos {
                    guestKind = .macos
                    updatePreset(for: .macos)
                }
            }
        }

        switch bootMode {
        case .iso:
            Section("Installation ISO") {
                if environment.isos.isEmpty {
                    Text("No ISO images in the library yet. Add an ARM64 installation ISO to continue.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("ISO image", selection: Binding(
                        get: { selectedISO?.id ?? UUID() },
                        set: { selectedISOID = $0 }
                    )) {
                        ForEach(environment.isos) { iso in
                            Text("\(iso.name) (\(iso.sizeBytes / (1024 * 1024)) MB)").tag(iso.id)
                        }
                    }
                    .accessibilityLabel("ISO image")
                }
                Button("Add ISO Image…") { chooseISO() }
                    .accessibilityLabel("Add ISO image from disk")
                Text("ISOs stay where you placed them; the VM bundle references them by catalog ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .restoreImage:
            Section("macOS Restore Image") {
                HStack {
                    TextField("Local IPSW path", text: $restoreImagePath)
                        .accessibilityLabel("Local IPSW path")
                    Button("Browse…") { chooseRestoreImage() }
                }
                if let restoreInfo {
                    Label(
                        "\(restoreInfo.operatingSystemVersion) (\(restoreInfo.buildVersion)) · min \(restoreInfo.minimumCPUCount ?? 2) CPUs, \(restoreInfo.minimumMemoryBytes.map { "\($0 / (1024 * 1024)) MB" } ?? "2 GB")",
                        systemImage: "checkmark.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.green)
                }
                Text("The restore image must be supported by this host. Apple's macOS licensing terms apply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .task(id: restoreImagePath) {
                guard !restoreImagePath.isEmpty, FileManager.default.fileExists(atPath: restoreImagePath) else {
                    restoreInfo = nil
                    return
                }
                restoreInfo = try? await environment.installation.inspectRestoreImage(
                    at: URL(fileURLWithPath: restoreImagePath)
                )
            }
        case .disk, .none:
            Section("Media") {
                Text(bootMode == .disk
                     ? "The VM will boot from its first attached disk."
                     : "An empty VM is created with EFI variables and a blank disk; attach media later.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var hardwareStep: some View {
        Section("Compute") {
            Stepper(value: $cpuCount, in: 1...min(16, ProcessInfo.processInfo.activeProcessorCount)) {
                HStack {
                    Text("Virtual CPUs")
                    Spacer()
                    Text("\(cpuCount)").monospacedDigit()
                }
            }
            .accessibilityLabel("Virtual CPUs")

            Picker("Memory", selection: $memoryGB) {
                ForEach([2, 4, 6, 8, 12, 16, 24, 32], id: \.self) { Text("\($0) GB").tag($0) }
            }
            .accessibilityLabel("Memory in gigabytes")
        }
    }

    @ViewBuilder
    private var storageStep: some View {
        Section("Disk") {
            Picker("Disk size", selection: $diskSizeGB) {
                ForEach([8, 16, 32, 64, 128, 256], id: \.self) { Text("\($0) GB").tag($0) }
            }
            .accessibilityLabel("Disk size in gigabytes")

            Stepper(value: $diskCount, in: 1...4) {
                HStack {
                    Text("Disk count")
                    Spacer()
                    Text("\(diskCount)").monospacedDigit()
                }
            }
            .accessibilityLabel("Disk count")
            Text("Disks are created as sparse RAW images inside the VM bundle.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Network") {
            Picker("Adapter mode", selection: $networkMode) {
                Text("NAT (shared with host)").tag(AttachmentMode.nat)
                Text("Disconnected").tag(AttachmentMode.none)
                if guestKind != .windows && !bridgedNetworks.isEmpty { Text("Bridged").tag(AttachmentMode.bridged) }
                if guestKind != .windows && !logicalNetworks.isEmpty { Text("Custom vmnet").tag(AttachmentMode.vmnet) }
            }
            .accessibilityLabel("Network adapter mode")
            if guestKind == .windows {
                Picker("Hardware de red", selection: $nicSelection) {
                    Text("Compatibilidad automática").tag(NICSelectionPolicy.automatic)
                    Text("Modelo avanzado").tag(NICSelectionPolicy.manual)
                }
                .accessibilityLabel("Network hardware selection policy")
                if nicSelection == .manual {
                    Picker("Modelo de NIC", selection: $nicModel) {
                        ForEach(NICModel.allCases) { Text($0.displayName).tag($0) }
                    }
                    .accessibilityLabel("Network adapter hardware model")
                } else {
                    LabeledContent("Modelo previsto", value: windowsProfile.nicModel.displayName)
                }
                let selectedModel = nicSelection == .automatic ? windowsProfile.nicModel : nicModel
                Text(selectedModel.windowsARM64Status == .requiresDriver
                     ? "Requiere NetKVM ARM64 durante la instalación de Windows; la ISO se montará automáticamente si está disponible."
                     : "Modelo emulado experimental: su compatibilidad nativa con Windows ARM64 aún no está validada.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if networkMode == .bridged {
                Picker("Bridged interface", selection: $networkID) {
                    ForEach(bridgedNetworks) { Text($0.name).tag(Optional($0.id)) }
                }
                .accessibilityLabel("Bridged interface")
            } else if networkMode == .vmnet {
                Picker("Logical network", selection: $networkID) {
                    ForEach(logicalNetworks) { Text("\($0.name) (\($0.subnetCIDR ?? $0.mode))").tag(Optional($0.id)) }
                }
                .accessibilityLabel("Logical network")
            }
            Text("Custom vmnet networks are created in the Networks section and must be owned by this process.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: networkMode) { _, mode in
            networkID = (mode == .bridged ? bridgedNetworks : logicalNetworks).first?.id
        }

        Section("Shared Folders") {
            ForEach(shares) { share in
                HStack {
                    Image(systemName: "folder")
                    VStack(alignment: .leading) {
                        Text(share.name)
                        Text(share.path).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { shares.removeAll { $0.id == share.id } }
                }
            }
            Button("Add Folder…") { chooseShare() }
        }
    }

    @ViewBuilder
    private var reviewStep: some View {
        Section("Summary") {
            LabeledContent("Name", value: name.isEmpty ? "(unnamed)" : name)
            LabeledContent("Guest", value: guestLabel)
            LabeledContent("Boot", value: bootSummary)
            LabeledContent("CPU / Memory", value: "\(cpuCount) vCPU · \(memoryGB) GB")
            LabeledContent("Disk", value: "\(diskCount) × \(diskSizeGB) GB (RAW)")
            LabeledContent("Network", value: networkMode == .nat ? "NAT" : "Disconnected")
            if guestKind == .windows {
                LabeledContent("NIC", value: (nicSelection == .automatic ? windowsProfile.nicModel : nicModel).displayName)
                LabeledContent("Driver ISO", value: attachDriverMedia ? "Preparar automáticamente si está disponible" : "Sin montaje automático")
            }
            LabeledContent("Library", value: environment.libraryRoot.path)
        }

        Section("Validation") {
            if isValidating {
                ProgressView("Checking configuration…")
            } else if issues.filter({ $0.severity == .error }).isEmpty {
                Label("Configuration is ready to create.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                ForEach(issues) { issue in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: issue.severity == .error
                              ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.message)
                            Text(issue.field)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if issue.severity == .error, let target = step(for: issue.field) {
                                Button("Go to \(target.rawValue)") { step = target }
                                    .buttonStyle(.borderless)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }

        Section("Backend Capabilities") {
            ForEach(environment.capabilityReports.filter { $0.level != .supported }) { report in
                Label {
                    VStack(alignment: .leading) {
                        Text(report.id)
                        Text(report.reason ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: report.level == .conditional
                          ? "questionmark.circle" : "xmark.circle")
                }
                .foregroundStyle(report.level == .conditional ? .orange : .secondary)
            }
        }
    }

    // MARK: - Actions

    private func validateCurrentStep() -> [String] {
        var errors: [String] = []
        switch step {
        case .guest:
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("Enter a name for the virtual machine.")
            }
        case .boot:
            switch bootMode {
            case .iso:
                if selectedISO == nil { errors.append("Select an ARM64 installation ISO or add one to the library.") }
            case .restoreImage:
                if restoreImagePath.isEmpty || !FileManager.default.fileExists(atPath: restoreImagePath) {
                    errors.append("Choose a local macOS restore image (IPSW).")
                }
            case .disk, .none:
                break
            }
        case .hardware:
            if cpuCount < 1 { errors.append("Allocate at least one virtual CPU.") }
            if memoryGB < 2 { errors.append("Allocate at least 2 GB of memory.") }
        case .storage:
            if diskSizeGB < 8 { errors.append("The boot disk must be at least 8 GB.") }
            if diskCount < 1 { errors.append("At least one disk is required.") }
        case .review:
            break
        }
        return errors
    }

    private func step(for field: String) -> Step? {
        if field == "name" || field == "guest" { return .guest }
        if field.hasPrefix("boot") || field.contains("iso") || field.contains("restoreImage") { return .boot }
        if field == "cpuCount" || field == "memoryBytes" { return .hardware }
        if field.hasPrefix("disk") || field.hasPrefix("adapters") || field == "shares" { return .storage }
        return nil
    }

    private func advance() {
        let errors = validateCurrentStep()
        stepErrors = errors
        guard errors.isEmpty else { return }
        if step == .review {
            Task { await create() }
            return
        }
        if let index = Step.allCases.firstIndex(of: step),
           let next = Step.allCases.dropFirst(index + 1).first {
            step = next
        }
    }

    private var bridgedNetworks: [NetworkCatalogRecord] {
        environment.networks.filter { $0.mode == NetworkMode.bridged.rawValue }
    }

    private var logicalNetworks: [NetworkCatalogRecord] {
        environment.networks.filter { $0.mode == NetworkMode.hostOnly.rawValue || $0.mode == NetworkMode.shared.rawValue }
    }

    private var bootSummary: String {
        switch bootMode {
        case .iso: selectedISO?.name ?? "No ISO selected"
        case .disk: "Installed disk"
        case .none: "Empty (EFI only)"
        case .restoreImage: restoreImagePath.isEmpty ? "No restore image" : URL(fileURLWithPath: restoreImagePath).lastPathComponent
        }
    }

    private func draftDefinitionForAttachments() -> VMDefinition {
        VMDefinition(
            name: name,
            guest: GuestProfile(kind: guestKind, label: guestLabel),
            cpuCount: cpuCount,
            memoryBytes: UInt64(memoryGB) * 1024 * 1024 * 1024,
            disks: [DiskAttachment(diskID: UUID(), controller: guestKind == .windows ? .nvme : .virtioBlock)],
            adapters: [NetworkAdapter(
                mode: networkMode,
                networkID: networkID,
                model: guestKind == .windows ? (nicSelection == .automatic ? windowsProfile.nicModel : nicModel) : nil,
                selectionPolicy: guestKind == .windows ? nicSelection : nil
            )]
        )
    }

    private func presets(for kind: GuestKind) -> [String] {
        switch kind {
        case .linux: [
            "Ubuntu 24.04 LTS (ARM64)",
            "Fedora 41 (ARM64)",
            "Debian 12 (ARM64)",
            "Rocky Linux 10 (ARM64)",
            "Other Linux (ARM64)"
        ]
        case .macos: ["macOS 26", "macOS 15", "Other macOS"]
        case .windows: ["Windows 11 ARM64 (Experimental)"]
        case .other: ["Other ARM64 OS"]
        }
    }

    private func updatePreset(for kind: GuestKind) {
        guestLabel = presets(for: kind).first ?? "ARM64 Guest"
        if kind != .macos && bootMode == .restoreImage { bootMode = .iso }
        if kind == .windows {
            nicSelection = .automatic
            nicModel = .virtio
        }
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
            errorMessage = error.localizedDescription
        }
    }

    private func runValidation() async {
        guard let coordinator = environment.creationCoordinator else {
            issues = [ValidationIssue(field: "catalog", message: environment.setupError ?? "Catalog unavailable.")]
            return
        }
        isValidating = true
        let attachments = environment.networkAttachments(for: draftDefinitionForAttachments())
        issues = await coordinator.validate(request: request, networkAttachments: attachments ?? BackendAttachmentSet())
        isValidating = false
    }

    private func create() async {
        guard let coordinator = environment.creationCoordinator, !isCreating else { return }
        isCreating = true
        errorMessage = nil
        creationProgress = 0
        cancelFlag.reset()
        do {
            let attachments = environment.networkAttachments(for: draftDefinitionForAttachments())
            let created = try await coordinator.create(
                request,
                progress: { value in Task { @MainActor in creationProgress = value } },
                isCancelled: { cancelFlag.isCancelled },
                networkAttachments: attachments ?? BackendAttachmentSet()
            )
            try environment.refresh()
            createdName = created.definition.name
            createdVMID = created.definition.id
        } catch {
            errorMessage = String(describing: error)
        }
        isCreating = false
    }

    private func chooseISO() {
        let panel = NSOpenPanel()
        panel.title = "Add Installation ISO"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let record = try environment.addISO(at: url)
            selectedISOID = record.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func chooseRestoreImage() {
        let panel = NSOpenPanel()
        panel.title = "Choose macOS Restore Image"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "ipsw") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restoreImagePath = url.path
    }

    private func chooseShare() {
        let panel = NSOpenPanel()
        panel.title = "Share a Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.lastPathComponent
        shares.append(DirectoryShare(name: name, path: url.path, readOnly: false))
    }
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func reset() {
        lock.lock(); cancelled = false; lock.unlock()
    }
}
