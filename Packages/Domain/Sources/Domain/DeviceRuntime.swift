import Foundation

public enum DeviceBackendError: Error, CustomStringConvertible, Equatable, Sendable {
    case directorySharingUnsupported
    case usbControllerUnavailable
    case usbDeviceNotFound(UUID)
    case guestNotRunning(String)
    case shareTagMismatch(expected: String, requested: String)
    case liveUpdateUnsupported
    case multipleSharesRequireRestart

    public var description: String {
        switch self {
        case .directorySharingUnsupported:
            "This guest has no virtiofs directory sharing device."
        case .usbControllerUnavailable:
            "This VM has no USB controller; add one at creation time."
        case .usbDeviceNotFound(let id):
            "USB device \(id.uuidString) is not attached."
        case .guestNotRunning(let state):
            "Live device changes require a running guest (observed: \(state))."
        case .shareTagMismatch(let expected, let requested):
            "Sharing tag '\(requested)' differs from the boot tag '\(expected)'; restart required."
        case .liveUpdateUnsupported:
            "This device change is not supported live by this backend."
        case .multipleSharesRequireRestart:
            "Multiple directory shares cannot be updated live; apply at next boot."
        }
    }
}

extension DeviceBackendError: LocalizedError {
    public var errorDescription: String? { description }
}

/// Optional runtime device operations supported by a backend (plan §12 runtime
/// change contract; §18 Phase 8). Backend-independent so Application depends
/// only on Domain.
public protocol DeviceRuntime: AnyObject, Sendable {
    /// Reconnect existing network devices without changing their topology.
    func updateNetworkAttachments(_ adapters: [NetworkAdapter], attachments: BackendAttachmentSet) async throws
    /// Updates the primary virtiofs directory share live.
    func updateDirectoryShares(_ shares: [DirectoryShare]) async throws
    /// Attaches a file-backed USB mass storage device and returns its UUID.
    func attachUSBMassStorage(diskURL: URL, readOnly: Bool) async throws -> UUID
    /// Detaches a previously attached USB mass storage device.
    func detachUSBMassStorage(uuid: UUID) async throws
    /// Attached USB device UUIDs observed from the runtime.
    func attachedUSBDevices() async -> [UUID]
}

extension DeviceRuntime {
    public func updateNetworkAttachments(_ adapters: [NetworkAdapter], attachments: BackendAttachmentSet) async throws {
        throw DeviceBackendError.liveUpdateUnsupported
    }
}
