import Foundation
import Domain
import Storage
import AppleBackend

/// Resolves the artifact URLs referenced by a manifest from its bundle and
/// the ISO catalog. Shared by creation and lifecycle so both use one mapping.
public func resolveVMArtifacts(
    definition: VMDefinition,
    layout: BundleLayout,
    isoURL: URL?,
    additionalISOURLs: [URL] = [],
    networkAttachments: NetworkAttachmentSet = NetworkAttachmentSet()
) -> ResolvedArtifacts {
    var diskURLs: [UUID: URL] = [:]
    for disk in definition.disks {
        diskURLs[disk.diskID] = layout.diskURL(diskID: disk.diskID)
    }
    let efiURL = definition.boot.efiVariablesPath.map { layout.resolve($0) }
    let hardwareData = try? Data(contentsOf: layout.hardwareModelURL)
    let identifierData = try? Data(contentsOf: layout.machineIdentifierURL)

    return ResolvedArtifacts(
        bootISOURL: isoURL,
        additionalISOURLs: additionalISOURLs,
        diskURLs: diskURLs,
        efiVariablesURL: efiURL,
        consoleLogURL: layout.root.appendingPathComponent("console.log"),
        macHardwareModel: hardwareData,
        macMachineIdentifier: identifierData,
        auxiliaryStorageURL: layout.auxiliaryStorageURL,
        networkAttachments: networkAttachments
    )
}
