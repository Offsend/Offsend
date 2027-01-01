import KeyboardShortcuts
import SwiftUI

public struct HotkeyShortcutRecorder: View {
    private let name: KeyboardShortcuts.Name
    private let title: String
    private let conflictMessage: String
    @State private var previous: KeyboardShortcuts.Shortcut?
    @State private var showConflict = false

    public init(_ kind: HotkeyKind, title: String, conflictMessage: String) {
        self.name = HotkeyDisplay.name(for: kind)
        self.title = title
        self.conflictMessage = conflictMessage
    }

    public var body: some View {
        KeyboardShortcuts.Recorder(for: name) { shortcut in
            // The recorder commits before invoking onChange. Undo a conflict and
            // re-enable the owner of the shortcut that was just unregistered.
            if let shortcut, HotkeyService.conflicts(shortcut, for: name) {
                name.shortcut = previous
                KeyboardShortcuts.enable(HotkeyService.names)
                showConflict = true
            }
        }
        .accessibilityLabel(title)
        .controlSize(.small)
        .onAppear { previous = name.shortcut }
        .onReceive(NotificationCenter.default.publisher(for: .keyboardShortcutDidChange)) { _ in
            if let shortcut = name.shortcut, HotkeyService.conflicts(shortcut, for: name) { return }
            previous = name.shortcut
        }
        .alert(conflictMessage, isPresented: $showConflict) {}
    }
}
