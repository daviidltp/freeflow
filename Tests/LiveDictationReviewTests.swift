import Foundation

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func append(_ text: String) { lock.withLock { texts.append(text) } }
    var all: [String] { lock.withLock { texts } }
}

/// El repaso adelantado da el mismo texto que repasarlo entero al soltar, pero sin la espera.
enum LiveDictationReviewTests {
    private static let vocabulary = ["Budky", "Claude", "Wispr Flow", "Superwhisper", "bro"]

    private static func make(
        _ requests: Requests, delay: Double = 0, hasRoom: Bool = true, answer: @escaping @Sendable (String) -> String? = { "«\($0)»" }
    ) -> LiveDictationReview {
        LiveDictationReview(
            needsReview: { DictationReview.reasonToReview($0, vocabulary: vocabulary) != nil },
            hasRoomForEarlyRequest: { hasRoom }
        ) { text in
            requests.append(text)
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            return Task.isCancelled ? nil : answer(text).map { ($0, "test") }
        }
    }

    private static func pause() async { try? await Task.sleep(nanoseconds: 60_000_000) }

    static func run() async {
        testReasons()
        await testEarlyReview()
    }

    private static func testReasons() {
        func asks(_ text: String) -> Bool { DictationReview.reasonToReview(text, vocabulary: vocabulary) != nil }
        for text in [
            "Abre el proyecto y mira qué ha pasado con las pruebas.",
            "¿Me puedes enseñar cómo queda la pantalla nueva?",
            "Vale, me parece bien. No hace falta que lo cambies ahora.",
            "Dile a Claude que revise lo de Budky.",
        ] {
            TestSupport.expect(!asks(text), "the Mac already leaves this as the review would: \(text)")
        }
        for text in [
            "Quedamos el martes, no, el jueves por la tarde.",
            "Quedamos el martes. No, el jueves.",
            "Súbelo a la rama principal, perdón, a la de pruebas.",
            "Y eh dile que no corre prisa.",
            "Quiero que mires... Bueno, que lo revises.",
            "Son veinticinco euros al mes.",
            "Escríbele a ana arroba ejemplo punto com.",
            "Tengo tres tareas: llamar a Juan, estudiar y dormir.",
            "Dile a Claudia que lo revise.",
            "Compáralo con Whisper Flou y me dices.",
            "Me gusta más el otro, ¿no crees",
            "Qué hora es en Japón.",
            Array(repeating: "palabra distinta", count: 55).joined(separator: " ") + ".",
        ] {
            TestSupport.expect(asks(text), "this may need the review: \(text)")
        }
    }

    private static func testEarlyReview() async {
        // Nada que mejorar: ni una petición, y vale el texto del Mac.
        let none = Requests()
        let plain = make(none)
        await plain.update("Abre el proyecto.")
        await pause()
        let untouched = await plain.finish("Abre el proyecto y mira las pruebas.")
        TestSupport.expect(untouched == nil && none.all.isEmpty, "clean text needs no request")

        // Lo dudoso ya está repasado al soltar: mismo resultado, sin otra petición ni espera.
        let ready = Requests()
        let early = make(ready, delay: 0.2)
        await early.update("Quedamos el martes, no, el jueves.")
        try? await Task.sleep(nanoseconds: 300_000_000)
        let start = ContinuousClock.now
        let reviewed = await early.finish("Quedamos el martes, no, el jueves.")
        TestSupport.expectEqual(reviewed?.text, "«Quedamos el martes, no, el jueves.»")
        TestSupport.expectEqual(ready.all.count, 1)
        TestSupport.expect(ContinuousClock.now - start < .milliseconds(100), "a finished review must not be awaited again")

        // Lo que se dice después y está bien se añade detrás, tal cual.
        let tail = Requests()
        let continued = make(tail)
        await continued.update("Quedamos el martes, no, el jueves. Avisa a mi")
        await pause()
        TestSupport.expectEqual(tail.all, ["Quedamos el martes, no, el jueves."])
        let stitched = await continued.finish("Quedamos el martes, no, el jueves. Avisa a mi hermano.")
        TestSupport.expectEqual(stitched?.text, "«Quedamos el martes, no, el jueves.» Avisa a mi hermano.")
        TestSupport.expectEqual(tail.all.count, 1)

        // Si lo siguiente corrige lo anterior, se repasa entero: la IA necesita las dos partes.
        let corrected = Requests()
        let correction = make(corrected)
        await correction.update("Ponlo en verde, digo en azul. Mándalo el lunes.")
        await pause()
        let whole = "Ponlo en verde, digo en azul. Mándalo el lunes. No, el martes."
        let joined = await correction.finish(whole)
        TestSupport.expectEqual(joined?.text, "«\(whole)»")

        // Un borrador que cambia invalida lo pedido.
        let revised = Requests()
        let changed = make(revised)
        await changed.update("Ponlo en verde, digo en a.")
        await pause()
        let final = await changed.finish("Ponlo en verde, digo en azul.")
        TestSupport.expectEqual(final?.text, "«Ponlo en verde, digo en azul.»")

        // Una frase a medias no se pega a la respuesta: el punto sobraría.
        let open = Requests()
        let unfinished = make(open)
        await unfinished.update("Ponlo en verde, digo en azul")
        await pause()
        let closed = await unfinished.finish("Ponlo en verde, digo en azul oscuro.")
        TestSupport.expectEqual(closed?.text, "«Ponlo en verde, digo en azul oscuro.»")

        // Si la petición adelantada falla, al soltar se vuelve a pedir, como siempre.
        let flaky = Requests()
        let retried = make(flaky, answer: { [flaky] in flaky.all.count > 1 ? "«\($0)»" : nil })
        await retried.update("Ponlo en verde, digo en azul.")
        await pause()
        let second = await retried.finish("Ponlo en verde, digo en azul.")
        TestSupport.expectEqual(second?.text, "«Ponlo en verde, digo en azul.»")
        TestSupport.expectEqual(flaky.all.count, 2)

        // Sin cuota de sobra no se adelanta nada; al soltar se repasa igual.
        let saved = Requests()
        let scarce = make(saved, hasRoom: false)
        await scarce.update("Ponlo en verde, digo en azul.")
        await pause()
        TestSupport.expect(saved.all.isEmpty, "early requests must not use the last of the quota")
        let late = await scarce.finish("Ponlo en verde, digo en azul.")
        TestSupport.expectEqual(late?.text, "«Ponlo en verde, digo en azul.»")

        // Una frase a medias no gasta una petición.
        let talking = Requests()
        let speaking = make(talking)
        await speaking.update("Quiero que...")
        await speaking.update("Súbelo con Opus 5.")
        await pause()
        TestSupport.expect(talking.all.isEmpty, "an unfinished sentence must not use a request")

        // Un dictado largo tiene tope: no se come la cuota.
        let many = Requests()
        let talkative = make(many)
        var text = ""
        for index in 0..<8 {
            text += "Ponlo en verde, digo en azul \(index). "
            await talkative.update(text.trimmingCharacters(in: .whitespaces))
            await pause()
        }
        TestSupport.expectEqual(many.all.count, LiveDictationReview.maximumEarlyRequests)
        await talkative.cancel()
    }
}
