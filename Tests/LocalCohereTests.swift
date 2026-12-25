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
    private static let rate = CohereLiveTranscriber.sampleRate

    private static func speech(_ seconds: Double, amplitude: Double = 3_000) -> [Int16] {
        (0..<Int(seconds * Double(rate))).map { Int16(amplitude * sin(Double($0) * 0.2)) }
    }

    private static func silence(_ seconds: Double) -> [Int16] {
        Array(repeating: 20, count: Int(seconds * Double(rate)))
    }

    /// Entrega el audio como el micro y deja terminar cada borrador antes de seguir.
    private static func dictate(_ audio: [Int16], to transcriber: CohereLiveTranscriber) async {
        var start = 0
        while start < audio.count {
            let end = min(start + 1_600, audio.count)
            transcriber.append(Array(audio[start..<end]))
            start = end
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    static func run() async {
        testLocalTranscriptCleaner()
        testVocabularyMatcher()
        testCleanupRouter()
        testLanguageNormalization()
        testChunkJoiner()
        await testLiveTranscriber()
        await testLocalEngineCloudFallback()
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

    private static func testLiveTranscriber() async {
        // Si callas antes de soltar, el borrador ya está hecho: soltar no transcribe nada más.
        let ready = SampleCounts()
        let paused = CohereLiveTranscriber(language: "es") { samples, _ in
            ready.append(samples.count)
            return "Hola, ¿qué tal?"
        }
        await dictate(speech(2.0) + silence(0.5), to: paused)
        let callsBeforeRelease = ready.values.count
        let text1 = try? await paused.finish()
        TestSupport.expectEqual(text1, "Hola, ¿qué tal?")
        TestSupport.expectEqual(ready.values.count, callsBeforeRelease)

        // Si sueltas hablando, transcribe la ventana entera, sin perder el final.
        let live = SampleCounts()
        let interrupted = CohereLiveTranscriber(language: "es") { samples, _ in
            live.append(samples.count)
            return "Todo"
        }
        await dictate(speech(1.5), to: interrupted)
        _ = try? await interrupted.finish()
        TestSupport.expectEqual(live.values.last, Int(1.5 * Double(rate)))

        // Dure lo que dure, al soltar nunca queda más que la última ventana.
        let long = SampleCounts()
        let endless = CohereLiveTranscriber(language: "es") { samples, _ in
            long.append(samples.count)
            return ""
        }
        await dictate(speech(70), to: endless)
        _ = try? await endless.finish()
        TestSupport.expect(long.values.allSatisfy { $0 <= 19 * rate }, "every request stays short")

        // Una pausa clara cierra la ventana; la siguiente repite unos segundos y se empalma.
        let overlapping = CohereLiveTranscriber(language: "es") { samples, _ in
            samples.count >= 8 * rate ? "Mira la lista, por favor. Y..." : "por favor. Y luego me avisas."
        }
        await dictate(speech(9.0) + silence(0.8) + speech(2.0) + silence(0.4), to: overlapping)
        let text2 = try? await overlapping.finish()
        TestSupport.expectEqual(text2, "Mira la lista, por favor. Y luego me avisas.")

        // Un borrador lento y ya inútil se corta al soltar: no hay que esperarlo.
        let slow = CohereLiveTranscriber(language: "es") { samples, _ in
            if samples.count < 3 * rate { try await Task.sleep(nanoseconds: 5_000_000_000) }
            return "Entero"
        }
        await dictate(speech(2.0) + silence(0.3) + speech(2.0), to: slow)
        let start = ContinuousClock.now
        let text3 = try? await slow.finish()
        TestSupport.expectEqual(text3, "Entero")
        TestSupport.expect(ContinuousClock.now - start < .seconds(2), "a stale draft must not delay the text")

        // Si el motor falla, el error llega a la app para que use la reserva.
        let broken = CohereLiveTranscriber(language: "es") { _, _ in throw FakeCohereError() }
        await dictate(speech(1.0) + silence(0.3), to: broken)
        do {
            _ = try await broken.finish()
            TestSupport.expect(false, "engine errors must reach the app")
        } catch {
            TestSupport.expect(error is FakeCohereError, "unexpected error")
        }

        // Solo silencio: ni una llamada.
        let quiet = SampleCounts()
        let nothing = CohereLiveTranscriber(language: "es") { samples, _ in
            quiet.append(samples.count)
            return "Gracias."
        }
        await dictate(silence(2.0), to: nothing)
        let text4 = try? await nothing.finish()
        TestSupport.expectEqual(text4, "")
        TestSupport.expectEqual(quiet.values.count, 0)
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
