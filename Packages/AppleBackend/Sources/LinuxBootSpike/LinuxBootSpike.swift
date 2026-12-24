import Foundation
@preconcurrency import Virtualization
/// Linux boot feasibility spike — Phase 1 of the THISVIRT master plan (§5, §18).
///
/// Builds a real `VZVirtualMachineConfiguration` (EFI boot, RAW disk, NAT,
/// virtio serial console), validates it against the framework, boots a guest
/// when media is supplied, and records observed state transitions with
/// timestamps. This is evidence-gathering code, not product code: product
/// configuration building lands in `AppleBackend` during Phase 3.
///
/// Usage:
///   linux-boot-spike [--iso <path>] [--disk <path>] [--seconds <n>]
///                    [--cpus <n>] [--memory-mb <n>] [--disk-gb <n>]
///                    [--validate-only] [--keep]
///
/// Exit codes: 0 success, 64 usage, 2 validation failed, 3 start failed.
@main
struct LinuxBootSpike {

    static func main() async {
        let options: Options
        do {
            options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            fputs("error: \(error)\n\n\(Options.usage)\n", stderr)
            exit(64)
        }

        do {
            let code = try await run(options)
            exit(code)
        } catch {
            fputs("error: \(error)\n", stderr)
            exit(70)
        }
    }

    // MARK: - Run

    private static func run(_ options: Options) async throws -> Int32 {
        let fileManager = FileManager.default
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("thisvirt-linux-boot-spike-\(UUID().uuidString)")
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)

        log("host: \(ProcessInfo.processInfo.operatingSystemVersionString) (\(currentArchitecture()))")
        log("workspace: \(workspace.path)")
        log("cpus: \(options.cpus) memory: \(options.memoryMB) MB disk: \(options.diskGB) GB")

        // 1. Disk image (RAW, size must be a multiple of 512 bytes).
        let diskURL: URL
        if let provided = options.diskPath {
            diskURL = URL(fileURLWithPath: provided)
            guard fileManager.fileExists(atPath: diskURL.path) else {
                throw SpikeError.message("disk image not found: \(diskURL.path)")
            }
            log("disk: using provided image \(diskURL.path)")
        } else {
            diskURL = workspace.appendingPathComponent("disk.raw")
            let bytes = UInt64(options.diskGB) * 1024 * 1024 * 1024
            try createSparseImage(at: diskURL, bytes: bytes)
            log("disk: created sparse RAW image \(diskURL.path) (\(options.diskGB) GB)")
        }

        // 2. EFI variable store (created fresh per VM, kept with the bundle in
        //    the product; temporary here because this is a spike).
        let efiURL = workspace.appendingPathComponent("efi-variables")
        let variableStore = try VZEFIVariableStore(creatingVariableStoreAt: efiURL, options: [])
        log("efi: variable store at \(efiURL.path)")

        // 3. Guest serial console → file, so our logs stay readable.
        let consoleURL = workspace.appendingPathComponent("console.log")
        fileManager.createFile(atPath: consoleURL.path, contents: nil)
        let consoleHandle = try FileHandle(forWritingTo: consoleURL)

        // 4. Configuration.
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = options.cpus
        configuration.memorySize = UInt64(options.memoryMB) * 1024 * 1024

        let bootLoader = VZEFIBootLoader()
        bootLoader.variableStore = variableStore
        configuration.bootLoader = bootLoader

        var storageDevices: [VZStorageDeviceConfiguration] = []
        if let isoPath = options.isoPath {
            let isoURL = URL(fileURLWithPath: isoPath)
            guard fileManager.fileExists(atPath: isoURL.path) else {
                throw SpikeError.message("ISO not found: \(isoURL.path)")
            }
            let isoAttachment = try VZDiskImageStorageDeviceAttachment(url: isoURL, readOnly: true)
            storageDevices.append(VZVirtioBlockDeviceConfiguration(attachment: isoAttachment))
            log("boot media: \(isoURL.path) (read-only)")
        } else {
            log("boot media: none — empty disk, EFI firmware only")
        }
        let diskAttachment = try VZDiskImageStorageDeviceAttachment(
            url: diskURL,
            readOnly: false,
            cachingMode: .cached,
            synchronizationMode: .full
        )
        storageDevices.append(VZVirtioBlockDeviceConfiguration(attachment: diskAttachment))
        configuration.storageDevices = storageDevices

        let networkDevice = VZVirtioNetworkDeviceConfiguration()
        networkDevice.attachment = VZNATNetworkDeviceAttachment()
        configuration.networkDevices = [networkDevice]

        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        let consoleDevice = VZVirtioConsoleDeviceConfiguration()
        let consolePort = VZVirtioConsolePortConfiguration()
        consolePort.isConsole = true
        consolePort.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: nil,
            fileHandleForWriting: consoleHandle
        )
        consoleDevice.ports[0] = consolePort
        configuration.consoleDevices = [consoleDevice]

        // 5. Validate against the framework (the product surfaces these errors
        //    field-specific, plan VM-02).
        do {
            try configuration.validate()
            log("validate: OK")
        } catch {
            log("validate: FAILED — \(error)")
            try? consoleHandle.close()
            if !options.keepWorkspace { try? fileManager.removeItem(at: workspace) }
            return 2
        }

        if options.validateOnly {
            log("validate-only: configuration is valid; not starting a VM")
            try? consoleHandle.close()
            if !options.keepWorkspace { try? fileManager.removeItem(at: workspace) }
            return 0
        }

        // 6. Boot on a dedicated serial queue (plan §7: bridge calls to the
        //    queue required by VZ and keep framework objects there).
        let queue = DispatchQueue(label: "dev.thisvirt.spike")
        let machine = VZVirtualMachine(configuration: configuration, queue: queue)
        let delegate = SpikeDelegate(queue: queue)
        queue.sync { machine.delegate = delegate }

        log("state: \(currentState(machine, on: queue).description) → starting")
        let startedAt = Date()
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    machine.start { result in
                        switch result {
                        case .success: continuation.resume()
                        case .failure(let error): continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } catch {
            log("start: FAILED — \(error)")
            log("result: START_FAILED")
            try? consoleHandle.close()
            if !options.keepWorkspace { try? fileManager.removeItem(at: workspace) }
            return 3
        }

        // 7. Observe state transitions for the requested duration. Every access
        //    to the VM object goes through its serial queue — violating that
        //    contract traps (observed during Phase 1).
        var lastState = currentState(machine, on: queue)
        var runningSince: Date?
        let deadline = Date().addingTimeInterval(TimeInterval(options.seconds))
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
            let state = currentState(machine, on: queue)
            if state != lastState {
                let elapsed = String(format: "%.2f", Date().timeIntervalSince(startedAt))
                log("state: \(lastState.description) → \(state.description) (+\(elapsed)s)")
                if state == .running && runningSince == nil { runningSince = Date() }
                lastState = state
            }
        }

        // 8. Exercise pause/resume/stop when the backend allows it (plan §12
        //    lifecycle contract) — evidence for Phase 4.
        let canPause = queue.sync { machine.canPause }
        if lastState == .running, canPause {
            await perform("pause", machine, on: queue) { machine.pause(completionHandler: $0) }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let canResume = queue.sync { machine.canResume }
        if currentState(machine, on: queue) == .paused, canResume {
            await perform("resume", machine, on: queue) { machine.resume(completionHandler: $0) }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let canStop = queue.sync { machine.canStop }
        if canStop {
            // `stop(completionHandler:)` reports `Error?` rather than a Result.
            let stopError: Error? = await withCheckedContinuation { continuation in
                queue.async {
                    machine.stop { error in continuation.resume(returning: error) }
                }
            }
            if let stopError {
                log("stop: FAILED — \(stopError)")
            } else {
                log("stop: ok")
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        let finalState = currentState(machine, on: queue)
        if let runningSince {
            log(String(format: "running for %.2fs before stop", Date().timeIntervalSince(runningSince)))
        }
        log("final state: \(finalState.description)")

        // 9. Guest serial output as evidence.
        try? consoleHandle.close()
        printConsoleTail(consoleURL)
        log("console log: \(consoleURL.path)")

        if !options.keepWorkspace {
            // Console log is printed above; workspace is spike scratch space.
            try? fileManager.removeItem(at: workspace)
        } else {
            log("workspace kept: \(workspace.path)")
        }

        let reachedRunning = runningSince != nil || finalState == .stopped
        log(reachedRunning ? "result: OK" : "result: DID_NOT_REACH_RUNNING")
        return reachedRunning ? 0 : 3
    }

    // MARK: - Helpers

    private static func currentState(_ machine: VZVirtualMachine, on queue: DispatchQueue) -> VZVirtualMachine.State {
        queue.sync { machine.state }
    }

    private static func perform(
        _ label: String,
        _ machine: VZVirtualMachine,
        on queue: DispatchQueue,
        _ operation: @escaping (@escaping (Result<Void, Error>) -> Void) -> Void
    ) async {
        let error: Error? = await withCheckedContinuation { continuation in
            queue.async {
                operation { result in
                    switch result {
                    case .success: continuation.resume(returning: nil)
                    case .failure(let failure): continuation.resume(returning: failure)
                    }
                }
            }
        }
        if let error {
            log("\(label): FAILED — \(error)")
        } else {
            log("\(label): ok")
        }
    }

    private static func createSparseImage(at url: URL, bytes: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: bytes)
    }

    private static func printConsoleTail(_ url: URL, maxLines: Int = 40) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty
        else {
            log("guest serial: (no output)")
            return
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        log("guest serial (last \(min(maxLines, lines.count)) lines):")
        for line in lines.suffix(maxLines) {
            log("  | \(line)")
        }
    }

    private static func currentArchitecture() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    private static func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:ss.SSS"
        print("[\(formatter.string(from: Date()))] \(message)")
        // Unbuffered: crash evidence must survive a trapped process.
        fflush(stdout)
    }
}

// MARK: - Options

struct Options {
    var isoPath: String?
    var diskPath: String?
    var seconds = 20
    var cpus: Int
    var memoryMB = 2048
    var diskGB = 4
    var validateOnly = false
    var keepWorkspace = false

    static let usage = """
    usage: linux-boot-spike [--iso <path>] [--disk <path>] [--seconds <n>]
                            [--cpus <n>] [--memory-mb <n>] [--disk-gb <n>]
                            [--validate-only] [--keep]
    """

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options(cpus: min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 1)))
        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw SpikeError.message("missing value for \(flag)") }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--iso": options.isoPath = try value(for: argument)
            case "--disk": options.diskPath = try value(for: argument)
            case "--seconds": options.seconds = try Int(try value(for: argument)) ?? options.seconds
            case "--cpus": options.cpus = try Int(try value(for: argument)) ?? options.cpus
            case "--memory-mb": options.memoryMB = try Int(try value(for: argument)) ?? options.memoryMB
            case "--disk-gb": options.diskGB = try Int(try value(for: argument)) ?? options.diskGB
            case "--validate-only": options.validateOnly = true
            case "--keep": options.keepWorkspace = true
            default: throw SpikeError.message("unknown argument: \(argument)")
            }
            index += 1
        }
        return options
    }
}

enum SpikeError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}

// MARK: - Delegate

/// Prints delegate callbacks observed during the spike (plan §10: attachment
/// disconnect events must be surfaced, never silently swallowed).
final class SpikeDelegate: NSObject, VZVirtualMachineDelegate {
    private let queue: DispatchQueue

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        print("delegate: guest did stop")
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        print("delegate: stopped with error — \(error)")
    }

    func virtualMachine(
        _ virtualMachine: VZVirtualMachine,
        networkDevice: VZNetworkDevice,
        attachmentWasDisconnectedWithError error: Error
    ) {
        print("delegate: network attachment disconnected — \(error)")
    }
}

extension VZVirtualMachine.State: @retroactive CustomStringConvertible {
    public var description: String {
        switch self {
        case .stopped: "stopped"
        case .starting: "starting"
        case .running: "running"
        case .pausing: "pausing"
        case .paused: "paused"
        case .resuming: "resuming"
        case .stopping: "stopping"
        case .saving: "saving"
        case .restoring: "restoring"
        case .error: "error"
        @unknown default: "unknown(\(rawValue))"
        }
    }
}
