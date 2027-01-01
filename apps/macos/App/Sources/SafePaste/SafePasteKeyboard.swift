import AppKit
import DetectionCore

enum SafePasteKey: Equatable {
    case next, previous, primary, original, cancel, activate, direct

    init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, modifiers) {
        case (48, []): self = .next
        case (48, .shift): self = .previous
        case (36, []), (76, []): self = .primary
        case (36, .option), (76, .option): self = .original
        case (53, []): self = .cancel
        case (49, []): self = .activate
        default: return nil
        }
    }
}

enum SafePasteControl: Hashable {
    case primary, cancel, original
    case disclosure(SensitiveEntityType)
    case category(SensitiveEntityType)

    static func controls(counts: [(SensitiveEntityType, Int)], critical: Bool) -> [Self] {
        var controls: [Self] = [.primary, .cancel]
        if !critical { controls.append(.original) }
        for (type, count) in counts {
            if count > 1 { controls.append(.disclosure(type)) }
            controls.append(.category(type))
        }
        return controls
    }

    func moved(in controls: [Self], backwards: Bool) -> Self {
        guard let index = controls.firstIndex(of: self) else { return .primary }
        return controls[(index + (backwards ? -1 : 1) + controls.count) % controls.count]
    }
}
