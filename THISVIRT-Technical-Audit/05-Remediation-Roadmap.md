# Remediation roadmap

No implementation has started. Each task refers to findings in [03](03-Technical-Findings.md). Complexity is relative engineering effort, with S small, M moderate, L large and XL very large. Milestones are ordered by dependency.

## M1 · Runtime and data integrity

### R01 · P0 · M · Runtime ownership (F01, F02)
- Problem and cause — repeated load replaces a live runner and independent tasks can reorder events.
- Solution — make load idempotent for a matching revision, reject replacement while active, tag events by runtime generation and serialize delivery.
- Files — VMLifecycleCoordinator, VZRuntime, Composition, VMDetailView.
- Dependencies — none.
- Risk — changed load semantics may affect callers that expect a fresh runtime.
- Acceptance — repeated load returns the same active runtime; obsolete events cannot change its snapshot.
- Verification — fake runtime identity and deliberately reordered event tests, plus navigation smoke.

### R02 · P0 · L · Creation commit recovery (F06)
- Problem and cause — cleanup can delete a published bundle after a later failure.
- Solution — reserve an operation-specific staging directory, publish once, commit catalog rows together, and reconcile journal failures without deleting published data. Record enough information for restart recovery.
- Files — VMCreationCoordinator, BundleLayout, ArtifactStore, CatalogStore, OperationJournal.
- Dependencies — none.
- Risk — migration of recovery metadata and orphan handling.
- Acceptance — failure at every boundary leaves either a recoverable staged operation or a complete published bundle; concurrent same-name requests cannot remove each other's work.
- Verification — inject failures before and after each commit step and reopen the catalog.

### R03 · P0 · M · Offline storage leases (F07, F10)
- Problem and cause — growth and export operate independently of runtime state.
- Solution — introduce a per-VM offline lease shared with lifecycle commands; enforce it in services and reflect availability in UI. Reject live export until consistent snapshots exist.
- Files — StorageService, VMLifecycleCoordinator, StorageView, VMDetailView, CheckpointPanel.
- Dependencies — R01.
- Risk — external or unowned disks need an explicit ownership policy.
- Acceptance — active and transitioning VMs cannot grow or export; a competing start cannot race a granted lease.
- Verification — concurrent fake-runtime tests and offline copy/growth tests.

## M2 · Configuration and portability

### R04 · P1 · M · Next boot and shutdown (F03, F04)
- Problem and cause — queued force stop waits behind shutdown; staged revisions do not rebuild loaded runtimes.
- Solution — define an explicit force-stop interruption path and rebuild stopped runtimes when revision changes.
- Files — VMLifecycleCoordinator, DeviceChangeCoordinator, Composition.
- Dependencies — R01, R03.
- Risk — interruption during backend transitions requires careful reconciliation.
- Acceptance — force stop has a bounded response and next start uses the staged revision.
- Verification — delayed shutdown, cancellation and stage/stop/start tests.

### R05 · P1 · M · Import identity and references (F08, F09)
- Problem and cause — import retains IDs and ignores external reference mapping.
- Solution — reject duplicate IDs by default, offer explicit clone semantics later, and resolve or ask for missing ISO references before publication.
- Files — StorageService, BundleTransfer, ISOCatalog, CatalogStore.
- Dependencies — R02.
- Risk — relocating media and existing IDs require user-visible decisions.
- Acceptance — importing a duplicate never redirects an existing VM; a fresh catalog can resolve the selected ISO.
- Verification — separate-catalog, missing-media and duplicate-ID tests.

### R06 · P1 · M · macOS installation (F14)
- Problem and cause — preparation is wired while installer execution is disconnected.
- Solution — integrate the installer into the creation workflow with progress, cancellation and durable outcomes.
- Files — VMCreationCoordinator, MacOSInstallationCoordinator, VZRuntime, CreationWizardView.
- Dependencies — R01, R02.
- Risk — requires a compatible local IPSW and signed host execution.
- Acceptance — successful installation boots to macOS setup; cancellation leaves an intelligible recoverable state.
- Verification — fake installer failure tests and real Apple Silicon IPSW smoke.

### R07 · P1 · M · VZ construction and devices (F15, F16, F18)
- Problem and cause — attachment and log errors are suppressed and live share cardinality is unchecked.
- Solution — propagate attachment failures with field context, enforce share constraints and open logs for append with visible warnings.
- Files — VZConfigurationBuilder, VZMachine+Devices, DevicePlanner, DeviceChangeCoordinator.
- Dependencies — R01.
- Risk — stricter validation may reject previously accepted incomplete configurations.
- Acceptance — requested disks cannot be silently omitted; unsupported share updates fail before persistence; logs survive rebuild.
- Verification — failure injection and share transition tests.

### R08 · P1 · M · Network lifecycle (F19–F21)
- Problem and cause — catalog records outlive process-local handles and interface enumeration creates new IDs.
- Solution — reconcile interfaces by identifier, recreate logical handles on demand and surface resolution errors.
- Files — NetworkRegistry, VmnetCoordinator, CatalogStore, Composition.
- Dependencies — R01.
- Risk — recreated networks may receive different subnets.
- Acceptance — relaunch has one row per interface and each logical network either attaches or reports a precise failure.
- Verification — restart simulation and signed two-guest host smoke.

## M3 · UI and recovery

### R09 · P1 · M · Responsive state (F05, F22, F23)
- Problem and cause — shared presentation state and synchronous I/O on the main actor.
- Solution — key errors and devices by VM, move blocking work to a worker, publish progress and cache history/checkpoint summaries.
- Files — Composition, StorageView, VMDetailView, DevicesView, CheckpointPanel.
- Dependencies — R03, R05.
- Risk — stale results when selection changes.
- Acceptance — navigation remains responsive during copies and results apply only to the requesting VM.
- Verification — UI interaction tests with delayed services and timing measurements.

### R10 · P2 · M · Recovery and validation (F12, F13, F17, F26)
- Problem and cause — optional roots, ambiguous running journal rows and incomplete checkpoint/share validation.
- Solution — require resolvable roots, track session ownership, validate share IDs, label fingerprints as heuristic and check host compatibility through VZ.
- Files — StorageService, OperationJournal, CheckpointCoordinator, DevicePlanner, Domain/Validation, ActivityView.
- Dependencies — R02, R07.
- Risk — old journal rows need conservative classification.
- Acceptance — no active job is marked recovered; malformed definitions return errors; incompatible restores fail explicitly.
- Verification — relaunch, malformed manifest and checkpoint regression tests.

## M4 · Repeatable delivery

### R11 · P2 · S · Repository hygiene (F24)
- Problem and cause — generated build and user-state files are tracked.
- Solution — review tracked generated paths, remove them from version control in a separate approved change, retain source and regeneration instructions.
- Files — ignore rules, tracked build outputs, Xcode project metadata.
- Dependencies — none.
- Risk — accidental removal of required project inputs.
- Acceptance — fresh checkout regenerates and builds without generated caches.
- Verification — compare tracked inputs and run clean checkout CI.

### R12 · P2 · M · Host and CI matrix (F11, F25)
- Problem and cause — host capacity queries and toolchain assumptions vary.
- Solution — inject capacity in unit tests, add a real-volume integration check, assert toolchain and architecture, and run minimum-host validation.
- Files — ArtifactStore, CopyJob, package tests, Scripts/ci.sh, .github/workflows/ci.yml.
- Dependencies — none.
- Risk — minimum-host runners and signed hardware tests may require dedicated infrastructure.
- Acceptance — deterministic tests pass independently of host capacity reporting and supported hosts have recorded results.
- Verification — run clean CI and signed smoke on each supported host.

### R13 · P3 · S · Spike compiler warnings (F27)
- Problem and cause — spike closures capture non-Sendable values and contain unnecessary try expressions.
- Solution — confine VM access to its owning queue, review callback types and remove redundant effect markers.
- Files — LinuxBootSpike.swift.
- Dependencies — R01.
- Risk — changing queue dispatch can alter spike behavior.
- Acceptance — spike builds without these warnings and retains its lifecycle behavior.
- Verification — clean build and signed validate-only spike on a suitable host.
