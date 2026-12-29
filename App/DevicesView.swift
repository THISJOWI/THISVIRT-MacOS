import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain
import Persistence
import Devices
import Application

/// Device change preview and live/staged application (plan §12 runtime change
/// contract; §18 Phase 8).
struct DeviceManagerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let record: CatalogVMRecord
    var onClose: (() -> Void)?

    @State private var desired: VMDefinition
    @State private var readOnlyUSB = true
    @State private var newDisks: [UUID: UInt64] = [:]
    @State private var diskSizeGB = 64
    @State private var isSaving = false
    @State private var isAddingAdapter = false
    @State private var adapterMessage: String?
    @State private var isChangingLiveMedia = false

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

    private var current: VMDefinition? {
        environment.definition(for: record)
    }

    private var changes: [DeviceChange] {
        guard let current else { return [] }
        let capabilities = DeviceCapabilities(
            liveDirectoryShareUpdate: record.guestKind != .windows,
            liveNetworkUpdate: true,
            liveNetworkHotPlug: record.guestKind == .windows
        )
        return environment.devicePlanner.plan(desired: desired, current: current, capabilities: capabilities)
    }

    private var allLive: Bool {
        !changes.isEmpty && changes.allSatisfy { $0.decision == .liveUpdate }
            && Set(changes.map(\.category)).count == 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Virtual Machine Settings — \(record.name)").font(.title2).fontWeight(.semibold)

            if let message = environment.deviceMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            List {
                liveMediaSection
                Section("Disks") {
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
                    Text("Detaching a disk keeps its image on disk.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("ISO Images") {
                    ForEach(desired.additionalISOs ?? [], id: \.self) { id in
                        HStack {
                            Label {
                                Text(isoName(for: id))
                            } icon: {
                                Image(systemName: "opticaldisc")
                            }
                            Spacer()
                            Button("Detach") {
                                desired.additionalISOs?.removeAll { $0 == id }
                            }.buttonStyle(.borderless)
                        }
                    }
                    Menu("Attach Catalog ISO") {
                        ForEach(environment.isos) { iso in
                            Button(iso.name) { attachISO(iso.id) }
                                .disabled((desired.additionalISOs ?? []).contains(iso.id) || isBootISO(iso.id))
                        }
                    }
                    Button("Add ISO File…") { chooseISO() }
                    Text("Additional ISOs are read-only and attach at next boot.")
                        .font(.caption).foregroundStyle(.secondary)

                }
                windowsStorageSection
                networkAdaptersSection
                Section("Shared Folders") {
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
                }

                Section("Change Preview") {
                    if changes.contains(where: { $0.decision == .restartRequired }) {
                        Text("Done saves these changes. Restart the VM for them to take effect.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if changes.isEmpty {
                        Text("No pending device changes.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(changes) { change in
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(change.label)
                                    Spacer()
                                    Text(change.decision.rawValue)
                                        .font(.caption)
                                        .foregroundStyle(change.decision == .liveUpdate ? .green : .orange)
                                }
                                Text(change.reason).font(.caption).foregroundStyle(.secondary)
                                if let guestAction = change.guestAction {
                                    Text("Guest: \(guestAction)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }


            }

            HStack {
                Spacer()
                Button("Done") {
                    Task { await saveAndClose() }
                }
                .disabled(isSaving || isAddingAdapter || !desired.adapters.allSatisfy { validMAC($0.macAddress) })
            }
        }
        .padding(16)
        .frame(width: 640, height: 540)
        .task {
            if let loaded = environment.definition(for: record) { desired = loaded }
            await environment.refreshAttachedUSB(vmID: record.id)
        }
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
        if let onClose { onClose() } else { dismiss() }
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

    private var isRunning: Bool {
        environment.lifecycleStore.snapshots[record.id]?.state == .running
    }

    private var liveMediaSection: some View {
        Section("Live Devices") {
            if let devices = environment.attachedUSBDevices[record.id], !devices.isEmpty {
                ForEach(devices, id: \.self) { uuid in
                    HStack {
                        Label(environment.liveMediaNames[uuid] ?? "Media \(uuid.uuidString.prefix(8))",
                              systemImage: environment.liveMediaNames[uuid]?.lowercased().hasSuffix(".iso") == true
                                  ? "opticaldisc" : "externaldrive")
                        Spacer()
                        Button("Detach") {
                            changeLiveMedia { await environment.detachUSB(vmID: record.id, uuid: uuid) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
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
            Button("Connect ISO File…") { chooseLiveISO() }
            Toggle("Connect USB disks read-only", isOn: $readOnlyUSB)
            Button("Connect USB Disk…") { chooseUSBDisk() }
            Text("Live devices are temporary. Eject media in the guest before detaching.")
                .font(.caption).foregroundStyle(.secondary)
            if !isRunning {
                Text("Start the VM to connect live devices.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(!isRunning || isChangingLiveMedia)
    }

    private func changeLiveMedia(_ operation: @escaping @MainActor () async -> Void) {
        guard !isChangingLiveMedia else { return }
        isChangingLiveMedia = true
        Task { @MainActor in
            defer { isChangingLiveMedia = false }
            await operation()
        }
    }

    private var isWindowsRunning: Bool {
        record.guestKind == .windows && environment.lifecycleStore.snapshots[record.id]?.state == .running
    }

    private var networkAdaptersSection: some View {
        Section {
            Text("Connection selects the mode for each adapter. Use Add Adapter to create another.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(desired.adapters) { adapter in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Network Adapter", systemImage: "network")
                        Text(String(adapter.id.uuidString.prefix(8)))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") {
                            desired.adapters.removeAll { $0.id == adapter.id }
                        }.buttonStyle(.borderless)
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
                    TextField("MAC address (automatic if empty)", text: macAddressBinding(adapter.id))
                        .textFieldStyle(.roundedBorder)
                    if !validMAC(adapter.macAddress) {
                        Text("Use six hexadecimal pairs, for example 02:11:22:33:44:55.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 4)
            }
            if let adapterMessage {
                Text(adapterMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(isWindowsRunning
                 ? "New adapters connect immediately. Removing an adapter or changing its MAC requires a restart."
                 : "Changes are saved with Done. Some changes require a restart.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            HStack {
                Text("Network Adapters (\(desired.adapters.count))")
                Spacer()
                Button {
                    addNetworkAdapter()
                } label: {
                    Label(isAddingAdapter ? "Connecting…" : "Add Adapter", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .disabled(isAddingAdapter || isSaving)
            }
        }
        .disabled(isAddingAdapter || isSaving)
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
        let adapter = NetworkAdapter()
        guard isWindowsRunning, var candidate = current else {
            desired.adapters.append(adapter)
            return
        }
        // Apply only the new adapter to the running VM. Keep unrelated edits
        // in the form until the user presses Done.
        candidate.adapters.append(adapter)
        isAddingAdapter = true
        adapterMessage = nil
        Task { @MainActor in
            defer { isAddingAdapter = false }
            if await environment.applyDeviceChanges(desired: candidate, bundleRoot: environment.bundleRoot(for: record), live: true) {
                desired.adapters.append(adapter)
                if let loaded = environment.definition(for: record) { desired.revision = loaded.revision }
                adapterMessage = "Adapter connected to QEMU."
            } else {
                adapterMessage = environment.deviceMessage ?? "Could not connect the adapter."
            }
        }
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
        panel.title = "Hot-plug ISO"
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
        let record = environment.isos.first(where: { $0.id == id })
        return record?.name ?? id.uuidString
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

    private func chooseUSBDisk() {
        let panel = NSOpenPanel()
        panel.title = "Attach USB Mass Storage Image"
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        changeLiveMedia { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: readOnlyUSB) }
    }
}
