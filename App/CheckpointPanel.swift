import SwiftUI
import Domain
import Persistence
import Application

/// Saved-session checkpoints with disk-generation validation and offline copies
/// (plan §13, §15; §18 Phase 9).
struct CheckpointPanel: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord
    let state: RuntimeState

    private var bundleRoot: URL { environment.bundleRoot(for: record) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Checkpoints").font(.headline)
                Spacer()
                Button("Save Session") {
                    Task { await environment.saveCheckpoint(vmID: record.id, bundleRoot: bundleRoot) }
                }
                .disabled(state != .paused)
                Button("Offline Copy…") { chooseOfflineCopy() }
            }

            if let message = environment.checkpointMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if environment.checkpoints.isEmpty {
                Text("Save a paused session to create a checkpoint bound to this VM's configuration revision and disk generation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(environment.checkpoints) { manifest in
                    let compatibility = environment.checkpointCompatibility[manifest.id] ?? .compatible
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(manifest.createdAt, style: .date)
                            Text("rev \(manifest.configurationRevision)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if compatibility == .compatible {
                                Label("Compatible", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Label("Incompatible", systemImage: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            Button("Restore") {
                                Task {
                                    await environment.restoreCheckpoint(
                                        manifest,
                                        bundleRoot: bundleRoot,
                                        vmID: record.id
                                    )
                                }
                            }
                            .disabled(compatibility != .compatible || state == .running)
                        }
                        if case .incompatible(let reasons) = compatibility {
                            ForEach(reasons, id: \.self) { reason in
                                Text(reason).font(.caption).foregroundStyle(.red)
                            }
                            Text("A cold boot discards this saved session. Restore is refused to protect guest disk consistency.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .task(id: record.id) { environment.refreshCheckpoints(for: record) }
    }

    private func chooseOfflineCopy() {
        let panel = NSOpenPanel()
        panel.title = "Export Offline Copy"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await environment.exportVM(
                vmID: record.id,
                to: url.appendingPathComponent("\(record.name)-offline.thisvirt")
            )
        }
    }
}
