import Foundation
import Darwin
import Domain

/// Allocated resources for one managed VM (plan §8 Monitoring: "Host process
/// metrics, uptime and allocation summaries").
public struct AllocatedVM: Sendable, Equatable {
    public var id: UUID
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var state: RuntimeState

    public init(id: UUID, cpuCount: Int, memoryBytes: UInt64, state: RuntimeState = .stopped) {
        self.id = id
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.state = state
    }
}

public struct AllocationSummary: Codable, Equatable, Sendable {
    public var vmCount: Int
    public var runningCount: Int
    public var allocatedCPUCount: Int
    public var allocatedMemoryBytes: UInt64
}

/// One host sample. `cpuUsagePercent` is `nil` when no prior sample exists or
/// CPU counters reset (e.g. after sleep) — never a fabricated 0% or 100%.
public struct HostSample: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var cpuUsagePercent: Double?
    public var physicalMemoryBytes: UInt64
    public var freeMemoryBytes: UInt64?
    public var uptimeSeconds: TimeInterval
    public var allocation: AllocationSummary?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        cpuUsagePercent: Double?,
        physicalMemoryBytes: UInt64,
        freeMemoryBytes: UInt64?,
        uptimeSeconds: TimeInterval,
        allocation: AllocationSummary? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.cpuUsagePercent = cpuUsagePercent
        self.physicalMemoryBytes = physicalMemoryBytes
        self.freeMemoryBytes = freeMemoryBytes
        self.uptimeSeconds = uptimeSeconds
        self.allocation = allocation
    }
}

public enum HostSamplerError: Error, CustomStringConvertible, Equatable, Sendable {
    case countersUnavailable(String)

    public var description: String {
        switch self {
        case .countersUnavailable(let detail): "Host metrics unavailable: \(detail)"
        }
    }
}

/// Samples host CPU/memory/uptime and summarizes VM allocations.
public actor HostSampler {
    private var previousCPU: (user: UInt64, system: UInt64, idle: UInt64)?

    public init() {}

    public func sample(allocatedVMs: [AllocatedVM] = []) throws -> HostSample {
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        var cpuInfo = host_cpu_load_info_data_t()
        let status = withUnsafeMutablePointer(to: &cpuInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { buffer in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, buffer, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            throw HostSamplerError.countersUnavailable("host_statistics returned \(status)")
        }

        let user = UInt64(cpuInfo.cpu_ticks.0)
        let system = UInt64(cpuInfo.cpu_ticks.1)
        let idle = UInt64(cpuInfo.cpu_ticks.2)
        let usage = Self.cpuPercent(previous: previousCPU, user: user, system: system, idle: idle)
        previousCPU = (user, system, idle)

        var vmStats = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let vmStatus = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { buffer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, buffer, &vmCount)
            }
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let freeMemory: UInt64?
        if vmStatus == KERN_SUCCESS, pageSize > 0, vmStats.free_count >= 0 {
            freeMemory = UInt64(vmStats.free_count) * UInt64(pageSize)
        } else {
            freeMemory = nil
        }

        var uptime = timespec()
        clock_gettime(CLOCK_UPTIME_RAW, &uptime)

        let running = allocatedVMs.filter {
            switch $0.state {
            case .stopped, .failed: false
            default: true
            }
        }
        let summary = AllocationSummary(
            vmCount: allocatedVMs.count,
            runningCount: running.count,
            allocatedCPUCount: running.reduce(0) { $0 + $1.cpuCount },
            allocatedMemoryBytes: running.reduce(UInt64(0)) { $0 + $1.memoryBytes }
        )

        return HostSample(
            cpuUsagePercent: usage,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            freeMemoryBytes: freeMemory,
            uptimeSeconds: TimeInterval(uptime.tv_sec) + Double(uptime.tv_nsec) / 1_000_000_000,
            allocation: summary
        )
    }

    /// Pure CPU-usage calculation, isolated for regression tests.
    public static func cpuPercent(
        previous: (user: UInt64, system: UInt64, idle: UInt64)?,
        user: UInt64,
        system: UInt64,
        idle: UInt64
    ) -> Double? {
        guard let previous,
              user >= previous.user, system >= previous.system, idle >= previous.idle else {
            return nil // missing sample or counter reset (unchecked subtraction would trap)
        }
        let activeDelta = (user - previous.user) + (system - previous.system)
        let idleDelta = idle - previous.idle
        let total = activeDelta + idleDelta
        guard total > 0 else { return nil }
        return min(100, max(0, Double(activeDelta) * 100 / Double(total)))
    }
}
