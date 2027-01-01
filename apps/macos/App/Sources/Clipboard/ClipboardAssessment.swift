import DetectionCore
import Foundation
import RiskScoringCore

enum ClipboardAssessmentStatus {
    case idle
    case safe
    case warning
    case risk
}

enum SafePasteMode {
    case review
    case direct
}

enum SafePasteDecision {
    case clean
    case review
    case maskAll
    case stop
}

struct ClipboardAssessmentSnapshot {
    let text: String
    let options: DetectionOptions
    let detection: DetectionResult
    let assessment: RiskAssessment

    func matches(_ text: String, options: DetectionOptions) -> Bool {
        self.options == options && self.text.utf8.elementsEqual(text.utf8)
    }

    func decision(for mode: SafePasteMode, protectionEnabled: Bool) -> SafePasteDecision {
        guard protectionEnabled, detection.aiDetectionError == nil,
              !text.isEmpty, !text.utf8.contains(0),
              text.utf8.elementsEqual(detection.scannedText.utf8) else { return .stop }
        if detection.wasTruncated {
            return mode == .review && !detection.entities.isEmpty ? .review : .stop
        }
        if assessment.hasCriticalSecret || assessment.recommendedAction == .block {
            return detection.entities.isEmpty ? .stop : .review
        }
        guard !detection.entities.isEmpty else { return .clean }
        if mode == .direct { return .maskAll }
        return assessment.recommendedAction == .allow ? .clean : .review
    }
}
