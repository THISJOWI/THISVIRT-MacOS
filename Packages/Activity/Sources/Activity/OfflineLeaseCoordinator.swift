import Foundation

/// Errors raised by `OfflineLeaseCoordinator` (findings F07, F10).
public enum OfflineLeaseError: Error, Equatable, Sendable, CustomStringConvertible {
    case vmAlreadyLocked(UUID)
    case vmTransitioning(UUID)

    public var description: String {
        switch self {
        case .vmAlreadyLocked(let id):
            "Virtual machine \(id.uuidString) has an offline storage operation in progress."
        case .vmTransitioning(let id):
            "Virtual machine \(id.uuidString) is running a lifecycle operation."
        }
    }
}

/// Grants exclusive offline access to one VM's disks, mutually exclusive with
/// lifecycle commands such as start (findings F07, F10).
///
/// - A storage operation (grow, export, copy) acquires a lease for the VM and
///   blocks lifecycle commands that would mutate its disks until released.
/// - A lifecycle command marks the VM as transitioning and blocks new storage
///   leases until it finishes.
/// A competing start therefore cannot race a granted offline lease.
public actor OfflineLeaseCoordinator: Sendable {
    private var lockedVMs: Set<UUID> = []       // VMs with an active offline lease
    private var transitioningVMs: Set<UUID> = [] // VMs in a lifecycle command

    public init() {}

    /// Returns a lease if the VM is neither leased nor transitioning.
    public func acquire(vmID: UUID) -> OfflineLease? {
        guard !lockedVMs.contains(vmID), !transitioningVMs.contains(vmID) else {
            return nil
        }
        lockedVMs.insert(vmID)
        return OfflineLease(coordinator: self, vmID: vmID)
    }

    /// Called by lifecycle commands when they begin for a VM. Returns false if
    /// the VM already has an offline lease (command must wait or be rejected).
    public func willTransition(vmID: UUID) -> Bool {
        guard !lockedVMs.contains(vmID) else { return false }
        transitioningVMs.insert(vmID)
        return true
    }

    /// Called by lifecycle commands when they end for a VM.
    public func didTransition(vmID: UUID) {
        transitioningVMs.remove(vmID)
    }

    public func isLocked(vmID: UUID) -> Bool {
        lockedVMs.contains(vmID)
    }

    public func isTransitioning(vmID: UUID) -> Bool {
        transitioningVMs.contains(vmID)
    }

    internal func release(vmID: UUID) {
        lockedVMs.remove(vmID)
    }
}

/// Handle returned by `acquire`. Call `release` when the offline operation
/// finishes, or rely on `deinit` as a best-effort release.
public actor OfflineLease {
    private let coordinator: OfflineLeaseCoordinator
    private let vmID: UUID
    private var released = false

    fileprivate init(coordinator: OfflineLeaseCoordinator, vmID: UUID) {
        self.coordinator = coordinator
        self.vmID = vmID
    }

    public func release() async {
        guard !released else { return }
        released = true
        await coordinator.release(vmID: vmID)
    }

    deinit {
        if !released {
            let coordinator = self.coordinator
            let vmID = self.vmID
            Task { await coordinator.release(vmID: vmID) }
        }
    }
}
