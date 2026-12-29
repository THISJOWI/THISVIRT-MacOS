import Foundation
import Domain
import Persistence
import Activity
import AppleBackend
import Storage

/// Applies device change plans with journal-first recording and manifest
/// commits only on success (plan §12 runtime change contract; §18 Phase 8).
public struct DeviceChangeCoordinator: Sendable {
    public let repository: VMRepository
    public let catalog: CatalogStore
    public let journal: OperationJournal

    public init(catalog: CatalogStore, journal: OperationJournal? = nil) {
        self.repository = VMRepository()
        self.catalog = catalog
        self.journal = journal ?? OperationJournal(catalog: catalog)
    }

    /// Applies a live directory-share change to the running backend and then
    /// commits the desired definition. On failure the previous manifest stays
    /// intact and the error is recorded (plan §12: "On detach failure retain
    /// the device in the list and explain the error").
    @discardableResult
    public func applyLiveShareUpdate(
        desired: VMDefinition,
        bundleRoot: URL,
        runtime: any DeviceRuntime,
        networkAttachments: NetworkAttachmentSet = NetworkAttachmentSet()
    ) async throws -> VMDefinition {
        let operation = OperationRecord(vmID: desired.id, kind: "devices.liveShareUpdate")
        try journal.append(operation)
        do {
            let previous = try repository.load(bundleRoot: bundleRoot)
            if previous.adapters != desired.adapters {
                try await runtime.updateNetworkAttachments(desired.adapters, attachments: networkAttachments)
            }
            if previous.shares != desired.shares {
                try await runtime.updateDirectoryShares(desired.shares)
            }
            var committed = desired
            committed.revision += 1
            try repository.save(committed, bundleRoot: bundleRoot)
            let record = try catalog.vm(id: desired.id)
            try catalog.upsert(CatalogVMRecord(
                definition: committed,
                bundlePath: record?.bundlePath ?? bundleRoot.path,
                updatedAt: Date()
            ))
            try journal.finish(id: operation.id, outcome: .succeeded)
            return committed
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "liveDeviceUpdateFailed",
                errorDetail: error.localizedDescription
            )
            throw error
        }
    }

    /// Stages a deferred (boot-only) configuration change with an explicit
    /// journal record; it takes effect when the VM is next loaded.
    @discardableResult
    public func stageForNextBoot(_ desired: VMDefinition, bundleRoot: URL) throws -> VMDefinition {
        let operation = OperationRecord(vmID: desired.id, kind: "devices.deferred")
        try journal.append(operation)
        do {
            var committed = desired
            committed.revision += 1
            try repository.save(committed, bundleRoot: bundleRoot)
            let record = try catalog.vm(id: desired.id)
            try catalog.upsert(CatalogVMRecord(
                definition: committed,
                bundlePath: record?.bundlePath ?? bundleRoot.path,
                updatedAt: Date()
            ))
            try journal.finish(id: operation.id, outcome: .succeeded)
            return committed
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "manifestWriteFailed",
                errorDetail: error.localizedDescription
            )
            throw error
        }
    }

    /// Attaches a file-backed USB mass storage device to a running VM.
    @discardableResult
    public func attachUSBMassStorage(
        vmID: UUID,
        diskURL: URL,
        readOnly: Bool,
        runtime: any DeviceRuntime
    ) async throws -> UUID {
        let operation = OperationRecord(vmID: vmID, kind: "devices.usbAttach")
        try journal.append(operation)
        do {
            let uuid = try await runtime.attachUSBMassStorage(diskURL: diskURL, readOnly: readOnly)
            try journal.finish(id: operation.id, outcome: .succeeded)
            return uuid
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "usbAttachFailed",
                errorDetail: error.localizedDescription
            )
            throw error
        }
    }

    /// Detaches a USB mass storage device. On failure the device remains
    /// attached and the error is surfaced to the user (safe-eject in guest).
    public func detachUSBMassStorage(
        vmID: UUID,
        uuid: UUID,
        runtime: any DeviceRuntime
    ) async throws {
        let operation = OperationRecord(vmID: vmID, kind: "devices.usbDetach")
        try journal.append(operation)
        do {
            try await runtime.detachUSBMassStorage(uuid: uuid)
            try journal.finish(id: operation.id, outcome: .succeeded)
        } catch {
            try? journal.finish(
                id: operation.id,
                outcome: .failed,
                errorCategory: "usbDetachFailed",
                errorDetail: error.localizedDescription
            )
            throw error
        }
    }
}
