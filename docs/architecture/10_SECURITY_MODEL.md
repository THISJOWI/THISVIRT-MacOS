# Security model

Security implementation, hardening, entitlement configuration and privileged-service design require a dedicated review. This document records the unresolved scope and does not certify the product.

The proposed process layout includes the application, optional per-VM worker and guest agents. Their ownership and deployment requirements need independent assessment before shipping. The existing app has signing and entitlement configuration and a release-channel review in the macos root. No new privileged daemon is proposed as a prerequisite for the initial execution experiment.

Release gate: obtain an appropriate specialist review of isolation, IPC, permissions, firmware trust, TPM, secrets and distribution requirements. No security assurance or production readiness is established by this architecture plan.
