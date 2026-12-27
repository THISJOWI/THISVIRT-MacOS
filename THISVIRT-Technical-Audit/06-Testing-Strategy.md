# Testing strategy and verification record

## Observed in this investigation

Host reported arm64, macOS 27.3.1 (26C91), Xcode 27.3 (27C47), Swift 6.4.4. Tests ran against a temporary copy of the working tree, excluding generated build outputs and user state. SwiftPM nested sandbox execution was disabled because the environment refused sandbox initialization. No source was changed.

| Package | Result |
|---|---|
| Domain | 9 tests passed |
| Persistence | 16 passed |
| Activity | 3 passed |
| Storage | 11 run, 5 issues |
| AppleBackend | 9 passed |
| Installation | 3 passed |
| Console | 4 passed |
| Networking | 2 passed |
| Devices | 4 passed |
| Monitoring | 3 passed |
| Application | 26 run, 9 issues |

Storage and Application failures were dominated by the capacity check reporting 0 MB. A separate Foundation query returned 0 for important-usage capacity and 124,928,000,000 bytes for ordinary capacity on the temporary volume. The OS reason for this discrepancy was not established. Several fault-injection assertions never reached their intended injection point. These results do not establish that the same failure occurs on an unrestricted host.

The build emitted Swift warnings in LinuxBootSpike concerning non-Sendable captures and unnecessary try expressions. Xcode app test attempts failed during package resolution with cache write or nested sandbox permission errors (exit 74). The app build and app tests remain unverified. Package tests are not evidence of a complete app build or guest boot. Earlier host evidence is recorded in `macos/COMPATIBILITY-REPORT.md` and was not independently repeated here.

## Required regression suites

| Area | Deterministic coverage | Host validation |
|---|---|---|
| Lifecycle | Repeated loads, stale callbacks, cancellation, force stop during shutdown, revision changes | Signed start/pause/resume/stop and navigation |
| Persistence | Every creation commit boundary, restart replay, duplicate imports, catalog reconciliation, migration fixtures | Interrupted operation recovery on a disposable library |
| Storage | Inject capacity values, partial copy, concurrent start/grow, live export rejection, external references | APFS clone and streaming fallback, offline round trip |
| VZ | Attachment errors, invalid configurations, unsupported share transitions | Signed Linux install and reboot; compatible IPSW install |
| Networking | Missing handles, stable interface IDs, relaunch and unavailable interfaces | NAT, bridge and shared two-guest connectivity |
| Checkpoints | Revision changes, disk changes, missing files, restore failures | Save and restore supported configuration |
| UI | Per-VM state, delayed operations, cancellation, keyboard navigation and accessibility | Manual VoiceOver and responsiveness pass |
| Delivery | Fresh checkout, package and app tests, generated project consistency | Minimum supported macOS and current supported host |

Use disposable test libraries for all mutating smoke tests. Verify the app target separately with `xcodebuild -project ThisVirt.xcodeproj -scheme ThisVirt -destination 'platform=macOS' test`. Record toolchain, host, full output and exit status. Repeat signed guest tests with known compatible media.
