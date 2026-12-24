/// Runtime state model (plan §9).
///
/// Observed states come from backend callbacks and operation results only.
/// A failed operation may leave the VM running, so the UI refreshes observed
/// state before presenting recovery actions (plan §9).

/// States observed from the backend.
public enum RuntimeState: String, Codable, CaseIterable, Sendable {
    case stopped
    case starting
    case running
    case pausing
    case paused
    case resuming
    case stopping
    case saving
    case restoring
    case failed
}

/// State the user asked for. Kept separate from `RuntimeState` so a failed
/// operation can be reported without corrupting the desired configuration.
public enum DesiredState: String, Codable, CaseIterable, Sendable {
    case stopped
    case running
    case paused
    case saved
}

/// Structured outcome of a lifecycle operation (plan §4 — record operation
/// IDs and outcomes).
public enum OperationOutcome: String, Codable, Sendable {
    case succeeded
    case failed
    case cancelled
}
