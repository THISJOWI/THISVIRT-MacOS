import Foundation

/// Marker for a backend-provided console attachment surface.
///
/// Platform view types stay in their concrete backend package; Application only
/// transports the opaque capability and App binds it to a view
/// (architecture plan §14 "A console provider is a separate optional interface").
public protocol VMConsoleAttachment: AnyObject, Sendable {}
