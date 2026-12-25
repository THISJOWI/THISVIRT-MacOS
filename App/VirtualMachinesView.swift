import SwiftUI
import Domain
import Persistence
import Application

/// Searchable VM inventory with installation completion action
/// (plan §15 Virtual Machines; §12 "remove the installation media from the
/// next boot configuration").
struct VirtualMachinesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var search = ""
    @State private var selectedID: UUID?
    @State private var statusMessage: String?

    private var filtered: [CatalogVMRecord] {
        search.isEmpty ? environment.vms : environment.vms.filter {
            $0.name.localizedCaseInsensitiveContains(search) ||
            $0.guestLabel.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            if let statusMessage {
                Label(statusMessage, systemImage: "info.circle")
                    .font(.caption)
                    .padding(.horizontal)
            }
            List(filtered, selection: $selectedID) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(record.name)
                            .font(.headline)
                        Spacer()
                        Text("rev \(record.revision)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        Label(record.guestLabel, systemImage: "desktopcomputer")
                        Text("\(record.cpuCount) vCPU")
                        Text("\(record.memoryBytes / (1024 * 1024 * 1024)) GB")
                        if environment.definition(for: record)?.boot.source.isISO == true {
                            Label("Install media attached", systemImage: "opticaldisc")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .contextMenu {
                    Button("Boot from Disk (Finish Installation)") {
                        finishInstallation(record)
                    }
                }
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
        .navigationTitle("Virtual Machines")
    }

    private func finishInstallation(_ record: CatalogVMRecord) {
        do {
            try environment.completeInstallation(vmID: record.id)
            statusMessage = "\(record.name) now boots from its disk."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

private extension BootSource {
    var isISO: Bool {
        if case .iso = self { return true }
        return false
    }
}
