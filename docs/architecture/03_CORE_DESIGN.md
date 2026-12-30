# Core design

Reuse Domain and Application. VMDefinition is the persisted source of configuration, with schemaVersion and revision. RuntimeState is observed; DesiredState captures intent. Creation and deletion are catalog operations, while starting and stopping are runtime operations.

## Lifecycle
VMLifecycleCoordinator already serializes commands per VM using a mailbox. Actors can reenter at await points, so retain explicit serialization. Start validates artifacts and capabilities, starts the backend and reconciles callbacks. Graceful shutdown has a timeout and leaves the VM observed as running if it has not stopped. Force stop is a distinct command. Restart is a completed stop followed by start. Pause and resume use backend acknowledgements.

Created/configured describe persistent objects. Booting may be displayed as progress when evidence exists. Saving and restoring correspond to checkpoint operations; suspended means a durable checkpoint exists. Rebooting is an operation, not a guaranteed backend state. Avoid expanding the persisted runtime enum without a migration.

## Ownership
An offline lease coordinates storage edits with active runtimes. Creation stages artifacts before committing catalog references. Journals record operation outcomes and recovery. Each runner owns its backend instance and event stream. Release resources only after confirmed stop. Report backend errors as typed categories with human-readable detail.

## Refactor
The runtime contract has now moved to Domain. Inject a backend registry into composition. Move VZ-specific validation out of Application and into AppleBackend. Associate the backend identifier with the VM manifest through a versioned migration before changing selection. Keep existing Windows records routed to the legacy adapter during migration. Test old fixtures and concurrent commands before switching defaults.
