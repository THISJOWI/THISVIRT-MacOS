# Windows ARM64 console

Windows guests use `qemu-system-aarch64` with Apple's HVF acceleration
(`-machine virt,accel=hvf -cpu host`). Linux and macOS guests continue using
Virtualization.framework. Install QEMU with Homebrew (`brew install qemu`);
the app looks for the ARM64 executable and EDK2 firmware in the standard
Homebrew prefixes.

## Hardware exposed to the guest

- Boot firmware: EDK2 (`edk2-aarch64-code.fd` read-only plus a per-VM copy of
  `edk2-arm-vars.fd` at `efi/qemu-variables.fd`).
- Display: `ramfb`.
- USB: `qemu-xhci`, `usb-kbd`, `usb-tablet`; installation and driver ISOs are
  attached as `usb-storage` optical media.
- Boot disk: **NVMe by default** (`-device nvme,drive=d0,serial=THISVIRT0`),
  using the driver included with Windows. `VirtIO Block` in the storage
  selector now translates to `-device virtio-blk-pci,...` and requires the
  `viostor` ARM64 driver during Setup.
- Network: QEMU user-mode NAT (`-netdev user`), with a model selected in the
  creation wizard or Devices settings. The default is `virtio-net-pci`
  (NetKVM ARM64 driver required); `e1000`, `e1000e` and `rtl8139` are offered
  as experimental alternatives whose native ARM64 support is not yet validated.
  `set_link` toggles NAT / disconnected mode at runtime; changing the NIC model
  requires a restart because it creates a new PCI device in Windows.
- No VirtIO GPU, RNG, Balloon, Serial or QEMU Guest Agent channel is configured.

The exact arguments are constructed by `WindowsQEMUArguments.build` in
`Packages/AppleBackend/Sources/AppleBackend/WindowsQEMUArguments.swift` and
documented in `docs/THISVIRT-windows-hardware.md`.

## Driver media

When a local VirtIO-Win ISO with ARM64 binaries is available, a new Windows VM
attaches it automatically as an additional read-only USB optical medium. Media
is recognised by inspecting ISO 9660 contents (families, architectures,
Windows versions and version), not by file name. Windows Setup does **not**
install its INF files automatically from a mounted ISO: during Setup, browse to
the appropriate `NetKVM\arm64` (or `viostor\arm64`) folder in Device Manager.
After installation, the "Windows Tools" pane lists expected devices, PCI IDs,
driver families and guided steps. Without guest-side integration, the guest
state is shown as "Estado pendiente de comprobar" — QMP cannot confirm that
Windows installed a driver.

## Console and limitations

Use Show Console and Full Screen in the VM detail pane. The console uses
periodic framebuffer captures and translated keyboard/mouse events. Clipboard
sharing, live display resizing, shared folders, checkpoints and live device
changes are unavailable for this backend. The QEMU EFI variable store is
separate from the Apple variable store. A disk previously installed under
another controller may need guest-side preparation before switching backends.
Back up the disk before changing its controller.
