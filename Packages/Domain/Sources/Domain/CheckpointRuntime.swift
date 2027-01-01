import Foundation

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

extension CheckpointBackendError: LocalizedError {
    public var errorDescription: String? { description }
}

/// Saved-session operations exposed to the application layer without platform
/// types in the signature (plan §13, §18 Phase 9).
public protocol CheckpointRuntime: AnyObject, Sendable {
    func validateSaveRestoreSupport() async throws
    func saveMachineState(to url: URL) async throws
    func restoreMachineState(from url: URL) async throws
    func currentState() async -> RuntimeState
}
