import SwiftUI
import Domain
import Persistence

/// Searchable VM inventory + detail pane (plan §15 Virtual Machines; §12
/// lifecycle operation contract).
struct VirtualMachinesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedID: UUID?

    var body: some View {
        HSplitView {
            VMListView(selectedID: $selectedID)
                .frame(minWidth: 260, idealWidth: 300)
            if let selectedID,
               let record = environment.vms.first(where: { $0.id == selectedID }) {
                VMDetailView(record: record)
                    .frame(minWidth: 420)
            } else {
                ContentUnavailableView(
                    "Select a Virtual Machine",
                    systemImage: "desktopcomputer",
                    description: Text("Use File → New Virtual Machine… to create one.")
                )
                .frame(minWidth: 420)
            }
        }
        .navigationTitle("Virtual Machines")
        .onChange(of: environment.vms) { _, vms in
            if let selectedID, !vms.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    environment.consoleZoom.zoomOut()
                } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .disabled(selectedID == nil || !environment.consoleZoom.canZoomOut)
                .help("Decrease console zoom")

                Button {
                    environment.consoleZoom.reset()
                } label: {
                    Text("\(environment.consoleZoom.percentage)%")
                        .monospacedDigit()
                        .frame(minWidth: 44)
                }
                .disabled(selectedID == nil)
                .help("Reset console zoom to 100%")

                Button {
                    environment.consoleZoom.zoomIn()
                } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .disabled(selectedID == nil || !environment.consoleZoom.canZoomIn)
                .help("Increase console zoom")
            }
        }
    }
}

private struct VMListView: View {
    @Environment(AppEnvironment.self) private var environment
    @Binding var selectedID: UUID?
    @State private var search = ""

    private var filtered: [CatalogVMRecord] {
        search.isEmpty ? environment.vms : environment.vms.filter {
            $0.name.localizedCaseInsensitiveContains(search) ||
            $0.guestLabel.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        List(filtered, selection: $selectedID) { record in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(record.name).font(.headline)
                    Spacer()
                    StateBadge(state: environment.lifecycleStore.snapshots[record.id]?.state)
                }
                HStack(spacing: 10) {
                    Text(record.guestLabel)
                    Text("\(record.cpuCount) vCPU")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .searchable(text: $search, prompt: "Search virtual machines")
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView(
                    "No Virtual Machines",
                    systemImage: "desktopcomputer",
                    description: Text("Use File → New Virtual Machine… to create one.")
                )
            }
        }
    }
}

struct StateBadge: View {
    let state: RuntimeState?

    var body: some View {
        if let state {
            Label(state.rawValue, systemImage: symbol(for: state))
                .font(.caption)
                .foregroundStyle(tint(for: state))
        } else {
            Text("not loaded").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func symbol(for state: RuntimeState) -> String {
        switch state {
        case .running: "play.circle.fill"
        case .paused: "pause.circle.fill"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        default: "arrow.triangle.2.circlepath"
        }
    }

    private func tint(for state: RuntimeState) -> Color {
        switch state {
        case .running: .green
        case .paused: .orange
        case .failed: .red
        case .stopped: .secondary
        default: .accentColor
        }
    }
}
