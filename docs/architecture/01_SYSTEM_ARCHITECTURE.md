# System architecture

## Baseline and evidence
The application lives in `macos/`, an existing Git repository. The parent directory holds earlier product plans and design assets. SwiftUI/AppKit uses local Swift packages, Swift 6 concurrency and an XcodeGen project targeting macOS 26 on arm64. The current Apple backend is substantive. Windows currently invokes an installed QEMU executable through WindowsQEMU; this is a legacy path and does not satisfy the custom-engine objective. No independent HVF engine was found in the source inventory. Existing host evidence is recorded in [CAPABILITY-REGISTER.md](../../CAPABILITY-REGISTER.md).

## Boundaries
- App owns windows, interaction and composition. It receives value snapshots and console surfaces.
- Domain owns versioned VMDefinition, validation, capability reports and runtime contracts.
- Application owns lifecycle, creation, checkpoint and device coordinators. Persistence owns manifests, catalog and migrations. Storage owns disk artifacts and transfers.
- AppleBackend owns VZ objects and their queue. A future ThisVirtVMM adapter owns a native worker connection. VMM owns machine execution and device models.
- Guest agents communicate through a versioned transport adapter. Integration owns desktop-facing behavior.
- Infrastructure supplies operation journals, diagnostics and resource observations.

Dependencies flow from UI composition to application services to domain. Concrete backends are assembled at the edge. The current Application package still imports AppleBackend; remove that dependency only after extracting the runtime factory and console seams. Existing Application also uses VZConfigurationBuilder directly.

## Decisions
Prefer Swift for orchestration and a C++ native execution/device library behind a narrow C ABI. A separate process per custom VM accommodates the process-associated HVF VM and simplifies independent lifetimes. Compare a single process, which complicates multiple machines, with one worker per VM, which adds IPC and deployment overhead. VZ remains a separate backend with its own lifecycle. Never share runtime state between them.

Start with a deterministic machine description and controlled guest before firmware. Keep console surfaces separate from the VM API. See the remaining documents for component decisions, evidence and gates.
