# THISVIRT — macOS application

Native macOS application for managing Apple Silicon virtual machines.
Development follows `../THISVIRT-MASTER-PLAN.md`; API evidence lives in
[`CAPABILITY-REGISTER.md`](CAPABILITY-REGISTER.md).

**Baseline:** Xcode 27.3 · Swift 6.4 (language mode 6, strict concurrency) ·
SDK macOS 27.3 · minimum host macOS 26.0.

## Layout

```text
macos/
├── project.yml              # Xcode project definition (xcodegen)
├── ThisVirt.xcodeproj       # generated — never edit by hand
├── App/                     # SwiftUI shell, composition root, entitlements
├── Packages/                # Domain, Application, AppleBackend, Persistence,
│                            # Storage, Networking, Devices, Installation,
│                            # Console, Monitoring, Activity
├── Tests/                   # app-level tests and manifest fixtures
├── Resources/               # spike entitlements and shared resources
└── Scripts/                 # run-spike.sh, run-creation-smoke.sh (host evidence, not CI)
```

## Commands

```sh
cd macos

# Regenerate the project after editing project.yml (requires xcodegen)
xcodegen

# Build and test the application
xcodebuild -project ThisVirt.xcodeproj -scheme ThisVirt -destination 'platform=macOS' build
xcodebuild -project ThisVirt.xcodeproj -scheme ThisVirt -destination 'platform=macOS' test

# Package tests (run per package; Domain carries the manifest fixtures)
swift test --package-path Packages/Domain

# Linux boot feasibility spike (plan §18, Phase 1) — signs with the required
# com.apple.security.virtualization entitlement automatically
./Scripts/run-spike.sh --validate-only
./Scripts/run-spike.sh --iso /path/to/arm64.iso --seconds 30

# Phase 3 creation smoke (signs with the virtualization entitlement)
./Scripts/run-creation-smoke.sh --library /tmp/thisvirt-smoke --iso /path/to/arm64.iso
./Scripts/run-creation-smoke.sh --library /tmp/thisvirt-smoke --iso /path/to/arm64.iso --validate-only

# Phase 7 vmnet/bridged gate, full CI, performance baseline and packaging
./Scripts/run-vmnet-spike.sh
./Scripts/ci.sh
./Scripts/perf-baseline.sh /tmp/thisvirt-perf
./Scripts/package-release.sh 0.1.0-dev
```

### GitHub Releases

Push a version tag (for example, `git tag v0.1.0 && git push origin v0.1.0`) to
run `.github/workflows/release.yml`. The workflow builds the Release app and
publishes `ThisVirt-0.1.0.zip` plus its `.sha256` checksum to the matching
GitHub Release. The ZIP contains `ThisVirt.app`; GitHub Releases cannot upload
an `.app` bundle as a directory. This workflow currently uses ad-hoc signing
and does not notarize the app, so it is intended for development releases, not
frictionless public distribution.

## Status

- **Phase 1 (Foundation)** — done: xcodegen project, 11 package scaffolds,
  SwiftUI shell, manifest fixtures, capability register, repeatable Linux boot
  spike (validated on a real host with a Rocky 10 ARM64 ISO).
- **Phase 2 (Domain and persistence)** — done: field-specific validation
  (`VMDefinition.validationIssues()`), versioned manifest repository with
  atomic writes and a 0→1 migration, SQLite catalog with explicit schema
  migrations (VM + ISO inventory), and the operation journal with interrupted
  operation replay. 22 package tests + 3 app fixture tests, all green.
- **Phase 3 (VM creation)** — done: `VZConfigurationBuilder` with field-specific
  validation, queue-owned `VZMachine`, staged sparse RAW disk + EFI variable
  creation, `VMCreationCoordinator` with journal-first commit and staging
  cleanup, ISO catalog, macOS restore-image inspection / `VZMacOSInstaller`
  path, capability reports, and a native creation wizard wired to File → New
  Virtual Machine…. 43 package tests + 3 app fixture tests, all green; signed
  real-host smoke passed with a Rocky 10 ARM64 ISO (ISO boot + disk-only reboot
  validation). macOS guest installation awaits a host-compatible IPSW for
  real-host verification.
- **Phase 4 (Lifecycle)** — done: `VZMachine` capability flags and
  `requestStop()`, `VMLifecycleCoordinator` with a strict per-VM command
  mailbox, state/capability reconciliation from delegate callbacks, journaled
  outcomes, graceful shutdown with timeout and cancellation (never falsely
  reporting stopped), restart as shutdown+start, VM detail controls and an
  AppKit quit guard offering cancel / shut down / force stop. 52 package tests
  + 3 app fixture tests, all green; signed smoke verified start, pause,
  resume, shutdown timeout recovery, force stop and disk-only boot on host.
- **Phase 5 (Console)** — done: `Console` package with `ConsoleHostView`
  (`NSViewRepresentable` over `VZVirtualMachineView`), `ConsoleNSView` focus
  callbacks, `ConsoleFocusController` (focus / leave focus for keyboard-only
  users), full-screen toggle, system-key capture, live display auto-resize and
  even-pixel resize policy; `ConsoleAttachable` seam keeps VZ objects in
  `AppleBackend`. 53 package tests + 3 app fixture tests, all green; signed
  smoke attached, resized and detached a real console view on host.
- **Phase 6 (Storage)** — done: catalog schema v2/v3 disk inventory,
  APFS copy-on-write clone with streaming fallback (`CopyJob`), staged/offline
  growth (`DiskGrowth`), portable export/import (`BundleTransfer`) preserving
  owned artifacts and `references.json`, `StorageService` with journaled
  operations, and Storage UI. 65 package tests + 3 app fixture tests green;
  signed smoke verified APFS COW clone, offline growth and export/import with
  VZ validation of the imported bundle.
- **Phase 7 (Networking)** — done: NAT shipped, bridged host interfaces
  cataloged, vmnet gate passed on host (host-only `192.168.128.0/24` and shared
  `192.168.64.0/24` via macOS 26 APIs), `NetworkRegistry` + `VmnetCoordinator`
  with same-process handle ownership, `NetworkAttachmentSet` bridge into
  `VZConfigurationBuilder`, Networks UI and creation wizard network choices.
  70 package tests + 3 app fixture tests green; `Scripts/run-vmnet-spike.sh`
  and signed smoke both passed.
- **Phase 8 (Devices)** — done: `DevicePlanner` (live update / restart required
  / unavailable with guest action), `DeviceRuntime` and `VZMachine` live
  virtiofs share updates and USB mass storage attach/detach, XHCI controller
  configured at creation, `DeviceChangeCoordinator` with journal-first commits
  and deferred staging, and Devices sheet with preview and safe-eject guidance.
  74 package tests + 3 app fixture tests green; signed smoke verified live
  share update/removal, tag-mismatch refusal and USB attach/detach on host.
- **Phase 9 (Checkpoints)** — done: `VZMachine` save/restore support,
  `CheckpointCoordinator` with disk-generation fingerprints (size, mtime,
  head/tail SHA-256) and configuration-revision binding, mismatch rejection,
  offline copies including checkpoint files, and Checkpoint UI. 79 package
  tests + 3 app fixture tests green; signed smoke saved a real paused session
  and correctly rejected it after the boot-source revision changed.
- **Phase 10 (Product refinement)** — done: `Monitoring` host sampler (counter
  reset handling, allocation summaries), Overview, Activity with interrupted
  operation recovery, Templates/presets (catalog schema v4), Settings capability
  report, native File/Navigate commands and accessibility labels. 85 package
  tests + 3 app fixture tests green.
- **Phase 11 (Reliability)** — done: fault-injection and restart-replay tests,
  migration chain tests (catalog v0→4, future-version rejection), systematic
  review (`REVIEW-NOTES.md`) and release-channel entitlement review
  (`RELEASE-CHANNEL-REVIEW.md`). 90 package tests + 3 app fixture tests green.
- **Phase 12 (Release)** — done: `Scripts/ci.sh` + `.github/workflows/ci.yml`,
  `Scripts/package-release.sh` (Release, arm64-only, signing/notarization hook),
  `Scripts/perf-baseline.sh`, `COMPATIBILITY-REPORT.md`,
  `PERFORMANCE-BASELINE.md`, `RELEASE-CHECKLIST.md`. Full CI green; ad-hoc
  release ZIP packaged with `com.apple.security.virtualization`.
  Public distribution still requires Developer ID signing/notarization, a host
  IPSW for macOS guest verification, and a two-guest vmnet connectivity run
  (documented in `RELEASE-CHECKLIST.md`).
