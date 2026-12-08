import AVFoundation
import Foundation
import os.log

private let incrementalLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "IncrementalTranscription")

/// Decide dónde cortar el audio mientras se graba: solo en una pausa y cuando el
/// trozo pendiente ya es largo, para no partir palabras ni dar a Whisper audios cortos.
struct PauseChunker {
    static let sampleRate = 16_000
    static let frameSamples = 320 // 20 ms
    static let minimumChunkSamples = 15 * sampleRate
    static let minimumPauseFrames = 30 // 0,6 s
    static let silenceFloor = 150.0
    static let silenceRatio = 0.1

    private var consumed = 0
    private var lastCut = 0
    private var peak = 0.0
    private var silentFrames = 0
    private var partial: [Int16] = []

    /// Devuelve los puntos de corte (en muestras desde el inicio), en mitad de la pausa.
    mutating func append(_ samples: [Int16]) -> [Int] {
        partial.append(contentsOf: samples)
        var cuts: [Int] = []
        var offset = 0
        while partial.count - offset >= Self.frameSamples {
            var sum = 0.0
            for index in offset..<(offset + Self.frameSamples) {
                let value = Double(partial[index])
                sum += value * value
            }
            offset += Self.frameSamples
            consumed += Self.frameSamples
            let rms = (sum / Double(Self.frameSamples)).squareRoot()
            peak = max(peak, rms)
            silentFrames = rms < max(Self.silenceFloor, Self.silenceRatio * peak) ? silentFrames + 1 : 0
            if consumed - lastCut >= Self.minimumChunkSamples, silentFrames >= Self.minimumPauseFrames {
                let cut = consumed - (silentFrames / 2) * Self.frameSamples
                cuts.append(cut)
                lastCut = cut
                peak = 0
                silentFrames = 0
            }
        }
        partial.removeFirst(offset)
        return cuts
    }
}

/// Transcribe por trozos mientras se habla, para que al soltar solo quede el final.
/// Cada trozo lleva como pista el final del anterior. Si algo falla, transcribe la
/// grabación entera como siempre.
final class IncrementalTranscriber: @unchecked Sendable {
    /// Un final más corto se transcribe junto con el trozo anterior: con audios tan
    /// cortos Whisper se inventa frases como "Thank you".
    static let minimumTailSamples = 8 * PauseChunker.sampleRate

    private struct Chunk {
        let end: Int
        let task: Task<String, Error>
    }

    private let service: TranscriptionService
    private let lock = NSLock()
    private var chunker = PauseChunker()
    private var pending: [Int16] = []
    private var pendingStart = 0
    private var chunks: [Chunk] = []
    private var isClosed = false

    init(service: TranscriptionService) {
        self.service = service
    }

    /// Se llama en la cola de captura con las muestras en el mismo orden que el WAV.
    func append(_ samples: [Int16]) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        pending.append(contentsOf: samples)
        for cut in chunker.append(samples) {
            let count = cut - pendingStart
            let audio = Array(pending.prefix(count))
            pending.removeFirst(count)
            pendingStart = cut
            let previous = chunks.last?.task
            let service = service
            let task = Task<String, Error> {
                let previousText = try await previous?.value
                let url = try Self.writeTemporaryWAV(audio)
                defer { try? FileManager.default.removeItem(at: url) }
                return try await service.transcribe(fileURL: url, previousText: previousText)
            }
            chunks.append(Chunk(end: cut, task: task))
        }
    }

    func cancel() {
        let tasks: [Task<String, Error>] = lock.withLock {
            isClosed = true
            pending = []
            return chunks.map(\.task)
        }
        tasks.forEach { $0.cancel() }
    }

    /// Une los trozos ya transcritos con el final de `recordingURL`, el WAV completo.
    func finish(recordingURL: URL) async throws -> String {
        let chunks: [Chunk] = lock.withLock {
            isClosed = true
            pending = []
            return self.chunks
        }
        return try await withTaskCancellationHandler {
            let samples = chunks.isEmpty ? [] : (try? Self.readSamples(recordingURL)) ?? []
            let kept = Self.keptChunkCount(
                cuts: chunks.map(\.end),
                totalSamples: samples.count,
                minimumTailSamples: Self.minimumTailSamples
            )
            chunks[kept...].forEach { $0.task.cancel() }
            guard kept > 0 else { return try await service.transcribe(fileURL: recordingURL) }
            do {
                var texts: [String] = []
                for chunk in chunks[..<kept] {
                    texts.append(try await chunk.task.value)
                }
                let tailURL = try Self.writeTemporaryWAV(Array(samples[chunks[kept - 1].end...]))
                defer { try? FileManager.default.removeItem(at: tailURL) }
                texts.append(try await service.transcribe(fileURL: tailURL, previousText: texts.last))
                os_log(.info, log: incrementalLog, "joined %d chunks transcribed while recording", kept)
                return Self.join(texts)
            } catch {
                try Task.checkCancellation()
                os_log(.error, log: incrementalLog, "chunked transcription failed, using the full recording: %{public}@", error.localizedDescription)
                chunks.forEach { $0.task.cancel() }
                return try await service.transcribe(fileURL: recordingURL)
            }
        } onCancel: {
            chunks.forEach { $0.task.cancel() }
        }
    }

    /// Cuántos trozos se aprovechan: se descartan los últimos si dejan un final demasiado corto.
    static func keptChunkCount(cuts: [Int], totalSamples: Int, minimumTailSamples: Int) -> Int {
        var kept = cuts.count
        while kept > 0, totalSamples - cuts[kept - 1] < minimumTailSamples {
            kept -= 1
        }
        return kept
    }

    static func join(_ texts: [String]) -> String {
        texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// WAV de 16 kHz mono PCM16, el mismo formato que la grabación.
    static func wavData(_ samples: [Int16]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(PauseChunker.sampleRate))
        append(UInt32(PauseChunker.sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        samples.forEach { append($0) }
        return data
    }

    private static func writeTemporaryWAV(_ samples: [Int16]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try wavData(samples).write(to: url)
        return url
    }

    private static func readSamples(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard file.processingFormat.sampleRate == Double(PauseChunker.sampleRate),
              file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw TranscriptionError.audioPreparationFailed("Unexpected recording format")
        }
        try file.read(into: buffer)
        guard let samples = buffer.int16ChannelData?[0] else {
            throw TranscriptionError.audioPreparationFailed("Unreadable recording")
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
    }
}
