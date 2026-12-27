import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Host overview with live metrics and quick actions (plan §15 Overview; §18
/// Phase 10).
struct OverviewView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Overview").font(.largeTitle).fontWeight(.semibold)

                HStack(spacing: 16) {
                    metricCard(
                        "Virtual Machines",
                        value: "\(environment.vms.count)",
                        detail: "\(environment.runningVMCount) active"
                    )
                    metricCard(
                        "Host CPU",
                        value: environment.hostSample?.cpuUsagePercent.map { String(format: "%.0f%%", $0) } ?? "—",
                        detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores"
                    )
                    metricCard(
                        "Memory Free",
                        value: (environment.hostSample?.freeMemoryBytes)
                            .map { "\($0 / (1024 * 1024 * 1024)) GB" } ?? "—",
                        detail: "of \((environment.hostSample?.physicalMemoryBytes).map { "\($0 / (1024 * 1024 * 1024)) GB" } ?? "—")"
                    )
                    metricCard(
                        "Allocated to Guests",
                        value: environment.hostSample?.allocation
                            .map { "\($0.allocatedMemoryBytes / (1024 * 1024 * 1024)) GB" } ?? "—",
                        detail: environment.hostSample?.allocation
                            .map { "\($0.allocatedCPUCount) vCPU" } ?? "—"
                    )
                }

                if let message = environment.hostMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }

                GroupBox("Library") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Location", value: environment.libraryRoot.path)
                        LabeledContent("ISO Images", value: "\(environment.isos.count)")
                        LabeledContent("Disks", value: "\(environment.disks.count)")
                        LabeledContent("Networks", value: "\(environment.networks.count)")
                        LabeledContent("Presets", value: "\(environment.presets.count)")
                        LabeledContent("Host Uptime", value: environment.hostSample
                            .map { String(format: "%.1f hours", $0.uptimeSeconds / 3600) } ?? "—")
                    }
                    .font(.subheadline)
                    .textSelection(.enabled)
                }

                HStack {
                    Button("New Virtual Machine…") { environment.showCreationWizard = true }
                    Button("Add ISO Image…") {
                        let panel = NSOpenPanel()
                        panel.title = "Add Installation ISO"
                        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
                        guard panel.runModal() == .OK else { return }
                        for url in panel.urls { _ = try? environment.addISO(at: url) }
                    }
                    Button("Refresh Metrics") {
                        Task { await environment.sampleHost() }
                    }
                }
                Spacer()
            }
            .padding(20)
        }
        .task {
            while !Task.isCancelled {
                await environment.sampleHost()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func metricCard(_ title: String, value: String, detail: String) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.title).fontWeight(.semibold).monospacedDigit()
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value), \(detail)")
    }
}
