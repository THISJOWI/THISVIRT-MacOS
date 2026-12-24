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
└── Scripts/                 # run-spike.sh (host evidence, not CI)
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
- **Next: Phase 3 (VM creation)** — Linux configuration translator in
  `AppleBackend`, disk and EFI variable creation in `Storage`/`Installation`,
  creation wizard in `UI`, then the macOS installer path.
