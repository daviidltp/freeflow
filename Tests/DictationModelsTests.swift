import Foundation

enum DictationModelsTests {
    private static let groq = DictationModels.groqURL
    private static let cloudflare = DictationModels.cloudflareURL(account: "abc")
    private static let qwen = "qwen/qwen3.8-27b"
    private static let gptOSS = "openai/gpt-oss-120b"

    static func run() async {
        testSavedChoicesAreShownAsTheyWork()
        testCloudVoicesFindTheirKey()
        testCleanupOffersOnlyWhatWorks()
        testQuotaSaysWhatIsLeft()
        let fallback = "openai/gpt-oss-20b"
        let cloud = PostProcessingService(apiKey: "", baseURL: groq, preferredModel: qwen, preferredFallbackModel: fallback)
        TestSupport.expectEqual(cloud.candidateCleanupModels(), [qwen, fallback, gptOSS])
        let single = PostProcessingService(apiKey: "", baseURL: groq, preferredModel: qwen, preferredFallbackModel: qwen)
        TestSupport.expectEqual(single.candidateCleanupModels(), [qwen])
        await testReviewStartsWithTheChosenModel()
    }

    private static func configuration(
        text: String = groq, key: String = "texto", voice: String = "", voiceKey: String = ""
    ) -> ValidatedAPIConfiguration {
        ValidatedAPIConfiguration(apiKey: key, baseURL: text, transcriptionAPIURL: voice, transcriptionAPIKey: voiceKey)
    }

    /// Lo que enseñan los dos selectores con unos ajustes guardados.
    private static func shown(
        _ saved: [String: Any], _ configuration: ValidatedAPIConfiguration
    ) -> (voice: String?, cleanup: String?) {
        let suite = "FreeFlowTests.DictationModels.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        saved.forEach { defaults.set($1, forKey: $0) }

        let engine = TranscriptionEngine(rawValue: defaults.string(forKey: TranscriptionEngine.storageKey) ?? "") ?? .cloud
        let model = defaults.string(forKey: "post_processing_model") ?? qwen
        let usesAI = !defaults.bool(forKey: "preserve_exact_wording")
            && (engine != .cohere || defaults.bool(forKey: DictationReview.storageKey))
        let models = DictationModels.cleanupModels(
            engine: engine, baseURL: configuration.baseURL, apiKey: configuration.apiKey, current: model
        )
        return (
            engine == .cloud
                ? DictationModels.cloudVoice(
                    model: defaults.string(forKey: "transcription_model") ?? "", configuration: configuration
                )?.label
                : engine.rawValue,
            DictationModels.activeCleanup(usesAI: usesAI, models: models, current: model)
        )
    }

    private static func testQuotaSaysWhatIsLeft() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func reading(_ remaining: Int) -> GroqRateLimitSnapshot {
            GroqRateLimitSnapshot(limitRequests: 100, remainingRequests: remaining, resetSeconds: nil, capturedAt: now)
        }
        TestSupport.expectEqual(DictationModels.quota(reading(3), at: now), "Quedan 3 de 100 usos. Vuelve uno cada 14 minutos.")
        TestSupport.expectEqual(
            DictationModels.quota(reading(0), at: now.addingTimeInterval(900)), "Queda 1 de 100 usos. Vuelve uno cada 14 minutos."
        )
        TestSupport.expectEqual(DictationModels.quota(reading(100), at: now), "Quedan 100 de 100 usos.")
        TestSupport.expectEqual(DictationModels.quota([("a", reading(3)), ("b", reading(88))], at: now), "Quedan 3 usos en a y 88 en b.")
        TestSupport.expectEqual(DictationModels.quota([("b", reading(1))], at: now), "Queda 1 uso en b.")
        TestSupport.expectEqual(DictationModels.quota([], at: now), nil)
    }

    private static func testSavedChoicesAreShownAsTheyWork() {
        let local: [String: Any] = [
            "transcription_engine": "cohere", "dictation_ai_review_enabled": true,
            "post_processing_model": qwen, "transcription_model": "nova-3",
        ]
        let deepgram = configuration(voice: DictationModels.deepgramURL, voiceKey: "voz")
        TestSupport.expect(shown(local, deepgram) == ("cohere", qwen), "Cohere con repaso se ve como está")
        TestSupport.expectEqual(
            shown(local.merging(["dictation_ai_review_enabled": false]) { $1 }, deepgram).cleanup, nil
        )

        let cloud: [String: Any] = [
            "transcription_engine": "cloud", "realtime_streaming_enabled": true, "transcription_model": "nova-3",
        ]
        TestSupport.expect(shown(cloud, deepgram) == ("Deepgram en directo", qwen), "Deepgram con Groq se ve como está")

        let llama = "@cf/meta/llama-3.1-8b-instruct-fast"
        let withCloudflare = configuration(text: cloudflare, voice: DictationModels.deepgramURL, voiceKey: "voz")
        TestSupport.expect(
            shown(cloud.merging(["post_processing_model": llama]) { $1 }, withCloudflare) == ("Deepgram en directo", llama),
            "Deepgram con Cloudflare se ve como está"
        )
        TestSupport.expectEqual(
            shown(cloud.merging(["preserve_exact_wording": true]) { $1 }, deepgram).cleanup, nil
        )
    }

    private static func testCloudVoicesFindTheirKey() {
        let deepgram = configuration(voice: "https://api.deepgram.com/v1", voiceKey: "voz")
        TestSupport.expectEqual(DictationModels.configuration(deepgram, using: .deepgram, savedKey: ""), deepgram)
        // De Deepgram a Whisper vale la clave de la limpieza si es de Groq.
        TestSupport.expectEqual(DictationModels.configuration(deepgram, using: .groq, savedKey: ""), configuration())
        // Y nunca se manda la de otro proveedor.
        TestSupport.expectEqual(
            DictationModels.configuration(configuration(text: cloudflare), using: .groq, savedKey: ""), nil
        )
        TestSupport.expectEqual(DictationModels.configuration(configuration(), using: .deepgram, savedKey: ""), nil)
        TestSupport.expectEqual(
            DictationModels.configuration(configuration(), using: .deepgram, savedKey: "voz"),
            configuration(voice: DictationModels.deepgramURL, voiceKey: "voz")
        )
        TestSupport.expectEqual(
            DictationModels.configuration(configuration(key: ""), adding: "nueva", for: .groq), configuration(key: "nueva")
        )
        TestSupport.expectEqual(
            DictationModels.configuration(configuration(text: cloudflare), adding: "nueva", for: .groq),
            configuration(text: cloudflare, voice: groq, voiceKey: "nueva")
        )
    }

    private static func testCleanupOffersOnlyWhatWorks() {
        func models(_ engine: TranscriptionEngine, _ url: String, key: String = "clave", current: String = qwen) -> [String] {
            DictationModels.cleanupModels(engine: engine, baseURL: url, apiKey: key, current: current)
        }
        TestSupport.expectEqual(models(.cohere, groq), [qwen, gptOSS])
        TestSupport.expectEqual(models(.cohere, cloudflare), [])
        TestSupport.expectEqual(models(.cloud, groq, key: ""), [])
        TestSupport.expectEqual(models(.cloud, groq), [qwen, "openai/gpt-oss-20b", gptOSS])
        TestSupport.expectEqual(models(.parakeet, groq), models(.cloud, groq))
        TestSupport.expectEqual(models(.cloud, "http://localhost:11434/v1", current: "llama3"), ["llama3"])
        // Uno que Cohere no usa para repasar: se enseña el que va a usar.
        TestSupport.expectEqual(
            DictationModels.activeCleanup(usesAI: true, models: models(.cohere, groq), current: "openai/gpt-oss-20b"), qwen
        )
        TestSupport.expectEqual(DictationModels.cleanupModel(gptOSS, movedTo: groq), gptOSS)
        TestSupport.expectEqual(DictationModels.cleanupModel(qwen, movedTo: DictationModels.cerebrasURL), "qwen-3.8-27b")
        TestSupport.expectEqual(DictationModels.cloudflareAccount(in: cloudflare), "abc")
        // La reserva nunca es el mismo modelo que limpia: si no, no habría segundo intento.
        TestSupport.expectEqual(DictationModels.fallbackModel(gptOSS, for: gptOSS, baseURL: groq), qwen)
        TestSupport.expectEqual(DictationModels.fallbackModel(gptOSS, for: qwen, baseURL: groq), gptOSS)
    }

    private static func testReviewStartsWithTheChosenModel() async {
        TestSupport.expectEqual(DictationReview.models(first: qwen), [qwen, gptOSS])
        TestSupport.expectEqual(DictationReview.models(first: gptOSS), [gptOSS, qwen])
        TestSupport.expectEqual(DictationReview.models(first: "openai/gpt-oss-20b"), [qwen, gptOSS])

        let service = PostProcessingService(apiKey: "test", preferredModel: gptOSS) { request in
            let body = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": "Dame cuatro opciones."]]],
            ])
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let answer = await service.review("Dame tres, no, cuatro opciones.", vocabulary: [])
        TestSupport.expectEqual(answer?.model, gptOSS)
    }
}
