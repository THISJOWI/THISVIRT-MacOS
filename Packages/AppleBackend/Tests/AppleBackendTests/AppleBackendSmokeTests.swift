import AppleBackend
import Testing

/// Placeholder smoke test until Phase 3 lands `VZConfigurationBuilder` tests
/// (plan §8 — AppleBackend: "Builder tests and real-host smoke tests").
struct AppleBackendSmokeTests {
    @Test("Backend module is linkable")
    func moduleIsLinkable() {
        #expect(AppleBackendModule.name == "AppleBackend")
    }
}
