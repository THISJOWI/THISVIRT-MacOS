# Testing strategy

## Deterministic tests
Run each Swift package's tests and the Xcode app tests through Scripts/ci.sh. Test manifest migrations, invalid configurations, capability selection, repeated commands, cancellation and recovery. Use fake runtimes for deterministic lifecycle tests.

Native tests cover mapping boundaries, allocation failures, register round trips, controlled exits and teardown. Device tests exercise feature negotiation, queue wrap, reset, invalid descriptors and completion order. Use synthetic memory and disk fixtures.

## Hardware gates
Run signed tests on Apple Silicon with recorded host model, macOS, SDK, guest image and configuration. Separate API validation from actual guest boot. Test one CPU before SMP; exercise timer delivery, interrupts, repeated pause/resume and concurrent VMs. Test Windows installer and installed OS independently. Record driver versions and observed devices.

## Performance
Measure cold boot to a defined guest readiness event, idle CPU, memory footprint, disk throughput and network throughput. Report median and p95 across at least five runs with identical settings. Compare against a baseline on the same host. Test memory pressure and sustained I/O. Establish budgets from measured results before release gates.

## Evidence
A passing build proves compilation only. Store commands, logs, version identifiers and failures with each result. Hardware tests needing media or interactive sessions remain explicitly pending when unavailable.
