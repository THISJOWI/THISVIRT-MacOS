import SwiftUI
import Domain
import Persistence

/// Versioned creation presets (plan §15 Templates; §8: "Templates are
/// versioned creation presets").
struct TemplatesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var newName = ""
    @State private var newLabel = "Other Linux (ARM64)"
    @State private var newCPU = 2
    @State private var newMemoryGB = 4
    @State private var newDiskGB = 32

    var body: some View {
        VStack(alignment: .leading) {
            List {
                Section("Presets") {
                    ForEach(environment.presets) { preset in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.name).font(.headline)
                                Text("\(preset.guest.label) · \(preset.cpuCount) vCPU · \(preset.memoryBytes / (1024 * 1024 * 1024)) GB RAM · \(preset.diskSizeBytes / (1024 * 1024 * 1024)) GB disk")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !preset.notes.isEmpty {
                                    Text(preset.notes).font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if preset.isBuiltIn {
                                Text("Built-in").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("Delete") { delete(preset) }
                                    .buttonStyle(.borderless)
                            }
                            Button("Use") { environment.usePreset(preset) }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("New Preset") {
                    TextField("Preset name", text: $newName)
                        .accessibilityLabel("Preset name")
                    TextField("Guest label", text: $newLabel)
                        .accessibilityLabel("Guest label")
                    HStack {
                        Stepper("\(newCPU) vCPU", value: $newCPU, in: 1...16)
                        Stepper("\(newMemoryGB) GB RAM", value: $newMemoryGB, in: 2...64, step: 2)
                        Stepper("\(newDiskGB) GB disk", value: $newDiskGB, in: 8...512, step: 8)
                    }
                    Button("Save Preset") { savePreset() }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationTitle("Templates")
    }

    private func savePreset() {
        let preset = VMPreset(
            name: newName.trimmingCharacters(in: .whitespacesAndNewlines),
            guest: GuestProfile(kind: .linux, label: newLabel),
            cpuCount: newCPU,
            memoryBytes: UInt64(newMemoryGB) * 1024 * 1024 * 1024,
            diskSizeBytes: UInt64(newDiskGB) * 1024 * 1024 * 1024
        )
        environment.savePreset(preset)
        newName = ""
    }

    private func delete(_ preset: VMPreset) {
        try? environment.catalog?.removePreset(id: preset.id)
        try? environment.refresh()
    }
}
