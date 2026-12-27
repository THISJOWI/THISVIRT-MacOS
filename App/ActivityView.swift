import SwiftUI
import Activity

/// Operation history with filters and interrupted-operation recovery
/// (plan §15 Activity; §3 OP-01; §8 Activity).
struct ActivityView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var statusFilter: OperationStatus? = nil
    @State private var vmFilter: UUID? = nil

    private var records: [OperationRecord] {
        environment.operations(status: statusFilter)
            .filter { vmFilter == nil || $0.vmID == vmFilter }
    }

    private var interrupted: [OperationRecord] {
        environment.interruptedOperations()
    }

    var body: some View {
        VStack(alignment: .leading) {
            if !interrupted.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(interrupted.count) interrupted operation(s) found after relaunch",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Temporary outputs were left intact. Recover explicitly — nothing is deleted or guessed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(interrupted) { record in
                        HStack {
                            Text("\(record.kind) · \(record.startedAt, style: .date)")
                            Spacer()
                            Button("Recover as Cancelled") {
                                environment.recoverInterruptedOperation(id: record.id)
                            }
                        }
                        .font(.caption)
                    }
                }
                .padding(12)
                .background(.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal)
            }

            HStack {
                Picker("Outcome", selection: $statusFilter) {
                    Text("All").tag(Optional<OperationStatus>.none)
                    ForEach(OperationStatus.allCases, id: \.self) { status in
                        Text(status.rawValue).tag(Optional(status))
                    }
                }
                .accessibilityLabel("Filter by outcome")

                Picker("VM", selection: $vmFilter) {
                    Text("All VMs").tag(Optional<UUID>.none)
                    ForEach(environment.vms) { vm in
                        Text(vm.name).tag(Optional(vm.id))
                    }
                }
                .accessibilityLabel("Filter by virtual machine")
                Spacer()
            }
            .padding(.horizontal)

            List(records) { record in
                HStack(alignment: .top) {
                    Image(systemName: symbol(for: record.status))
                        .foregroundStyle(tint(for: record.status))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.kind).font(.subheadline).fontWeight(.medium)
                        if let category = record.errorCategory {
                            Text("Category: \(category)").font(.caption).foregroundStyle(.orange)
                        }
                        if let detail = record.errorDetail {
                            Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if let progress = record.progress {
                            ProgressView(value: progress).frame(maxWidth: 180)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(record.status.rawValue).font(.caption)
                        Text(record.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
            .overlay {
                if records.isEmpty {
                    ContentUnavailableView(
                        "No Operations",
                        systemImage: "list.bullet.rectangle",
                        description: Text("Creation, lifecycle, storage and device operations appear here.")
                    )
                }
            }
        }
        .navigationTitle("Activity")
    }

    private func symbol(for status: OperationStatus) -> String {
        switch status {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "minus.circle"
        case .running: "clock"
        }
    }

    private func tint(for status: OperationStatus) -> Color {
        switch status {
        case .succeeded: .green
        case .failed: .red
        case .cancelled, .running: .secondary
        }
    }
}
