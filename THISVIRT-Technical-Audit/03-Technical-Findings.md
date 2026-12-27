# Technical findings

References below are relative to `macos/`. Confirmed means the described source behavior is visible. Consequences are source-derived unless explicitly marked as observed in tests.

## Lifecycle and UI

**F01 · P0 · Confirmed ownership defect.** `Packages/Application/Sources/Application/VMLifecycleCoordinator.swift:151–181` creates a new runner and unconditionally replaces the entry for the same VM ID. `App/VMDetailView.swift:57–60` loads on appearance. Reopening a detail view can replace the handle for an already active guest. The quit guard and controls then rely on snapshots for the replacement. Verify with a fake runtime and repeated load while running. Actual guest lifetime after replacement is unverified.

**F02 · P1 · Confirmed ordering risk.** `AppleBackend/.../VZRuntime.swift:297–299` creates a separate Task for each delegate event. `VMLifecycleCoordinator.swift:281–313` applies events after another Task and awaits capabilities. Event order is not explicitly preserved. A delayed stopped event can overwrite a later running state. Exercise deliberately reordered callbacks.

**F03 · P1 · Confirmed command behavior.** The lifecycle mailbox drains commands serially (`VMLifecycleCoordinator.swift:328–359`), while graceful shutdown polls until its deadline (`:488–519`). A force-stop submitted during the wait queues behind it. The UI offers force stop based on capability flags. Define an explicit interruption policy and test bounded response.

**F04 · P1 · Confirmed stale configuration risk.** `DeviceChangeCoordinator.swift:60–74` writes the next-boot manifest. The loaded runner retains its original runtime (`VMLifecycleCoordinator.swift:228–239`); the UI start path sends start to that runner. A stopped VM can start with old hardware after staging. Test stage, stop and start against the new revision.

**F05 · P2 · Confirmed UI state mixing.** `App/Composition.swift:20–44, 90–96, 360–362` uses global error and USB lists. `App/VMDetailView.swift:44–47` and `App/DevicesView.swift:96–103` display them without a VM key. Switching VMs can display another VM's information. Scope state by VM ID.

## Persistence and storage

**F06 · P0 · Confirmed partial-commit cleanup.** `VMCreationCoordinator.swift:242–264` saves the manifest, upserts VM and disk rows, finishes the journal and cleans staging in one throwing block. Any later failure removes the bundle even after catalog rows were committed. The result can be dangling catalog entries. Concurrent same-name creation also shares the destination and cleanup path. Use operation-owned staging and explicit commit/recovery boundaries. The existing artifact-failure test does not cover post-catalog failures.

**F07 · P0 · Confirmed missing offline guard.** `StorageService.swift:81–93` grows the file in place, and `App/StorageView.swift:45–54` enables growth based on size alone. No runtime state is checked in this path. An attached disk can be resized while the guest is active. Require a lifecycle lease and reject active or transitioning VMs before changing disk contents.

**F08 · P1 · Confirmed import identity gap.** `StorageService.swift:152–172` imports a bundle then upserts the VM by its existing ID. `BundleTransfer.swift:152–178` chooses a new folder name but retains the manifest identity. An existing catalog row can be redirected to the imported copy. Decide between explicit replacement, rejection and independent cloning before commit.

**F09 · P1 · Confirmed reference loss.** `BundleTransfer.swift:130–135` reads external references into the import plan, but `StorageService.swift:153–171` does not register or remap ISO IDs from it. Moving a bundle to a clean catalog can leave its ISO boot source unresolved. Test with separate catalogs and a relocated ISO.

**F10 · P1 · Confirmed unchecked live export.** `StorageService.swift:108–130` and `BundleTransfer.swift:82–92` copy owned files without coordinating VM state. The detail export button is always available. A running guest may change a disk while copying. Require a consistent offline snapshot or reject the operation.

**F11 · P1 · Confirmed capacity/test discrepancy.** In this execution environment Storage tests reported 0 MB available and failed five assertions across five tests. `ArtifactStore.swift:176–179` uses important-usage volume capacity. `CopyJob.swift:55–60` and `ArtifactStore.swift:103–105` enforce capacity. `df` reported 117 GiB available. The reason for the API discrepancy is unverified. Inject capacity readings in deterministic tests and separately verify the real host query.

**F12 · P2 · Confirmed optional dependency crash.** `StorageService.swift:31–32` force-unwraps optional libraryRoot for relative paths. Its public initializer defaults to nil. Require a root or return a typed resolution error.

**F13 · P2 · Confirmed recovery classification gap.** `Composition.swift:466–479` treats every running journal row as interrupted, including current-session work. `ActivityView.swift:20–35` offers cancellation. Track session ownership and allow recovery only for orphaned operations.

## Virtualization and devices

**F14 · P1 · Confirmed incomplete installation wiring.** `VMCreationCoordinator.swift:216–227` prepares macOS platform artifacts. `Installation/.../MacOSInstallationCoordinator.swift:94–105` implements runInstaller, but no app or creation call site invokes it. Wizard completion can report creation before an OS is installed. Wire a journaled install workflow with progress and cancellation, and verify on a compatible IPSW host.

**F15 · P1 · Confirmed silent storage omission.** `AppleBackend/.../VZConfigurationBuilder.swift:299–311` uses try? for disk attachments and skips failures. Validation checks existence and size, which does not guarantee attachment creation. A valid configuration could lack a requested disk. Propagate a field-specific error and test attachment failure.

**F16 · P1 · Confirmed live share contract mismatch.** `VZMachine+Devices.swift:16–32` uses only the first requested share, while `DeviceChangeCoordinator.swift:34–44` persists the full desired definition. The backend method itself accepts an array and does not reject multiple entries. The planner usually routes multiple desired shares to restart. Enforce supported cardinality at the backend and test all transitions.

**F17 · P2 · Confirmed checkpoint evidence limits.** `CheckpointCoordinator.swift:20–42` hashes only disk head and tail and records size and mtime. `:200–228` compares these values and checks state-file existence, but does not compare the recorded hostDescription. This cannot establish exact disk generation or cross-host compatibility. Treat it as a heuristic and rely on VZ restore validation. Test middle-only changes with preserved timestamps and differing hosts.

**F18 · P2 · Confirmed error suppression.** `VZConfigurationBuilder.swift:361–366` recreates console.log during configuration and silently skips an unavailable file handle. Repeated builds may truncate diagnostics. Open for append and surface a warning when logging cannot be initialized.

## Networking and operations

**F19 · P1 · Confirmed missing handle restoration.** `Composition.swift:85–86, 252–259` retains vmnet handles in memory; startup creates an empty dictionary. `NetworkRegistry.swift:127–129` requires a handle for vmnet adapters. Persisted logical networks cannot be attached after relaunch without recreating handles. Recreate on demand with explicit failure reporting. Whether the same subnet can be restored is unverified.

**F20 · P2 · Confirmed duplicate interface rows.** `Composition.swift:153–159` creates fresh IDs for bridged interfaces on each startup; `CatalogStore.swift:495–500` upserts by ID. Old rows remain. Reconcile by stable interface identifier and handle disappearance.

**F21 · P2 · Confirmed error masking.** `Composition.swift:246–250` converts attachment resolution errors to nil. Callers substitute an empty set. The backend may later reject the missing attachment, losing the original cause. Return a typed result and show the resolution failure.

## UI responsiveness and project operations

**F22 · P1 · Confirmed synchronous UI work.** Main-actor `Composition.swift:297–338` calls synchronous copy, growth, export and import operations. `StorageView.swift:90–100` and `VMDetailView.swift:71` invoke these directly. Large copies can block interaction. Move I/O off the main actor with progress and cancellation.

**F23 · P2 · Confirmed repeated UI work.** `Composition.swift:393–409` synchronously validates each checkpoint, including disk reads; `VMDetailView.swift:27` queries operation history from a computed property. Repeated view evaluation may repeat I/O. Cache read models and refresh on relevant changes.

**F24 · P2 · Confirmed repository hygiene.** Git tracks 28,955 paths matching build outputs under .build or build, and 13 xcuserdata paths in this checkout. `project.yml` is the documented project source, while the root ignore rules do not remove already tracked artifacts. Plan a separately reviewed cleanup and verify a clean checkout can regenerate the project.

**F25 · P2 · Confirmed CI reproducibility gap.** `.github/workflows/ci.yml` uses macos-latest and selects /Applications/Xcode.app; `project.yml` and README specify Xcode 27.3. The workflow does not assert that version or runner architecture. Record and enforce supported toolchain versions and test the minimum host separately.

**F26 · P2 · Confirmed planner assumption.** `Devices/.../DevicePlanner.swift:79–80` constructs dictionaries with unique share IDs. Duplicate IDs in a decoded definition can trap; domain validation currently checks duplicate disks and adapters, not shares. Validate IDs before planning and test malformed manifests.

**F27 · P3 · Observed compiler warnings.** `Packages/AppleBackend/Sources/LinuxBootSpike/LinuxBootSpike.swift:153, 203, 251` emitted non-Sendable capture warnings. Lines 336–339 emitted unnecessary try warnings. These are in the spike executable; assess queue confinement before updating its concurrency annotations.
