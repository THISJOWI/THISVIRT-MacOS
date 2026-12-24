import Foundation
import Observation

/// Dependency assembly for the application layer (plan §7, §8 — App/Composition).
///
/// Phase 1 owns only the shell. Each phase registers its services here:
/// Phase 2 adds the manifest repository, catalog store and operation journal;
/// Phase 3 adds the creation workflow; Phase 4 the runtime adapter; and so on.
/// Keeping assembly in one place preserves the boundary between UI and packages.
@MainActor
final class AppEnvironment: Observable {

    static func make() -> AppEnvironment {
        AppEnvironment()
    }

    private init() {}
}
