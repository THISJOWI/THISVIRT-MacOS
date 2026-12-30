import SwiftUI
import AppKit
import Persistence

/// Disk inventory with owner resolution, selectable full path, offline copy
/// and growth (plan §6.7, Fase 9). Import lives in the File menu; exports
/// remain available from VM library actions and checkpoints.
struct StorageView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedDiskID: UUID?
    @State private var growTargetGB = 64

    private var selected: DiskCatalogRecord? {
        environment.disks.first { $0.id == selectedDiskID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Storage").font(.largeTitle).fontWeight(.semibold)
                Text("\(environment.disks.count) disks")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let message = environment.storageMessage {
                InlineFeedback(level: .info, message: message)
            }
            if environment.disks.isEmpty {
                EmptyState(
                    title: "No Disks",
                    message: "Creating a virtual machine allocates its RAW disk images in the library.",
                    systemImage: "internaldrive",
                    primaryTitle: "New Virtual Machine…",
                    primaryAction: { environment.showCreationWizard = true }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    HSplitView {
                        diskTable
                            .frame(minWidth: 380, maxHeight: .infinity)
                        if selected != nil || geometry.size.width >= 760 {
                            diskInspector
                                .frame(minWidth: 300, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .navigationTitle("Storage")
    }

    private var diskTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.s8) {
                Text("File").frame(maxWidth: .infinity, alignment: .leading)
                Text("Format").frame(width: 72, alignment: .leading)
                Text("Size").frame(width: 72, alignment: .trailing)
                Text("Owner").frame(width: 160, alignment: .leading)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.rowPadding)
            .padding(.vertical, DesignTokens.Spacing.s8)
            Divider()
            List(environment.disks, selection: $selectedDiskID) { disk in
                HStack(spacing: DesignTokens.Spacing.s8) {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    Text(URL(fileURLWithPath: disk.path).lastPathComponent)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(disk.format.uppercased())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)
                    Text(DesignTokens.diskText(UInt64(disk.sizeBytes)))
                        .font(.subheadline)
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                    Text(ownerName(for: disk))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 160, alignment: .leading)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(URL(fileURLWithPath: disk.path).lastPathComponent), \(disk.format), \(DesignTokens.diskText(UInt64(disk.sizeBytes))), owner \(ownerName(for: disk))")
            }
            .listStyle(.inset)
        }
    }

    private var diskInspector: some View {
        Text("test")
    }

    private func ownerName(for disk: DiskCatalogRecord) -> String {
        guard let owner = disk.ownerVMID else { return "Independent" }
        return environment.vms.first { $0.id == owner }?.name ?? owner.uuidString.prefix(8).description
    }

    private func chooseCopyDestination(_ disk: DiskCatalogRecord) {
        let panel = NSSavePanel()
        panel.title = "Copy Disk Image"
        panel.nameFieldStringValue = "\(disk.id.uuidString.prefix(8))-copy.raw"
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await environment.copyDisk(diskID: disk.id, to: url) }
    }
}
