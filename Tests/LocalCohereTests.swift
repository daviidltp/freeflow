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

    /// Ruido sin tono: una respiración o el clic de la tecla.
    private static func breath(_ seconds: Double, amplitude: Int) -> [Int16] {
        var generator = SystemRandomNumberGenerator()
        return (0..<Int(seconds * Double(rate))).map { _ in Int16(Int.random(in: -amplitude...amplitude, using: &generator)) }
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
        testTextFinisher()
        testLanguageNormalization()
        testTimedJoin()
        await testLiveTranscriber()
        await testLocalEngineCloudFallback()
        testDictationFormat()
        await testDictationReview()
    }

    /// El repaso con IA mejora el texto si llega a tiempo y es fiel; si no, vale el local.
    private static func testDictationFormat() {
        TestSupport.expectEqual(
            DictationFormat.numberedList("Tengo dos cosas. Uno, llamar a Juan. Dos, comprar pan."),
            "Tengo dos cosas.\n\n1. Llamar a Juan.\n2. Comprar pan."
        )
        let intro = "Estas son las mejoras del taller. Te las voy enumerando, ¿vale?"
        let tail = "Por otra parte, el presupuesto es de 5.000 euros."
        let mixed = intro + " Uno, limpiar la mesa. Dos, revisar la puerta. Tres, pintar. 4. Ventilar.\n\n5. Ahorrar un 30%.\n\n" + tail
        let expected = intro + "\n\n1. Limpiar la mesa.\n2. Revisar la puerta.\n3. Pintar.\n4. Ventilar.\n5. Ahorrar un 30%.\n\n" + tail
        TestSupport.expectEqual(DictationFormat.numberedList(mixed), expected)
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: mixed, style: .formal, cleanup: .clean), expected)
        TestSupport.expectEqual(DictationReview.accepted(mixed, for: expected, vocabulary: []), nil)
        TestSupport.expectEqual(DictationFormat.numberedList(expected), expected)
        TestSupport.expectEqual(DictationFormat.numberedList(mixed.replacingOccurrences(of: "\n\n", with: " ")), expected)
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: mixed, style: .formal, cleanup: .verbatim), mixed)
        let spoken = "Lista de la compra, uno, bacon, dos, plátanos, tres, queso"
        let list = "Lista de la compra:\n1. Bacon\n2. Plátanos\n3. Queso"
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: spoken, style: .formal, cleanup: .clean), list)
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: spoken, style: .formal, cleanup: .verbatim), spoken)
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: spoken, style: .formal, cleanup: .noFillers), spoken)
        TestSupport.expectEqual(DictationFormat.numberedList("Lista de la compra: 1. bacon, 2. plátanos, 3. queso"), list)
        TestSupport.expectEqual(DictationFormat.numberedList(list), list)
        TestSupport.expectEqual(DictationFormat.numberedList("Lista de la compra, uno, bacon, dos, plátanos y tres, queso"), list)
        let long = "Lista, uno, pan, dos, té, tres, sal, cuatro, café, cinco, fruta, seis, agua, siete, leche, ocho, arroz, nueve, ajo, diez, queso, once, uvas y doce, cacao"
        TestSupport.expectEqual(DictationFormat.listMarkers(DictationFormat.numberedList(long)), Array(1...12))
        let spaced = list.replacingOccurrences(of: ":\n", with: ":\n\n")
        TestSupport.expectEqual(DictationReview.accepted(spaced, for: list, vocabulary: []), spaced)
        TestSupport.expectEqual(DictationReview.accepted("16:30", for: "¿Qué hora es?", vocabulary: []), nil)
        TestSupport.expectEqual(DictationReview.accepted(spoken, for: list, vocabulary: []), nil)
        TestSupport.expectEqual(DictationReview.accepted(list, for: list, vocabulary: []), list)
        for sentence in ["Tengo dos perros y tres gatos.", "Lista de la compra, dos huevos, tres patatas.",
                         "Uno, dos, tres.", "Lista, uno, pan, tres, queso.", "Uno de cada dos, tres veces."] {
            TestSupport.expectEqual(DictationFormat.numberedList(sentence), sentence)
        }
        TestSupport.expectEqual(DictationFormat.standaloneAmount("Veinticinco euros"), "25 €")
        TestSupport.expectEqual(DictationFormat.standaloneAmount("Quince por ciento"), "15 %")
        TestSupport.expectEqual(DictationFormat.standaloneAmount("Debo quince euros"), nil)
        for (spoken, formatted) in [
            ("Primero, pan, segundo, leche, tercero, queso, cuarto, fruta", "1. Pan\n2. Leche\n3. Queso\n4. Fruta"),
            ("Cuatro y cuarto de la tarde", "16:15"), ("Cuatro de la tarde", "16:00"),
            ("Cuatro y media", "4:30"), ("Doce y media del mediodía", "12:30"),
            ("De diez de la mañana a dos de la tarde", "De 10:00 a 14:00"),
            ("Treinta y un euros", "31 €"), ("El treinta y un por ciento", "El 31 %"),
            ("Treinta y un euros con cincuenta", "31,50 €"), ("Son mil euros", "Son 1.000 €"),
            ("Cuatro y media de la tarde", "16:30"), ("Veintiún euros", "21 €"),
            ("De cuatro y media a seis y media de la tarde", "De 16:30 a 18:30"),
            ("Veinticinco euros con cincuenta", "25,50 €"), ("Diez euros y quince por ciento", "10 € y 15 %"),
            ("Veinticinco euros", "25 €"), ("El quince por ciento", "El 15 %"),
            ("A las cuatro y media de la tarde", "A las 16:30"),
            ("Ana arroba ejemplo punto com", "ana@ejemplo.com"),
            ("Hola Ángel, he terminado, un abrazo, David", "Hola Ángel,\n\nHe terminado.\n\nUn abrazo,\nDavid"),
            ("Tengo tres tareas, llamar, comprar y estudiar", "Tengo tres tareas:\n- Llamar\n- Comprar\n- Estudiar"),
            ("Ya está listo. Por cierto, mañana voy.", "Ya está listo.\n\nPor cierto, mañana voy.")
        ] {
            TestSupport.expectEqual(DictationReview.accepted(formatted, for: spoken, vocabulary: []), formatted)
        }
    }

    private static func testDictationReview() async {
        func review(_ text: String, answer: String, delay: Double = 0) async -> String? {
            let service = PostProcessingService(apiKey: "test", transport: { request in
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            return await service.review(text, vocabulary: ["Budky", "Claude", "Wispr Flow", "OpenWhispr", "bro"])?.text
        }
        let better = await review("Dame tres, no, cuatro opciones.", answer: "Dame cuatro opciones.")
        TestSupport.expectEqual(better, "Dame cuatro opciones.")
        let short = await review("Pregúntale a Claudia", answer: "Pregúntale a Claude.")
        TestSupport.expectEqual(short, "Pregúntale a Claude.")
        let swapped = await review("Compáralo con los ajustes de Super Whisper.", answer: "Compáralo con los ajustes de Wispr Flow.")
        TestSupport.expect(swapped == nil, "a dictionary name nobody said must not appear")
        for (text, answer) in [
            ("Abre Super Whisper ahora mismo.", "Abre OpenWhispr ahora mismo."),
            ("Super Whisper lo hace mejor.", "Wispr Flow lo hace mejor."),
            ("Me gusta Super Whisper, lo uso mucho.", "Me gusta Wispr Flow, lo uso mucho."),
            ("En Super Whisper los ajustes son distintos.", "En Wispr Flow los ajustes son distintos."),
        ] {
            let similar = await review(text, answer: answer)
            TestSupport.expect(similar == nil, "a similar dictionary name nobody said must not appear")
        }
        let heard = await review("Con Whisper Flou lo hago mejor.", answer: "Con Wispr Flow lo hago mejor.")
        TestSupport.expectEqual(heard, "Con Wispr Flow lo hago mejor.")
        let inside = await review("Dame tres, no, cuatro libros.", answer: "Dame cuatro libros.")
        TestSupport.expectEqual(inside, "Dame cuatro libros.")
        for answer in ["Son las seis.", "En Japón son las seis de la tarde, ocho horas más que aquí."] {
            let answered = await review("¿Qué hora es en Japón?", answer: answer)
            TestSupport.expect(answered == nil, "an answer is not a cleanup")
        }
        let start = ContinuousClock.now
        let late = await review("Dame tres, no, cuatro opciones.", answer: "Dame cuatro opciones.", delay: 10)
        TestSupport.expect(late == nil && ContinuousClock.now - start < .seconds(3), "a slow review must not block")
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
        // Énfasis de dos palabras: no es tartamudeo.
        TestSupport.expectEqual(LocalTranscriptCleaner.clean("Que sí, que sí, que ya lo sé."), "Que sí, que sí, que ya lo sé.")
        TestSupport.expectEqual(
            LocalTranscriptCleaner.clean("Allí uso maría.lópez@budky.app."), "Allí uso maria.lopez@budky.app."
        )
        // Correcciones dichas en voz alta.
        for (said, meant) in [
            ("Explícame la práctica seis, perdón, la práctica siete.", "Explícame la práctica siete."),
            ("Quedamos el martes, no, el jueves.", "Quedamos el jueves."),
            ("Mola la velocidad de... Bueno, a la que se corrige esto, a la que se escribe, perdón.", "Mola la velocidad a la que se escribe."),
        ] {
            TestSupport.expectEqual(LocalTranscriptCleaner.clean(said), meant)
        }
        // Frases normales que se parecen a una corrección: no se pierde nada.
        for sentence in [
            "Me gusta la verde, no la azul.", "El de ayer, no, el de hoy sí.",
            "Te llamo por la tarde. Perdón, por la mañana no puedo.", "Me vale el lunes, no, el martes no puedo.",
            "No te he llamado, no te he escrito, perdón.", "Te mando el enlace ahora. Perdón, el enlace no funciona.", "Depende de... Bueno, a mí me da igual.",
        ] {
            TestSupport.expectEqual(LocalTranscriptCleaner.clean(sentence), sentence)
        }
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

        // Capa 1: uniones y mayúsculas exactas.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "Compara Super Whisper con free flow y t3 code.",
                vocabulary: vocab
            ),
            "Compara Superwhisper con FreeFlow y T3 Code."
        )

        // "noción" en español normal NO se toca.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "No tengo ni noción de todo eso en Code y Super.",
                vocabulary: vocab
            ),
            "No tengo ni noción de todo eso en Code y Super."
        )

        // Capa 2: nombre propio capitalizado en mitad de frase.
        TestSupport.expectEqual(
            VocabularyMatcher.apply(
                to: "A pesar de tener puesta la cuenta de Budgie, tira de la de David.",
                vocabulary: vocab
            ),
            "A pesar de tener puesta la cuenta de Budky, tira de la de David."
        )
        TestSupport.expectEqual(
            VocabularyMatcher.apply(to: "Abre Tetris Code y revisa Bootkey y lo de Koodmax.", vocabulary: vocab),
            "Abre T3 Code y revisa Budky y lo de Cutmax."
        )
        // Lo que solo se parece un poco se queda como está.
        let unrelated = "Dile a Claudia que hay un juego como Kahoot. Para Todos, activa T3 Core y usa Cortex. Codecs de vídeo."
        TestSupport.expectEqual(VocabularyMatcher.apply(to: unrelated, vocabulary: vocab), unrelated)
    }

    private static func testCleanupRouter() {
        func bypasses(language: String = "", prompt: String = "", style: WritingStyle = .formal, custom: String = "") -> Bool {
            CohereCleanupRouter.canBypassLLM(
                outputLanguage: language, customSystemPrompt: prompt, style: style, customStyleInstruction: custom
            )
        }
        TestSupport.expect(bypasses(), "local dictation never waits for the network")
        TestSupport.expect(bypasses(style: .casual) && bypasses(style: .veryCasual), "built-in styles are applied on device")
        TestSupport.expect(!bypasses(language: "English"), "translation still needs the LLM")
        TestSupport.expect(!bypasses(prompt: "Responde en verso"), "a custom prompt still needs the LLM")
        TestSupport.expect(!bypasses(style: .casual, custom: "Sin comas"), "an edited style still needs the LLM")
        TestSupport.expect(!bypasses(style: .excited), "the excited style still needs the LLM")
    }

    private static func testTextFinisher() {
        TestSupport.expectEqual(
            LocalTextFinisher.finish("Compra pan, punto y aparte, llama a Marta.", style: .formal),
            "Compra pan.\nLlama a Marta."
        )
        for sentence in ["Me mola el salto de línea.", "Me mola el \"punto y aparte\".", "Eso es punto y aparte.", "Dile que sí, press enter."] {
            TestSupport.expectEqual(LocalTextFinisher.finish(sentence, style: .formal), sentence)
        }
        TestSupport.expectEqual(
            LocalTextFinisher.finish("Hola, ¿qué tal? Te escribo luego.", style: .casual),
            "Hola, qué tal? Te escribo luego"
        )
        TestSupport.expectEqual(
            LocalTextFinisher.finish("¿Vienes? Estoy con Budky y la API.", style: .veryCasual, vocabulary: ["Budky"]),
            "vienes? estoy con Budky y la API"
        )
        let sentence = "Esta frase de ejemplo tiene exactamente diez palabras bien contadas."
        let first = Array(repeating: sentence, count: 5).joined(separator: " ")
        let second = "Por otro lado " + Array(repeating: sentence, count: 4).joined(separator: " ")
        TestSupport.expectEqual(
            LocalTextFinisher.finish(first + " " + second, style: .formal),
            first + "\n\n" + second
        )
        TestSupport.expectEqual(LocalTextFinisher.finish(first, style: .formal), first)
    }

    private static func testLanguageNormalization() {
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("es"), "es")
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(" ES "), "es")
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("auto"), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode("multi"), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(""), nil)
        TestSupport.expectEqual(LocalCohereEngine.normalizedLanguageCode(nil), nil)
    }

    /// Palabras de medio segundo seguidas, a partir de `start`.
    private static func words(_ text: String, from start: Double = 0) -> [TimedWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let begin = start + Double(index) / 2
            return TimedWord(text: String(word), start: begin, end: begin + 0.4)
        }
    }

    private static func testTimedJoin() {
        func join(_ before: [TimedWord], _ after: [TimedWord], at cut: Double) -> String {
            CohereLiveTranscriber.join(before, after, at: cut).map(\.text).joined(separator: " ")
        }
        // Lo repetido se descarta por el instante en que suena.
        TestSupport.expectEqual(
            join(words("Mira la lista."), words("la lista. Y luego", from: 0.5), at: 1.5), "Mira la lista. Y luego"
        )
        // Quien se corrige repitiendo palabras no pierde lo de en medio.
        TestSupport.expectEqual(
            join(words("con la que tenemos"), words("que tenemos, o sea, con la que hacemos", from: 1), at: 2),
            "con la que tenemos o sea, con la que hacemos"
        )
        // Una palabra justo en el corte no sale dos veces.
        TestSupport.expectEqual(
            join(words("Hola a todos."), [TimedWord(text: "todos", start: 1.1, end: 2.0)] + words("los", from: 2.1), at: 1.5),
            "Hola a todos. los"
        )
    }

    private static func testLiveTranscriber() async {
        // Si callas antes de soltar, el borrador ya está hecho: soltar no transcribe nada más.
        let ready = SampleCounts()
        let paused = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            ready.append(samples.count)
            return words("Hola, ¿qué tal?")
        })
        await dictate(speech(2.0) + silence(0.5), to: paused)
        let callsBeforeRelease = ready.values.count
        let text1 = try? await paused.finish()
        TestSupport.expectEqual(text1, "Hola, ¿qué tal?")
        TestSupport.expectEqual(ready.values.count, callsBeforeRelease)

        // Si sueltas hablando, transcribe la ventana entera, sin perder el final.
        let live = SampleCounts()
        let interrupted = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            live.append(samples.count)
            return words("Todo")
        })
        await dictate(speech(1.5), to: interrupted)
        _ = try? await interrupted.finish()
        TestSupport.expectEqual(live.values.last, Int(1.5 * Double(rate)))

        // Con un borrador hecho, al soltar se transcribe lo nuevo con 5 o 6 segundos de contexto: con
        // menos se oye mal el final, y con toda la ventana se espera de más.
        let endings = SampleCounts()
        let extended = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            endings.append(samples.count)
            return words(Array(repeating: "ya", count: samples.count * 2 / rate).joined(separator: " "))
        })
        await dictate(speech(10.0) + silence(0.2), to: extended)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await dictate(speech(1.0), to: extended)
        _ = try? await extended.finish()
        let ending = endings.values.last ?? .max
        TestSupport.expect(ending >= 5 * rate && ending <= 6 * rate, "the ending needs context, but not the whole window")

        // Un correo es una sola palabra larga: si la unión cae dentro, no sale dos veces.
        let email = SampleCounts()
        let spelled = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            email.append(samples.count)
            let seconds = Double(samples.count) / Double(rate)
            // El audio siempre acaba dentro del correo, que empezó en el segundo 3.
            let start = email.values.count < 2 ? 3 : max(0, 3 - (8.4 - seconds))
            return [TimedWord(text: start > 0 ? "ana@budky.app" : "budky.app", start: start, end: seconds)]
        })
        await dictate(speech(7.0) + silence(0.2), to: spelled)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await dictate(speech(1.2), to: spelled)
        let address = try? await spelled.finish()
        TestSupport.expectEqual(address, "ana@budky.app")

        // Hablando sin parar, cada petición sigue siendo corta y no se pierde ni se repite nada.
        let long = SampleCounts()
        let endless = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            long.append(samples.count)
            return words(Array(repeating: "ya", count: samples.count * 2 / rate).joined(separator: " "))
        })
        await dictate(speech(60), to: endless)
        let text2 = try? await endless.finish()
        TestSupport.expect(long.values.allSatisfy { $0 <= 20 * rate }, "every request stays short")
        let count = text2?.split(separator: " ").count ?? 0
        TestSupport.expect((114...126).contains(count), "expected about 120 words, got \(count)")

        // Tras una pausa que cierra la frase, un final dicho en voz baja también se transcribe.
        let murmured = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            words(Array(repeating: "ya", count: samples.count * 2 / rate).joined(separator: " "))
        })
        await dictate(speech(9.0, amplitude: 10_000) + silence(1.0), to: murmured)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await dictate(speech(2.0, amplitude: 400), to: murmured)
        let text5 = try? await murmured.finish()
        let spoken = text5?.split(separator: " ").count ?? 0
        TestSupport.expect(spoken >= 23, "a quiet ending must not be lost, got \(spoken) words")

        // El clic de la tecla al soltar no es voz: el borrador que ya estaba hecho sigue valiendo.
        let clicked = SampleCounts()
        let pressed = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            clicked.append(samples.count)
            return words("Hola, ¿qué tal?")
        })
        await dictate(speech(2.0) + silence(0.5), to: pressed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let callsBeforeClick = clicked.values.count
        await dictate(breath(0.1, amplitude: 2_500), to: pressed)
        _ = try? await pressed.finish()
        TestSupport.expectEqual(clicked.values.count, callsBeforeClick)

        // Si el borrador se cortó con la última palabra a medias, la pausa lo completa: al soltar ya está.
        let clipped = SampleCounts()
        let prompt = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            clipped.append(samples.count)
            return words("Hola, ¿qué tal?")
        })
        await dictate(speech(2.6, amplitude: 10_000) + speech(0.3, amplitude: 400) + silence(0.4), to: prompt)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let callsInPause = clipped.values.count
        _ = try? await prompt.finish()
        TestSupport.expectEqual(clipped.values.count, callsInPause)

        // Ni una respiración. Algo más largo sí se transcribe: puede ser una palabra susurrada.
        let breaths = SampleCounts()
        let breathy = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            breaths.append(samples.count)
            return words("Hola, ¿qué tal?")
        })
        await dictate(speech(2.0, amplitude: 10_000) + silence(0.5), to: breathy)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let callsBeforeBreath = breaths.values.count
        await dictate(breath(0.14, amplitude: 900) + silence(0.2), to: breathy)
        _ = try? await breathy.finish()
        TestSupport.expectEqual(breaths.values.count, callsBeforeBreath)

        let whispers = SampleCounts()
        let whispered = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            whispers.append(samples.count)
            return words("Hola, no")
        })
        await dictate(speech(2.0, amplitude: 10_000) + silence(0.5), to: whispered)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let callsBeforeWhisper = whispers.values.count
        await dictate(breath(0.18, amplitude: 900) + silence(0.2), to: whispered)
        _ = try? await whispered.finish()
        TestSupport.expectEqual(whispers.values.count, callsBeforeWhisper + 1)

        // Una palabra corta justo antes de soltar sí se transcribe.
        let brief = SampleCounts()
        let shortWord = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            brief.append(samples.count)
            return words("Hola, sí")
        })
        await dictate(speech(2.0) + silence(0.5), to: shortWord)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let callsBeforeWord = brief.values.count
        await dictate(speech(0.2), to: shortWord)
        _ = try? await shortWord.finish()
        TestSupport.expectEqual(brief.values.count, callsBeforeWord + 1)

        // Cancelar a la vez que se termina no cierra la app.
        let dropped = CohereLiveTranscriber(language: "es", transcribeChunk: { _, _ in words("Hola") })
        await dictate(speech(1.0) + silence(0.3) + speech(0.5), to: dropped)
        dropped.cancel()
        _ = try? await dropped.finish()

        // Con ruido y sin palabras la ventana tampoco crece sin tope.
        let noise = SampleCounts()
        let wordless = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            noise.append(samples.count)
            return []
        })
        await dictate(speech(60), to: wordless)
        _ = try? await wordless.finish()
        TestSupport.expect(noise.values.allSatisfy { $0 <= 20 * rate }, "noise must not grow the window")

        // Un borrador lento y ya inútil se corta al soltar: no hay que esperarlo.
        let slow = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            if samples.count < 3 * rate { try await Task.sleep(nanoseconds: 5_000_000_000) }
            return words("Entero")
        })
        await dictate(speech(2.0) + silence(0.3) + speech(2.0), to: slow)
        let start = ContinuousClock.now
        let text3 = try? await slow.finish()
        TestSupport.expectEqual(text3, "Entero")
        TestSupport.expect(ContinuousClock.now - start < .seconds(2), "a stale draft must not delay the text")

        // Si el motor falla, el error llega a la app para que use la reserva.
        let broken = CohereLiveTranscriber(language: "es", transcribeChunk: { _, _ in throw FakeCohereError() })
        await dictate(speech(1.0) + silence(0.3), to: broken)
        do {
            _ = try await broken.finish()
            TestSupport.expect(false, "engine errors must reach the app")
        } catch {
            TestSupport.expect(error is FakeCohereError, "unexpected error")
        }

        // Solo silencio: ni una llamada.
        let quiet = SampleCounts()
        let nothing = CohereLiveTranscriber(language: "es", transcribeChunk: { samples, _ in
            quiet.append(samples.count)
            return words("Gracias.")
        })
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
