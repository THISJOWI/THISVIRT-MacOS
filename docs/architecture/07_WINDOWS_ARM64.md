# Windows ARM64 compatibility

Microsoft provides Arm64 installation ISOs. Apple Silicon can run Arm64 guests using hardware virtualization, subject to the backend and virtual hardware. The current Windows path uses QEMU and is outside the custom-engine acceptance criteria.

## Validation sequence
Start with an ARM64 UEFI boot and a visible installation console. Verify ACPI tables, CPU topology, timers, storage discovery and interrupt delivery against the actual installer. Establish a supported boot-storage driver before installation. Record ISO version, driver versions, hardware model and observed results. Test reboot, updates, shutdown and network access on an installed guest.

## Drivers
The virtio-win source tree includes ARM64 build configurations for some components. Source availability does not establish a redistributable, tested ARM64 binary for each device. Inventory each release and device separately, including storage, network and serial. Verify license and distribution terms for the actual artifacts; do not assume an x64 driver works. Microsoft driver requirements and release qualification are independent gates.

## Display
A basic framebuffer is a bring-up surface. Windows display-driver support and accelerated graphics require separate engineering and validation. No WDDM acceleration or Windows compatibility is claimed. TPM and Secure Boot requirements remain unresolved release dependencies for specialist evaluation.

References: https://learn.microsoft.com/windows/arm/iso ; https://learn.microsoft.com/en/windows/whats-new/windows-11-requirements ; https://github.com/virtio-win/kvm-guest-drivers-windows
