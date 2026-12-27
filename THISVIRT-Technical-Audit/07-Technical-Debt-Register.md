# Technical debt register

| Item | Priority | Evidence | Direction |
|---|---|---|---|
| Runtime generation ownership | P0 | F01–F04 | Make ownership and revision explicit |
| Cross-store commit recovery | P0 | F06–F10 | Stage, publish and reconcile operations |
| Installation orchestration | P1 | F14 | Connect installer to creation workflow |
| Backend construction failures | P1 | F15–F16 | Enforce complete configuration contracts |
| Process-local network handles | P1 | F19–F21 | Recreate and reconcile on demand |
| Presentation state and blocking I/O | P1 | F05, F22–F23 | Publish per-VM asynchronous read models |
| Host-dependent tests | P2 | F11, F25 | Separate deterministic and host checks |
| Checkpoint and log semantics | P2 | F17–F18 | Document heuristic limits and preserve logs |
| Recovery and model validation | P2 | F12–F13, F26 | Validate input models and active sessions |
| Generated files in Git | P2 | F24 | Review clean-checkout regeneration |

Finding details and evidence are in [03](03-Technical-Findings.md). Planned work and dependencies are in [05](05-Remediation-Roadmap.md). Reassess debt after each milestone.
