import SwiftUI
import Domain
import Persistence
import Console
import AppleBackend
import Application

/// Searchable VM inventory + detail pane (plan §15 Virtual Machines; §12
/// lifecycle operation contract).
struct VirtualMachinesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedID: UUID?
    @State private var showConsole = false
    @State private var showDevices = false
    @State private var windowsConsole: WindowsQEMU?

    private var focusController: ConsoleFocusController { environment.consoleFocus }

    private var selected: CatalogVMRecord? {
        environment.vms.first { $0.id == selectedID }
    }

    private var snapshot: LifecycleSnapshot? {
        selectedID.flatMap { environment.lifecycleStore.snapshots[$0] }
    }

    private func sendKeys(_ chord: ConsoleKeyChord) {
        if let windowsConsole {
            try? windowsConsole.command("sendkey " + chord.qemuKeys)
        } else {
                    environment.consoleFocus.send(chord)
        }
    }

    var body: some View {
        HSplitView {
            VMListView(selectedID: $selectedID)
                .frame(minWidth: 260, idealWidth: 300, maxHeight: .infinity, alignment: .top)
            if let selectedID,
               let record = environment.vms.first(where: { $0.id == selectedID }) {
                VMDetailView(focusController: focusController, showConsole: $showConsole, record: record)
                    .frame(minWidth: 420, maxHeight: .infinity, alignment: .top)
            } else {
                ContentUnavailableView(
                    "Select a Virtual Machine",
                    systemImage: "desktopcomputer",
                    description: Text("Use File → New Virtual Machine… to create one.")
                )
                .frame(minWidth: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Virtual Machines")
        .onChange(of: selectedID) { _, id in environment.selectedVMID = id }
        .onChange(of: environment.vms) { _, vms in
            if let selectedID, !vms.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
        }
        .task(id: selectedID) {
            windowsConsole = nil
            showConsole = false
            guard let selectedID else { return }
            await environment.loadVM(vmID: selectedID)
            guard !Task.isCancelled else { return }
            windowsConsole = await environment.lifecycle?.windowsConsole(vmID: selectedID)
        }
        .sheet(isPresented: $showDevices) {
            if let selected {
                DeviceManagerView(record: selected).environment(environment)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    if let id = selectedID { Task { await environment.send(.start, vmID: id) } }
                } label: { Label("Start Up", systemImage: "play.fill") }
                .disabled(selectedID == nil || snapshot?.capabilities.canStart != true)
                Button {
                    if let id = selectedID {
                        let command: LifecycleCommand = snapshot?.state == .paused ? .resume : .pause
                        Task { await environment.send(command, vmID: id) }
                    }
                } label: {
                    Label(snapshot?.state == .paused ? "Resume" : "Pause",
                          systemImage: snapshot?.state == .paused ? "play.circle" : "pause.fill")
                }
                .disabled(snapshot?.state != .running && snapshot?.state != .paused)
                Menu {
                    Button("Shut Down") {
                        if let id = selectedID { Task { await environment.send(.requestStop(timeout: 30), vmID: id) } }
                    }
                    .disabled(snapshot?.capabilities.canRequestStop != true)
                    Button("Restart") {
                        if let id = selectedID { Task { await environment.send(.restart(shutdownTimeout: 30), vmID: id) } }
                    }
                    .disabled(snapshot?.state != .running && snapshot?.state != .paused)
                    Button("Force Shut Down", role: .destructive) {
                        if let id = selectedID { Task { await environment.send(.forceStop, vmID: id) } }
                    }
                    .disabled(snapshot?.capabilities.canStop != true)
                } label: { Label("Power", systemImage: "power") }
                .disabled(selectedID == nil)
                Toggle(isOn: $showConsole) {
                    Label("Show Console", systemImage: "display")
                }
                .disabled(selectedID == nil)
                Button {
                    if let id = selectedID { Task { await environment.openConsoleFullScreen(vmID: id) } }
                } label: { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                .disabled(selectedID == nil)
                Menu {
                    ForEach(ConsoleKeyChord.allCases, id: \.self) { chord in
                        Button(chord.rawValue) { sendKeys(chord) }
                    }
                } label: { Label("Send Key", systemImage: "keyboard") }
                .disabled(selectedID == nil || !showConsole || snapshot?.state != .running)
                Button {
                    sendKeys(.secureAttention)
                } label: { Label("Ctrl+Alt+Del", systemImage: "control") }
                .disabled(selectedID == nil || !showConsole || snapshot?.state != .running)
                Button { showDevices = true } label: {
                    Label("Settings", systemImage: "externaldrive.connected.to.line.below")
                }
                .disabled(selectedID == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { environment.consoleZoom.zoomOut() } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .disabled(selectedID == nil || !environment.consoleZoom.canZoomOut)
                Button { environment.consoleZoom.reset() } label: {
                    Text("\(environment.consoleZoom.percentage)%").monospacedDigit()
                }
                .disabled(selectedID == nil)
                Button { environment.consoleZoom.zoomIn() } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .disabled(selectedID == nil || !environment.consoleZoom.canZoomIn)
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
        ScrollViewReader { proxy in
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
                .id(record.id)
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
            .onChange(of: filtered.first?.id) { old, new in
                if old == nil, let new { proxy.scrollTo(new, anchor: .top) }
            }
            .task {
                // AppKit may restore the List's previous scroll offset.
                // Reset it once when this inventory is presented.
                await Task.yield()
                if let first = filtered.first {
                    proxy.scrollTo(first.id, anchor: .top)
                }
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
