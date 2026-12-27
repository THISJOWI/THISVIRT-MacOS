# THISVIRT — Performance baseline (Phase 12)

Measured on the development host (Apple Silicon, macOS 27.3.1, Xcode 27.3,
Debug configuration unless noted) with `Scripts/perf-baseline.sh` on 2026-12-27.

| Operation | Measurement | Notes |
|---|---|---|
| Catalog insert, 500 VM rows | 53.2 ms | SQLite v4 schema, serialized connection |
| Search `vms(matching: "ubuntu")` over 500 rows | 1.87 ms (100 matches) | Indexed `LIKE` on name/guest label |
| Manifest save + load × 100 | 200.9 ms (~2.0 ms per round trip) | Staging + fsync + POSIX rename |
| VM creation + VZ validate (ISO boot) | ~0.3 s excluding guest boot | Sparse RAW + EFI variable store |
| ISO boot to `running` | ~0.15 s after `start` | Rocky 10 aarch64 minimal ISO |
| `pause` / `resume` / `forceStop` | < 0.05 s each | Signed smoke runner |

These are single-host development baselines, not release thresholds. Compare
Release builds against them on the target host matrix before setting CI
regression limits (plan §17 Performance).

Re-run:
```sh
./Scripts/perf-baseline.sh /tmp/thisvirt-perf
```
