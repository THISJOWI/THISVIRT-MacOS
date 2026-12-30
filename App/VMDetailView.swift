import SwiftUI
import AppKit
import Domain
import Persistence
import Activity
import AppleBackend
import Console
import Application

/// Administrative detail pane for one VM (plan §6.3, §13): technical summary,
/// clipboard integration, checkpoints and operation history. Console ownership
/// lives in `VMConsolePane`, and lifecycle commands live in the workspace
/// toolbar so administration and guest display remain separate.
struct VMDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[record.id]
    }

    private var state: RuntimeState { snapshot?.state ?? .stopped }
    private var operations: [OperationRecord] { environment.operations(for: record.id) }
    private var persistedClipboardSharing: Bool {
        environment.clipboardSharingByVM[record.id] ?? false
    }

    @State private var clipboardSharing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let message = environment.lifecycleMessage {
                    InlineFeedback(level: .warning, message: message)
                }
                if let error = environment.lifecycleStore.lastError {
                    InlineFeedback(level: .error, message: error)
                }
                summary
                clipboardSection
                CheckpointPanel(record: record, state: state)
                Divider()
                history
            }
            .padding(DesignTokens.contentMargin)
        }
        .onChange(of: persistedClipboardSharing) { _, persisted in
            clipboardSharing = persisted
        }
        .task(id: record.id) {
            clipboardSharing = persistedClipboardSharing
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(record.name).font(.title2).fontWeight(.semibold)
                Text(record.guestLabel).foregroundStyle(.secondary)
            }
            Spacer()
            VMStateLabel(state: snapshot?.state)
        }
    }

    private var summary: some View {
        DetailSection(title: "Details") {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
                LabeledContent("Guest", value: record.guestLabel)
                LabeledContent("CPU", value: "\(record.cpuCount)")
                LabeledContent("Memory", value: DesignTokens.memoryText(record.memoryBytes))
                LabeledContent("Manifest revision", value: "\(record.revision)")
                LabeledContent("Observed state", value: state.rawValue)
                if let desired = snapshot?.desiredState {
                    LabeledContent("Requested state", value: desired.rawValue)
                }
                LabeledContent("Bundle", value: environment.bundleRoot(for: record).path)
            }
            .font(.subheadline)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var clipboardSection: some View {
        if record.guestKind == .linux {
            DetailSection(title: "Clipboard Sharing") {
                Toggle("Share clipboard with Linux guest (SPICE)", isOn: $clipboardSharing)
                HStack(spacing: DesignTokens.Spacing.s8) {
                    Label(clipboardStatus, systemImage: clipboardSharing != persistedClipboardSharing
                          ? "arrow.clockwise" : (persistedClipboardSharing ? "checkmark.circle" : "minus.circle"))
                        .font(.caption)
                        .foregroundStyle(clipboardSharing != persistedClipboardSharing ? .orange : .secondary)
                    Spacer()
                    if clipboardSharing != persistedClipboardSharing {
                        Button("Apply") {
                            if !environment.setClipboardSharing(vmID: record.id, enabled: clipboardSharing) {
                                clipboardSharing = persistedClipboardSharing
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                Text("Install and run spice-vdagent in a Linux desktop session (X11 first; Wayland depends on the compositor). The host cannot verify the guest agent, and clipboard contents are never stored. Stop and start the VM to apply changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var clipboardStatus: String {
        if clipboardSharing != persistedClipboardSharing {
            return "Restart required to apply"
        }
        return persistedClipboardSharing ? "Configured; guest agent not verified" : "Disabled"
    }

    private var history: some View {
        DetailSection(title: "Recent Operations") {
            if operations.isEmpty {
                Text("No lifecycle operations recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(operations) { op in
                    HStack {
                        Image(systemName: op.status == .succeeded
                              ? "checkmark.circle.fill"
                              : op.status == .cancelled ? "minus.circle" : "xmark.circle.fill")
                            .foregroundStyle(op.status == .succeeded ? .green : .orange)
                        VStack(alignment: .leading) {
                            Text(op.kind)
                            if let detail = op.errorDetail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(op.startedAt, style: .time)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
    }
}
