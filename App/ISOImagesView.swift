import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Read-only ISO inventory (plan §11, §15 ISO Images).
struct ISOImagesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }
            List {
                ForEach(environment.isos) { iso in
                    HStack {
                        Image(systemName: "opticaldisc")
                        VStack(alignment: .leading) {
                            Text(iso.name)
                            Text(iso.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(iso.sizeBytes / (1024 * 1024)) MB")
                            .font(.caption)
                            .monospacedDigit()
                        Button("Remove Reference") {
                            remove(iso.id)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .overlay {
                if environment.isos.isEmpty {
                    ContentUnavailableView(
                        "No ISO Images",
                        systemImage: "opticaldisc",
                        description: Text("Add an ARM64 installation ISO to create a Linux VM.")
                    )
                }
            }
            HStack {
                Button("Add ISO Image…") { addISO() }
                Spacer()
            }
            .padding(12)
        }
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
            for url in panel.urls {
                _ = try environment.addISO(at: url)
            }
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
