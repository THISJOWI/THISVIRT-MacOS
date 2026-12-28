# Windows ARM64 console

Windows guests use QEMU with Apple's HVF acceleration. Linux and macOS guests
continue using Virtualization.framework. Install QEMU with Homebrew
(`brew install qemu`); the app looks for the ARM64 executable and EDK2 firmware
in the standard Homebrew prefixes.

Use Show Console and Full Screen in the VM detail pane. The console is rendered
inside ThisVirt. Windows disks are presented as NVMe, and NAT uses a USB network
adapter with Microsoft OS descriptors. Driver availability depends on the
Windows ARM64 release. The installation ISO is attached as USB optical media.

The QEMU console currently uses periodic framebuffer captures and translated
keyboard/mouse events. Clipboard sharing, live display resizing, shared folders,
checkpoints and live device changes are unavailable for this backend. The
QEMU EFI variable store is separate from the Apple variable store. A disk
previously installed under another controller may need guest-side preparation
before switching backends. Back up the disk before changing its controller.
