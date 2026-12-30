import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Host overview with adaptive metric grid, library summary and quick actions
/// (plan §6.2, Fase 9): 4 → 2 → 1 columns as width shrinks, explicit "No data"
/// state and cancelable sampling.
struct OverviewView: View {
    @Environment(AppEnvironment.self) private var environment

    private var metrics: [(title: String, value: String, detail: String)] {
        let sample = environment.hostSample
        return [
            ("Virtual Machines", "\(environment.vms.count)", "\(environment.runningVMCount) active"),
            ("Host CPU", sample?.cpuUsagePercent.map { String(format: "%.0f%%", $0) } ?? "—",
             "\(ProcessInfo.processInfo.activeProcessorCount) cores"),
            ("Memory Free", sample?.freeMemoryBytes.map { DesignTokens.memoryText($0) } ?? "—",
             sample.map { "of \(DesignTokens.memoryText($0.physicalMemoryBytes))" } ?? "No sample"),
            ("Allocated to Guests", sample?.allocation.map { DesignTokens.memoryText($0.allocatedMemoryBytes) } ?? "—",
             sample?.allocation.map { "\($0.allocatedCPUCount) vCPU assigned" } ?? "No sample")
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s20) {
                Text("Overview").font(.largeTitle).fontWeight(.semibold)

                if let message = environment.hostMessage {
                    InlineFeedback(level: .warning, message: message, recoveryTitle: "Retry") {
                        Task { await environment.sampleHost() }
                    }
                } else if environment.hostSample == nil {
                    InlineFeedback(level: .info, message: "No host metrics sampled yet.")
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 200), spacing: DesignTokens.Spacing.s16)],
                    spacing: DesignTokens.Spacing.s16
                ) {
                    ForEach(metrics, id: \.title) { metric in
                        GroupBox(metric.title) {
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s4) {
                                Text(metric.value)
                                    .font(.title)
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                Text(metric.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(metric.title): \(metric.value), \(metric.detail)")
                    }
                }

                GroupBox("Library") {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.s8) {
                        LabeledContent("Location", value: environment.libraryRoot.path)
                        LabeledContent("ISO Images", value: "\(environment.isos.count)")
                        LabeledContent("Disks", value: "\(environment.disks.count)")
                        LabeledContent("Networks", value: "\(environment.networks.count)")
                        LabeledContent("Presets", value: "\(environment.presets.count)")
                        LabeledContent("Host Uptime", value: environment.hostSample
                            .map { String(format: "%.1f hours", $0.uptimeSeconds / 3600) } ?? "—")
                        LabeledContent("Last Updated", value: environment.hostSample
                            .map { $0.timestamp.formatted(date: .omitted, time: .shortened) } ?? "—")
                    }
                    .font(.subheadline)
                    .textSelection(.enabled)
                }

                HStack(spacing: DesignTokens.Spacing.s8) {
                    Button("New Virtual Machine…") { environment.showCreationWizard = true }
                        .buttonStyle(.borderedProminent)
                    Button("Add ISO Image…") { addISO() }
                    Button("Refresh Metrics") { Task { await environment.sampleHost() } }
                }
                Spacer()
            }
            .padding(DesignTokens.contentMargin)
        }
        .navigationTitle("Overview")
        .task {
            while !Task.isCancelled {
                await environment.sampleHost()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func addISO() {
        let panel = NSOpenPanel()
        panel.title = "Add Installation ISO"
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { _ = try? environment.addISO(at: url) }
    }
}
