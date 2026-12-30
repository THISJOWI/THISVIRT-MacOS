# Device model

A versioned MachineSpec reserves nonoverlapping RAM and MMIO ranges, PCI ECAM and interrupt routes. A registry realizes devices in deterministic order and tears them down in reverse order. Each device owns its registers, queues and asynchronous work. The bus dispatches accesses by address and reports unmapped accesses explicitly.

## Transport
Begin with Virtio MMIO for Linux bring-up. PCIe adds enumeration, configuration space, BAR allocation and interrupt mechanisms; Windows driver matching must be tested separately. Prefer modern Virtio interfaces. Implement feature negotiation, status/reset, configuration generation and queue notifications according to the specification.

## Queues
Start with split virtqueues. Track descriptor, available and used rings, index wrap and notification suppression. Translate guest addresses through the memory engine and validate lengths and direction before processing. Complete requests in used rings and raise the configured interrupt. Test malformed and boundary cases with deterministic fixtures.

## Sequence
Block and console first, then network and RNG. Serial is a transport/device topology decision distinct from console semantics. Balloon and input follow demonstrated driver support. GPU requires a separate rendering project. Device reset, quiescence and state serialization are explicit lifecycle operations.

Reference: https://docs.oasis-open.org/virtio/virtio/v1.2/cs01/virtio-v1.2-cs01.html
