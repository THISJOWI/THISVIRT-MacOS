# API specification

## Existing contract
Domain owns VMDefinition, RuntimeState, DesiredState, RuntimeCapabilities, RuntimeEvent and VMRuntime. Application owns VMLifecycleCoordinator and its per-VM command runner. Preserve these contracts while extracting concrete dependencies.

## Proposed additions
A backend identifier is a stable string stored with a versioned VM definition. A registry maps identifiers to factories. A factory reports host/configuration-specific capabilities, validates a definition and resolved artifacts, and creates a runtime. Registration rejects duplicate identifiers. Unknown identifiers fail explicitly.

A runtime owns start, pause, resume, graceful stop, force stop and state observation. Unsupported operations return a typed capability error. Commands are serialized per VM. Events carry VM identity and an ordering token; subscribers reconcile after reconnect. A console provider is a separate optional interface.

## Contract rules
Configuration values are Sendable and contain no framework objects. Resolved file references remain outside persisted runtime state. Capability reports distinguish supported, conditional and unavailable. A failed operation may leave the guest running. Refresh observed state before presenting recovery actions.

## Evolution
Preserve current manifest decoding and route legacy records using their established guest path. Introduce explicit backend IDs with a tested schema migration. Reject unknown future schemas. Checkpoints bind backend, configuration revision and disk generation. Snapshot formats are backend-specific unless an explicit conversion is implemented and demonstrated.
