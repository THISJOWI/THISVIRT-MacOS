import AppleBackend

/// Apple Virtualization adapter (plan §7, §8).
///
/// Phase 1 scaffold. Phase 3 adds `VZConfigurationBuilder` (domain definition
/// → `VZVirtualMachineConfiguration` with field-specific validation errors),
/// Phase 4 adds `VZRuntime` (state mapping, command serialization, delegate
/// callbacks bridged to the VZ queue). All Apple types stay inside this
/// package; the application layer only sees the `VMRuntime` interface.
public enum AppleBackendModule {
    public static let name = "AppleBackend"
}
