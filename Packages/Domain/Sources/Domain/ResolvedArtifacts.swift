import Foundation

/// Opaque backend-owned attachment handle keyed by `NetworkAdapter.id`.
///
/// Concrete backends wrap their framework attachment here and downcast it
/// inside their own boundary; Domain and Application never import those
/// frameworks (architecture plan §14 contract rules).
public struct BackendAttachment: @unchecked Sendable {
    public let rawValue: Any

    public init(_ rawValue: Any) {
        self.rawValue = rawValue
    }
}

public struct BackendAttachmentSet: @unchecked Sendable {
    public var attachments: [UUID: BackendAttachment]

    public init(_ attachments: [UUID: BackendAttachment] = [:]) {
        self.attachments = attachments
    }

    public subscript(id: UUID) -> BackendAttachment? {
        attachments[id]
    }

    public func value<T>(for id: UUID, as type: T.Type = T.self) -> T? {
        attachments[id]?.rawValue as? T
    }

    public var isEmpty: Bool { attachments.isEmpty }
}

/// External and bundle-owned artifacts needed to construct a backend runtime
/// (plan §8, §9). Apple types never appear in `Domain`; resolution happens from
/// a bundle layout and ISO catalog lookup at the boundary.
public struct ResolvedArtifacts: Sendable {
    public var bootISOURL: URL?
    public var additionalISOURLs: [URL]
    /// Keyed by `DiskAttachment.diskID`.
    public var diskURLs: [UUID: URL]
    public var efiVariablesURL: URL?
    /// Where the guest serial console is appended. `nil` disables the console port.
    public var consoleLogURL: URL?
    /// macOS guest platform artifacts derived from a compatible restore image.
    public var macHardwareModel: Data?
    public var macMachineIdentifier: Data?
    public var auxiliaryStorageURL: URL?
    /// Backend-owned attachments for bridged / vmnet adapters, keyed by
    /// `NetworkAdapter.id` (created in the VM-owning process).
    public var networkAttachments: BackendAttachmentSet

    public init(
        bootISOURL: URL? = nil,
        additionalISOURLs: [URL] = [],
        diskURLs: [UUID: URL] = [:],
        efiVariablesURL: URL? = nil,
        consoleLogURL: URL? = nil,
        macHardwareModel: Data? = nil,
        macMachineIdentifier: Data? = nil,
        auxiliaryStorageURL: URL? = nil,
        networkAttachments: BackendAttachmentSet = BackendAttachmentSet()
    ) {
        self.bootISOURL = bootISOURL
        self.additionalISOURLs = additionalISOURLs
        self.diskURLs = diskURLs
        self.efiVariablesURL = efiVariablesURL
        self.consoleLogURL = consoleLogURL
        self.macHardwareModel = macHardwareModel
        self.macMachineIdentifier = macMachineIdentifier
        self.auxiliaryStorageURL = auxiliaryStorageURL
        self.networkAttachments = networkAttachments
    }
}
