import AppKit
import SwiftUI

/// Shares the app environment with the AppKit termination hook.
@MainActor
final class AppTerminationController {
    weak var environment: AppEnvironment?
}

/// Warns before quitting with running VMs and offers cancel, graceful shut
/// down, or explicit force stop (plan §12, §19: "For quit with running VMs,
/// offer cancel and supported shutdown actions. Do not silently force-stop
/// guests.").
final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: AppTerminationController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            guard let environment = controller?.environment else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            guard environment.runningVMCount > 0 else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }

            let alert = NSAlert()
            alert.messageText = "Virtual machines are still running"
            alert.informativeText = """
            \(environment.runningVMCount) virtual machine(s) are active. You can cancel, request a graceful shut down, or force stop them.
            """
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Shut Down & Quit")
            alert.addButton(withTitle: "Force Stop & Quit")

            switch alert.runModal() {
            case .alertSecondButtonReturn:
                let stopped = await stopActiveVMs(environment, force: false)
                sender.reply(toApplicationShouldTerminate: stopped)
            case .alertThirdButtonReturn:
                let stopped = await stopActiveVMs(environment, force: true)
                sender.reply(toApplicationShouldTerminate: stopped)
            default:
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    @MainActor
    private func stopActiveVMs(_ environment: AppEnvironment, force: Bool) async -> Bool {
        guard let lifecycle = environment.lifecycle else { return true }
        let active = environment.lifecycleStore.snapshots.values.filter { snapshot in
            switch snapshot.state {
            case .stopped, .failed: false
            default: true
            }
        }
        var allStopped = true
        for snapshot in active {
            do {
                _ = try await lifecycle.execute(
                    force ? .forceStop : .requestStop(timeout: 20),
                    vmID: snapshot.vmID
                )
            } catch {
                allStopped = false
                if !force {
                    let alert = NSAlert()
                    alert.messageText = "Shut down did not complete"
                    alert.informativeText = """
                    \(error.localizedDescription)

                    ThisVirt did not force-stop the guest. Choose “Force Stop & Quit” if you want to terminate it abruptly.
                    """
                    alert.addButton(withTitle: "OK")
                    alert.runModal()
                }
                break
            }
        }
        return allStopped
    }
}
