# THISVIRT — Host/guest compatibility report (Phase 12)

Measured on a real Apple Silicon host; evidence commands are repeatable via the
scripts below. All rows are phase-gated results, not promises of future support.

## Host baseline

| Item | Value |
|---|---|
| Hardware | Apple Silicon (arm64) |
| macOS | 27.3.1 (Build 26C91) |
| Xcode / Swift / SDK | 27.3 (27C47) / 6.4.4 / MacOSX27.3.sdk |
| Minimum host | macOS 26.0 (deployment target, `LSMinimumSystemVersion`) |
| Entitlement (dev build) | `com.apple.security.virtualization` only; App Sandbox off (see `RELEASE-CHANNEL-REVIEW.md`) |

## Guest matrix

| Guest / path | Evidence | Result |
|---|---|---|
| Rocky Linux 10 aarch64 minimal ISO (`~/Downloads/Rocky-10.3-aarch64-minimal.iso`) | `Scripts/run-spike.sh`, `Scripts/run-creation-smoke.sh` (2026-12-24…27) | **Booted**: `VZ validate: OK`, `running` for 30 s, pause → resume → stop OK; created bundle ISO boot `running`; graceful `requestStop` timed out (boot menu has no ACPI shutdown handler) and was recovered with explicit force stop. No unattended installer was driven to a desktop |
| EFI boot from blank RAW disk (after ejecting installation ISO) | `Scripts/run-creation-smoke.sh` | **Validated + booted**: `VZ validate (disk boot): OK`, reached `running`, then guest stopped cleanly (no installed OS) |
| macOS restore image (IPSW) | `VZMacOSRestoreImage` inspection + `VZMacOSInstaller` implementation | **Implemented, not host-verified**: no host-compatible local IPSW was available |
| Windows ARM64 | Plan §6 research gate | **Unsupported** in current scope |
| x86_64 guests | Apple Silicon host | **Out of scope** (Rosetta does not boot x86 OSes) |

## Capability matrix (validated on host)

| Capability | Result | Evidence |
|---|---|---|
| NAT networking | Supported | `VZNATNetworkDeviceAttachment` in every smoke run |
| Bridged networking | Conditional | `VZBridgedNetworkInterface.networkInterfaces` reports `en0` (Wi-Fi); attachment resolution unit-tested; guest DHCP not exercised |
| Custom vmnet (host-only / shared) | Supported on host | `Scripts/run-vmnet-spike.sh`: `192.168.128.0/24` and `192.168.64.0/24`; `VZ validate (vmnet attachment): OK`; two-guest packet-level matrix pending |
| Graphical console view, focus, live resize | Supported | Real `VZVirtualMachineView` attached/resized/detached in signed smoke; focus/resize unit tests |
| Live virtiofs directory share update | Supported | Live update + removal OK; tag mismatch correctly refused as restart-required |
| USB mass storage attach/detach | Supported | XHCI controller at creation; `VZUSBMassStorageDevice` attach/detach OK in signed smoke |
| Saved-state checkpoints | Supported for tested configuration | `checkpoint save/restore support: OK`, `checkpoint.create=succeeded`, matching compatibility OK, revision-change rejection OK |
| APFS COW disk clone, offline growth, export/import | Supported | `APFS COW`, growth to 6 GiB, export/import with `VZ validate (imported bundle): OK` |
| RAW only (no ASIF) | Limitation | No ASIF API exposed in SDK 27.3; capability register #26 |
| Guest serial console output | Limitation | Rocky ISO emitted no serial output; graphical view is the console path |

## Repeatability

```sh
cd macos
./Scripts/ci.sh                                   # deterministic tests + build
./Scripts/run-spike.sh --validate-only             # Phase 1 entitlement/API check
./Scripts/run-vmnet-spike.sh                       # Phase 7 vmnet/bridged gate
./Scripts/run-creation-smoke.sh --library <dir> --iso <arm64.iso>
./Scripts/perf-baseline.sh <dir>                   # performance baseline
./Scripts/package-release.sh <version>             # Release packaging
```

## Open verification items before public release

1. Two-guest communication over a shared vmnet network with installed guests.
2. Unattended guest installation and post-install desktop/network verification.
3. Host-compatible macOS IPSW restore-image installation.
4. Developer ID signing + notarization + App Sandbox entitlement review (see `RELEASE-CHANNEL-REVIEW.md`).
