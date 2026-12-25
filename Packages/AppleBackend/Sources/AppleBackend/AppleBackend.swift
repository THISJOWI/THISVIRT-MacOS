/// Apple Virtualization adapter (plan §7, §8).
///
/// `VZConfigurationBuilder` translates `VMDefinition` values into
/// `VZVirtualMachineConfiguration` with field-specific validation errors,
/// `VZMachine` owns every VZ object on a dedicated serial queue, and
/// `VZEFIVariableStoreFactory` / `VZMacOSRestoreImageInspector` provide the
/// platform artifacts needed during VM creation. All Apple types stay inside
/// this package; the application layer only sees domain values and the
/// `VMRuntime` interface.
public enum AppleBackendModule {
    public static let name = "AppleBackend"
}
