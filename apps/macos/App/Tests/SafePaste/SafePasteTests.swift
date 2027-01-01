import AppKit
import ClipboardService
import DetectionCore
@testable import HotkeyService
import MaskingCore
@testable import OffsendRustBridge
import RiskScoringCore
import Testing

struct SafePasteTests {
    private let detector = RustPreferringDetector()
    private let masking = RustMaskingEngine()

    private func scan(_ text: String, options: DetectionOptions = .default) async -> ClipboardAssessmentSnapshot {
        let detection = await detector.scan(DetectionRequest(text: text, options: options))
        return ClipboardAssessmentSnapshot(
            text: text, options: options, detection: detection,
            assessment: RustRiskScoringEngine().assess(detection.entities)
        )
    }

    @Test func customRegexMasksOnlyValuesAndReusesPlaceholders() async throws {
        let text = "📨 SMTP_PASS=MySMTPPassword\nSMTP_PASS=MySMTPPassword"
        let rule = CustomDictionaryItem(kind: .regex, value: #"(?<=SMTP_PASS=)[^\s]+"#)
        let options = DetectionOptions(enabledTypes: [.customSensitiveTerm], customDictionaries: [rule])
        let snapshot = await scan(text, options: options)
        #expect(snapshot.matches(text, options: options))
        #expect(!snapshot.matches(text, options: .default))
        #expect(snapshot.decision(for: .review, protectionEnabled: true) == .review)
        #expect(snapshot.decision(for: .direct, protectionEnabled: true) == .maskAll)
        let result = try masking.maskForPaste(text: text, entities: snapshot.detection.entities, ttl: .oneHour)
        #expect(result.maskedText == "📨 SMTP_PASS={{CUSTOM_1}}\nSMTP_PASS={{CUSTOM_1}}")
        #expect(result.mapping.count == 1)
        #expect(masking.restore(text: result.maskedText, mapping: result.mapping) == text)
    }

    @Test func failedOrPartialMaskCannotBePasted() async throws {
        let text = "a@example.com a@example.com"
        let entities = await scan(text).detection.entities
        #expect(entities.count == 2)
        let partial = try masking.maskForPaste(text: text, entities: [try #require(entities.first)], ttl: .neverStore)
        let unchanged = MaskingResult(maskedText: text, mapping: [:])
        for result in [unchanged, partial] {
            #expect(throws: RustMaskingEngine.PasteMaskError.self) {
                try RustMaskingEngine.validate(result, text: text, entities: entities)
            }
        }
        #expect(throws: RustMaskingEngine.PasteMaskError.self) {
            try masking.maskForPaste(text: text, entities: [], ttl: .neverStore)
        }
        #expect(throws: RustMaskingEngine.PasteMaskError.self) {
            try masking.maskForPaste(text: text, entities: entities + entities, ttl: .neverStore)
        }
    }

    @Test func directMasksEvenLowRiskDetections() async {
        let snapshot = await scan("192.168.10.11", options: DetectionOptions(enabledTypes: [.ipAddress]))
        #expect(snapshot.assessment.recommendedAction == .allow)
        #expect(snapshot.decision(for: .direct, protectionEnabled: true) == .maskAll)
        #expect(snapshot.decision(for: .direct, protectionEnabled: false) == .stop)
    }

    @Test(arguments: [SafePasteMode.direct, .review])
    func cleanAndCritical(mode: SafePasteMode) async {
        let clean = await scan("A plain sentence")
        #expect(clean.decision(for: mode, protectionEnabled: true) == .clean)
        let pemLabel = "PRIVATE KEY"
        let critical = await scan("-----BEGIN \(pemLabel)-----\nabc\n-----END \(pemLabel)-----")
        #expect(critical.assessment.hasCriticalSecret)
        #expect(critical.decision(for: mode, protectionEnabled: true) == .review)
    }

    @Test func incompleteScansNeverTreatUncheckedTextAsClean() async {
        let text = "Before\u{0}After"
        for snapshot in [
            await scan(text),
            await scan("Example", options: DetectionOptions(maximumLength: 3)),
            await scan("Example", options: DetectionOptions(aiDetectionEnabled: true))
        ] {
            #expect(snapshot.decision(for: .direct, protectionEnabled: true) == .stop)
            #expect(snapshot.decision(for: .review, protectionEnabled: true) == .stop)
        }
    }

    @Test func navigationWrapsAndHidesOriginalForCriticalSecrets() {
        let controls = SafePasteControl.controls(counts: [(.email, 2), (.phone, 1)], critical: false)
        #expect(controls == [.primary, .cancel, .original, .disclosure(.email), .category(.email), .category(.phone)])
        #expect(SafePasteControl.primary.moved(in: controls, backwards: true) == .category(.phone))
        #expect(SafePasteControl.category(.phone).moved(in: controls, backwards: false) == .primary)
        #expect(!SafePasteControl.controls(counts: [(.privateKey, 1)], critical: true).contains(.original))
    }

    @MainActor @Test func shortcutRouting() throws {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> SafePasteKey? {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            ))
            return SafePasteKey(event: event)
        }
        #expect(try key(48) == .next)
        #expect(try key(48, .shift) == .previous)
        #expect(try key(49) == .activate)
        #expect(try key(36) == .primary)
        #expect(try key(76, .numericPad) == .primary)
        #expect(try key(36, .option) == .original)
        #expect(try key(53) == .cancel)
        #expect(try key(9, .command) == nil)
        #expect(try key(36, .command) == nil)
    }

    @MainActor @Test func directIsOptInAndCannotTakePasteOrAnotherShortcut() throws {
        let direct = HotkeyDisplay.name(for: .directMaskAndPaste)
        #expect(direct.defaultShortcut == nil)
        #expect(HotkeyService.conflicts(.init(.v, modifiers: .command), for: direct))
        let review = try #require(HotkeyDisplay.shortcut(for: HotkeyKind.safePaste))
        #expect(HotkeyService.conflicts(review, for: direct))
    }

    @MainActor @Test(arguments: [true, false])
    func temporaryClipboardDoesNotOverwriteANewerCopy(userCopied: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardService(pasteboard: board)
        #expect(clipboard.writeString("original"))
        let sent = clipboard.temporarilyWrite("masked", restoreAfter: 0.01) {
            clipboard.readString() == "masked"
        }
        #expect(sent)
        if userCopied {
            board.clearContents()
            board.setString("new", forType: .string)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(clipboard.readString() == (userCopied ? "new" : "original"))
    }

    @Test func staleOrInvalidFindingsAreRejected() async throws {
        let snapshot = await scan("one@example.com")
        let entities = snapshot.detection.entities
        #expect(!snapshot.matches("new@example.com", options: snapshot.options))
        #expect(throws: RustMaskingEngine.PasteMaskError.self) {
            try masking.maskForPaste(text: "two@example.com", entities: entities, ttl: .neverStore)
        }
    }

    @MainActor @Test func failedPasteRestoresPreviousClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardService(pasteboard: board)
        #expect(clipboard.writeString("original"))
        let version = clipboard.changeCount
        let sent = clipboard.temporarilyWrite("masked", restoreAfter: 30) { false }
        #expect(!sent)
        try await Task.sleep(for: .milliseconds(50))
        #expect(clipboard.readString() == "original")
        #expect(!clipboard.markObserved(text: "original", version: version))
    }
}
