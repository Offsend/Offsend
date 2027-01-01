import AppKit
import Foundation

public protocol ClipboardServicing {
    func readString() -> String?
    @discardableResult func writeString(_ string: String) -> Bool
    @discardableResult func temporarilyWrite(_ string: String, restoreAfter delay: TimeInterval, operation: () -> Bool) -> Bool
    func startMonitoring(interval: TimeInterval, onStringChange: @escaping (String) -> Void)
    func stopMonitoring()
}

public final class ClipboardService: ClipboardServicing {
    private let pasteboard: NSPasteboard
    private var monitorTimer: Timer?
    private var lastObservedChangeCount: Int
    private var lastObservedString: String?

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.lastObservedChangeCount = pasteboard.changeCount
        self.lastObservedString = pasteboard.string(forType: .string)
    }

    public func readString() -> String? {
        pasteboard.string(forType: .string)
    }

    public var changeCount: Int { pasteboard.changeCount }

    @discardableResult
    public func writeString(_ string: String) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(string, forType: .string) else { return false }
        let version = changeCount
        guard readString()?.utf8.elementsEqual(string.utf8) == true else { return false }
        return markObserved(text: string, version: version)
    }

    @discardableResult
    public func temporarilyWrite(_ string: String, restoreAfter delay: TimeInterval = 0.8, operation: () -> Bool) -> Bool {
        let original = readString()
        guard writeString(string) else { return false }
        let writtenVersion = changeCount
        let sent = operation()

        DispatchQueue.main.asyncAfter(deadline: .now() + (sent ? delay : 0)) { [weak self] in
            // A new copy (even of the same text) belongs to the user.
            guard let self, let original, self.changeCount == writtenVersion else { return }
            self.writeString(original)
        }
        return sent
    }

    public func startMonitoring(interval: TimeInterval = 0.6, onStringChange: @escaping (String) -> Void) {
        stopMonitoring()
        markCurrentPasteboardAsObserved()

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.publishChangeIfNeeded(onStringChange)
        }
        RunLoop.main.add(timer, forMode: .common)
        monitorTimer = timer
    }

    public func stopMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = nil
    }

    private func publishChangeIfNeeded(_ onStringChange: (String) -> Void) {
        let currentChangeCount = pasteboard.changeCount
        guard currentChangeCount != lastObservedChangeCount else { return }

        lastObservedChangeCount = currentChangeCount
        guard let currentString = readString(), !currentString.isEmpty else {
            lastObservedString = nil
            return
        }

        guard currentString != lastObservedString else { return }

        lastObservedString = currentString
        onStringChange(currentString)
    }

    public func markObserved(text: String, version: Int) -> Bool {
        guard changeCount == version else { return false }
        lastObservedChangeCount = version
        lastObservedString = text
        return true
    }

    private func markCurrentPasteboardAsObserved() {
        lastObservedChangeCount = pasteboard.changeCount
        lastObservedString = readString()
    }
}
