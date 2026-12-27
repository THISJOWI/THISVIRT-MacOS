# THISVIRT — Release channel & entitlement review (Phase 11)

Decision record for plan §16 ("App Sandbox / distribution entitlements are a
release-channel review") and capability register #1/#16.

## Current state (development / Direct Distribution)

- `App/ThisVirt.entitlements` contains **only** `com.apple.security.virtualization = true`.
- App Sandbox is **not enabled**. Virtualization.framework requires the
  virtualization entitlement even for non-sandboxed processes (capability
  register #1), so that entitlement stays.
- The user selects ISOs, restore images, shared folders, USB disk images and
  export destinations through `NSOpenPanel`/`NSSavePanel`, which grant Powerbox
  access without blanket file entitlements.

## vmnet entitlement finding

`com.apple.vm.networking` was added to an ad-hoc signed spike binary and the
process was **killed with SIGKILL at launch** (before `main`) on macOS 27.3.1
(capability register #16). With only `com.apple.security.virtualization`,
`vmnet_network_configuration_create` and `vmnet_network_create` succeeded for
both host-only and shared modes. Therefore the development build intentionally
does **not** include `com.apple.vm.networking`.

## Release-channel requirements (Phase 12 gate)

| Item | Requirement | Status |
|---|---|---|
| Signing | Developer ID Application certificate + Hardened Runtime | `ENABLE_HARDENED_RUNTIME = YES` already set; certificate/provisioning not yet applied |
| Notarization | Notarized DMG / ZIP with stapled ticket | Pending Phase 12 packaging |
| App Sandbox | Optional, requires `com.apple.security.virtualization` plus explicit Powerbox exceptions and a reviewed `com.apple.vm.networking` provisioned profile if custom vmnet networks ship in a sandboxed build | Deferred; do not enable blindly — re-run `Scripts/run-vmnet-spike.sh` with a Developer ID signed build first |
| Minimum host | macOS 26.0 (`LSMinimumSystemVersion`, deployment target) | Set |
| Attribution/licensing | Apple macOS licensing terms surfaced in the macOS restore-image wizard | In wizard UI |
| Guest compatibility report | Published host/guest matrix with tested guests and limitations | Phase 12 |

## Risk

A sandboxed, notarized release might require `com.apple.vm.networking` or a
different entitlement combination than the ad-hoc development build. The vmnet
feature must be gated by a fresh real-host spike on the final signing identity
before enabling App Sandbox; otherwise fall back to NAT-only and publish the
limitation (plan §18 Phase 7 gate).
