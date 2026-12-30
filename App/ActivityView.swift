import SwiftUI
import AppKit
import Activity

/// Operation history with top filters, single selection, collapsible
/// interrupted-operation recovery and distinct empty states (plan §6.10,
/// Fase 9). Cancelled operations are never presented as successes.
struct ActivityView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var statusFilter: OperationStatus? = nil
    @State private var vmFilter: UUID? = nil
    @State private var selectedRecordID: UUID?
    @State private var interruptedExpanded = true

    private var records: [OperationRecord] {
        environment.operations(status: statusFilter)
            .filter { vmFilter == nil || $0.vmID == vmFilter }
    }

    private var interrupted: [OperationRecord] {
        environment.interruptedOperations()
    }

    private var hasFilters: Bool { statusFilter != nil || vmFilter != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Activity").font(.largeTitle).fontWeight(.semibold)
                Text("\(records.count) operations")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !interrupted.isEmpty {
                interruptedBanner
            }
            filterBar
            if records.isEmpty {
                emptyState
            } else {
                historySplit
            }
        }
        .padding(DesignTokens.contentMargin)
        .navigationTitle("Activity")
    }

    private var interruptedBanner: some View {
        DisclosureGroup(isExpanded: $interruptedExpanded) {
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
        } label: {
            Label("\(interrupted.count) interrupted operation(s) found after relaunch",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .padding(DesignTokens.Spacing.s12)
        .background(.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.surfaceRadius))
    }

    private var filterBar: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Picker("Outcome", selection: $statusFilter) {
                Text("All Outcomes").tag(Optional<OperationStatus>.none)
                ForEach(OperationStatus.allCases, id: \.self) { status in
                    Text(status.rawValue).tag(Optional(status))
                }
            }
            .frame(width: 180)
            .accessibilityLabel("Filter by outcome")

            Picker("VM", selection: $vmFilter) {
                Text("All VMs").tag(Optional<UUID>.none)
                ForEach(environment.vms) { vm in
                    Text(vm.name).tag(Optional(vm.id))
                }
            }
            .frame(width: 200)
            .accessibilityLabel("Filter by virtual machine")

            if hasFilters {
                Button("Clear Filters", action: clearFilters)
                    .buttonStyle(.borderless)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if hasFilters {
            EmptyState(
                title: "No Matching Operations",
                message: "No operation matches the active filters.",
                systemImage: "magnifyingglass",
                primaryTitle: "Clear Filters",
                primaryAction: clearFilters
            )
        } else {
            EmptyState(
                title: "No Operations Yet",
                message: "Creation, lifecycle, storage and device operations appear here.",
                systemImage: "list.bullet.rectangle"
            )
        }
    }

    private var historySplit: some View {
        HSplitView {
            historyTable
                .frame(minWidth: 460)
            operationDetail
                .frame(minWidth: 260)
        }
    }

    private var historyTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.s8) {
                Text("Operation").frame(maxWidth: .infinity, alignment: .leading)
                Text("VM").frame(width: 150, alignment: .leading)
                Text("Result").frame(width: 90, alignment: .leading)
                Text("Date").frame(width: 140, alignment: .trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.rowPadding)
            .padding(.vertical, DesignTokens.Spacing.s8)
            Divider()
            List(records, selection: $selectedRecordID) { record in
                ActivityRow(
                    record: record,
                    vmName: vmName(for: record.vmID),
                    symbol: symbol(for: record.status),
                    tint: tint(for: record.status)
                )
                .padding(.vertical, 3)
            }
            .listStyle(.inset)
        }
    }

    private var operationDetail: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
            Text("Operation Details").font(.headline)
            if let selected = records.first(where: { $0.id == selectedRecordID }) {
                OperationDetailView(record: selected, vmName: vmName(for: selected.vmID))
            } else {
                Text("Select an operation to inspect its details.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(DesignTokens.contentMargin)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func clearFilters() {
        statusFilter = nil
        vmFilter = nil
    }

    private func vmName(for id: UUID?) -> String {
        guard let id else { return "Host" }
        return environment.vms.first { $0.id == id }?.name ?? id.uuidString.prefix(8).description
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

private struct OperationDetailView: View {
    let record: OperationRecord
    let vmName: String

    var body: some View {
        DetailSection(title: record.kind) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
                LabeledContent("Result", value: record.status.rawValue)
                LabeledContent("VM", value: vmName)
                LabeledContent("Started", value: record.startedAt.formatted())
                if let finished = record.finishedAt {
                    LabeledContent("Finished", value: finished.formatted())
                }
                if let category = record.errorCategory {
                    LabeledContent("Category", value: category)
                }
                if let progress = record.progress {
                    ProgressView(value: progress)
                }
                if let detail = record.errorDetail {
                    Text(detail)
                        .font(.caption)
                        .textSelection(.enabled)
                        .foregroundStyle(record.status == .succeeded ? Color.secondary : Color.orange)
                }
            }
        }
        .font(.subheadline)
    }
}

private struct ActivityRow: View {
    let record: OperationRecord
    let vmName: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.s8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(record.kind)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(vmName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 150, alignment: .leading)
            Text(record.status.rawValue)
                .font(.caption)
                .foregroundStyle(tint)
                .frame(width: 90, alignment: .leading)
            Text(record.startedAt, style: .date)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 140, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(record.kind), \(vmName), \(record.status.rawValue), \(record.startedAt.formatted())")
    }
}
