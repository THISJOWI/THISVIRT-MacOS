import SwiftUI
import Domain
import Persistence
import Application

/// Saved-session checkpoints with disk-generation validation, compatibility
/// reasons and explicit restore confirmation (plan §6.12, §13).
struct CheckpointPanel: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord
    let state: RuntimeState
    @State private var restoreTarget: CheckpointManifest?

    private var bundleRoot: URL { environment.bundleRoot(for: record) }

    var body: some View {
        DetailSection(title: "Checkpoints") {
            HStack(spacing: DesignTokens.Spacing.s8) {
                Button("Save Session") {
                    Task { await environment.saveCheckpoint(vmID: record.id, bundleRoot: bundleRoot) }
                }
                .disabled(state != .paused)
                .help("Pause the VM and ensure save/restore is supported by the backend before saving a session.")
                Button("Offline Copy…") { chooseOfflineCopy() }
                Spacer()
            }

            if let message = environment.checkpointMessage {
                InlineFeedback(level: .info, message: message)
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
                            Label(compatibility == .compatible ? "Compatible" : "Incompatible",
                                  systemImage: compatibility == .compatible ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(compatibility == .compatible ? .green : .red)
                            Button("Restore") { restoreTarget = manifest }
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
        .confirmationDialog(
            restoreTarget.map { "Restore session from \($0.createdAt.formatted())?" } ?? "",
            isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let restoreTarget {
                Button("Cancel", role: .cancel) { self.restoreTarget = nil }
                Button("Restore Session", role: .destructive) {
                    let root = bundleRoot
                    Task {
                        await environment.restoreCheckpoint(restoreTarget, bundleRoot: root, vmID: record.id)
                    }
                    self.restoreTarget = nil
                }
            }
        } message: {
            Text("Restoring replaces the current VM state with the saved session. Unsaved guest work since that session is lost.")
        }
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
