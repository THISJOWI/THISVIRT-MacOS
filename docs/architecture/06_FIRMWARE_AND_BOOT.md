# Firmware and boot

Select EDK II as a candidate firmware foundation. ArmVirtPkg contains platform examples with different hardware assumptions. A binary built for another machine cannot be assumed to boot on THISVIRT. Define the platform memory map, console, timers, interrupt controller, boot media and firmware interfaces first.

## Boot sequence
1. Create worker, map RAM and firmware regions, instantiate interrupt controller and devices.
2. Load firmware image at its specified reset address, establish initial CPU state and start the boot CPU.
3. Firmware initializes platform services and discovers devices. Supply the platform tables expected by the target OS.
4. UEFI boot manager locates the EFI system partition and boot entry.
5. The guest loader takes control and initializes the OS.

Persist per-VM variable storage separately from immutable firmware code. Version firmware artifacts and test updates against copies of existing variable stores. Define boot order and recovery behavior. Linux direct kernel boot is a separate bring-up path.

## Missing work
A THISVIRT EDK II platform port, build reproducibility, platform table generation, console, block access and variable persistence are not implemented. Windows requires a separate compatibility gate. Firmware trust and platform security features require specialist review before any release claim.

References: https://github.com/tianocore/edk2/tree/master/ArmVirtPkg ; https://uefi.org/specifications
