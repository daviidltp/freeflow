import Foundation

enum RecoveryTests {
    static func run() {
        let cancelled = PipelineHistoryItem.cancelled(audioFileName: "synthetic.wav")
        TestSupport.expect(cancelled.canRecoverCancellation, "Cancelled audio must remain recoverable")
        TestSupport.expect(cancelled.audioFileName == "synthetic.wav", "Keep the original file reference")
        TestSupport.expect(cancelled.selectedText == nil && cancelled.capturedSelection == nil &&
                           cancelled.contextScreenshotDataURL == nil && cancelled.contextSummary.isEmpty &&
                           cancelled.rawTranscript.isEmpty && cancelled.postProcessedTranscript.isEmpty,
                           "A cancelled recording must not retain context or fake a transcript")
        for button in DictationMouseButton.allCases {
            for number in 0...5 {
                TestSupport.expect(!button.matches(number, modified: true), "Preserve modified clicks")
                let expected = number >= 2 && number == button.rawValue
                TestSupport.expect(button.matches(number, modified: false) == expected, "Only intercept the chosen button")
            }
        }
    }
}
