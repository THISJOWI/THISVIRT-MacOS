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
    private var replies: [String: CheckedContinuation<Void, Error>] = [:]
    private var outputBuffer = Data()
    private var hotDevices: [UUID: String] = [:]
    private var pendingDetach: Set<UUID> = []
    private var activeAdapters: [NetworkAdapter]
    private var adapterDevices: [UUID: String] = [:]
    public let frameURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("thisvirt-frame-\(UUID().uuidString).ppm")

    public init(definition: VMDefinition, artifacts: ResolvedArtifacts,
                event: @escaping @Sendable (RuntimeEvent) -> Void) {
        self.definition = definition
        self.activeAdapters = definition.adapters
        self.adapterDevices = Dictionary(uniqueKeysWithValues: definition.adapters.enumerated().map {
            ($0.element.id, "nic\($0.offset)")
        })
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
        let configuredAdapters = lock.withLock { activeAdapters }
        guard definition.shares.isEmpty,
              configuredAdapters.allSatisfy({ $0.mode == .nat || $0.mode == .none }),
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
            "-device", "usb-tablet",
            "-display", "none", "-qmp", "stdio",
            "-serial", "none", "-net", "none"
        ]
        if case .iso = definition.boot.source {
            guard let iso = artifacts.bootISOURL else { throw QEMUError("Installation ISO is missing.") }
            args += ["-drive", "if=none,id=install,format=raw,media=cdrom,readonly=on,file=\(path(iso))",
                     "-device", "usb-storage,drive=install,bootindex=1"]
        }
        for (i, iso) in artifacts.additionalISOURLs.enumerated() {
            args += ["-drive", "if=none,id=extraISO\(i),format=raw,media=cdrom,readonly=on,file=\(path(iso))",
                     "-device", "usb-storage,drive=extraISO\(i)"]
        }
        for (i, disk) in definition.disks.enumerated() {
            guard let url = artifacts.diskURLs[disk.diskID] else { throw QEMUError("Disk image is missing.") }
            args += ["-drive", "if=none,id=d\(i),format=raw,file=\(path(url))" + (disk.readOnly ? ",readonly=on" : ""),
                     "-device", "nvme,drive=d\(i),serial=THISVIRT\(i),bootindex=\(i + 2)"]
        }
        for (i, adapter) in configuredAdapters.enumerated() {
            args += ["-netdev", "user,id=n\(i)", "-device", "usb-net,id=nic\(i),netdev=n\(i)" + (adapter.macAddress.map { ",mac=\($0)" } ?? "")]
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = bin
        process.arguments = args
        process.standardInput = pipe
        let output = Pipe()
        // Drain QMP replies and asynchronous events so the child never blocks.
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            else { self?.receive(data) }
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
            adapterDevices = Dictionary(uniqueKeysWithValues: configuredAdapters.enumerated().map {
                ($0.element.id, "nic\($0.offset)")
            })
            child = process
            monitor = pipe.fileHandleForWriting
            state = .running
        }
        try qmp(["execute": "qmp_capabilities"])
        let adapters = lock.withLock { activeAdapters }
        for (i, adapter) in adapters.enumerated() where adapter.mode == .none {
            try await request("set_link", arguments: ["name": "nic\(i)", "up": false])
        }
        try await Task.sleep(nanoseconds: 600_000_000)
        if await currentState() != .running { throw QEMUError("QEMU failed to start. See qemu.log in the VM bundle.") }
    }

    private func exited(_ process: Process) {
        let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
            let pending = Array(replies.values)
            replies.removeAll()
            outputBuffer.removeAll()
            hotDevices.removeAll()
            pendingDetach.removeAll()
            return pending
        }
        for reply in pending { reply.resume(throwing: QEMUError("QEMU stopped.")) }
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

    private func receive(_ data: Data) {
        let messages: [Data] = lock.withLock {
            outputBuffer.append(data)
            var lines: [Data] = []
            while let end = outputBuffer.firstIndex(of: 10) {
                lines.append(Data(outputBuffer[..<end]))
                outputBuffer.removeSubrange(...end)
            }
            return lines
        }
        for line in messages {
            guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let id = json["id"] as? String else { continue }
            let continuation = lock.withLock { replies.removeValue(forKey: id) }
            if let error = json["error"] as? [String: Any] {
                continuation?.resume(throwing: QEMUError(error["desc"] as? String ?? "QEMU device operation failed."))
            } else {
                continuation?.resume()
            }
        }
    }

    private func request(_ command: String, arguments: [String: Any]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let id = UUID().uuidString
            do {
                let data = try JSONSerialization.data(withJSONObject: [
                    "execute": command, "arguments": arguments, "id": id
                ]) + Data([10])
                try lock.withLock {
                    guard let monitor, child?.isRunning == true else { throw QEMUError("QEMU is stopped.") }
                    replies[id] = continuation
                    do { try monitor.write(contentsOf: data) }
                    catch { replies.removeValue(forKey: id); throw error }
                }
            } catch { continuation.resume(throwing: error) }
        }
    }

    public func attachMedia(url: URL, readOnly: Bool) async throws -> UUID {
        let uuid = UUID()
        // QEMU limits block node names to 31 bytes.
        let node = "m" + String(uuid.uuidString.replacingOccurrences(of: "-", with: "").prefix(28))
        let device = "dev" + uuid.uuidString.replacingOccurrences(of: "-", with: "")
        let isISO = url.pathExtension.lowercased() == "iso"
        let bridge = "usb" + uuid.uuidString.replacingOccurrences(of: "-", with: "")
        try await request("blockdev-add", arguments: [
            "driver": "raw", "node-name": node, "read-only": isISO || readOnly,
            "file": ["driver": "file", "filename": url.path, "read-only": isISO || readOnly]
        ])
        do {
            // USB mass storage uses the guest's USB storage driver, whereas
            // the virtio SCSI controller may need a separate Windows driver.
            try await request("device_add", arguments: ["driver": "usb-bot", "id": bridge])
            try await request("device_add", arguments: [
                "driver": isISO ? "scsi-cd" : "scsi-hd", "id": device, "drive": node,
                "bus": bridge + ".0"
            ])
            lock.withLock { hotDevices[uuid] = device + ":" + node + ":" + bridge }
        } catch {
            try? await request("device_del", arguments: ["id": bridge])
            try? await request("blockdev-del", arguments: ["node-name": node])
            throw error
        }
        return uuid
    }

    public func detachMedia(_ uuid: UUID) async throws {
        guard let entry = lock.withLock({ hotDevices[uuid] }) else {
            throw DeviceBackendError.usbDeviceNotFound(uuid)
        }
        let parts = entry.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if !lock.withLock({ pendingDetach.contains(uuid) }) {
            try await request("device_del", arguments: ["id": parts[0]])
            _ = lock.withLock { pendingDetach.insert(uuid) }
        }
        // Device removal is asynchronous in QEMU. Wait until the block node
        // is released before forgetting the attachment.
        for _ in 0..<50 {
            do {
                try await request("blockdev-del", arguments: ["node-name": parts[1]])
                if parts.count > 2, !parts[2].isEmpty {
                    try? await request("device_del", arguments: ["id": parts[2]])
                }
                lock.withLock {
                    hotDevices.removeValue(forKey: uuid)
                    pendingDetach.remove(uuid)
                }
                return
            } catch {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        throw QEMUError("QEMU is still ejecting this device. Try again after the guest releases it.")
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

    /// Forward physical key transitions so the guest can apply its keyboard layout.
    public func keyboardKey(_ qcode: String, down: Bool) {
        let event: [String: Any] = [
            "type": "key",
            "data": ["down": down, "key": ["type": "qcode", "data": qcode]]
        ]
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

extension WindowsQEMU: DeviceRuntime {
    public func attachUSBMassStorage(diskURL: URL, readOnly: Bool) async throws -> UUID {
        try await attachMedia(url: diskURL, readOnly: readOnly)
    }
    public func detachUSBMassStorage(uuid: UUID) async throws { try await detachMedia(uuid) }
    public func attachedUSBDevices() async -> [UUID] { lock.withLock { Array(hotDevices.keys) } }
    public func updateNetworkAttachments(_ adapters: [NetworkAdapter], attachments: NetworkAttachmentSet) async throws {
        let previous = lock.withLock { activeAdapters }
        guard Array(adapters.prefix(previous.count)).map(\.id) == previous.map(\.id),
              zip(previous, adapters).allSatisfy({ $0.macAddress == $1.macAddress }),
              adapters.allSatisfy({ ($0.mode == .nat || $0.mode == .none) && $0.networkID == nil })
        else { throw DeviceBackendError.liveUpdateUnsupported }
        var changed: [NetworkAdapter] = []
        var added: [(UUID, String, String)] = []
        do {
            for i in previous.indices where previous[i].mode != adapters[i].mode {
                guard i < previous.count,
                      let device = lock.withLock({ adapterDevices[previous[i].id] })
                else { continue }
                try await request("set_link", arguments: ["name": device, "up": adapters[i].mode == .nat])
                changed.append(previous[i])
            }
            for adapter in adapters.dropFirst(previous.count) {
                let suffix = adapter.id.uuidString.replacingOccurrences(of: "-", with: "")
                let device = "nic" + suffix
                let netdev = "net" + suffix
                try await request("netdev_add", arguments: ["type": "user", "id": netdev])
                do {
                    var args: [String: Any] = ["driver": "usb-net", "id": device, "netdev": netdev]
                    if let mac = adapter.macAddress { args["mac"] = mac }
                    try await request("device_add", arguments: args)
                } catch {
                    try? await request("netdev_del", arguments: ["id": netdev])
                    throw error
                }
                added.append((adapter.id, device, netdev))
                if adapter.mode == .none {
                    try await request("set_link", arguments: ["name": device, "up": false])
                }
            }
        } catch {
            for (_, device, netdev) in added.reversed() {
                try? await request("device_del", arguments: ["id": device])
                try? await request("netdev_del", arguments: ["id": netdev])
            }
            for adapter in changed {
                if let device = lock.withLock({ adapterDevices[adapter.id] }) {
                    try? await request("set_link", arguments: ["name": device, "up": adapter.mode == .nat])
                }
            }
            throw error
        }
        lock.withLock {
            for (id, device, _) in added { adapterDevices[id] = device }
            activeAdapters = adapters
        }
    }
    public func updateDirectoryShares(_ shares: [DirectoryShare]) async throws {
        throw DeviceBackendError.liveUpdateUnsupported
    }
}
