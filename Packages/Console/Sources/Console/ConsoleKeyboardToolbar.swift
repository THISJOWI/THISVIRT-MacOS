import SwiftUI

/// Shared keyboard shortcuts for embedded and full-screen consoles.
public struct ConsoleKeyboardToolbar: View {
    private let send: (ConsoleKeyChord) -> Void
    public init(send: @escaping (ConsoleKeyChord) -> Void) { self.send = send }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Guest keyboard")
            Button("Ctrl+Alt+Del") { send(.secureAttention) }
                .help("Send Ctrl+Alt+Delete to the guest")
            Menu("Send Keys") {
                ForEach(ConsoleKeyChord.allCases.filter { $0 != .secureAttention }, id: \.self) { chord in
                    Button(chord.rawValue) { send(chord) }
                }
            }
        }
        .controlSize(.small)
        .padding(6)
    }
}
