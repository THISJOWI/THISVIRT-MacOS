# Repository architecture

## Current design

- `App/ThisVirtApp.swift`, `ContentView.swift` and `Composition.swift` form the SwiftUI shell and composition root. The environment owns catalog-backed lists, runtime snapshots and shared messages.
- `Packages/Domain` holds portable definitions and validation. `Persistence` owns SQLite and versioned manifests; `Activity` journals operations through the same database.
- `Storage` owns bundle layout and artifact copying. `AppleBackend` maps definitions into VZ configurations and owns queue-confined VM objects.
- `Application` coordinates creation, lifecycle, storage, devices and checkpoints. `Networking`, `Installation` and `Devices` supply specialized services. `Console` bridges AppKit and `Monitoring` samples the host.
- `project.yml` defines the app and app test target. Eleven local packages have individual manifests and test targets. CI runs package tests followed by Xcode tests.

## Strengths

The domain has no Apple virtualization dependency. Runtime protocols allow fake backends, and the per-VM command mailbox accounts for actor reentrancy. Manifests use staged replacement. Platform-specific capabilities and previously observed host limitations are documented.

## Boundaries to improve

The application layer directly depends on AppleBackend and several concrete stores. The UI can replace a live runtime by loading a detail view again. Storage operations lack a shared lifecycle lease. Multiple coordinators write manifests, catalog rows and journal outcomes independently. AppEnvironment combines presentation state with synchronous disk work and error handling. These are specific ownership problems addressed in the roadmap.

For eventual remote hosting, first make runtime identity, command outcomes and artifact locations explicit. Then extract a narrow runtime service protocol at the application boundary if a second backend is actually built. Keep VZ objects local to AppleBackend. A wholesale rewrite or service split now would increase migration cost without resolving the observed defects.
