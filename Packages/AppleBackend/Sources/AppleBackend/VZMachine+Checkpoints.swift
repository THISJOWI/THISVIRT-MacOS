import Foundation
import Domain
@preconcurrency import Virtualization

/// Saved-session contracts now live in `Domain` (plan §13, architecture §14).
public typealias CheckpointBackendError = Domain.CheckpointBackendError
public typealias CheckpointRuntime = Domain.CheckpointRuntime

extension VZMachine: CheckpointRuntime {}

extension VZMachine {
    /// Validates save/restore support for the configuration that created this
    /// VM (macOS 14+, capability register).
    public func validateSaveRestoreSupport() async throws {
        var caught: Error?
        queue.sync {
            do {
                try self.configuration.validateSaveRestoreSupport()
            } catch {
                caught = error
            }
        }
        if let caught { throw CheckpointBackendError.saveRestoreUnsupported(caught.localizedDescription) }
    }

    /// Serializes execution state to `url` on the VM's serial queue.
    public func saveMachineState(to url: URL) async throws {
        let caught: Error? = await withCheckedContinuation { continuation in
            queue.async {
                self.machine.saveMachineStateTo(url: url) { error in
                    continuation.resume(returning: error)
                }
            }
        }
        if let caught { throw caught }
    }

    /// Restores execution state from `url` into this (compatible) VM object.
    public func restoreMachineState(from url: URL) async throws {
        let caught: Error? = await withCheckedContinuation { continuation in
            queue.async {
                self.machine.restoreMachineStateFrom(url: url) { error in
                    continuation.resume(returning: error)
                }
            }
        }
        if let caught { throw caught }
    }
}
