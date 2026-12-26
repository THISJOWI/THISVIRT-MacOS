import Foundation
import Domain
import Persistence
import Activity
import Storage
import AppleBackend
import Installation
import Application

/// Real-host smoke test for Phase 3 (plan §18: "Install and reboot supported
/// guests; failed creation cleans staging").
///
/// Creates a real VM bundle from an ARM64 ISO, validates the resulting VZ
/// configuration in an entitled process, boots the ISO guest, stops it, then
/// ejects the installation medium and validates/boots the disk-only
/// configuration. Prints timestamped evidence; exits 0 on success.
///
/// Usage:
///   vm-creation-smoke --library <dir> --iso <path> [--seconds 12]
///                    [--disk-gb 8] [--name Smoke-Linux] [--validate-only]
@main
struct VMCreationSmoke {
    static func main() async {
        do {
            let options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
            let code = try await run(options)
            exit(code)
        } catch {
            log("error: \(error)")
            exit(70)
        }
    }

    private static func run(_ options: Options) async throws -> Int32 {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: options.library, withIntermediateDirectories: true)
        let catalogDir = options.library.appendingPathComponent(".catalog")
        let catalog = try CatalogStore(directory: catalogDir)
        let coordinator = VMCreationCoordinator(catalog: catalog, libraryRoot: options.library)
        let isoURL = URL(fileURLWithPath: options.iso).standardizedFileURL

        log("host: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        log("library: \(options.library.path)")
        log("iso: \(isoURL.path)")
        log("iso size: \(try fileManager.attributesOfItem(atPath: isoURL.path)[.size] ?? 0) bytes")

        let isoRecord = try coordinator.isoCatalog.addISO(at: isoURL)
        log("iso catalog id: \(isoRecord.id.uuidString)")

        let request = CreationRequest(
            name: options.name,
            guest: GuestProfile(kind: .linux, label: "ARM64 Linux (ISO install)"),
            cpuCount: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            bootSource: .iso(isoRecord.id),
            isoURL: isoURL,
            diskSizeBytes: UInt64(options.diskGB) * 1024 * 1024 * 1024,
            libraryRoot: options.library
        )
        let preflight = await coordinator.validate(request: request)
            .filter { $0.severity == .error }
        guard preflight.isEmpty else {
            log("preflight FAILED: \(preflight.map { "\($0.field): \($0.message)" })")
            return 2
        }
        log("preflight: OK")

        let created = try await coordinator.create(request)
        log("bundle: \(created.layout.root.path)")
        log("manifest: revision \(created.definition.revision), schema \(created.definition.schemaVersion)")
        log("artifacts: disk \(created.definition.disks.count), efi \(created.definition.boot.efiVariablesPath ?? "none")")
        log("journal: \(created.operationID.uuidString) -> succeeded")

        // Real VZ validation in an entitled process — this is the check that
        // unit tests cannot perform when the runner is unsigned.
        let isoArtifacts = coordinator.resolveArtifacts(
            definition: created.definition,
            layout: created.layout
        )
        let isoConfig = try coordinator.builder.build(
            definition: created.definition,
            artifacts: isoArtifacts
        )
        try isoConfig.validate()
        log("VZ validate (ISO boot): OK")

        if options.validateOnly {
            log("result: VALIDATE_ONLY_OK")
            return 0
        }

        // Phase 4 real-host lifecycle evidence through the serialized
        // coordinator (start → pause → resume → requestStop → forceStop).
        let lifecycle = VMLifecycleCoordinator(
            journal: coordinator.journal,
            makeRuntime: { definition, artifacts, onEvent in
                let configuration = try VZConfigurationBuilder().build(
                    definition: definition,
                    artifacts: artifacts
                )
                return VZMachine(configuration: configuration, onEvent: onEvent)
            },
            onUpdate: { snapshot, event in
                if let event { log("delegate: \(describe(event))") }
                log("observed: \(snapshot.state.rawValue) (desired \(snapshot.desiredState.rawValue))")
            }
        )
        _ = try await lifecycle.load(
            vmID: created.definition.id,
            bundleRoot: created.layout.root,
            isoURL: isoURL
        )

        log("lifecycle start")
        let started = try await lifecycle.execute(.start, vmID: created.definition.id)
        log("after start: \(started.state.rawValue)")
        try await Task.sleep(nanoseconds: UInt64(options.seconds) * 1_000_000_000)

        let paused = try await lifecycle.execute(.pause, vmID: created.definition.id)
        log("after pause: \(paused.state.rawValue)")
        let resumed = try await lifecycle.execute(.resume, vmID: created.definition.id)
        log("after resume: \(resumed.state.rawValue)")

        // Rocky's boot menu has no ACPI shutdown handler; a timeout here is
        // expected and must be recovered only by an explicit force stop.
        do {
            let stopped = try await lifecycle.execute(.requestStop(timeout: 2), vmID: created.definition.id)
            log("after requestStop: \(stopped.state.rawValue)")
        } catch {
            log("requestStop: \(error) — explicit force stop follows")
        }
        let forced = try await lifecycle.execute(.forceStop, vmID: created.definition.id)
        log("after forceStop: \(forced.state.rawValue)")

        // Eject installation media and verify the disk-only boot configuration.
        let diskDefinition = try coordinator.completeInstallation(vmID: created.definition.id)
        log("completeInstallation: boot.source = disk, revision \(diskDefinition.revision)")
        let diskArtifacts = coordinator.resolveArtifacts(definition: diskDefinition, layout: created.layout)
        let diskIssues = coordinator.builder.validate(definition: diskDefinition, artifacts: diskArtifacts)
            .filter { $0.severity == .error }
        guard diskIssues.isEmpty else {
            log("disk boot validation FAILED: \(diskIssues.map { "\($0.field): \($0.message)" })")
            return 3
        }
        let diskConfig = try coordinator.builder.build(definition: diskDefinition, artifacts: diskArtifacts)
        try diskConfig.validate()
        log("VZ validate (disk boot): OK")

        try await lifecycle.unload(vmID: created.definition.id)
        _ = try await lifecycle.load(
            vmID: created.definition.id,
            bundleRoot: created.layout.root,
            isoURL: nil
        )
        let diskStarted = try await lifecycle.execute(.start, vmID: created.definition.id)
        log("disk boot: state \(diskStarted.state.rawValue)")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        if (await lifecycle.snapshot(vmID: created.definition.id))?.state != .stopped {
            _ = try await lifecycle.execute(.forceStop, vmID: created.definition.id)
        }
        log("disk boot: stopped")

        let records = try coordinator.journal.records(vmID: created.definition.id, limit: 50)
        log("journal entries: \(records.reversed().map { "\($0.kind)=\($0.status.rawValue)" }.joined(separator: ", "))")
        log("result: OK")
        return 0
    }

    private static func describe(_ event: RuntimeEvent) -> String {
        switch event {
        case .state(let state, let error):
            return "state \(state.rawValue)\(error.map { " (\($0))" } ?? "")"
        case .attachmentDisconnected(let detail):
            return "attachment disconnected: \(detail)"
        }
    }

    private static func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        print("[\(formatter.string(from: Date()))] \(message)")
        fflush(stdout)
    }
}

private struct Options {
    var library: URL
    var iso: String
    var seconds = 8
    var diskGB = 4
    var name = "Smoke-Linux"
    var validateOnly = false

    static let usage = """
    usage: vm-creation-smoke --library <dir> --iso <path> [--seconds <n>]
                             [--disk-gb <n>] [--name <name>] [--validate-only]
    """

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options(library: URL(fileURLWithPath: "/"), iso: "")
        var library: URL?
        var iso: String?
        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw SmokeError.message("missing value for \(flag)") }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--library": library = URL(fileURLWithPath: try value(for: argument))
            case "--iso": iso = try value(for: argument)
            case "--seconds": options.seconds = Int(try value(for: argument)) ?? options.seconds
            case "--disk-gb": options.diskGB = Int(try value(for: argument)) ?? options.diskGB
            case "--name": options.name = try value(for: argument)
            case "--validate-only": options.validateOnly = true
            default: throw SmokeError.message("unknown argument: \(argument)\n\(usage)")
            }
            index += 1
        }
        guard let library, let iso else {
            throw SmokeError.message("--library and --iso are required\n\(usage)")
        }
        options.library = library
        options.iso = iso
        return options
    }
}

private enum SmokeError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}
