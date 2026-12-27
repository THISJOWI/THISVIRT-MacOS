import SwiftUI
import AppKit
import Persistence

/// Disk inventory, independent copy, offline growth and bundle import/export
/// (plan §15 Storage; §18 Phase 6).
struct StorageView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedDiskID: UUID?
    @State private var growTargetGB = 64

    var body: some View {
        VStack(alignment: .leading) {
            if let message = environment.storageMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .padding(.horizontal)
            }
            HSplitView {
                List(environment.disks, selection: $selectedDiskID) { disk in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(disk.path).lineLimit(1).font(.subheadline)
                        HStack {
                            Text(disk.format.uppercased())
                            Text("\(disk.sizeBytes / (1024 * 1024 * 1024)) GB")
                            if let owner = disk.ownerVMID {
                                Text("owned by \(owner.uuidString.prefix(8))")
                            } else {
                                Text("unowned")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .frame(minWidth: 320)

                VStack(alignment: .leading, spacing: 16) {
                    Text("Disk Operations").font(.headline)
                    if let disk = selected {
                        LabeledContent("Path", value: disk.path)
                        LabeledContent("Format", value: disk.format.uppercased())
                        LabeledContent("Logical size", value: "\(disk.sizeBytes / (1024 * 1024)) MB")
                        HStack {
                            Button("Copy Disk…") { chooseCopyDestination(disk) }
                            Stepper("Grow to \(growTargetGB) GB", value: $growTargetGB, in: 1...4096, step: 8)
                            Button("Grow Offline") {
                                Task {
                                    await environment.growDisk(
                                        diskID: disk.id,
                                        toBytes: UInt64(growTargetGB) * 1024 * 1024 * 1024
                                    )
                                }
                            }
                            .disabled(growTargetGB * 1024 * 1024 * 1024 <= disk.sizeBytes)
                        }
                        Text("Growing a disk does not resize guest partitions; use your guest's partition tools afterwards.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Select a disk to copy or grow it.")
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Bundle Portability").font(.headline)
                    HStack {
                        Button("Import Bundle…") { chooseImport() }
                        Text("Exports keep referenced ISOs outside the bundle and record them in references.json.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(20)
                .frame(minWidth: 380)
            }
        }
        .navigationTitle("Storage")
    }

    private var selected: DiskCatalogRecord? {
        environment.disks.first { $0.id == selectedDiskID }
    }

    private func chooseCopyDestination(_ disk: DiskCatalogRecord) {
        let panel = NSSavePanel()
        panel.title = "Copy Disk Image"
        panel.nameFieldStringValue = "\(disk.id.uuidString.prefix(8))-copy.raw"
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await environment.copyDisk(diskID: disk.id, to: url)
        }
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.title = "Import VM Bundle"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        environment.importVM(from: url)
    }
}
