# THISVIRT — Independent code review notes (Phase 11)

Systematic review of product sources after Phases 1–10. No `try!`, `as!` or
`fatalError` exists in product code; all SQL uses bound parameters.

| Area | Finding | Action / disposition |
|---|---|---|
| Queue affinity | Every `VZVirtualMachine` access occurs on the VM's serial queue via `VZMachine`; `VZVirtualMachineView` attachment is the single documented MainActor handoff, using `VZVirtualMachineViewAdaptor` on macOS 27+ and `virtualMachine` on 26.0 | Documented in `CAPABILITY-REGISTER.md` #2, #14; verified on host |
| Concurrency | Swift actors do not serialize across `await`; `VMRunner` uses an explicit per-VM command mailbox with caller cancellation propagation | Fixed in Phase 4; concurrency test verifies one backend call and max in-flight 1 |
| Unsigned integer underflow | `HostSampler.cpuPercent` subtracted prior CPU counters before checking monotonicity, trapping (SIGTRAP) on counter resets | Fixed: guard monotonicity first, return `nil` on reset; regression test added |
| Path portability | `/var` ↔ `/private/var` aliasing leaked absolute paths into manifests/catalog during real-host smoke | Fixed with `realpath`-aware `BundleLayout.relativePath`; regression test + host smoke verify relative `efi/variables` and relative import path |
| Live device sharing | Creating a VM with zero shares produced no virtiofs device, so live share updates failed on host | Fixed: builder always configures one virtiofs device (tag `THISVIRT` when empty); `DevicePlanner` classifies tag changes as restart-required; host smoke verifies live update, tag-mismatch refusal and removal |
| Checkpoint consistency | Restoring memory against changed disks could corrupt a guest | Fixed via `DiskFingerprint` (size, mtime, head/tail SHA-256) + configuration revision binding; incompatible restore rejected and journaled; verified on host after boot-source change |
| Staging & ownership | Copy/growth/export/import/create failures must not leave partial destinations or delete originals | All operations stage under owned directories, rename atomically, and clean only their own staging/journal records; fault-injection tests cover disk/EFI/catalog failures and relaunch replay |
| vmnet lifetime | `vmnet_network_ref` must be released via `Unmanaged` (CFRelease unavailable in Swift) and outlive VZ attachments | `VmnetNetworkHandle` deinit releases; `AppEnvironment.vmnetHandles` keeps handles alive in the VM-owning process |
| App Quit | Quitting with running guests could silently force-stop them | `AppDelegate.applicationShouldTerminate` offers Cancel / Shut Down / Force Stop and cancels quit on graceful timeout |
| Accessibility | Wizard, controls and lists have accessibility labels; console focus can be entered and left via keyboard | `ConsoleFocusController` with focus/release actions; `VMDetailView` status text |

## Remaining recommended external review (Phase 12)

- Independent review of the final notarized signing identity and App Sandbox
  entitlement set (see `RELEASE-CHANNEL-REVIEW.md`).
- Guest-level validation of two-Guest vmnet connectivity and macOS restore-image
  installation once compatible media is available.
