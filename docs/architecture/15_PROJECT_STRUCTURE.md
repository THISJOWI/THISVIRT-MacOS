# Project structure

## Current layout
The Git repository is macos/. App contains SwiftUI and AppKit composition. Packages contains Domain, Application, AppleBackend, Persistence, Storage, Networking, Devices, Installation, Console, Monitoring and Activity. Tests live beside packages and under Tests for app fixtures. project.yml is the XcodeGen source. Scripts contains CI, smoke, performance and packaging commands. GitHub workflows build and package releases.

## Target evolution
Keep the existing structure. Add a native VMM package only when the controlled execution milestone begins. Add a ThisVirtBackend adapter with Domain dependencies and a worker executable. Extract WindowsQEMU into a clearly named legacy package and move its console adapter without changing stored VM behavior. Add Guest/Windows and Guest/Linux when agents have executable tests. Add a firmware platform build under Firmware when the platform map is established.

## Dependency direction
Domain has no backend dependencies. Application depends on Domain and storage interfaces. Concrete backends depend on Domain and their platform APIs. App assembles them. Native device code depends on machine interfaces and guest memory abstractions. Avoid empty directories and speculative package boundaries.

## Baseline
The application uses versioned JSON VM manifests, a SQLite catalog and bundle-local disk/EFI artifacts. Library storage defaults to Application Support/ThisVirt as selected by AppEnvironment. External references and exported bundles follow Storage and Persistence conventions. Preserve existing library paths and migration fixtures.

The nested repository currently tracks numerous .build artifacts and Xcode user state. Treat cleanup as separate maintenance. Existing changes to UserInterfaceState.xcuserstate and release.yml were left untouched.
