import Foundation
import Testing
import Domain
@testable import Monitoring

/// Monitoring tests (plan §8: "Counter resets and missing samples").
struct HostSamplerTests {
    @Test("First sample has no CPU percentage and subsequent samples compute usage")
    func cpuUsageFromDeltas() throws {
        #expect(HostSampler.cpuPercent(previous: nil, user: 100, system: 50, idle: 850) == nil)
        let usage = HostSampler.cpuPercent(
            previous: (user: 100, system: 50, idle: 850),
            user: 120, system: 60, idle: 920
        )
        #expect(usage == 30.0)
    }

    @Test("A counter reset produces no fabricated percentage")
    func counterResetIsNil() {
        #expect(HostSampler.cpuPercent(
            previous: (user: 900, system: 100, idle: 5000),
            user: 10, system: 0, idle: 100
        ) == nil)
    }

    @Test("Live host sample includes physical memory, uptime and allocation summary")
    func liveHostSample() async throws {
        let sampler = HostSampler()
        let vms = [
            AllocatedVM(id: UUID(), cpuCount: 2, memoryBytes: 4 * 1024 * 1024 * 1024, state: .running),
            AllocatedVM(id: UUID(), cpuCount: 4, memoryBytes: 8 * 1024 * 1024 * 1024, state: .stopped)
        ]
        let sample = try await sampler.sample(allocatedVMs: vms)
        #expect(sample.physicalMemoryBytes > 0)
        #expect(sample.uptimeSeconds > 0)
        #expect(sample.allocation?.vmCount == 2)
        #expect(sample.allocation?.runningCount == 1)
        #expect(sample.allocation?.allocatedCPUCount == 2)
        #expect(sample.allocation?.allocatedMemoryBytes == UInt64(4) * 1024 * 1024 * 1024)

        _ = try await sampler.sample(allocatedVMs: vms)
    }
}
