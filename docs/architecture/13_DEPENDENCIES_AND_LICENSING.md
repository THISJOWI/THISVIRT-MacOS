# Dependencies and licensing

Prefer platform frameworks and local packages. Record exact versions, origin, license, notices and distribution terms before accepting any external artifact.

- Apple frameworks and SDKs follow Apple developer terms. Check redistribution terms separately for any bundled material.
- EDK II is primarily BSD-2-Clause Plus Patent with per-component notices. Inspect the selected revision and every submodule before distribution.
- Virtio is a specification. Independent implementation avoids importing a device implementation, but specification and patent terms still need review.
- virtio-win source advertises BSD-3-Clause for its main driver project. Packages may contain differently licensed components and signed binaries with separate terms. Review actual artifacts individually.
- QEMU contains GPL and other licenses. Existing external invocation remains a legacy dependency. No QEMU code is selected for the custom VMM.
- crosvm, Cloud Hypervisor and Firecracker are architectural references. Review individual repositories and dependencies before reuse; their host assumptions differ from macOS.

Maintain a component inventory and notices for each release. Windows installation media is supplied separately by the user. This document is a planning inventory and needs legal review before distribution.

References: https://github.com/tianocore/edk2/blob/master/License.txt ; https://github.com/virtio-win/kvm-guest-drivers-windows/blob/master/LICENSE ; https://github.com/qemu/qemu/blob/master/COPYING
