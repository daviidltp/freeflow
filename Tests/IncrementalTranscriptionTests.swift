import AVFoundation
import Foundation

enum IncrementalTranscriptionTests {
    private static let rate = PauseChunker.sampleRate

    private static func speech(_ seconds: Double) -> [Int16] {
        (0..<Int(seconds * Double(rate))).map { Int16(3000 * sin(Double($0) * 0.2)) }
    }

    private static func silence(_ seconds: Double) -> [Int16] {
        Array(repeating: 20, count: Int(seconds * Double(rate)))
    }

    private static func cuts(_ audio: [Int16], block: Int = 1000) -> [Int] {
        var chunker = PauseChunker()
        var result: [Int] = []
        var index = 0
        while index < audio.count {
            let end = min(index + block, audio.count)
            result += chunker.append(Array(audio[index..<end]))
            index = end
        }
        return result
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
        var count: Int { lock.withLock { value } }
    }

    static func runAsync() async {
        // Responde rápido: no se repite.
        let fast = Counter()
        let quick = try? await HedgedRequest.run(after: 0.2) { fast.next() }
        TestSupport.expectEqual(quick, 1)
        try? await Task.sleep(nanoseconds: 300_000_000)
        TestSupport.expectEqual(fast.count, 1)

        // La primera se queda colgada: la repetida gana.
        let slow = Counter()
        let hedged = try? await HedgedRequest.run(after: 0.05) { () async throws -> Int in
            let attempt = slow.next()
            if attempt == 1 { try await Task.sleep(nanoseconds: 5_000_000_000) }
            return attempt
        }
        TestSupport.expectEqual(hedged, 2)

        // Si la primera falla, la repetida sirve de reintento.
        let failing = Counter()
        let retried = try? await HedgedRequest.run(after: 0.05) { () async throws -> Int in
            let attempt = failing.next()
            if attempt == 1 { throw URLError(.networkConnectionLost) }
            return attempt
        }
        TestSupport.expectEqual(retried, 2)

        // Un 429 rápido de la repetida no le gana a la primera, que sí responde bien.
        let limited = Counter()
        let preferred = try? await HedgedRequest.run(
            after: 0.05,
            isUsable: { $0 == 1 },
            shouldStopBeforeHedge: { $0 == 2 }
        ) { () async throws -> Int in
            let attempt = limited.next()
            if attempt == 1 { try await Task.sleep(nanoseconds: 200_000_000) }
            return attempt
        }
        TestSupport.expectEqual(preferred, 1)

        // Un 429 rápido de la primera ANTES de lanzar la repetida aborta la espera al instante.
        let rateLimitedFirst = Counter()
        let immediate = try? await HedgedRequest.run(
            after: 1.0,
            isUsable: { $0 == 200 },
            shouldStopBeforeHedge: { $0 == 429 }
        ) { () async throws -> Int in
            _ = rateLimitedFirst.next()
            return 429
        }
        TestSupport.expectEqual(immediate, 429)
        TestSupport.expectEqual(rateLimitedFirst.count, 1)
    }

    static func run() {
        // Corta en mitad de la pausa, solo cuando el trozo ya pasa de 25 s y la pausa es >= 0.5 s.
        TestSupport.expectEqual(cuts(speech(26) + silence(0.8) + speech(5)), [Int(26.26 * Double(rate))])
        TestSupport.expectEqual(cuts(speech(15) + silence(1) + speech(10)), [])
        // Sin pausas no se corta nunca: no se parte ninguna palabra.
        TestSupport.expectEqual(cuts(speech(40)), [])
        TestSupport.expectEqual(cuts(speech(26) + silence(0.3) + speech(5)), [])

        // Misma transcripción si coinciden las palabras, aunque cambien mayúsculas y puntuación.
        TestSupport.expect(TranscriptWords.same("Hola, ¿qué tal me escuchas?", "Hola ¿Qué tal me escuchas"), "same words")
        TestSupport.expect(!TranscriptWords.same("Sube la PR de la práctica.", "Sube la peor de la práctica."), "different word")
        TestSupport.expect(!TranscriptWords.same("esta bien", "está bien"), "accents count")
        TestSupport.expect(!TranscriptWords.same("", ""), "empty is never the same")

        // Solo se gasta una limpieza de más si quedan tokens de sobra en el último minuto.
        let now = Date()
        func response(remaining: Int, requests: Int = 90) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://api.groq.com")!, statusCode: 200, httpVersion: nil, headerFields: [
                "x-ratelimit-remaining-tokens": String(remaining), "x-ratelimit-remaining-requests": String(requests),
            ])!
        }
        // Las últimas peticiones del día se guardan para cuando hacen falta al soltar.
        CleanupTokenBudget.record(response(remaining: 7_000, requests: 5), model: "qwen", now: now)
        CleanupTokenBudget.record(response(remaining: 7_000, requests: 90), model: "gpt", now: now)
        TestSupport.expect(!CleanupTokenBudget.hasRoomForExtraCleanup(now: now.addingTimeInterval(600)), "last requests of the day")
        CleanupTokenBudget.record(response(remaining: 7_000, requests: 0), model: "qwen", now: now)
        TestSupport.expect(CleanupTokenBudget.hasRoomForExtraCleanup(now: now), "a spent model leaves the other one")
        CleanupTokenBudget.record(response(remaining: 1_500), model: "gpt", now: now)
        TestSupport.expect(!CleanupTokenBudget.hasRoomForExtraCleanup(now: now.addingTimeInterval(10)), "low budget")
        TestSupport.expect(CleanupTokenBudget.hasRoomForExtraCleanup(now: now.addingTimeInterval(61)), "budget refills")
        CleanupTokenBudget.record(response(remaining: 7_000), model: "gpt", now: now)
        TestSupport.expect(CleanupTokenBudget.hasRoomForExtraCleanup(now: now), "plenty of budget")

        // Cuándo se repite una petición lenta (solo ante atascos reales para ahorrar cuota).
        TestSupport.expectApproximatelyEqual(TranscriptionService.hedgeDelay(audioSeconds: 10), 1.4)
        TestSupport.expectApproximatelyEqual(TranscriptionService.hedgeDelay(audioBytes: 10 * 32_000), 1.4)
        TestSupport.expectApproximatelyEqual(PostProcessingService.hedgeDelay(transcript: "uno dos tres cuatro"), 1.224)

        // Failover automático de modelos Whisper en Groq (duplica cuota diaria 100 -> 200).
        TestSupport.expectEqual(
            TranscriptionService.fallbackTranscriptionModel(for: "whisper-large-v3-turbo", host: "api.groq.com"),
            "whisper-large-v3"
        )
        TestSupport.expectEqual(
            TranscriptionService.fallbackTranscriptionModel(for: "whisper-large-v3", host: "api.groq.com"),
            "whisper-large-v3-turbo"
        )
        TestSupport.expectEqual(
            TranscriptionService.fallbackTranscriptionModel(for: "whisper-large-v3-turbo", host: "api.openai.com"),
            nil
        )

        // Un final de menos de 5 s se transcribe junto con el trozo anterior.
        let cutPoints = [25 * rate, 50 * rate, 75 * rate]
        let minimumTail = IncrementalTranscriber.minimumTailSamples
        TestSupport.expectEqual(IncrementalTranscriber.keptChunkCount(cuts: cutPoints, totalSamples: 78 * rate, minimumTailSamples: minimumTail), 2)
        TestSupport.expectEqual(IncrementalTranscriber.keptChunkCount(cuts: cutPoints, totalSamples: 85 * rate, minimumTailSamples: minimumTail), 3)
        TestSupport.expectEqual(IncrementalTranscriber.keptChunkCount(cuts: [25 * rate], totalSamples: 28 * rate, minimumTailSamples: minimumTail), 0)

        // Recorte de silencio y compresión M4A en memoria.
        let silentClip = AudioUploadCompressor.trimSilence(silence(2))
        TestSupport.expect(!silentClip.hasSpeech, "pure digital silence reports hasSpeech == false")

        // Voz suave / susurrada (RMS ~100) nunca debe descartarse.
        let whispered = (0..<rate).map { Int16(140 * sin(Double($0) * 0.2)) }
        let whisperedResult = AudioUploadCompressor.trimSilence(whispered)
        TestSupport.expect(whisperedResult.hasSpeech, "quiet whispered speech is preserved")
        TestSupport.expectEqual(whisperedResult.samples.count, whispered.count)

        // Un golpe fuerte (pico 25000) nunca puede eliminar un susurro muy bajo (RMS ~60) tras 0,5 s de silencio.
        let pop = (0..<320).map { Int16(25_000 * sin(Double($0) * 0.4)) }
        let veryQuietWhisper = (0..<rate).map { Int16(85 * sin(Double($0) * 0.2)) }
        let popAndWhisper = silence(1.0) + pop + silence(0.5) + veryQuietWhisper + silence(1.0)
        let popTrimmed = AudioUploadCompressor.trimSilence(popAndWhisper)
        TestSupport.expect(popTrimmed.hasSpeech, "very quiet whisper after loud pop detected")
        TestSupport.expect(popTrimmed.samples.count >= Int(1.5 * Double(rate)), "very quiet whisper (RMS ~60) after loud pop is not clipped")

        let paddedSpeech = silence(1.0) + speech(1.0) + silence(1.0)
        let trimmed = AudioUploadCompressor.trimSilence(paddedSpeech)
        TestSupport.expect(trimmed.hasSpeech, "speech detected after trimming")
        TestSupport.expect(trimmed.samples.count < paddedSpeech.count, "leading/trailing silence trimmed")
        TestSupport.expect(trimmed.samples.count >= Int(1.0 * Double(rate)), "speech preserved with padding")
        let compressed = AudioUploadCompressor.preparePayload(samples: speech(2.0), trimSilence: false, compressToM4A: true)
        TestSupport.expect(compressed.hasSpeech, "compressed speech hasSpeech")
        TestSupport.expectEqual(compressed.fileName, "audio.m4a")
        TestSupport.expect(compressed.data.count < 35_000, "M4A payload is much smaller than 64KB WAV")

        let uncompressed = AudioUploadCompressor.preparePayload(samples: speech(2.0), trimSilence: false, compressToM4A: false)
        TestSupport.expectEqual(uncompressed.fileName, "audio.wav")
        TestSupport.expect(TranscriptionService.supportsCompressedUpload(host: "api.groq.com"), "Groq supports M4A")
        TestSupport.expect(TranscriptionService.supportsCompressedUpload(host: "api.eu.deepgram.com"), "Deepgram EU supports M4A")
        TestSupport.expect(!TranscriptionService.supportsCompressedUpload(host: "localhost"), "Local servers keep WAV")

        TestSupport.expectEqual(IncrementalTranscriber.join([" Hola. ", "", "Adiós."]), "Hola. Adiós.")

        // La pista lleva el glosario y el final del texto anterior, sin pasar del límite.
        TestSupport.expectEqual(TranscriptionService.prompt(vocabulary: nil, previousText: nil), nil)
        TestSupport.expectEqual(TranscriptionService.prompt(vocabulary: "Glosario: Budky.", previousText: "  "), "Glosario: Budky.")
        TestSupport.expectEqual(TranscriptionService.prompt(vocabulary: nil, previousText: "Hola, qué tal."), "Hola, qué tal.")
        TestSupport.expectEqual(TranscriptionService.prompt(vocabulary: "Glosario: Budky.", previousText: "Hola."), "Glosario: Budky. Hola.")
        let longText = Array(repeating: "palabra", count: 100).joined(separator: " ")
        let prompt = TranscriptionService.prompt(vocabulary: "Glosario: Budky.", previousText: longText) ?? ""
        TestSupport.expect(prompt.hasPrefix("Glosario: Budky. palabra"), "tail starts at a word")
        TestSupport.expect(prompt.count <= "Glosario: Budky. ".count + TranscriptionService.maximumPreviousTextCharacters, "tail is bounded")
        let fullGlossary = String(repeating: "x", count: 600)
        let bounded = TranscriptionService.prompt(vocabulary: fullGlossary, previousText: longText) ?? ""
        TestSupport.expect(bounded.count <= TranscriptionService.maximumPromptCharacters, "prompt fits the provider limit")

        // Los trozos se suben como WAV de 16 kHz mono PCM16, igual que la grabación.
        let samples: [Int16] = [0, 1000, -1000, 32767, -32768]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try IncrementalTranscriber.wavData(samples).write(to: url)
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            TestSupport.expectEqual(file.processingFormat.sampleRate, Double(rate))
            TestSupport.expectEqual(file.processingFormat.channelCount, 1)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16)!
            try file.read(into: buffer)
            TestSupport.expectEqual(Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength))), samples)
        } catch {
            TestSupport.expect(false, "WAV round trip failed: \(error)")
        }
    }
}
