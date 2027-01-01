import AppKit
import DetectionCore
import Foundation
import MaskingCore
import OffsendRustBridge
import PasteService
import RiskScoringCore
import StorageCore

private enum ClipboardIntent: Equatable {
    case paste(SafePasteMode)
    case inspect
    case monitor
    case refresh
}

@MainActor
private struct PasteContext {
    let destination = PasteDestination()
    let version: Int
}

extension AppCoordinator {
    func performSafePaste(mode: SafePasteMode = .review) {
        guard settings.protectionEnabled else {
            if mode == .direct {
                lastStatusMessage = OffsendStrings.statusSafePasteOff
            } else if let target = PasteDestination(), pasteService.canPasteIntoActiveApp {
                _ = pasteService.paste(into: target)
            } else {
                lastStatusMessage = OffsendStrings.statusAccessibilityMissingClipboardUnchanged
            }
            return
        }
        if let panel = safePastePanel, panel.hasKeyboardFocus {
            if mode == .direct { panel.requestDirectPaste() }
            return
        }
        checkClipboard(.paste(mode))
    }

    func showClipboardStatus() {
        checkClipboard(.inspect)
    }

    private func checkClipboard(_ intent: ClipboardIntent) {
        let context = PasteContext(version: clipboardService.changeCount)
        guard let text = clipboardService.readString(), !text.isEmpty else {
            lastStatusMessage = OffsendStrings.statusClipboardHasNoText
            return
        }
        // A pending monitor tick for this same copy must not replace a manual action.
        guard clipboardService.markObserved(text: text, version: context.version) else {
            lastStatusMessage = OffsendStrings.statusSafePasteTargetChanged
            return
        }
        safePastePanel?.close()
        lastStatusMessage = OffsendStrings.statusClipboardScanning
        assess(text, intent: intent, context: context)
    }

    func handleMonitoredClipboardText(_ text: String) {
        guard settings.protectionEnabled, settings.clipboardMonitoringEnabled else { return }
        assess(text, intent: .monitor, context: PasteContext(version: clipboardService.changeCount))
    }

    func syncClipboardAssessmentFromCurrentPasteboard() {
        guard !isClipboardScanInProgress, safePastePanel == nil else { return }
        guard let text = clipboardService.readString(), !text.isEmpty else {
            clipboardAssessmentStatus = .idle
            return
        }
        syncClipboardAssessmentStatus(for: text)
    }

    func syncClipboardAssessmentStatus(for text: String) {
        assess(text, intent: .refresh, context: PasteContext(version: clipboardService.changeCount))
    }

    private func assess(_ text: String, intent: ClipboardIntent, context: PasteContext) {
        runClipboardAssessment(for: text) { [weak self] snapshot, cached in
            guard let self else { return }
            if intent == .monitor || intent == .refresh {
                guard settings.protectionEnabled, settings.clipboardMonitoringEnabled else {
                    clipboardAssessmentStatus = .idle
                    return
                }
                if let app = frontmostExcludedClipboardApplicationName() {
                    clipboardAssessmentStatus = .idle
                    if intent == .monitor { lastStatusMessage = OffsendStrings.statusClipboardMonitoringPausedForApp(app) }
                    return
                }
            }

            let mode: SafePasteMode
            if case .paste(let requested) = intent {
                mode = requested
                analytics.track(.safePasteUsed(
                    riskLevel: snapshot.assessment.level,
                    entityCount: snapshot.detection.entities.count,
                    usedCachedScan: cached
                ))
            } else {
                mode = .review
            }
            guard intent == .refresh || (
                context.destination?.isFrontmost != false && context.version == clipboardService.changeCount
            ) else {
                lastStatusMessage = OffsendStrings.statusSafePasteTargetChanged
                return
            }
            let decision = snapshot.decision(for: mode, protectionEnabled: settings.protectionEnabled)
            switch decision {
            case .stop:
                clipboardAssessmentStatus = .warning
                lastStatusMessage = OffsendStrings.statusSafePasteScanFailed
            case .clean:
                clipboardAssessmentStatus = .safe
                guard intent != .refresh else { return }
                if case .paste = intent {
                    if settings.defaultNoRiskAction == .pasteOriginal {
                        pasteOriginal(context, message: OffsendStrings.statusNoSensitiveData)
                    } else {
                        lastStatusMessage = OffsendStrings.statusNoSensitiveData
                    }
                } else {
                    lastStatusMessage = OffsendStrings.statusClipboardLooksSafe
                    if intent == .inspect {
                        showClipboardStatusPopup(assessment: snapshot.assessment, wasTruncated: false)
                    }
                }
            case .review:
                clipboardAssessmentStatus = resolvedClipboardAssessmentStatus(
                    for: snapshot.detection, assessment: snapshot.assessment
                )
                guard intent != .refresh else { return }
                lastStatusMessage = OffsendStrings.statusClipboardRiskDetected(AppLocalization.riskLevelName(snapshot.assessment.level))
                showSafePastePopup(snapshot, context: context, interactive: intent != .monitor)
            case .maskAll:
                applyMask(snapshot, entities: snapshot.detection.entities, context: context, copyOnly: false)
            }
        }
    }

    private func pasteOriginal(_ context: PasteContext, message: String) {
        guard pasteService.canPasteIntoActiveApp else {
            lastStatusMessage = OffsendStrings.statusAccessibilityMissingClipboardUnchanged
            return
        }
        guard let target = context.destination, context.version == clipboardService.changeCount,
              pasteService.paste(into: target) else {
            lastStatusMessage = OffsendStrings.statusSafePasteTargetChanged
            return
        }
        lastStatusMessage = message
    }

    private func showSafePastePopup(_ snapshot: ClipboardAssessmentSnapshot, context: PasteContext, interactive: Bool) {
        safePastePanel?.close()
        let panel = SafePastePanelController(
            originalText: snapshot.text,
            entities: snapshot.detection.entities,
            assessment: snapshot.assessment,
            wasTruncated: snapshot.detection.wasTruncated,
            interactive: interactive
        ) { [weak self] panel, action in
            guard let self, self.safePastePanel === panel else { return }
            self.safePastePanel = nil
            guard let action else { return } // Closed by clicking outside or superseded.
            let generation = self.clipboardScanGeneration
            Task { @MainActor [weak self] in
                guard let self, self.clipboardScanGeneration == generation else { return }
                let restored = await context.destination?.restoreAfterPreview()
                guard self.clipboardScanGeneration == generation else { return }
                if case .cancel = action {
                    self.lastStatusMessage = OffsendStrings.statusSafePasteCancelled
                    return
                }
                guard restored != false, self.settings.protectionEnabled,
                      context.version == self.clipboardService.changeCount,
                      snapshot.options == self.detectionOptions() else {
                    self.lastStatusMessage = OffsendStrings.statusSafePasteTargetChanged
                    return
                }
                switch action {
                case .maskAndPaste(let selected):
                    guard !snapshot.assessment.hasCriticalSecret else { return }
                    self.applyMask(snapshot, entities: selected, context: context, copyOnly: false)
                case .copySafeVersion(let selected):
                    self.applyMask(snapshot, entities: selected, context: context, copyOnly: true)
                case .pasteOriginal:
                    guard !snapshot.assessment.hasCriticalSecret else { return }
                    self.analytics.track(.pasteOriginalChosen(riskLevel: snapshot.assessment.level))
                    self.pasteOriginal(context, message: OffsendStrings.statusOriginalTextPasted)
                case .cancel:
                    break
                }
            }
        }
        safePastePanel = panel
        panel.show(from: menuBarStatusItemController.statusItem)
    }

    private func applyMask(
        _ snapshot: ClipboardAssessmentSnapshot, entities: [SensitiveEntity],
        context: PasteContext, copyOnly: Bool
    ) {
        let result: MaskingResult
        do {
            result = try maskingEngine.maskForPaste(text: snapshot.text, entities: entities, ttl: effectiveMappingTTL)
        } catch {
            lastStatusMessage = OffsendStrings.statusSafePasteMaskFailed
            return
        }
        do {
            try store.saveMapping(result)
        } catch {
            lastStatusMessage = OffsendStrings.statusCouldNotSaveMapping(error.localizedDescription)
            return
        }
        try? refreshMappingSummaries()
        guard context.version == clipboardService.changeCount, context.destination?.isFrontmost != false else {
            lastStatusMessage = OffsendStrings.statusSafePasteTargetChanged
            return
        }

        if !copyOnly && pasteService.canPasteIntoActiveApp {
            guard let target = context.destination, pasteText(result.maskedText, into: target) else {
                lastStatusMessage = OffsendStrings.statusSafePasteFailed
                return
            }
            lastStatusMessage = OffsendStrings.statusMaskedTextPasted
            if settings.preserveOriginalClipboard {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                    self?.syncClipboardAssessmentFromCurrentPasteboard()
                }
            }
        } else {
            guard clipboardService.writeString(result.maskedText) else {
                lastStatusMessage = OffsendStrings.statusSafePasteFailed
                return
            }
            lastStatusMessage = copyOnly ? OffsendStrings.statusSafeVersionCopied : OffsendStrings.statusAccessibilityMissingSafeVersionCopied
        }
        analytics.track(.maskApplied)
        syncClipboardAssessmentStatus(for: result.maskedText)
    }
}
