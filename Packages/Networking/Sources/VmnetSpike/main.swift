import Foundation
import Virtualization
import Networking

/// vmnet + bridged feasibility spike (plan §18 Phase 7 gate, §5).
/// Must be signed with `com.apple.vm.networking` and
/// `com.apple.security.virtualization` entitlements; run via
/// `Scripts/run-vmnet-spike.sh`.
@main
struct VmnetSpike {
    static func main() {
        log("spike started, pid \(ProcessInfo.processInfo.processIdentifier)")
        log("host: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let interfaces = VZBridgedNetworkInterface.networkInterfaces
        log("bridged interfaces: \(interfaces.count)")
        for interface in interfaces {
            log("  - \(interface.identifier) (\(interface.localizedDisplayName ?? ""))")
        }

        for mode in [NetworkMode.hostOnly, .shared] {
            do {
                let handle = try VmnetCoordinator().createNetwork(mode: mode)
                let attachment = handle.makeAttachment()
                log("vmnet \(mode.rawValue): OK subnet \(handle.subnetCIDR ?? "unknown") attachment \(type(of: attachment))")
            } catch {
                log("vmnet \(mode.rawValue): FAILED — \(error)")
            }
        }
        log("result: COMPLETE")
    }

    private static func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        print("[\(formatter.string(from: Date()))] \(message)")
        fflush(stdout)
    }
}
