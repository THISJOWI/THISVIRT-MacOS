# Guest integration

Build Windows ARM64 and Linux agents around a shared versioned message schema. Prefer a Rust agent for portable protocol and business logic, with platform adapters for Windows and Linux APIs. C++ is an alternative for Windows native integration; C# adds a runtime deployment decision. Prove packaging and API coverage before committing.

## Transport and messages
Use a Virtio console port for the custom backend where drivers exist. VZ has its own console attachments. Vsock is a future alternative when supported by both ends. Frame messages with length, protocol version, request ID, operation and payload. Negotiate supported operations at connection time and bound message size and request timeouts. Reconnect after guest restart.

Start with guest information, IP addresses, shutdown requests and health. Add clipboard text/images with format negotiation and change IDs to prevent echo loops. File transfers need cancellation, progress and bounded buffers. Directory sharing requires filesystem semantics including locking and permissions; evaluate VZ shared directories separately from a custom filesystem transport.

Windows and Linux OS adapters own desktop APIs and session changes. A per-user desktop process may be needed alongside a system service for clipboard and window access. Guest integration is unverified until tested on each OS version.
