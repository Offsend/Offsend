import DetectionCore
import Foundation
import OffsendRustBridge
import RiskScoringCore

extension AppCoordinator {
    private func assessClipboardText(_ text: String) async -> ClipboardAssessmentSnapshot {
        beginAIModelSession()
        defer { endAIModelSession() }

        await ensureAIModelLoadedForDetection()
        let options = detectionOptions()
        let detector = self.detector
        let risk = riskEngine
        return await Task.detached(priority: .userInitiated) {
            let detection = await detector.scan(DetectionRequest(text: text, options: options))
            return ClipboardAssessmentSnapshot(
                text: text, options: options, detection: detection, assessment: risk.assess(detection.entities)
            )
        }.value
    }

    func runClipboardAssessment(
        for text: String,
        onComplete: @escaping @MainActor (ClipboardAssessmentSnapshot, Bool) -> Void
    ) {
        clipboardScanTask?.cancel()
        clipboardScanGeneration += 1
        let generation = clipboardScanGeneration
        isClipboardScanInProgress = false
        if let snapshot = clipboardAssessmentSnapshot, snapshot.matches(text, options: detectionOptions()),
           !wantsAIDetection || snapshot.options.aiDetectionEnabled {
            onComplete(snapshot, true)
            return
        }

        let version = clipboardService.changeCount
        isClipboardScanInProgress = true
        clipboardScanTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if clipboardScanGeneration == generation {
                    isClipboardScanInProgress = false
                }
            }

            let result = await assessClipboardText(text)
            guard !Task.isCancelled, generation == clipboardScanGeneration else { return }
            guard version == clipboardService.changeCount, result.options == detectionOptions() else {
                lastStatusMessage = OffsendStrings.statusSafePasteCancelled
                return
            }
            guard result.detection.aiDetectionError == nil, !wantsAIDetection || result.options.aiDetectionEnabled else {
                clipboardAssessmentStatus = .warning
                lastStatusMessage = OffsendStrings.statusSafePasteScanFailed
                return
            }
            clipboardAssessmentSnapshot = result
            onComplete(result, false)
        }
    }
}
