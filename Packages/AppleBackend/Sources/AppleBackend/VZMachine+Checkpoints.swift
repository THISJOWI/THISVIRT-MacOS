import Foundation
import Domain
@preconcurrency import Virtualization

public enum CheckpointBackendError: Error, CustomStringConvertible, Equatable, Sendable {
    case saveRestoreUnsupported(String)
    case invalidState(String)

    public var description: String {
        switch self {
        case .saveRestoreUnsupported(let detail): "Save/restore is not supported for this configuration: \(detail)"
        case .invalidState(let detail): detail
        }
    }
}

/// Saved-session operations exposed to the application layer without Apple
/// types in the signature (plan §13, §18 Phase 9).
public protocol CheckpointRuntime: AnyObject, Sendable {
    func validateSaveRestoreSupport() async throws
    func saveMachineState(to url: URL) async throws
    func restoreMachineState(from url: URL) async throws
    func currentState() async -> RuntimeState
}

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
