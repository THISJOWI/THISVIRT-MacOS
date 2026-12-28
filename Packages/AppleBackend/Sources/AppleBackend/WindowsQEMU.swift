import Foundation
import Domain

public struct QEMUError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Windows runs with HVF and a native NVMe controller. The monitor is connected
/// only to the child process's pipes; no listening port is opened.
public final class WindowsQEMU: VMRuntime, @unchecked Sendable {
    private let lock = NSLock()
    private let definition: VMDefinition
    private let artifacts: ResolvedArtifacts
    private let event: @Sendable (RuntimeEvent) -> Void
    private var child: Process?
    private var monitor: FileHandle?
    private var state: RuntimeState = .stopped
    public let frameURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("thisvirt-frame-\(UUID().uuidString).ppm")

    public init(definition: VMDefinition, artifacts: ResolvedArtifacts,
                event: @escaping @Sendable (RuntimeEvent) -> Void) {
        self.definition = definition
        self.artifacts = artifacts
        self.event = event
    }

    private func installation() throws -> (URL, URL, URL) {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let bin = URL(fileURLWithPath: prefix + "/bin/qemu-system-aarch64")
            let code = URL(fileURLWithPath: prefix + "/share/qemu/edk2-aarch64-code.fd")
            let vars = URL(fileURLWithPath: prefix + "/share/qemu/edk2-arm-vars.fd")
            if FileManager.default.isExecutableFile(atPath: bin.path),
               FileManager.default.fileExists(atPath: code.path),
               FileManager.default.fileExists(atPath: vars.path) { return (bin, code, vars) }
        }
        throw QEMUError("Install QEMU with Homebrew (brew install qemu).")
    }

    public func start() async throws {
        let (bin, code, template) = try installation()
        guard definition.shares.isEmpty,
              definition.adapters.allSatisfy({ $0.mode == .nat || $0.mode == .none }),
              let root = artifacts.consoleLogURL?.deletingLastPathComponent()
        else { throw QEMUError("Windows QEMU requires a VM bundle with NAT or disconnected networking and no shared folders.") }
        let vars = root.appendingPathComponent("efi/qemu-variables.fd")
        if !FileManager.default.fileExists(atPath: vars.path) {
            try FileManager.default.copyItem(at: template, to: vars)
        }
        func path(_ url: URL) -> String { url.path.replacingOccurrences(of: ",", with: ",,") }
        var args = [
            "-machine", "virt,accel=hvf", "-cpu", "host", "-smp", String(definition.cpuCount),
            "-m", String(definition.memoryBytes / 1048576),
            "-drive", "if=pflash,format=raw,readonly=on,file=\(path(code))",
            "-drive", "if=pflash,format=raw,file=\(path(vars))",
            "-device", "ramfb", "-device", "qemu-xhci", "-device", "usb-kbd",
            "-device", "usb-tablet", "-display", "none", "-qmp", "stdio",
            "-serial", "none", "-net", "none"
        ]
        if case .iso = definition.boot.source {
            guard let iso = artifacts.bootISOURL else { throw QEMUError("Installation ISO is missing.") }
            args += ["-drive", "if=none,id=install,format=raw,media=cdrom,readonly=on,file=\(path(iso))",
                     "-device", "usb-storage,drive=install,bootindex=1"]
        }
        for (i, disk) in definition.disks.enumerated() {
            guard let url = artifacts.diskURLs[disk.diskID] else { throw QEMUError("Disk image is missing.") }
            args += ["-drive", "if=none,id=d\(i),format=raw,file=\(path(url))" + (disk.readOnly ? ",readonly=on" : ""),
                     "-device", "nvme,drive=d\(i),serial=THISVIRT\(i),bootindex=\(i + 2)"]
        }
        for (i, adapter) in definition.adapters.enumerated() where adapter.mode == .nat {
            args += ["-netdev", "user,id=n\(i)", "-device", "usb-net,netdev=n\(i)" + (adapter.macAddress.map { ",mac=\($0)" } ?? "")]
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = bin
        process.arguments = args
        process.standardInput = pipe
        let output = Pipe()
        // Drain QMP replies and asynchronous events so the child never blocks.
        output.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        process.standardOutput = output
        let logURL = root.appendingPathComponent("qemu.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            _ = FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        let log = try FileHandle(forWritingTo: logURL)
        try log.seekToEnd()
        process.standardError = log
        process.terminationHandler = { [weak self] p in self?.exited(p) }
        try lock.withLock {
            guard child == nil else { throw QEMUError("VM already running.") }
            try process.run()
            child = process
            monitor = pipe.fileHandleForWriting
            state = .running
        }
        try qmp(["execute": "qmp_capabilities"])
        try await Task.sleep(nanoseconds: 600_000_000)
        if await currentState() != .running { throw QEMUError("QEMU failed to start. See qemu.log in the VM bundle.") }
    }

    private func exited(_ process: Process) {
        let result: RuntimeEvent? = lock.withLock {
            guard child === process else { return nil }
            let failed = process.terminationStatus != 0 && state != .stopping
            child = nil
            try? monitor?.close()
            monitor = nil
            state = failed ? .failed : .stopped
            return .state(state, error: failed ? "QEMU exited. See qemu.log." : nil)
        }
        if let result { event(result) }
    }

    private func qmp(_ message: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: message) + Data([10])
        try lock.withLock {
            guard let monitor, child?.isRunning == true else { throw QEMUError("QEMU is stopped.") }
            try monitor.write(contentsOf: data)
        }
    }

    /// Keep monitor commands and absolute pointer events on the same QMP pipe.
    public func command(_ command: String) throws {
        try qmp(["execute": "human-monitor-command", "arguments": ["command-line": command]])
    }

    public func movePointer(x: Int, y: Int) {
        let events: [[String: Any]] = [
            ["type": "abs", "data": ["axis": "x", "value": max(0, min(32767, x))]],
            ["type": "abs", "data": ["axis": "y", "value": max(0, min(32767, y))]]
        ]
        try? qmp(["execute": "input-send-event", "arguments": ["events": events]])
    }

    public func pointerButton(_ button: String, down: Bool) {
        guard ["left", "right", "middle", "wheel-up", "wheel-down"].contains(button) else { return }
        let event: [String: Any] = ["type": "btn", "data": ["button": button, "down": down]]
        try? qmp(["execute": "input-send-event", "arguments": ["events": [event]]])
    }

    public func requestFrame() {
        try? command("screendump \(frameURL.path)")
    }

    public func pause() async throws { try command("stop"); lock.withLock { state = .paused } }
    public func resume() async throws { try command("cont"); lock.withLock { state = .running } }
    public func requestStop() throws {
        if lock.withLock({ state == .paused }) { try command("cont"); lock.withLock { state = .running } }
        try command("system_powerdown")
    }
    public func stop() async throws {
        lock.withLock { state = .stopping }
        try command("quit")
        for _ in 0..<100 {
            if lock.withLock({ child == nil }) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw QEMUError("QEMU did not stop.")
    }
    public func currentState() async -> RuntimeState { lock.withLock { state } }
    public func capabilities() async -> RuntimeCapabilities {
        lock.withLock {
            RuntimeCapabilities(canStart: child == nil, canStop: child != nil,
                                canPause: state == .running, canResume: state == .paused,
                                canRequestStop: state == .running || state == .paused)
        }
    }
    deinit { try? FileManager.default.removeItem(at: frameURL) }
}
