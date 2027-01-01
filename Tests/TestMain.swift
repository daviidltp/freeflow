import Foundation

@main
struct FreeFlowTests {
    static func main() async {
        AppContextServiceTests.run()
        await LLMAPITransportTests.run()
        await GroqDirectTransportTests.run()
        TemperatureCapabilityCacheTests.run()
        ModelConfigurationTests.run()
        RecordingCaptureTimingTests.run()
        MicrophoneSelectionCoreTests.run()
        LiveAudioLevelNormalizerTests.run()
        RecordingTimerPreferenceTests.run()
        DockIconPreferenceTests.run()
        DictationStatsTests.run()
        WritingStyleTests.run()
        OriginalFieldInsertionPreferenceTests.run()
        RecoveryTests.run()
        ShortcutCoreTests.run()
        SemanticVersionTests.run()
        LLMCooldownManagerTests.run()
        PostProcessingServiceTests.run()
        TranscriptionErrorPresentationCoreTests.run()
        TranscriptTextCoreTests.run()
        AppTextInsertionCoreTests.run()
        AppTextInsertionDispatchTests.run()
        IncrementalTranscriptionTests.run()
        await IncrementalTranscriptionTests.runAsync()
        await TranscriptionServiceTests.run()
        await LiveSpeculativeCleanerTests.run()
        await LocalTranscriptionFallbackTests.run()
        await LocalCohereTests.run()
        await DictationModelsTests.run()
        await APIConfigurationDraftTests.run()
        DropdownCoreTests.run()
        print("FreeFlowTests passed")
    }
}
