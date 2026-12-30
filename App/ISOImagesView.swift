import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Persistence

/// ISO reference inventory (plan §6.8, Fase 9). Removing a reference never
/// deletes the original file; full paths remain selectable and copyable.
struct ISOImagesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedISOID: UUID?
    @State private var errorMessage: String?

    private var selected: ISOCatalogRecord? {
        environment.isos.first { $0.id == selectedISOID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("ISO Images").font(.largeTitle).fontWeight(.semibold)
                Text("\(environment.isos.count) references")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add ISO Image…") { addISO() }
                    .buttonStyle(.borderedProminent)
            }
            if let errorMessage {
                InlineFeedback(level: .error, message: errorMessage)
            }
            if environment.isos.isEmpty {
                EmptyState(
                    title: "No ISO Images",
                    message: "Add an ARM64 installation ISO to create a Linux virtual machine.",
                    systemImage: "opticaldisc",
                    primaryTitle: "Add ISO Image…",
                    primaryAction: addISO
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: DesignTokens.Spacing.s8) {
                            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Size").frame(width: 76, alignment: .trailing)
                            Text("Location").frame(width: 220, alignment: .leading)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DesignTokens.rowPadding)
                        .padding(.vertical, DesignTokens.Spacing.s8)
                        Divider()
                        List(environment.isos, selection: $selectedISOID) { iso in
                            HStack(spacing: DesignTokens.Spacing.s8) {
                                Image(systemName: "opticaldisc").foregroundStyle(.secondary)
                                Text(iso.name)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(DesignTokens.diskText(UInt64(clamping: iso.sizeBytes)))
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .frame(width: 76, alignment: .trailing)
                                Text(URL(fileURLWithPath: iso.path).deletingLastPathComponent().path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 220, alignment: .leading)
                            }
                            .padding(.vertical, 4)
                            .contextMenu {
                                Button("Remove Reference", role: .destructive) { remove(iso.id) }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(iso.name), \(DesignTokens.diskText(UInt64(clamping: iso.sizeBytes))), \(iso.path)")
                        }
                        .listStyle(.inset)
                    }
                    .frame(minWidth: 400, maxHeight: .infinity)

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
                        Text("ISO Details").font(.headline)
                        if let selected {
                            DetailSection(title: selected.name) {
                                LabeledContent("Full path", value: selected.path)
                                    .textSelection(.enabled)
                                LabeledContent("Size", value: DesignTokens.diskText(UInt64(clamping: selected.sizeBytes)))
                                Button("Remove Reference", role: .destructive) { remove(selected.id) }
                                Text("Removing a reference unregisters the ISO from ThisVirt. The original file is not deleted.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                        } else {
                            Text("Select an ISO to inspect its full path.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(DesignTokens.contentMargin)
                    .frame(minWidth: 280)
                    .background(Color(nsColor: .controlBackgroundColor))
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .navigationTitle("ISO Images")
    }

    private func addISO() {
        let panel = NSOpenPanel()
        panel.title = "Add Installation ISO"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        guard panel.runModal() == .OK else { return }
        do {
            for url in panel.urls { _ = try environment.addISO(at: url) }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ id: UUID) {
        do {
            try environment.removeISO(id: id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
