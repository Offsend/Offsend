import ApplicationServices
import AppKit
import Foundation

/// Capture before scanning, while the editor still owns keyboard focus.
@MainActor
public struct PasteDestination {
    private let app: NSRunningApplication

    public init?() {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return nil }
        self.app = app
    }

    public var isFrontmost: Bool {
        !app.isTerminated && NSWorkspace.shared.frontmostApplication == app
    }

    /// Only transfer focus back from our own preview. Never override a user app switch.
    public func restoreAfterPreview() async -> Bool {
        if isFrontmost { return true }
        guard NSWorkspace.shared.frontmostApplication == .current,
              !app.isTerminated, app.activate(options: []) else { return false }
        for _ in 0..<50 {
            if isFrontmost { return true }
            guard NSWorkspace.shared.frontmostApplication == .current, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return isFrontmost
    }

    fileprivate var pid: pid_t { app.processIdentifier }
}

public protocol PasteServicing {
    var canPasteIntoActiveApp: Bool { get }
    @discardableResult func pasteIntoActiveApp() -> Bool
}

public final class PasteService: PasteServicing {
    public init() {}

    public var canPasteIntoActiveApp: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public func pasteIntoActiveApp() -> Bool {
        postPaste(to: nil)
    }

    @MainActor
    public func paste(into destination: PasteDestination) -> Bool {
        guard destination.isFrontmost else { return false }
        return postPaste(to: destination.pid)
    }

    private func postPaste(to pid: pid_t?) -> Bool {
        guard canPasteIntoActiveApp,
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            if let pid {
                event.postToPid(pid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }
        return true
    }
}
