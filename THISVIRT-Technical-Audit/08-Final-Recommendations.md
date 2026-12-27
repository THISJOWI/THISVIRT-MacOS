# Final recommendations

## Immediate

1. Stabilize runtime identity and prevent unsafe concurrent offline operations.
2. Make creation and catalog publication recoverable across failures.
3. Establish deterministic capacity tests and rerun the full suite.
4. Address staged configuration, import identity and the missing installation workflow before claiming production readiness.

## Postpone

Remote hosting, additional backends, broader guest support and new abstractions should follow reliable local lifecycle and storage behavior. Validate platform capabilities on actual supported hosts before expanding the compatibility matrix.

## Preserve

Keep the native SwiftUI and Virtualization.framework approach, the domain/backend separation, the existing package boundaries and the fake-runtime tests. Retain the manifest as the source of truth and the catalog as a rebuildable index. Avoid a broad rewrite without evidence that incremental changes cannot meet the requirements.

## Release gate

Require clean package and app tests, fault-injection recovery tests, offline storage consistency, a real Linux installation and reboot, a compatible macOS IPSW installation, and recorded minimum-host and current-host results. Confirm shared networking with two guests. Public distribution readiness requires separate review outside this assessment's scope.
