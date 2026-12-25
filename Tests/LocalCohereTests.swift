import Foundation

private struct FakeCohereError: LocalizedError {
    var errorDescription: String? { "Cohere model unavailable" }
}

private struct FakeCloudBackupError: LocalizedError {
    var errorDescription: String? { "Cloud failed" }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

private final class SampleCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int] = []
    func append(_ count: Int) { lock.withLock { counts.append(count) } }
    var values: [Int] { lock.withLock { counts } }
}

enum LocalCohereTests {
    private static let rate = CoherePauseChunker.sampleRate

    private static func speech(_ seconds: Double, amplitude: Double = 3_000) -> [Int16] {
        (0..<Int(seconds * Double(rate))).map { Int16(amplitude * sin(Double($0) * 0.2)) }
    }

    private static func silence(_ seconds: Double) -> [Int16] {
        Array(repeating: 20, count: Int(seconds * Double(rate)))
    }

    private static func runChunker(_ audio: [Int16], block: Int = 1_600) -> [Int] {
        var chunker = CoherePauseChunker()
        var cuts: [Int] = []
        var idx = 0
        while idx < audio.count {
            let end = min(idx + block, audio.count)
            cuts += chunker.append(Array(audio[idx..<end]))
            idx = end
        }
        return cuts
    }

    static func run() async {
        testPauseChunker()
        testLocalTranscriptCleaner()
        testVocabularyMatcher()
        testCleanupRouter()
        testLanguageNormalization()
        testChunkJoiner()
        await testIncrementalTranscriber()
        await testLocalEngineCloudFallback()
    }

    private static func testPauseChunker() {
        // Corta tras >= 10 s con pausa >= 0,6 s.
        let naturalCuts = runChunker(speech(11.0) + silence(0.8) + speech(4.0))
        TestSupport.expectEqual(naturalCuts.count, 1)
        TestSupport.expect(naturalCuts[0] >= 11 * rate && naturalCuts[0] <= Int(11.8 * Double(rate)), "cut falls inside pause")

        // No corta si el tramo lleva < 10 s o la pausa es < 0,6 s.
        TestSupport.expectEqual(runChunker(speech(7.0) + silence(1.0) + speech(3.0)), [])
        TestSupport.expectEqual(runChunker(speech(12.0) + silence(0.3) + speech(4.0)), [])

        // Si se habla sin pausa hasta 28 s, fuerza corte en el tramo más suave de los últimos 2 s.
        let dipAt26_5s = speech(26.5, amplitude: 3_000) + speech(0.4, amplitude: 300) + speech(3.1, amplitude: 3_000)
        let forcedCuts = runChunker(dipAt26_5s)
        TestSupport.expectEqual(forcedCuts.count, 1)
        TestSupport.expect(
            forcedCuts[0] >= Int(26.4 * Double(rate)) && forcedCuts[0] <= Int(27.0 * Double(rate)),
            "forced cut picks quietest dip before 28s"
        )
    }

    private static func testLocalTranscriptCleaner() {
        // Muletillas y tartamudeos.
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("eh pues que me que me conteste de de una forma"),
            "Pues que me conteste de una forma"
        )
        // Conserva énfasis intencionado ("no no", "muy muy").
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("No no, eso es muy muy bueno."),
            "No no, eso es muy muy bueno."
        )
        // Extensiones dictadas.
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("Revisa el archivo agents punto md y config punto json."),
            "Revisa el archivo agents.md y config.json."
        )
        // Cortes falsos entre pausas.
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("O sea. Noto diferencia. Y. Luego revisa."),
            "O sea, noto diferencia. Y luego revisa."
        )
        // Frase repetida de 2-4 palabras.
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("te cuento aquí te cuento aquí cómo va"),
            "Te cuento aquí cómo va"
        )
    }

    private static func testVocabularyMatcher() {
        let vocab = """
        Claude
        Codex
        Drive
        bro
        Railway
        Superwall
        Paywall
        Cutmax
        FreeFlow
        Groq
        OpenWhispr
        Wispr Flow
        T3 Code
        Todoist
        Notion
        Grok
        Budky
        Cloudflare
        Superwhisper
        """

        // Capa 1: uniones y mayúsculas exactas sin nube.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "Compara Super Whisper con free flow y t3 code.",
                cloudReference: nil,
                vocabulary: vocab
            ),
            "Compara Superwhisper con FreeFlow y T3 Code."
        )

        // Capa 2: cruce con Deepgram corrige nombres ambiguos y multi-palabra sin cruzar comas.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "Todo lo delego a Claudio, de hecho, usando Totelescode y Teters Code en noción.",
                cloudReference: "Todo lo delego a Claude, de hecho, usando T3 Code y T3 Code en Notion.",
                vocabulary: vocab
            ),
            "Todo lo delego a Claude, de hecho, usando T3 Code y T3 Code en Notion."
        )

        // Corregir un nombre no se come las palabras de al lado.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "Abre el archivo de Bootkey y dile a Claudia que lo revise en T3 Code.",
                cloudReference: "Abre el archivo de Budky y dile a Claude que lo revise en T3 Code.",
                vocabulary: vocab
            ),
            "Abre el archivo de Budky y dile a Claude que lo revise en T3 Code."
        )
        // Si Cohere pega al nombre las palabras vecinas, se recuperan separadas.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "Las que son con mis amigos Vanadrive. Y las capturas las borras.",
                cloudReference: "Las que son con mis amigos Van a Drive. Y las capturas las borras.",
                vocabulary: vocab
            ),
            "Las que son con mis amigos van a Drive. Y las capturas las borras."
        )

        // Sin confirmación de Deepgram, "noción" en español normal NO se toca.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "No tengo ni noción de todo eso en Code y Super.",
                cloudReference: "No tengo ni noción de todo eso en Code y Super.",
                vocabulary: vocab
            ),
            "No tengo ni noción de todo eso en Code y Super."
        )

        // Capa 3: nombre propio capitalizado en mitad de frase se corrige incluso sin Deepgram.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "A pesar de tener puesta la cuenta de Budgie, tira de la de David.",
                cloudReference: "A pesar de tener puesta la cuenta de Budgy, tira de la de David.",
                vocabulary: vocab
            ),
            "A pesar de tener puesta la cuenta de Budky, tira de la de David."
        )
    }

    private static func testCleanupRouter() {
        // Corto/medio limpio sin autocorrección -> salta el LLM (0 cuota, 0 ms).
        TestSupport.expect(
            CohereCleanupRouter.canBypassLLM(
                cleanedTranscript: "Busca el archivo agents.md y revisa los tests del proyecto.",
                recordedSeconds: 12.0,
                outputLanguage: "",
                styleInstruction: nil,
                customSystemPrompt: "",
                appName: "T3 Code",
                bundleIdentifier: "dev.t3.code",
                windowTitle: nil
            ),
            "clean short/medium dictation bypasses LLM"
        )

        // Dictado largo (>= 25 s) -> pasa por LLM para párrafos y pulido.
        TestSupport.expect(
            !CohereCleanupRouter.canBypassLLM(
                cleanedTranscript: "Texto largo de ejemplo.",
                recordedSeconds: 30.0,
                outputLanguage: "",
                styleInstruction: nil,
                customSystemPrompt: "",
                appName: "T3 Code",
                bundleIdentifier: "dev.t3.code",
                windowTitle: nil
            ),
            "long dictation >= 25s routes to LLM"
        )

        // Autocorrección -> pasa por LLM.
        TestSupport.expect(
            !CohereCleanupRouter.canBypassLLM(
                cleanedTranscript: "Quedamos el martes, no perdón, el jueves.",
                recordedSeconds: 5.0,
                outputLanguage: "",
                styleInstruction: nil,
                customSystemPrompt: "",
                appName: "T3 Code",
                bundleIdentifier: "dev.t3.code",
                windowTitle: nil
            ),
            "self-correction routes to LLM"
        )

        // Correo o idioma de salida -> pasa por LLM.
        TestSupport.expect(
            !CohereCleanupRouter.canBypassLLM(
                cleanedTranscript: "Hola Juan, te mando el resumen.",
                recordedSeconds: 4.0,
                outputLanguage: "",
                styleInstruction: nil,
                customSystemPrompt: "",
                appName: "Mail",
                bundleIdentifier: "com.apple.mail",
                windowTitle: "Inbox"
            ),
            "email app routes to LLM"
        )
        TestSupport.expect(
            !CohereCleanupRouter.canBypassLLM(
                cleanedTranscript: "Hola mundo.",
                recordedSeconds: 2.0,
                outputLanguage: "English",
                styleInstruction: nil,
                customSystemPrompt: "",
                appName: "Notes",
                bundleIdentifier: "com.apple.Notes",
                windowTitle: nil
            ),
            "translation routes to LLM"
        )
    }

    private static func testLanguageNormalization() {
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("es"), "es")
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(" ES "), "es")
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("auto"), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("multi"), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(""), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(nil), nil)
    }

    private static func testChunkJoiner() {
        // Empalma por las palabras repetidas y descarta el punto y la mayúscula inventados en el corte.
        TestSupport.expectEqual(
            CohereChunkJoiner.join(
                "Mira si el sistema está cambiando las respuestas, ¿vale? O...",
                "las respuestas, ¿vale? O si está haciendo que conteste peor.",
                overlapSeconds: 3
            ),
            "Mira si el sistema está cambiando las respuestas, ¿vale? O si está haciendo que conteste peor."
        )
        TestSupport.expectEqual(
            CohereChunkJoiner.join("No sé por qué lo hace.", "se por qué lo hace así siempre.", overlapSeconds: 3),
            "No sé por qué lo hace así siempre."
        )
        // Una frase repetida lejos del corte no se confunde con el solape.
        TestSupport.expectEqual(
            CohereChunkJoiner.join(
                "O sea, primero abre la lista. O sea, luego mira la fecha.",
                "luego mira la fecha y borra la lista. O sea, todo.",
                overlapSeconds: 3
            ),
            "O sea, primero abre la lista. O sea, luego mira la fecha y borra la lista. O sea, todo."
        )
        // Sin coincidencia fiable no une: una sola palabra común no basta.
        TestSupport.expectEqual(CohereChunkJoiner.join("Hola a todos.", "Mañana voy a casa.", overlapSeconds: 3), nil)
        TestSupport.expectEqual(CohereChunkJoiner.join("Hola.", "", overlapSeconds: 3), nil)
    }

    private static func testIncrementalTranscriber() async {
        // El segundo trozo repite el final del primero y se empalma con una sola llamada.
        let overlapped = SampleCounts()
        let overlapping = CohereIncrementalTranscriber(language: "es") { samples, _ in
            overlapped.append(samples.count)
            return overlapped.values.count == 1 ? "Mira la lista, por favor. Y..." : "por favor. Y luego me avisas."
        }
        overlapping.append(speech(11.0) + silence(0.8) + speech(3.0))
        let merged = try? await overlapping.finish()
        TestSupport.expectEqual(merged, "Mira la lista, por favor. Y luego me avisas.")
        TestSupport.expectEqual(overlapped.values.count, 2)
        TestSupport.expect(overlapped.values[1] > 5 * rate && overlapped.values[1] < 8 * rate, "second chunk carries the overlap")

        // Trozo y solape nunca superan la ventana de 30 s del modelo.
        let long = SampleCounts()
        let longDictation = CohereIncrementalTranscriber(language: "es") { samples, _ in
            long.append(samples.count)
            return ""
        }
        longDictation.append(speech(70))
        _ = try? await longDictation.finish()
        TestSupport.expect(long.values.allSatisfy { $0 <= CohereIncrementalTranscriber.maximumRequestSamples }, "requests fit the model window")

        // Si el solape no coincide, transcribe el trozo solo para no perder ni repetir palabras.
        let calls = AtomicCounter()
        let transcriber = CohereIncrementalTranscriber(language: "es") { _, _ in
            calls.increment()
            return calls.count == 1 ? "O sea." : "Noto diferencia."
        }
        transcriber.append(speech(11.0))
        transcriber.append(silence(0.8))
        transcriber.append(speech(3.0))
        let joined = try? await transcriber.finish()
        TestSupport.expectEqual(calls.count, 3)
        TestSupport.expectEqual(joined, "O sea, noto diferencia.")

        // Cola de silencio puro al final no dispara segunda llamada.
        let silentTailCalls = AtomicCounter()
        let silentTail = CohereIncrementalTranscriber(language: "es") { _, _ in
            silentTailCalls.increment()
            return "Solo el primer trozo."
        }
        silentTail.append(speech(11.0))
        silentTail.append(silence(1.5))
        let onlyFirst = try? await silentTail.finish()
        TestSupport.expectEqual(silentTailCalls.count, 1)
        TestSupport.expectEqual(onlyFirst, "Solo el primer trozo.")
    }

    private static func testLocalEngineCloudFallback() async {
        let cloudCalls = AtomicCounter()
        let ok = try? await LocalEngineCloudFallback.transcribe(
            cloudAvailable: true,
            local: { "Texto local de Cohere" },
            cloud: { cloudCalls.increment(); return "Texto nube" }
        )
        TestSupport.expectEqual(ok, .init(text: "Texto local de Cohere", localFailure: nil))
        TestSupport.expectEqual(cloudCalls.count, 0)

        // Si Cohere falla (p. ej. SSD desconectado), la nube rescata el dictado.
        let rescued = try? await LocalEngineCloudFallback.transcribe(
            cloudAvailable: true,
            local: { throw FakeCohereError() },
            cloud: { "Rescatado por Deepgram" }
        )
        TestSupport.expectEqual(rescued, .init(text: "Rescatado por Deepgram", localFailure: "Cohere model unavailable"))

        // Si ambos fallan, se informa del error de Cohere.
        do {
            _ = try await LocalEngineCloudFallback.transcribe(
                cloudAvailable: true,
                local: { throw FakeCohereError() },
                cloud: { throw FakeCloudBackupError() }
            )
            TestSupport.expect(false, "double failure should throw")
        } catch {
            TestSupport.expect(error is FakeCohereError, "double failure preserves local error")
        }

        // Cancelar no dispara la nube.
        let cancelledCloud = AtomicCounter()
        do {
            _ = try await LocalEngineCloudFallback.transcribe(
                cloudAvailable: true,
                local: { throw CancellationError() },
                cloud: { cancelledCloud.increment(); return "no" }
            )
            TestSupport.expect(false, "cancellation should propagate")
        } catch {
            TestSupport.expect(error is CancellationError, "cancellation propagates")
        }
        TestSupport.expectEqual(cancelledCloud.count, 0)
    }
}
