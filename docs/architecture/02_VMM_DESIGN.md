# Custom VMM design

## Execution
Use Hypervisor.framework for CPU execution and guest physical mappings. Apple documents hv_vm_create/destroy, hv_vm_map/unmap/protect, hv_vcpu_create/run/destroy and register/system-register APIs. Verify the arm64 declarations in the selected SDK; x86 examples have different signatures. hv_vm_create creates the VM associated with the current process. The proposed worker owns its VM from creation to teardown.

Each vCPU owns a dedicated OS thread. Apple requires vCPU calls on the creating thread except the documented exit-request operation. Dispatch queues and Swift actors do not guarantee thread identity. The worker accepts commands through a mailbox, requests exit using the documented API, and acknowledges quiescence before changing shared state. Run loops report typed exits to a machine dispatcher. Unknown exits terminate the run with diagnostics.

## Memory and concurrency
Allocate page-aligned ordinary read/write host regions, record guest ranges and backing ownership, then map them into the guest IPA space. **Never use `MAP_JIT` for guest RAM.** An incident on 2027-01-01 showed SPTM panicking with `VIOLATION_ILLEGAL_MAPPING_TYPE` when an `XNU_USER_JIT` page was supplied to an HVF stage-2 mapping. Guest executable permission belongs in the HVF mapping flags; it does not require the host allocation to be JIT memory. Initialize RAM before guest execution and unmap before releasing backing. Validate range arithmetic and SDK alignment requirements. Device DMA uses bounded guest-memory views; MMIO is a separate address range. Resizing and dirty tracking remain future work pending API and guest testing.

Use per-vCPU execution threads, one serialized machine-control path and per-device queue ownership. Device I/O completion must not hold the global machine lock. A pause barrier waits for all vCPUs and in-flight device work; cancellation and timeouts must preserve observed state. Start with one vCPU. SMP requires timer, interrupt routing, PSCI and memory-ordering tests.

## Interrupts and machine
Apple documents hv_gic_create as GICv3 support, available from macOS 15 in the local SDK. Create it after the VM and before vCPUs. Query its configuration and address constraints; do not assume GICv2 support. Verify timer delivery and SPI routing experimentally before claiming a working guest. Describe RAM, GIC, UART, timers, PCI windows and devices in a versioned machine map.

## Validation
Phase 2 proves a controlled guest runs, exits and resumes, maps RAM, and shuts down without leaked resources. Subsequent gates exercise two vCPUs, timer interrupts and device completion. No custom execution has yet been demonstrated in this repository.

References: https://developer.apple.com/documentation/hypervisor ; https://developer.apple.com/documentation/hypervisor/vcpu-management ; https://developer.apple.com/documentation/hypervisor/hv_gic_create%28_%3A%29
