import SwiftUI
import Domain
import Persistence
import AppleBackend
import Application
import Console

/// Value type used by `WindowGroup(for:)` so each VM has at most one
/// dedicated workspace window (plan §5, Fase 4).
struct VMWorkspaceID: Hashable, Codable, Identifiable {
    let vmID: UUID
    var id: UUID { vmID }
}

/// Dedicated VM workspace window: contextual power toolbar, guest console and
/// administrative detail. Closing the window never stops the VM (plan §6.3).
struct VMWorkspaceView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let vmID: UUID
    @State private var showConsole = true
    @State private var showDetails = false

    private var record: CatalogVMRecord? {
        environment.vms.first { $0.id == vmID }
    }

    private var snapshot: LifecycleSnapshot? {
        environment.lifecycleStore.snapshots[vmID]
    }

    private var state: RuntimeState? { snapshot?.state }
    private var caps: RuntimeCapabilities { snapshot?.capabilities ?? RuntimeCapabilities() }

    var body: some View {
        Group {
            if let record {
                VStack(alignment: .leading, spacing: 0) {
                    VMConsolePane(record: record, showConsole: $showConsole)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    HStack {
                        VMStateLabel(state: state)
                        Spacer()
                        VMResourceSummary(cpuCount: record.cpuCount, memoryBytes: record.memoryBytes)
                    }
                    .padding(.horizontal, DesignTokens.contentMargin)
                    .padding(.vertical, DesignTokens.Spacing.s8)
                }
                .sheet(isPresented: $showDetails) {
                    VStack(alignment: .trailing, spacing: 0) {
                        VMDetailView(record: record)
                        Divider()
                        Button("Done") { showDetails = false }
                            .keyboardShortcut(.defaultAction)
                            .padding(DesignTokens.sheetPadding)
                    }
                    .frame(width: 560, height: 480)
                }
                .navigationTitle(record.name)
                .toolbar { workspaceToolbar(for: record) }
                .onChange(of: environment.vms) { _, vms in
                    if !vms.contains(where: { $0.id == vmID }) { dismiss() }
                }
            } else {
                ContentUnavailableView(
                    "Virtual Machine Unavailable",
                    systemImage: "desktopcomputer",
                    description: Text("This VM is no longer in the library.")
                )
            }
        }
        .frame(minWidth: 680, minHeight: 520)
        .task {
            environment.selectedVMID = vmID
            await environment.loadVM(vmID: vmID)
        }
        .onDisappear {
            if environment.selectedVMID == vmID { environment.selectedVMID = nil }
        }
    }

    @ToolbarContentBuilder
    private func workspaceToolbar(for record: CatalogVMRecord) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if state == .running {
                Button("Pause") { Task { await environment.send(.pause, vmID: vmID) } }
                    .disabled(!caps.canPause)
            } else if state == .paused {
                Button("Resume") { Task { await environment.send(.resume, vmID: vmID) } }
                    .disabled(!caps.canResume)
            } else {
                Button("Start Up") { Task { await environment.send(.start, vmID: vmID) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!caps.canStart && state != nil && state != .stopped && state != .failed)
            }
        }
        ToolbarItemGroup(placement: .automatic) {
            Menu {
                Button("Shut Down") { Task { await environment.send(.requestStop(timeout: 30), vmID: vmID) } }
                    .disabled(!caps.canRequestStop)
                Button("Restart") { Task { await environment.send(.restart(shutdownTimeout: 30), vmID: vmID) } }
                    .disabled(state != .running && state != .paused)
                Divider()
                Button("Force Shut Down", role: .destructive) {
                    Task { await environment.send(.forceStop, vmID: vmID) }
                }
                .disabled(state == nil || state == .stopped || state == .failed || !caps.canStop)
            } label: {
                Label("Power", systemImage: "power")
            }
            Button {
                Task { await environment.openConsoleFullScreen(vmID: vmID) }
            } label: {
                Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .disabled(state != .running && state != .paused)
            Button {
                showDetails = true
            } label: {
                Label("Details", systemImage: "info.circle")
            }
            Button("Settings…") {
                environment.showConsoleDevices(vmID: vmID)
            }
            Menu("Tools") {
                Menu("Send Key") {
                    ForEach(ConsoleKeyChord.allCases, id: \.self) { chord in
                        Button(chord.rawValue) { environment.sendConsoleKey(chord) }
                    }
                }
                Divider()
                Button("Zoom In") { environment.activeConsoleZoom.zoomIn() }
                    .disabled(!environment.activeConsoleZoom.canZoomIn)
                Button("Zoom Out") { environment.activeConsoleZoom.zoomOut() }
                    .disabled(!environment.activeConsoleZoom.canZoomOut)
                Button("Actual Size") { environment.activeConsoleZoom.reset() }
                Text("Zoom: \(environment.activeConsoleZoom.percentage)%")
                    .font(.caption)
            }
            .disabled(state != .running)
        }
    }
}
