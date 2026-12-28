import SwiftUI
import AppKit
import Domain
import Persistence
import Devices
import Domain
import Application

/// Device change preview and live/staged application (plan §12 runtime change
/// contract; §18 Phase 8).
struct DeviceManagerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let record: CatalogVMRecord

    @State private var desired: VMDefinition
    @State private var readOnlyUSB = true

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
        return environment.devicePlanner.plan(desired: desired, current: current)
    }

    private var allLive: Bool {
        !changes.isEmpty && changes.allSatisfy { $0.decision == .liveUpdate }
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

                Section("USB Mass Storage (Runtime)") {
                    Toggle("Attach new USB disks read-only", isOn: $readOnlyUSB)
                    Button("Attach USB Disk…") { chooseUSBDisk() }
                    ForEach(environment.attachedUSBDevices, id: \.self) { uuid in
                        HStack {
                            Text("USB \(uuid.uuidString.prefix(8))")
                            Spacer()
                            Button("Detach") {
                                Task { await environment.detachUSB(vmID: record.id, uuid: uuid) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Text("USB mass storage is not a hot-added Virtio disk or optical drive. Eject it inside the guest before detaching.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("Apply Live") {
                    Task {
                        await environment.applyDeviceChanges(
                            desired: desired,
                            bundleRoot: environment.bundleRoot(for: record),
                            live: true
                        )
                    }
                }
                .disabled(!allLive)

                Button("Stage for Next Boot") {
                    Task {
                        await environment.applyDeviceChanges(
                            desired: desired,
                            bundleRoot: environment.bundleRoot(for: record),
                            live: false
                        )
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
