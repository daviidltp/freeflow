import Foundation

enum LiveAudioLevelNormalizerTests {
    static func run() {
        testSilenceStaysFlatAfterBluetoothStartup()
        testSilenceStaysFlatAfterDropout()
        testQuietSpeechStaysVisible()
    }

    /// Room noise of AirPods in a quiet room, wobbling a few dB around -66 dBFS.
    private static let roomNoise: [Float] = [-69, -65, -67, -62, -68, -64, -66, -60]
    private static let speech: [Float] = [-26, -18, -22, -16, -20]

    private static func rms(_ decibels: Float) -> Float { powf(10, decibels / 20) }

    /// Feeds 20 ms blocks and returns the highest and the last level shown.
    private static func feed(
        _ normalizer: inout LiveAudioLevelNormalizer, _ decibels: [Float], blocks: Int
    ) -> (peak: Float, last: Float) {
        var peak: Float = 0, last: Float = 0
        for block in 0..<blocks {
            last = normalizer.normalizedLevel(forRMS: rms(decibels[block % decibels.count]))
            peak = max(peak, last)
        }
        return (peak, last)
    }

    private static func feedZeros(_ normalizer: inout LiveAudioLevelNormalizer, blocks: Int) {
        for _ in 0..<blocks { _ = normalizer.normalizedLevel(forRMS: 0) }
    }

    /// A Bluetooth headset sends exact zeros while it connects. They used to sink the noise floor
    /// to -100 dB, so silence drew bars almost as tall as speech.
    private static func testSilenceStaysFlatAfterBluetoothStartup() {
        var normalizer = LiveAudioLevelNormalizer()
        feedZeros(&normalizer, blocks: 40)
        let silence = feed(&normalizer, roomNoise, blocks: 100)
        TestSupport.expect(silence.peak < 0.1, "Silence must stay flat, got \(silence.peak)")
        let talking = feed(&normalizer, speech, blocks: 100)
        TestSupport.expect(talking.last > 0.6, "Speech must fill the bars, got \(talking.last)")
        let after = feed(&normalizer, roomNoise, blocks: 100)
        TestSupport.expect(after.last < 0.1, "Silence after speech must be flat, got \(after.last)")
    }

    private static func testSilenceStaysFlatAfterDropout() {
        var normalizer = LiveAudioLevelNormalizer()
        _ = feed(&normalizer, roomNoise, blocks: 50)
        _ = feed(&normalizer, speech, blocks: 50)
        feedZeros(&normalizer, blocks: 50)
        let silence = feed(&normalizer, roomNoise, blocks: 50)
        TestSupport.expect(silence.peak < 0.1, "A dropout must not change the noise floor, got \(silence.peak)")
    }

    private static func testQuietSpeechStaysVisible() {
        var normalizer = LiveAudioLevelNormalizer()
        _ = feed(&normalizer, roomNoise, blocks: 50)
        _ = feed(&normalizer, speech, blocks: 50)
        let quiet = feed(&normalizer, [-45], blocks: 50)
        TestSupport.expect(quiet.last > 0.1, "Quiet speech must move the bars, got \(quiet.last)")

        // Also when the user starts speaking before any room noise has been measured.
        var fresh = LiveAudioLevelNormalizer()
        feedZeros(&fresh, blocks: 40)
        let first = feed(&fresh, [-45], blocks: 50)
        TestSupport.expect(first.last > 0.1, "Quiet speech right after connecting must show, got \(first.last)")
    }
}
