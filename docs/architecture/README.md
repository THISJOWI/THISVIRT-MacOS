# THISVIRT architecture plan

Read documents 01–15 in order. These are design proposals unless a section identifies existing implementation or documented API behavior. No custom guest boot is claimed.

## Additional subsystem decisions

Storage starts with sparse RAW files, already used by the app and accepted by VZ. Use offline APFS cloning with copy fallback and explicit growth. QCOW2 adds backing-chain and metadata complexity; VHDX adds another format and interoperability obligations. Evaluate conversion tooling separately. Do not invent a disk format initially. A disk snapshot captures storage only. A complete checkpoint must also bind CPU, RAM, devices, queues, interrupts and firmware state. Quiesce I/O and record a versioned manifest before committing. VZ save files are opaque; cross-backend live migration is unproven.

Networking begins with the existing VZ NAT and conditional vmnet attachments. Custom Virtio networking needs a host packet transport and DHCP/NAT strategy. User-space internal switching can connect worker endpoints; host-only and bridged links depend on host facilities and availability. Measure packet loss, throughput and multiple-guest reachability. Network Extension is a separate deployment decision.

Display begins with a software framebuffer. VZ Linux graphics is a documented separate path. A custom accelerated 2D/3D device requires guest drivers and a rendering protocol; Metal is a host renderer. Video decode is another independent project. No direct Apple GPU passthrough is established. Input uses focused host events with explicit keyboard layout and pointer mode. Audio needs a guest device and host CoreAudio buffering with clock drift handling. USB mass storage in VZ is not arbitrary USB passthrough; other devices need separate feasibility work.

## Research and evidence
- Apple [Hypervisor](https://developer.apple.com/documentation/hypervisor) and [vCPU management](https://developer.apple.com/documentation/hypervisor/vcpu-management) document process-associated VM execution and thread affinity.
- Apple [GIC creation](https://developer.apple.com/documentation/Hypervisor/hv_gic_create%28_%3A%29) documents GICv3. Local SDK headers annotate the API macOS 15.
- Apple [Virtualization](https://developer.apple.com/documentation/virtualization/vzvirtualmachine) and [save support validation](https://developer.apple.com/documentation/virtualization/vzvirtualmachineconfiguration/validatesaverestoresupport%28%29) describe configuration-dependent state support.
- [OASIS Virtio 1.2](https://docs.oasis-open.org/virtio/virtio/v1.2/cs01/virtio-v1.2-cs01.html), [UEFI specifications](https://uefi.org/specifications), [Arm GIC overview](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/GICv3_v4_overview.pdf) are standards references.
- [Microsoft Arm ISOs](https://learn.microsoft.com/windows/arm/iso) and [Windows requirements](https://learn.microsoft.com/en/windows/whats-new/windows-11-requirements) define installation inputs and requirements.
- [EDK II ArmVirtPkg](https://github.com/tianocore/edk2/tree/master/ArmVirtPkg) and [Cloud Hypervisor](https://github.com/cloud-hypervisor/cloud-hypervisor) illustrate platform and device organization. Their configurations cannot be assumed portable to HVF.
- Local SDK inspected with xcrun on arm64 macOS 27.3.1, Xcode 27.3. Existing host smoke evidence is historical and recorded in CAPABILITY-REGISTER.md. No new guest boot was run for this plan.

## Implementation boundary
The existing packages already provide the initial Core models, lifecycle, logging through Activity, tests and build definitions. The next code change is backend decoupling, with compatibility tests. This plan leaves application behavior intact.
