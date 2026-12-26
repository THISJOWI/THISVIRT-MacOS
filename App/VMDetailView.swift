import SwiftUI
import Domain
import Persistence
import Activity
import AppleBackend
import Application

/// Lifecycle controls and operation history for one VM (plan §12 lifecycle
/// contract; §15 VM detail).
struct VMDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    let record: CatalogVMRecord

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[record.id]
    }

    private var state: RuntimeState { snapshot?.state ?? .stopped }
    private var caps: RuntimeCapabilities { snapshot?.capabilities ?? RuntimeCapabilities() }
    private var operations: [OperationRecord] { environment.operations(for: record.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                controls
                if let message = environment.lifecycleMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if let error = environment.lifecycleStore.lastError {
                    Label(error, systemImage: "exclamationmark.octagon")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                summary
                Divider()
                history
            }
            .padding(20)
        }
        .task(id: record.id) {
            await environment.loadVM(vmID: record.id)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(record.name).font(.title2).fontWeight(.semibold)
                Text(record.guestLabel).foregroundStyle(.secondary)
            }
            Spacer()
            StateBadge(state: snapshot?.state)
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 8) {
            Button("Start") { Task { await environment.send(.start, vmID: record.id) } }
                .disabled(!(state == .stopped || state == .failed) || !caps.canStart)

            if state == .running {
                Button("Pause") { Task { await environment.send(.pause, vmID: record.id) } }
                    .disabled(!caps.canPause)
            }
            if state == .paused {
                Button("Resume") { Task { await environment.send(.resume, vmID: record.id) } }
                    .disabled(!caps.canResume)
            }

            Button("Shut Down") {
                Task { await environment.send(.requestStop(timeout: 30), vmID: record.id) }
            }
            .disabled(state != .running && state != .paused)

            Button("Force Stop") { Task { await environment.send(.forceStop, vmID: record.id) } }
                .disabled(state == .stopped || !caps.canStop)

            Button("Restart") {
                Task { await environment.send(.restart(shutdownTimeout: 30), vmID: record.id) }
            }
            .disabled(state != .running && state != .paused)
        }
        .accessibilityLabel("Virtual machine lifecycle controls")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Guest", value: record.guestLabel)
            LabeledContent("CPU", value: "\(record.cpuCount)")
            LabeledContent("Memory", value: "\(record.memoryBytes / (1024 * 1024 * 1024)) GB")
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

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Operations").font(.headline)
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
