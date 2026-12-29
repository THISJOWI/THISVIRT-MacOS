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

    @State private var desired: VMDefinition
    @State private var readOnlyUSB = true
    @State private var newDisks: [UUID: UInt64] = [:]
    @State private var diskSizeGB = 64

    init(record: CatalogVMRecord) {
        self.record = record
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
            liveNetworkUpdate: true
        )
        return environment.devicePlanner.plan(desired: desired, current: current, capabilities: capabilities)
    }

    private var allLive: Bool {
        !changes.isEmpty && changes.allSatisfy { $0.decision == .liveUpdate }
            && Set(changes.map(\.category)).count == 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Devices — \(record.name)").font(.title2).fontWeight(.semibold)

            if let message = environment.deviceMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            List {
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
                            Label(environment.isos.first { $0.id == id }?.name ?? id.uuidString, systemImage: "opticaldisc")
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
                    Menu("Hot-plug ISO") {
                        ForEach(environment.isos) { iso in
                            Button(iso.name) {
                                Task { await environment.attachUSB(vmID: record.id, diskURL: URL(fileURLWithPath: iso.path), readOnly: true) }
                            }
                        }
                    }
                    .disabled(environment.lifecycleStore.snapshots[record.id]?.state != .running)
                    Button("Hot-plug ISO File…") { chooseLiveISO() }
                        .disabled(environment.lifecycleStore.snapshots[record.id]?.state != .running)
                    Text("Live media appears as USB storage on Apple and as an optical drive on QEMU. Eject it in the guest before detaching.")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
                Section("Network Adapters") {
                    ForEach($desired.adapters) { $adapter in
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Adapter \(adapter.id.uuidString.prefix(8))")
                                Spacer()
                                Button("Remove") {
                                    desired.adapters.removeAll { $0.id == adapter.id }
                                }.buttonStyle(.borderless)
                            }
                            Menu(networkLabel(adapter.wrappedValue)) {
                                Button("NAT") { adapter.mode.wrappedValue = .nat; adapter.networkID.wrappedValue = nil }
                                Button("Disconnected") { adapter.mode.wrappedValue = .none; adapter.networkID.wrappedValue = nil }
                                if record.guestKind != .windows {
                                    ForEach(environment.networks.filter { ["bridged", "hostOnly", "shared"].contains($0.mode) }) { network in
                                        Button(network.name) {
                                            adapter.mode.wrappedValue = network.mode == "bridged" ? .bridged : .vmnet
                                            adapter.networkID.wrappedValue = network.id
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Button("Add Network Adapter") { desired.adapters.append(NetworkAdapter()) }
                    Text("Reconnect existing adapters live. Adding or removing adapters requires a restart.")
                        .font(.caption).foregroundStyle(.secondary)
                }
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

                Section("Live Media") {
                    Toggle("Attach new USB disks read-only", isOn: $readOnlyUSB)
                    Button("Attach USB Disk…") { chooseUSBDisk() }
                    ForEach(environment.attachedUSBDevices, id: \.self) { uuid in
                        HStack {
                            Text("Media \(uuid.uuidString.prefix(8))")
                            Spacer()
                            Button("Detach") {
                                Task { await environment.detachUSB(vmID: record.id, uuid: uuid) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Text("Eject live media inside the guest before detaching. Live attachments are temporary.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("Apply Live") {
                    Task {
                        if await environment.applyDeviceChanges(
                            desired: desired,
                            bundleRoot: environment.bundleRoot(for: record),
                            live: true
                        ), let loaded = environment.definition(for: record) { desired = loaded }
                    }
                }
                .disabled(!allLive)

                Button("Stage for Next Boot") {
                    Task {
                        if environment.stageDevices(desired, bundleRoot: environment.bundleRoot(for: record), newDisks: newDisks) {
                            if let loaded = environment.definition(for: record) { desired = loaded }
                            newDisks = [:]
                        }
                    }
                }
                .disabled(changes.isEmpty)

                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 640, height: 540)
        .task {
            if let loaded = environment.definition(for: record) { desired = loaded }
            await environment.refreshAttachedUSB(vmID: record.id)
        }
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
        Task {
            for url in urls { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: true) }
        }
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
        Task { await environment.attachUSB(vmID: record.id, diskURL: url, readOnly: readOnlyUSB) }
    }
}
