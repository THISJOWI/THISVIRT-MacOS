# Root cause analysis

## Runtime identity and ownership

F01, F02, F03 and F04 share an incomplete ownership contract. Loading creates a runtime and replaces a dictionary entry, while UI appearance can trigger loading repeatedly. Commands are serialized within each runner, so replacing the runner also bypasses that serialization. Delegate events are dispatched through independent tasks and have no generation identifier. Desired configuration revisions are not tied to runtime generations. The fix is an idempotent load operation, explicit replacement rules, ordered events and a defined interruption policy.

## Durable operations

F06–F10 and F13 arise because filesystem actions, catalog writes and journal transitions have separate commit points. Atomic manifest replacement protects one file. It cannot atomically commit multiple files and SQLite rows. Cleanup after a later error can invalidate an earlier successful commit. Introduce operation-owned staging and recovery records, publish only after validation, and make post-publication recovery idempotent. Guard offline work with a lease shared with lifecycle operations.

## Platform integration

F14 is an integration gap between artifact preparation and installation execution. F15 and F18 arise from best-effort construction where failures should be surfaced. F16 reflects a mismatch between the planner, live backend and persisted desired configuration. F19–F21 reflect the difference between persisted network definitions and process-local handles. Recreate runtime resources explicitly and report the original error.

## Presentation and verification

F05, F22 and F23 follow from a composition root that also acts as a mutable view model and synchronous I/O facade. Key state by VM, use asynchronous operations and publish bounded read models. F11 and F25 show that host assumptions need independent validation. F24 increases checkout and review noise. The prior compatibility report is useful evidence of earlier runs, with explicit open host checks.
