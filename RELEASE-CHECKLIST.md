# THISVIRT — Release checklist (Phase 12)

| Gate | Status | Evidence |
|---|---|---|
| Phase 1 Foundation | Done | xcodegen project, capability register, repeatable Linux boot spike |
| Phase 2 Domain & persistence | Done | Atomic manifest, migrations, SQLite v4 catalog, operation journal |
| Phase 3 VM creation | Done | Builder, staged EFI/RAW creation, wizard, creation smoke |
| Phase 4 Lifecycle | Done | Per-VM command mailbox, capability flags, graceful timeout + recovery, quit guard |
| Phase 5 Console | Done | `VZVirtualMachineView`, focus, full screen, resize |
| Phase 6 Storage | Done | COW clone, growth, export/import, disk catalog |
| Phase 7 Networking | Done (host-gated) | NAT, bridged interfaces, vmnet host-only/shared gate passed |
| Phase 8 Devices | Done | Device planner, live shares (tag-stable), USB mass storage |
| Phase 9 Checkpoints | Done | Disk-generation binding, mismatch rejection, offline copies |
| Phase 10 Product refinement | Done | Overview, monitoring, presets, activity recovery, native commands |
| Phase 11 Reliability | Done | Fault-injection, migration/restart replay, review notes, channel review |
| Phase 12 Release | Packaging/CI/docs done; notarization pending credentials | `Scripts/ci.sh`, `Scripts/package-release.sh`, reports below |
| Full test suite | 90 package tests + 3 app fixture tests green | `./Scripts/ci.sh` |
| Real-host smoke | Green | `run-spike.sh`, `run-vmnet-spike.sh`, `run-creation-smoke.sh`, `perf-baseline.sh` |
| Compatibility report | Complete with open items | `COMPATIBILITY-REPORT.md` |
| Performance baseline | Recorded | `PERFORMANCE-BASELINE.md` |
| Entitlement / sandbox review | Complete for dev channel | `RELEASE-CHANNEL-REVIEW.md` |
| Independent code review | Documented with fixes | `REVIEW-NOTES.md` |
| Developer ID signing + notarization | **Blocked on signing identity + notary credentials** | `SIGNING_IDENTITY=... NOTARIZE=1 ./Scripts/package-release.sh <version>` |
| macOS IPSW installation test | **Blocked on local compatible IPSW** | `VZMacOSRestoreImage` + `VZMacOSInstaller` implemented |

## Public release steps

1. Run `./Scripts/ci.sh` on an Apple Silicon runner with Xcode 27.3.
2. Re-run the real-host smoke scripts on the target host matrix.
3. Resolve the two open verification items above or publish their limitations.
4. Sign with Developer ID Application and notarize via `package-release.sh`.
5. Re-run `run-vmnet-spike.sh` with the final signing identity before enabling App Sandbox.
