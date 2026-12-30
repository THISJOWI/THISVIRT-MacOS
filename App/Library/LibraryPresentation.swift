import Foundation
import Domain
import Persistence
import Application
import AppleBackend

/// Pure presentation state for the VM library (plan §12 LibraryPresentationState,
/// §16 presentation tests). Kept free of SwiftUI and AppEnvironment so filtering,
/// ordering and selection stability can be tested deterministically.
struct LibraryPresentationState: Equatable, Sendable {
    enum ViewMode: String, CaseIterable, Sendable {
        case list = "List"
        case cards = "Cards"
    }

    enum SortOrder: String, CaseIterable, Sendable {
        case name = "Name"
        case state = "State"
    }

    enum StatusFilter: String, CaseIterable, Sendable {
        case all = "All States"
        case running = "Running"
        case paused = "Paused"
        case stopped = "Stopped"
        case failed = "Failed"
        case notQueried = "State not queried"

        func matches(_ state: RuntimeState?) -> Bool {
            switch self {
            case .all: true
            case .running: state == .running
            case .paused: state == .paused
            case .stopped: state == .stopped
            case .failed: state == .failed
            case .notQueried: state == nil
            }
        }
    }

    var search: String = ""
    var statusFilter: StatusFilter = .all
    var sortOrder: SortOrder = .name
    var viewMode: ViewMode = .list
    var inspectorVisible: Bool = false

    var hasActiveFilters: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || statusFilter != .all
    }

    func results(
        from vms: [CatalogVMRecord],
        snapshots: [UUID: LifecycleSnapshot]
    ) -> [CatalogVMRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = vms.filter { record in
            guard statusFilter.matches(snapshots[record.id]?.state) else { return false }
            guard !query.isEmpty else { return true }
            return record.name.localizedCaseInsensitiveContains(query)
                || record.guestLabel.localizedCaseInsensitiveContains(query)
        }
        switch sortOrder {
        case .name:
            return filtered.sorted { lhs, rhs in
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .state:
            return filtered.sorted { lhs, rhs in
                let left = rank(snapshots[lhs.id]?.state)
                let right = rank(snapshots[rhs.id]?.state)
                if left != right { return left < right }
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    private func rank(_ state: RuntimeState?) -> Int {
        guard let state else { return 6 }
        return switch state {
        case .running: 0
        case .paused: 1
        case .starting, .resuming, .pausing, .stopping, .saving, .restoring: 2
        case .stopped: 3
        case .failed: 4
        }
    }
}

/// One command descriptor shared by toolbar, menus and context menus
/// (plan §Anexo B rule 1). Availability is derived from observed capabilities,
/// never from catalog data alone.
struct VMActionDescriptor: Sendable, Equatable, Identifiable {
    enum Action: String, Sendable, Equatable {
        case open
        case start
        case pause
        case resume
        case shutDown
        case restart
        case forceShutDown
        case settings
        case fullScreen
        case export
        case remove
        case deleteFiles
    }

    let action: Action
    let title: String
    let symbol: String
    let isEnabled: Bool
    let disabledReason: String?
    let isDestructive: Bool

    var id: String { action.rawValue }

    static func descriptors(
        for record: CatalogVMRecord,
        snapshot: LifecycleSnapshot?,
        ownsBundle: Bool
    ) -> [VMActionDescriptor] {
        let state = snapshot?.state
        let caps = snapshot?.capabilities ?? RuntimeCapabilities()
        let stopped = state == nil || state == .stopped || state == .failed

        func make(_ action: Action, _ title: String, _ symbol: String,
                  enabled: Bool, reason: String? = nil, destructive: Bool = false) -> VMActionDescriptor {
            VMActionDescriptor(
                action: action, title: title, symbol: symbol,
                isEnabled: enabled, disabledReason: enabled ? nil : (reason ?? "Not available for this state."),
                isDestructive: destructive
            )
        }

        return [
            make(.open, "Open", "rectangle.on.rectangle", enabled: true),
            make(.start, "Start Up", "play.fill",
                 enabled: caps.canStart || (state == nil && caps == RuntimeCapabilities()),
                 reason: "The VM is already running or cannot be started."),
            make(.pause, "Pause", "pause.fill",
                 enabled: state == .running && caps.canPause,
                 reason: "Only a running VM can be paused."),
            make(.resume, "Resume", "play.circle",
                 enabled: state == .paused && caps.canResume,
                 reason: "Only a paused VM can be resumed."),
            make(.shutDown, "Shut Down", "power",
                 enabled: caps.canRequestStop,
                 reason: "The guest does not support a graceful shutdown."),
            make(.restart, "Restart", "arrow.clockwise",
                 enabled: state == .running || state == .paused,
                 reason: "Only a running or paused VM can be restarted."),
            make(.forceShutDown, "Force Shut Down", "bolt.shield",
                 enabled: !stopped && caps.canStop,
                 reason: "The VM is not running.", destructive: true),
            make(.fullScreen, "Full Screen", "arrow.up.left.and.arrow.down.right",
                 enabled: state == .running,
                 reason: "Start the VM before entering console full screen."),
            make(.settings, "Settings…", "gearshape", enabled: true),
            make(.export, "Export…", "square.and.arrow.up", enabled: stopped,
                 reason: "Stop the VM before exporting its bundle."),
            make(.remove, "Remove from Library", "trash",
                 enabled: stopped, reason: "Stop the VM before removing it.", destructive: true),
            make(.deleteFiles, "Delete Bundle & Disks", "trash.fill",
                 enabled: stopped && ownsBundle,
                 reason: ownsBundle ? "Stop the VM before deleting its files." : "This bundle is outside the ThisVirt library.",
                 destructive: true)
        ]
    }
}
