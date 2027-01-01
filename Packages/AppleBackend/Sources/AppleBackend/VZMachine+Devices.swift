import Foundation
import Domain
@preconcurrency import Virtualization

extension VZMachine: DeviceRuntime {
    public func updateNetworkAttachments(_ adapters: [NetworkAdapter], attachments: BackendAttachmentSet) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let devices = self.machine.networkDevices
                guard devices.count == adapters.count else {
                    continuation.resume(throwing: DeviceBackendError.liveUpdateUnsupported)
                    return
                }
                var resolved: [VZNetworkDeviceAttachment?] = []
                for adapter in adapters {
                    switch adapter.mode {
                    case .none: resolved.append(nil)
                    case .nat: resolved.append(VZNATNetworkDeviceAttachment())
                    default:
                        guard let attachment = attachments.vzAttachment(for: adapter.id) else {
                            continuation.resume(throwing: DeviceBackendError.liveUpdateUnsupported)
                            return
                        }
                        resolved.append(attachment)
                    }
                }
                for (device, attachment) in zip(devices, resolved) { device.attachment = attachment }
                continuation.resume()
            }
        }
    }

    /// Live update of directory shares. A single share can be swapped live
    /// (VZVirtioFileSystemDevice.share is mutable at runtime). Multiple shares
    /// require restart because the virtiofs tag and device topology are fixed
    /// at configuration time (plan §12, finding F16).
    public func updateDirectoryShares(_ shares: [DirectoryShare]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard let sharing = self.machine.directorySharingDevices.first as? VZVirtioFileSystemDevice else {
                    continuation.resume(throwing: DeviceBackendError.directorySharingUnsupported)
                    return
                }
                guard !shares.isEmpty else {
                    sharing.share = nil
                    continuation.resume()
                    return
                }
                do {
                    if shares.count > 1 {
                        throw DeviceBackendError.liveUpdateUnsupported
                    }
                    let first = shares[0]
                    guard first.name == sharing.tag else {
                        throw DeviceBackendError.shareTagMismatch(expected: sharing.tag, requested: first.name)
                    }
                    try VZVirtioFileSystemDeviceConfiguration.validateTag(first.name)
                    sharing.share = VZSingleDirectoryShare(
                        directory: VZSharedDirectory(
                            url: URL(fileURLWithPath: first.path),
                            readOnly: first.readOnly
                        )
                    )
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Attaches a file-backed USB mass storage device on the VM's serial
    /// queue (macOS 15+ XHCI controller configured at creation).
    public func attachUSBMassStorage(diskURL: URL, readOnly: Bool) async throws -> UUID {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UUID, Error>) in
            queue.async {
                guard let controller = self.machine.usbControllers.first else {
                    continuation.resume(throwing: DeviceBackendError.usbControllerUnavailable)
                    return
                }
                do {
                    let attachment = try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: readOnly)
                    let configuration = VZUSBMassStorageDeviceConfiguration(attachment: attachment)
                    let device = VZUSBMassStorageDevice(configuration: configuration)
                    let uuid = configuration.uuid as UUID
                    controller.attach(device: device) { error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: uuid) }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func detachUSBMassStorage(uuid: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard let controller = self.machine.usbControllers.first else {
                    continuation.resume(throwing: DeviceBackendError.usbControllerUnavailable)
                    return
                }
                guard let device = controller.usbDevices.first(where: { ($0.uuid as UUID) == uuid }) else {
                    continuation.resume(throwing: DeviceBackendError.usbDeviceNotFound(uuid))
                    return
                }
                controller.detach(device: device) { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
        }
    }

    public func attachedUSBDevices() async -> [UUID] {
        await withCheckedContinuation { continuation in
            queue.async {
                let devices = self.machine.usbControllers.first?.usbDevices ?? []
                continuation.resume(returning: devices.map { $0.uuid as UUID })
            }
        }
    }
}
