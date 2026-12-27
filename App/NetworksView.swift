import SwiftUI
import Networking
import Persistence

/// Network inventory and custom logical network creation (plan §10, §15
/// Networks; Phase 7 vmnet feasibility gate).
struct NetworksView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var newName = "Lab Network"
    @State private var newMode: NetworkMode = .hostOnly

    private var bridgedInterfaces: [(identifier: String, displayName: String)] {
        (environment.networkRegistry?.bridgedInterfaces() ?? []).map {
            ($0.identifier, $0.localizedDisplayName ?? $0.identifier)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = environment.networkMessage {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .padding(.horizontal)
            }
            List {
                Section("System NAT") {
                    Label("NAT (shared with host)", systemImage: "network")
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
                                Text(interface.identifier).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Custom vmnet Networks") {
                    ForEach(environment.networks) { network in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(network.name)
                                Text("\(network.mode) · \(network.subnetCIDR ?? "subnet unknown")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") { environment.removeNetwork(id: network.id) }
                                .buttonStyle(.borderless)
                        }
                    }
                    if environment.networks.isEmpty {
                        Text("No custom networks. Create a host-only or shared logical network below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Create Logical Network") {
                    HStack {
                        TextField("Network name", text: $newName)
                            .accessibilityLabel("Network name")
                        Picker("Mode", selection: $newMode) {
                            Text("Host-only").tag(NetworkMode.hostOnly)
                            Text("Shared (NAT)").tag(NetworkMode.shared)
                        }
                        .labelsHidden()
                        .accessibilityLabel("Network mode")
                        Button("Create") {
                            _ = environment.createNetwork(name: newName, mode: newMode)
                        }
                    }
                    Text("vmnet handles stay in the ThisVirt process so guest VMs can attach to the same network.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Networks")
    }
}
