# Backend architecture

## Apple Virtualization
VZVirtualMachineConfiguration describes the virtual hardware; validate before construction. VZVirtualMachine is queue-affine and the current VZMachine bridges it. VZVirtualMachineView is a native console surface. VZEFIBootLoader and VZEFIVariableStore support EFI paths; VZLinuxBootLoader accepts a kernel and optional initial RAM disk. VZMacPlatformConfiguration is for macOS guests with compatible restore images.

VZ exposes Virtio block/network/console, Linux graphics, directory sharing and USB mass-storage APIs. Availability depends on OS and configuration. Use the existing capability register and validateSaveRestoreSupport before saving. Save files are framework-defined and require compatible configuration and host conditions. Linux and macOS are documented guest paths. Windows ARM64 is not a documented general VZ target.

## Custom backend
A separate worker hosts HVF and a THISVIRT machine model. The adapter translates lifecycle requests into worker commands and maps events to Domain values. The first implementation is a controlled workload, followed by firmware and devices. A backend is advertised only when its operation is implemented and tested.

## Legacy transition
WindowsQEMU and QEMUConsoleView currently live in AppleBackend/Console. Extract a legacy package and console adapter without changing behavior. Keep the existing installation path available until the custom Windows acceptance gate passes. No QEMU dependency enters the new execution library. Remove the legacy path only by an explicit product decision.

References: https://developer.apple.com/documentation/virtualization/vzvirtualmachine ; https://developer.apple.com/documentation/virtualization/creating-and-running-a-linux-virtual-machine
