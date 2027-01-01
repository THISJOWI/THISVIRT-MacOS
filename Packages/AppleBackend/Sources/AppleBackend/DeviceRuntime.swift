import Domain

/// Runtime device contracts now live in `Domain`; these aliases preserve source
/// compatibility for AppleBackend clients while keeping the boundary clean
/// (architecture plan §14).
public typealias DeviceBackendError = Domain.DeviceBackendError
public typealias DeviceRuntime = Domain.DeviceRuntime
