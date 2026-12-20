import AVFoundation
import Foundation
import os.log

private let compressorLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "AudioUploadCompressor")

/// Trims dead silence and optionally compresses 16 kHz mono PCM audio to 32 kbps AAC (.m4a)
/// in-process (~5-20 ms on Apple Silicon) for providers known to accept M4A, shrinking
/// upload payloads ~6-7x while preserving raw WAV for custom/local servers.
enum AudioUploadCompressor {
    struct Payload: Sendable {
        let data: Data
        let fileName: String
        let audioSeconds: Double
        /// False only for unmistakable near-zero digital silence (never quiet speech).
        let hasSpeech: Bool
    }

    static let sampleRate = 16_000
    private static let frameSamples = 320 // 20 ms
    /// Near-zero digital silence floor; real whispered speech stays well above this.
    private static let digitalSilenceRMS = 40.0
    /// Fixed dead-air trim floor (never scaled by peak RMS so a loud click/pop
    /// can never raise the threshold above soft or whispered speech).
    private static let trimFloorRMS = 80.0
    private static let defaultPaddingSeconds = 0.25

    /// Trims leading and trailing dead air while preserving `paddingSeconds` around speech.
    /// Returns `hasSpeech = false` only when every frame is below the digital-silence floor.
    /// When audible audio is present below the trim floor, returns the original samples intact.
    static func trimSilence(
        _ samples: [Int16],
        sampleRate: Int = sampleRate,
        paddingSeconds: Double = defaultPaddingSeconds
    ) -> (samples: [Int16], hasSpeech: Bool) {
        guard !samples.isEmpty else { return ([], false) }
        let frameCount = (samples.count + frameSamples - 1) / frameSamples
        var frameRMS = [Double](repeating: 0, count: frameCount)
        var peakRMS = 0.0

        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            for frame in 0..<frameCount {
                let start = frame * frameSamples
                let end = min(start + frameSamples, samples.count)
                var sum = 0.0
                for i in start..<end {
                    let v = Double(base[i])
                    sum += v * v
                }
                let rms = (sum / Double(end - start)).squareRoot()
                frameRMS[frame] = rms
                if rms > peakRMS { peakRMS = rms }
            }
        }

        guard peakRMS >= digitalSilenceRMS else {
            return ([], false)
        }

        guard let firstSpeechFrame = frameRMS.firstIndex(where: { $0 >= trimFloorRMS }),
              let lastSpeechFrame = frameRMS.lastIndex(where: { $0 >= trimFloorRMS }) else {
            return (samples, true)
        }

        let paddingSamples = Int(paddingSeconds * Double(sampleRate))
        let startSample = max(0, firstSpeechFrame * frameSamples - paddingSamples)
        let endSample = min(samples.count, (lastSpeechFrame + 1) * frameSamples + paddingSamples)
        return (Array(samples[startSample..<endSample]), true)
    }

    /// Encodes 16 kHz mono PCM16 samples to 32 kbps AAC (.m4a) using CoreAudio in-process.
    static func encodeM4A(samples: [Int16], sampleRate: Int = sampleRate) -> Data? {
        guard !samples.isEmpty else { return nil }
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(sampleRate),
            channels: 1,
            interleaved: true
        ) else { return nil }

        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount) else {
            return nil
        }
        buffer.frameLength = frameCount
        guard let dst = buffer.int16ChannelData?[0] else { return nil }
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            dst.update(from: base, count: samples.count)
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]

        do {
            do {
                let file = try AVAudioFile(
                    forWriting: tempURL,
                    settings: settings,
                    commonFormat: .pcmFormatInt16,
                    interleaved: true
                )
                try file.write(from: buffer)
            }
            let encoded = try Data(contentsOf: tempURL)
            guard !encoded.isEmpty else { return nil }
            return encoded
        } catch {
            os_log(.error, log: compressorLog, "AAC encode failed, falling back to WAV")
            return nil
        }
    }

    /// Prepares an upload-ready payload from in-memory 16 kHz mono PCM16 samples.
    static func preparePayload(
        samples: [Int16],
        trimSilence shouldTrim: Bool = true,
        compressToM4A: Bool = true
    ) -> Payload {
        let prepared: [Int16]
        let hasSpeech: Bool
        if shouldTrim {
            let trimmed = trimSilence(samples)
            prepared = trimmed.hasSpeech ? trimmed.samples : samples
            hasSpeech = trimmed.hasSpeech
        } else {
            prepared = samples
            hasSpeech = !samples.isEmpty
        }

        let seconds = Double(prepared.count) / Double(sampleRate)
        let wavByteCount = 44 + prepared.count * 2
        if compressToM4A,
           prepared.count >= sampleRate,
           let m4a = encodeM4A(samples: prepared),
           m4a.count < wavByteCount {
            return Payload(data: m4a, fileName: "audio.m4a", audioSeconds: seconds, hasSpeech: hasSpeech)
        }
        return Payload(
            data: IncrementalTranscriber.wavData(prepared),
            fileName: "audio.wav",
            audioSeconds: seconds,
            hasSpeech: hasSpeech
        )
    }

    /// Prepares a file on disk for upload: trims & optionally compresses 16 kHz mono WAVs,
    /// reads real duration metadata for other formats, and preserves WAV when `compressToM4A` is false.
    static func preparePayload(fileURL: URL, compressToM4A: Bool = true) throws -> Payload {
        let ext = fileURL.pathExtension.lowercased()
        if let file = try? AVAudioFile(forReading: fileURL, commonFormat: .pcmFormatInt16, interleaved: true) {
            let duration = file.processingFormat.sampleRate > 0
                ? Double(file.length) / file.processingFormat.sampleRate
                : 0
            if ext == "wav",
               file.processingFormat.sampleRate == Double(sampleRate),
               file.processingFormat.channelCount == 1,
               file.length > 0,
               let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
               (try? file.read(into: buffer)) != nil,
               let ptr = buffer.int16ChannelData?[0] {
                let samples = Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
                return preparePayload(samples: samples, trimSilence: true, compressToM4A: compressToM4A)
            }
            let raw = try Data(contentsOf: fileURL)
            return Payload(
                data: raw,
                fileName: fileURL.lastPathComponent,
                audioSeconds: duration,
                hasSpeech: !raw.isEmpty
            )
        }
        let raw = try Data(contentsOf: fileURL)
        let estimatedSeconds = ext == "wav"
            ? max(0, Double(raw.count - 44) / Double(sampleRate * 2))
            : Double(raw.count) / 4_000.0
        return Payload(
            data: raw,
            fileName: fileURL.lastPathComponent,
            audioSeconds: estimatedSeconds,
            hasSpeech: !raw.isEmpty
        )
    }
}
