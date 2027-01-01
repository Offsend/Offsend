import Foundation
import KeyboardShortcuts

public extension KeyboardShortcuts.Name {
    static let safePaste = Self("safePaste", default: .init(.v, modifiers: [.command, .shift]))
    static let directMaskAndPaste = Self("directMaskAndPaste")
    static let restorePlaceholders = Self("restorePlaceholders", default: .init(.r, modifiers: [.command, .shift]))
}

@MainActor
public final class HotkeyService {
    static let names: [KeyboardShortcuts.Name] = [.safePaste, .directMaskAndPaste, .restorePlaceholders]

    public init() {}

    public func register(
        safePaste: @escaping () -> Void,
        directMaskAndPaste: @escaping () -> Void,
        restore: @escaping () -> Void
    ) {
        let actions: [(KeyboardShortcuts.Name, () -> Void)] = [
            (.safePaste, safePaste),
            (.directMaskAndPaste, directMaskAndPaste),
            (.restorePlaceholders, restore)
        ]
        for (name, action) in actions {
            KeyboardShortcuts.onKeyUp(for: name) {
                DispatchQueue.main.async { action() }
            }
        }
    }

    static func conflicts(_ shortcut: KeyboardShortcuts.Shortcut, for name: KeyboardShortcuts.Name) -> Bool {
        shortcut == .init(.v, modifiers: .command) ||
            names.contains { $0 != name && $0.shortcut == shortcut }
    }

    public func resetDefaults() {
        // Unregister first, in case the user swapped two shortcuts.
        for name in Self.names { name.shortcut = nil }
        KeyboardShortcuts.reset(Self.names)
    }
}
