import Foundation
import Domain
import AppleBackend
import Storage

/// Assembles concrete backends for tests that exercise the real registry
/// boundary without booting a guest.
enum TestBackendSupport {
    static func makeRegistry() throws -> BackendRegistry {
        let registry = BackendRegistry()
        try registry.register(VZBackendFactory())
        try registry.register(QemuLegacyBackendFactory())
        return registry
    }
}

/// Minimal EFI variable store factory for deterministic unit tests.
struct FileEFIStore: EFIVariableStoreCreating {
    func createEFIVariableStore(at url: URL) throws {
        try Data("efi".utf8).write(to: url)
    }
}
