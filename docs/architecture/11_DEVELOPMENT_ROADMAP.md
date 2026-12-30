# Development roadmap

Estimates are rough engineer-weeks for one experienced systems engineer, excluding external approvals and driver certification. Re-estimate after each gate. Existing application work is reused.

| Phase | Objective and dependency | Estimate | Exit evidence |
|---|---|---:|---|
| 0 | Architecture and repository baseline | 1–2 | Reviewed documents and API inventory |
| 1 | Decouple Core, register backends | 2–4 | Existing tests pass; mock and VZ lifecycle tests |
| 2 | HVF worker, memory and CPU | 3–6 | Controlled guest executes and exits; pause and cleanup verified |
| 3 | Machine map, interrupts, EDK II | 6–12 | UEFI console and persistent boot variables |
| 4 | Virtio block, console, network | 6–12 | Linux boots from disk and exchanges traffic |
| 5 | Windows hardware and drivers | 12–30+ | Windows installation and reboot on custom backend |
| 6 | Integration and checkpoints | 10–20+ | Tested clipboard, files and restore per backend |
| 7 | Seamless windows | 12–30+ | Multiple app windows, focus and DPI validated |
| 8 | Release qualification | 8–20+ | Compatibility, performance and specialist reviews complete |

Parallel work may shorten calendar time after contracts stabilize. Windows display, driver availability and firmware are major uncertainties.

## Milestone work packages
1. Core extraction. Create a backend registry and factory contract in Domain/Application; modify composition and lifecycle validation. Dependency is existing local packages. Inject factories, preserve command serialization and old manifests. Build with Scripts/ci.sh; test mock and VZ lifecycle and migration. Expect unchanged app behavior. Complete when no Application import of AppleBackend remains. Console extraction follows separately.
2. HVF foundation. Create a native worker package and execution tests; modify backend registration only after tests pass. Requires Apple Silicon and the supported SDK. Map RAM, run a controlled workload and reconcile stop. Build with the native toolchain and a signed host test. Expect a recorded guest exit and clean teardown. Firmware and SMP remain outside this gate.
3. Firmware and devices. Create platform port and device tests; modify machine registration. Requires phase 2 and EDK II tooling. Validate boot console, block I/O and network on a pinned Linux image. Build firmware reproducibly, then run hardware smoke. Windows remains unverified until phase 5.
4. Windows and integration. Create platform agents and integration tests; modify capability reporting and console adapters. Requires validated driver artifacts and Windows media. Run installer, reboot, input and transport tests on hardware. Record exact versions and failures. Graphics and seamless functionality have independent gates.

Each phase records changed files, commands, results, limitations and the next blocker in its completion report.
