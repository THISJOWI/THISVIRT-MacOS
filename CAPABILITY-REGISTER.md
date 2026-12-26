# THISVIRT — Capability register

Maintained evidence for the plan's capability matrix (§5, §6, §20: "Record SDK
availability annotations and observed results in a maintained capability
register"). Every row is verified against a real SDK unless marked otherwise.

## Host baseline (Phase 1, recorded 2026-12-24)

| Item | Value |
|---|---|
| Host | Apple Silicon (arm64), macOS 27.3.1 (Build 26C91) |
| Xcode | 27.3 (Build 27C47) |
| SDK | macOS 27.3 |
| Swift | 6.4.4 (Swift 6 language mode, strict concurrency) |
| Minimum host (decision) | **macOS 26.0** — chosen so vmnet, USB and save/restore are all available without availability forks; decided with product owner during Phase 1 |
| Signing | Ad-hoc / automatic; App Sandbox deferred to release-channel review (plan §16) |

## API availability (annotations read from SDK headers)

| Capability | API | Availability | Notes |
|---|---|---|---|
| VM lifecycle | `VZVirtualMachine` | macOS 11.0 | `canPause`, `canResume`, `canStop` read from the VM queue |
| EFI boot | `VZEFIBootLoader`, `VZEFIVariableStore` | macOS 13.0 | Variable store created per VM; Secure Boot helpers are macOS 27.0 |
| Linux kernel boot | `VZLinuxBootLoader` | macOS 11.0 | Kernel/initrd profile, advanced path (plan §12) |
| RAW disk image | `VZDiskImageStorageDeviceAttachment` | macOS 11.0 | Header states **only RAW images are supported**; size must be a multiple of 512 |
| ASIF images | — | **not exposed** | No `asif` symbol in the 27.3 SDK headers; treat ASIF as unverified until proven otherwise |
| NVMe / Virtio controllers | `VZNVMExpressControllerDeviceConfiguration`, `VZVirtioBlockDeviceConfiguration` | macOS 11.0 | Boot-time only for MVP |
| NAT | `VZNATNetworkDeviceAttachment` | macOS 11.0 | System-managed; no custom DHCP/DNS promise (plan §10) |
| Bridged | `VZBridgedNetworkDeviceAttachment` | macOS 11.0 | Conditional: entitlement/platform requirements, interface availability |
| Custom vmnet network | `VZVmnetNetworkDeviceAttachment` | **macOS 26.0** | Same-process ownership; requires entitlement — satisfied by minimum host 26.0 |
| vmnet configuration API | `vmnet_network_create`, `vmnet_network_configuration_create` | **macOS 26.0** | `vmnet.h` annotations in this SDK |
| Serial console | `VZVirtioConsoleDeviceConfiguration`, `VZFileHandleSerialPortAttachment` | macOS 13.0 / 11.0 | Used by the Phase 1 spike for guest output |
| Graphical console | `VZVirtualMachineView` | macOS 12.0 | Phase 5; input forwarding and resize are guest-dependent |
| Clipboard (SPICE) | `VZSpiceAgentPortAttachment` | macOS 13.0 | Guest agent required |
| USB controller / mass storage | `VZUSBController`, `VZUSBMassStorageDevice` | macOS 15.0 | Phase 8; available on minimum host |
| Save / restore state | `saveMachineStateToURL`, `restoreMachineStateFromURL`, `validateSaveRestoreSupportWithError:` | macOS 14.0 | Phase 9 gate; host/account-bound save files |
| Directory shares (live update) | `VZDirectorySharingDevice` | macOS 12.0 | Runtime share update documented |
| macOS guest | `VZMacPlatformConfiguration`, `VZMacOSInstaller`, `VZMacOSRestoreImage` | macOS 12.0 | Conditional: restore image must match host |
| Windows ARM64 guest | — | unverified | Not a documented target; stays experimental (plan §6) |

## Observed behavior (real-host spikes, 2026-12-24)

| # | Observation | Consequence |
|---|---|---|
| 1 | `configuration.validate()` fails with **"The process doesn't have the `com.apple.security.virtualization` entitlement"** — even for a non-sandboxed process | The entitlement is mandatory. Added to `App/ThisVirt.entitlements` and `Resources/LinuxBootSpike.entitlements`; every test host process must be signed with it |
| 2 | Accessing `VZVirtualMachine` properties (`state`, `canPause`, …) outside the VM's serial queue **traps (SIGTRAP)** | Confirms plan §7: bridge every call to the VZ queue. The `VMRuntime` adapter must make queue affinity unrepresentable, not merely documented |
| 3 | Completion-handler imports differ: `start`/`pause`/`resume` report `Result<Void, Error>`; `stop` reports `Error?` | Adapter must not assume one shape; wrap uniformly at the backend boundary |
| 4 | Delegate callback Swift name is `guestDidStop(_:)` (old name obsoleted) | Use current Swift names; compile against pinned SDK |
| 5 | Current SwiftUI SDK **no longer exposes `NavigationSplitView(selection:)`** — selection lives on the sidebar `List` | UI code follows `List(selection:)` pattern (documented in `ContentView.swift`) |
| 6 | Synthesized `Codable` for enums with associated values emits `{"iso":{"_0":"…"}}` | `BootSource` has hand-written `Codable` so manifests stay stable and readable; shape is pinned by a test |
| 7 | Spike with Rocky Linux 10 aarch64 ISO: config validates, VM reaches `running`, stays up 30 s, `pause` → `resume` → `stop` all succeed | Phase 1 exit criterion "repeatable Linux boot spike" met for lifecycle evidence |
| 8 | Guest serial console received **no output** from the Rocky ISO | Boot-menu/console evidence requires either a guest configured with `console=ttyS0` or the graphical view (Phase 5). Record guest image + kernel cmdline in future spike runs |
| 9 | Phase 3 signed smoke (`Scripts/run-creation-smoke.sh`, Rocky 10 ARM64 ISO, 2026-12-25): `VZ validate (ISO boot): OK`, ISO boot reached `running`, `completeInstallation` switched `boot.source` to `disk` (revision 2), `VZ validate (disk boot): OK`, disk boot reached `running` then guest stopped cleanly | Creation pipeline, field-specific validation, journaling, ISO boot and disk-boot configuration are verified on a real host |
| 10 | `VZMacOSInstaller.__install(completionHandler:)` is the Swift spelling behind `NS_SWIFT_ASYNC_NAME(install())`; init and install **must** run on the VM queue | `VZMachine.installMacOS` constructs and starts the installer on the VM's serial queue and observes `installer.progress` |
| 11 | `VZMacAuxiliaryStorage(url:)` is non-optional (macOS 13); `VZVirtioFileSystemDeviceConfiguration.validateTag(_:)` is throwing in Swift | Builder uses the pinned Swift signatures; capability reports reflect phase gates |
| 12 | Swift actor isolation does **not** serialize commands across `await` suspension points — five concurrent `start` calls all entered the backend in early Phase 4 tests | `VMRunner` uses an explicit per-VM command mailbox with cancellation propagation; repeated-concurrency test verifies one backend call and max in-flight 1 |
| 13 | Phase 4 signed smoke (2026-12-26, Rocky 10 ARM64 ISO): `start → running`, `pause → paused`, `resume → running`, `requestStop(timeout: 2)` failed with `shutdownTimeout` while observed state stayed `running` (no ACPI handler in the boot menu), `forceStop → stopped`; disk-only boot then `running` → delegate `stopped` | Graceful shutdown timeouts never falsely mark a guest stopped; force stop remains an explicit separate action; journal records all outcomes |

## Open items for later phases

- macOS restore-image installation: `VZMacOSRestoreImage` inspection and `VZMacOSInstaller` execution are implemented, but **no local host-compatible IPSW was available** for a real-host install test; requires media before marking macOS guests verified.

- ASIF support: re-check SDK headers each release; until a documented API exists, advertise RAW only (plan §11).
- Bridged networking entitlement/distribution requirements: verify against intended channel (plan §16).
- vmnet entitlement name and provisioning: confirm during networking spike (Phase 7 gate).
- CI: no pipeline yet — Phase 1 creates the project locally; CI lands with Phase 12 (and earlier smoke runs when a host is available).
