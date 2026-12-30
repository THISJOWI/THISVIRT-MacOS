import SwiftUI
import Domain
import Persistence

/// Versioned creation presets with an explicit library/detail split and a
/// separate creation sheet (plan §6.11, Fase 8). Built-in presets are
/// read-only; only custom presets can be removed.
struct TemplatesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var selectedPresetID: UUID?
    @State private var showNewPreset = false
    @State private var deleteTarget: VMPreset?
    @State private var errorMessage: String?

    private var selected: VMPreset? {
        environment.presets.first { $0.id == selectedPresetID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Templates").font(.largeTitle).fontWeight(.semibold)
                Spacer()
                Button("New Preset…") { showNewPreset = true }
                    .buttonStyle(.borderedProminent)
            }
            if let errorMessage {
                InlineFeedback(level: .error, message: errorMessage)
            }
            if environment.presets.isEmpty {
                EmptyState(
                    title: "No Templates",
                    message: "Built-in presets are seeded automatically. Create a custom preset to reuse your usual resources.",
                    systemImage: "rectangle.stack",
                    primaryTitle: "New Preset…",
                    primaryAction: { showNewPreset = true }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(environment.presets, selection: $selectedPresetID) { preset in
                        HStack {
                            Image(systemName: "rectangle.stack")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.name).font(.subheadline).fontWeight(.medium)
                                Text("\(preset.guest.label) · \(preset.cpuCount) vCPU · \(DesignTokens.memoryText(preset.memoryBytes))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if preset.isBuiltIn {
                                Text("Built-in").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(minWidth: 280)
                    .navigationTitle("Templates")

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.s16) {
                        if let selected {
                            DetailSection(title: selected.name) {
                                LabeledContent("Guest", value: selected.guest.label)
                                LabeledContent("CPU", value: "\(selected.cpuCount) vCPU")
                                LabeledContent("Memory", value: DesignTokens.memoryText(selected.memoryBytes))
                                LabeledContent("Disk", value: DesignTokens.diskText(selected.diskSizeBytes))
                                if !selected.notes.isEmpty {
                                    LabeledContent("Notes", value: selected.notes)
                                }
                                HStack {
                                    Button("Use Template") { environment.usePreset(selected) }
                                        .buttonStyle(.borderedProminent)
                                    if !selected.isBuiltIn {
                                        Button("Delete…", role: .destructive) { deleteTarget = selected }
                                    }
                                }
                                .padding(.top, DesignTokens.Spacing.s8)
                            }
                            .font(.subheadline)
                        } else {
                            Text("Select a template to inspect its resources or use it for a new virtual machine.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(DesignTokens.contentMargin)
                    .frame(minWidth: 300)
                }
            }
        }
        .padding(DesignTokens.contentMargin)
        .sheet(isPresented: $showNewPreset) {
            NewPresetSheet { preset in
                environment.savePreset(preset)
                selectedPresetID = preset.id
                errorMessage = nil
            }
        }
        .confirmationDialog(
            deleteTarget.map { "Delete template \($0.name)?" } ?? "",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let deleteTarget {
                Button("Cancel", role: .cancel) { self.deleteTarget = nil }
                Button("Delete Template", role: .destructive) {
                    do {
                        try environment.catalog?.removePreset(id: deleteTarget.id)
                        try environment.refresh()
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    self.deleteTarget = nil
                }
            }
        }
        .navigationTitle("Templates")
    }
}

private struct NewPresetSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (VMPreset) -> Void

    @State private var name = ""
    @State private var note = ""
    @State private var guestLabel = "Other Linux (ARM64)"
    @State private var cpuCount = 2
    @State private var memoryGB = 4
    @State private var diskGB = 32
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s12) {
            Text("New Preset").font(.title2).fontWeight(.semibold)
            if let errorMessage {
                InlineFeedback(level: .error, message: errorMessage)
            }
            Form {
                Section("Identity") {
                    TextField("Preset name", text: $name)
                        .accessibilityLabel("Preset name")
                    TextField("Notes (optional)", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                        .accessibilityLabel("Preset notes")
                    TextField("Guest label", text: $guestLabel)
                        .accessibilityLabel("Guest label")
                }
                Section("Resources") {
                    Stepper("\(cpuCount) vCPU", value: $cpuCount, in: 1...16)
                    Stepper("\(memoryGB) GB RAM", value: $memoryGB, in: 2...64, step: 2)
                    Stepper("\(diskGB) GB disk", value: $diskGB, in: 8...512, step: 8)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Preset") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DesignTokens.sheetPadding)
        .frame(width: 460, height: 440)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = VMPreset(
            name: trimmed,
            guest: GuestProfile(kind: .linux, label: guestLabel),
            cpuCount: cpuCount,
            memoryBytes: UInt64(memoryGB) * 1024 * 1024 * 1024,
            diskSizeBytes: UInt64(diskGB) * 1024 * 1024 * 1024,
            notes: note
        )
        onSave(preset)
        dismiss()
    }
}
