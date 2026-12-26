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
```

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
- **Next: Phase 5 (Console)** — embed `VZVirtualMachineView`, focus, full
  screen and resize behavior.
