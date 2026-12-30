import SwiftUI
import Networking
import Persistence

/// Network inventory grouped by type with a separate logical-network creation
/// sheet (plan §6.9, Fase 9). Available state comes from the host service;
/// no capability is invented.
struct NetworksView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedNetworkID: UUID?
    @State private var showCreateSheet = false
    @State private var deleteTarget: NetworkCatalogRecord?

    private var bridgedInterfaces: [(identifier: String, displayName: String)] {
        (environment.networkRegistry?.bridgedInterfaces() ?? []).map {
            ($0.identifier, $0.localizedDisplayName ?? $0.identifier)
        }
    }

    private var selected: NetworkCatalogRecord? {
        environment.networks.first { $0.id == selectedNetworkID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Networks").font(.largeTitle).fontWeight(.semibold)
                Spacer()
                Button("New Logical Network…") { showCreateSheet = true }
                    .buttonStyle(.borderedProminent)
            }
            if let message = environment.networkMessage {
                InlineFeedback(level: .info, message: message)
            }
            GeometryReader { geometry in
                HSplitView {
                    List(selection: $selectedNetworkID) {
                        Section("System NAT") {
                            HStack {
                                Label("NAT (shared with host)", systemImage: "network")
                                Spacer()
                                Label("Available", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                            Text("System-managed VZNATNetworkDeviceAttachment; DHCP and DNS are provided by macOS.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Section("Bridged Host Interfaces") {
                            if bridgedInterfaces.isEmpty {
                                Text("No bridged interfaces available on this host.")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(bridgedInterfaces, id: \.identifier) { interface in
                                    HStack {
                                        Label(interface.displayName, systemImage: "cable.connector")
                                        Spacer()
                                        Text(interface.identifier)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Section("Custom vmnet Networks") {
                            ForEach(environment.networks) { network in
                                HStack {
                                    Label(network.name, systemImage: "rectangle.grid.1x2")
                                    Spacer()
                                    Text("\(network.mode) · \(network.subnetCIDR ?? "subnet unknown")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .tag(Optional(network.id))
                                .contentShape(Rectangle())
                                .contextMenu {
                                    Button("Remove Network", role: .destructive) { deleteTarget = network }
                                }
                            }
                            if environment.networks.isEmpty {
                                Text("No custom networks yet. Create a host-only or shared logical network to attach multiple VMs.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 340)

                    if selected != nil || geometry.size.width >= 760 {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
                            Text("Network Details").font(.headline)
                            if let selected {
                                DetailSection(title: selected.name) {
                                    LabeledContent("Mode", value: selected.mode)
                                    LabeledContent("Subnet", value: selected.subnetCIDR ?? "unknown")
                                    LabeledContent("Created") { Text(selected.createdAt, style: .date) }
                                    Text("vmnet handles stay in the ThisVirt process so guest VMs can attach to the same network.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Button("Remove Network", role: .destructive) { deleteTarget = selected }
                                }
                                .font(.subheadline)
                            } else {
                                Text("Select a custom network to inspect its details.")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(DesignTokens.contentMargin)
                        .frame(minWidth: 280)
                        .background(Color(nsColor: .controlBackgroundColor))
                    }
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .navigationTitle("Networks")
        .sheet(isPresented: $showCreateSheet) {
            NewNetworkSheet { name, mode in
                let created = environment.createNetwork(name: name, mode: mode)
                selectedNetworkID = created?.id
            }
        }
        .confirmationDialog(
            deleteTarget.map { "Remove network \($0.name)?" } ?? "",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let deleteTarget {
                Button("Cancel", role: .cancel) { self.deleteTarget = nil }
                Button("Remove Network", role: .destructive) {
                    environment.removeNetwork(id: deleteTarget.id)
                    if selectedNetworkID == deleteTarget.id { selectedNetworkID = nil }
                    self.deleteTarget = nil
                }
            }
        } message: {
            Text("Detach this network from any VM before removing it.")
        }
    }
}

private struct NewNetworkSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (String, NetworkMode) -> Void

    @State private var name = "Lab Network"
    @State private var mode: NetworkMode = .hostOnly

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            Text("New Logical Network").font(.title2).fontWeight(.semibold)
            Form {
                Section("Network") {
                    TextField("Network name", text: $name)
                        .accessibilityLabel("Network name")
                    Picker("Mode", selection: $mode) {
                        Text("Host-only").tag(NetworkMode.hostOnly)
                        Text("Shared (NAT)").tag(NetworkMode.shared)
                    }
                    .accessibilityLabel("Network mode")
                    Text("vmnet handles stay in the ThisVirt process so guest VMs can attach to the same network.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    onCreate(name.trimmingCharacters(in: .whitespacesAndNewlines), mode)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DesignTokens.sheetPadding)
        .frame(width: 420, height: 280)
    }
}
