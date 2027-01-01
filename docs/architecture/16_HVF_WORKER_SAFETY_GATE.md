# HVF worker safety gate

## Current position

The backend seam and the existing VZ and QEMU paths are present. Phase 2 has not
started: this repository has no `Packages/VMM` worker, no HVF execution test,
and no evidence that a custom guest has run. Five retained reports for
`hvf-controlled-guest` (14:29:22–14:30:38 on 2027-01-01) record process-level
`EXC_BAD_ACCESS` / `SIGBUS`, subtype `KERN_PROTECTION_FAILURE`.

## Incident analysis

All five process reports identify the same faulting stack: `_platform_memset`
→ `MachineMemory.map(ipa:size:flags:initialContents:)`, line 78 →
`HVFWorker.mapMemory` → `runControlledWorkload`. The fault is a byte write at
the start of the guest-memory region. These reports do not show
`hv_vcpu_run` as the faulting operation.

More importantly, two system panic reports immediately following those
process crashes identify the direct cause of the Mac restarts. Both report
`[SPTM] VIOLATION_ILLEGAL_MAPPING_TYPE` from `sptm_map_page`, with
`page_fte->type(XNU_USER_JIT)`, and both name the panicked task as
`hvf-controlled-guest`. SPTM rejected a JIT page while constructing an HVF
stage-2 guest mapping. The invalid design was using `MAP_JIT` memory as guest
RAM. The `memset` SIGBUS was another symptom in the same guest-memory setup;
the kernel panic records the fatal HVF/SPTM conflict that rebooted the Mac.

The fix is clear even though `MachineMemory.swift` and `HVFWorker.swift` have
been removed: never use `MAP_JIT` for guest RAM. Allocate ordinary,
page-aligned read/write memory, initialize it before guest execution, and pass
that ordinary host region to `hv_vm_map` with the intended guest permissions.
Keep guest data and executable permissions in the HVF mapping flags; do not
request host JIT memory. Apple documents the host-region requirements for
[`hv_vm_map`](https://developer.apple.com/documentation/hypervisor/hv_vm_map%28_%3A_%3A_%3A_%3A%29)
and the distinct write-protection behavior for
[`MAP_JIT`](https://developer.apple.com/documentation/apple-silicon/porting-just-in-time-compilers-to-apple-silicon).

The two panic reports are
`/Library/Logs/DiagnosticReports/Retired/panic-full-2027-01-01-143156.0002.panic`
and `.../panic-full-2027-01-01-143348.0002.panic`. They occurred at 14:31 and
14:33, after the five SIGBUS reports from 14:29–14:30. This sequence confirms
that repeating the same experiment triggered repeated system panics. The
reboot cause is no longer uncertain: it was the JIT-page/HVF stage-2 mapping
violation. No experiment should be run with the old mapping design.

This document defines the design gate before any HVF execution code is added.
It does not claim that a child process can prevent a host kernel or
Hypervisor.framework failure. Process separation can contain application-level
faults and make worker cleanup observable; it cannot guarantee that the Mac
will remain responsive.

## Process boundary

- The app remains the supervisor and owns UI, persistence, and user-facing
  lifecycle state. A dedicated worker executable owns `hv_vm_create`, all VM
  mappings, vCPUs, and HVF teardown from start to exit.
- The app never calls HVF directly. Worker launch is explicit and one-shot;
  there is no automatic restart, retry loop, launch-at-login, or background
  boot after a worker crash.
- Use a versioned, length-prefixed local IPC protocol. Accept only known
  commands and bounded payloads. Treat malformed messages, unknown protocol
  versions, and unexpected worker exits as terminal failures for that run.
- The worker reports readiness only after VM creation and baseline validation.
  The supervisor records worker PID, protocol version, start/end timestamps,
  exit status, and a bounded diagnostic tail in the VM activity record.
- Shutdown is cooperative first: request vCPU exit, wait for a bounded
  quiescence acknowledgement, then tear down mappings and VM resources. If the
  worker does not answer, the supervisor marks the run failed and offers an
  explicit user-visible stop action. Never silently respawn it.

## Resource and execution bounds

- Start with one vCPU and a small fixed RAM ceiling selected in the test plan.
  Reject overflow, unaligned ranges, overlapping guest mappings, and allocations
  above the ceiling before making HVF calls.
- Give each vCPU one pinned owner thread for its full lifetime. Do not migrate
  vCPU calls across queues or actors. Do not mutate mappings until all vCPUs
  acknowledge quiescence.
- Use a controlled guest image with a deterministic instruction budget or
  explicit exit path, a wall-clock watchdog, and a hard run deadline. Timeout
  means stop and capture diagnostics, never repeat the same run automatically.
- Keep the initial worker free of firmware, disk, network, USB, and host shared
  folders. Add each device only behind its own test gate after CPU and memory
  teardown evidence exists.
- Do not use `MAP_JIT` for guest RAM. Guest memory must use a documented,
  validated mapping strategy with explicit ownership and unmap-before-free.

## Evidence gates

1. **Static and deterministic checks:** validate protocol parsing, range math,
   allocation failure handling, command ordering, and cleanup with fake HVF
   calls. These checks must not create an HVF VM or execute guest instructions.
2. **Worker supervision checks:** exercise clean exit, malformed IPC, worker
   crash, timeout, and repeated start/stop using a stub worker. Confirm there is
   no automatic relaunch and that the app remains usable.
3. **Native gate:** before any real HVF execution, review the exact test binary,
   guest payload, RAM/CPU bounds, timeout, logs, and stop procedure. Run one
   controlled session only, with no retry. A crash, host stall, or unexpected
   diagnostic report closes the gate; do not rerun until the cause and revised
   containment plan are reviewed.
4. **Phase 2 exit:** require recorded worker and guest exits, pause/resume
   evidence, mapping teardown evidence, and a clean second session started
   manually. A successful build alone does not pass this gate.

## Recovery record

For every native session, save the exact host model, macOS and SDK versions,
worker build identifier, test payload hash, limits, timestamps, worker exit
status, and relevant diagnostic report path. Keep prior crash reports for
investigation. Never remove diagnostic reports as part of cleanup.

## Next implementation task

Implement the protocol and supervisor against a stub worker first. Do not add
HVF calls or register the custom backend until the native gate above is
explicitly reviewed and its required evidence can be collected.
