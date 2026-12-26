import Foundation

enum WritingStyleTests {
    static func run() {
        let suite = "WritingStyleTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WritingStyleStore(defaults: defaults)

        // Clasificación por identificador de bundle
        TestSupport.expectEqual(store.group(appName: "WhatsApp", bundleIdentifier: "net.whatsapp.WhatsApp"), .personal)
        TestSupport.expectEqual(store.group(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap"), .work)
        TestSupport.expectEqual(store.group(appName: "Mail", bundleIdentifier: "com.apple.mail"), .email)
        TestSupport.expectEqual(store.group(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode"), .other)

        // En un navegador manda el título de la pestaña
        TestSupport.expectEqual(
            store.group(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "Inbox (3) - Gmail"),
            .email
        )
        TestSupport.expectEqual(
            store.group(appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "WhatsApp Web"),
            .personal
        )
        TestSupport.expectEqual(
            store.group(appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "Apple"),
            .other
        )

        // Los estilos del panel los aplica el Mac: el modelo solo limpia
        for style in WritingStyle.padStyles {
            store.setStyle(style, for: .personal)
            TestSupport.expect(
                store.instruction(appName: "WhatsApp", bundleIdentifier: "net.whatsapp.WhatsApp", windowTitle: nil) == nil,
                "\(style) no debe añadir instrucción"
            )
        }
        TestSupport.expectEqual(store.style(for: .personal), .veryCasual)

        // Un estilo que el grupo no ofrece cae a Formal
        store.setStyle(.excited, for: .personal)
        TestSupport.expectEqual(store.style(for: .personal), .formal)

        // Apps añadidas a mano se mueven de un grupo a otro
        store.add(bundleIdentifier: "com.example.chat", to: .work)
        TestSupport.expectEqual(store.group(appName: "Chat", bundleIdentifier: "com.example.chat"), .work)
        store.add(bundleIdentifier: "com.example.chat", to: .personal)
        TestSupport.expectEqual(store.group(appName: "Chat", bundleIdentifier: "com.example.chat"), .personal)
        TestSupport.expect(!store.bundleIdentifiers(for: .work).contains("com.example.chat"), "Debe salir del grupo anterior")

        // Quitar una app de serie la manda a Other
        store.remove(bundleIdentifier: "net.whatsapp.WhatsApp", from: .personal)
        TestSupport.expectEqual(store.group(appName: "WhatsApp", bundleIdentifier: "net.whatsapp.WhatsApp"), .other)
    
        // El prompt de estilo se declara como prioritario y trae ejemplos
        let excited = WritingStylePrompt.instruction(for: .excited, group: .email) ?? ""
        TestSupport.expect(excited.hasPrefix("STYLE OVERRIDE") && excited.contains("Examples:"),
                           "El estilo debe presentarse como prioritario, con ejemplos")

        // Instrucción editable
        store.setStyle(.casual, for: .work)
        store.setCustomInstruction("Siempre termina con 'jeje'.", for: .casual)
        let custom = store.instruction(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", windowTitle: nil)
        TestSupport.expect(custom?.contains("jeje") == true, "Debe usar el texto propio")
        store.setCustomInstruction("", for: .casual)
        let restored = store.instruction(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", windowTitle: nil)
        TestSupport.expect(restored == nil, "Vacío vuelve a lo de serie")
        store.setCustomInstruction(WritingStyle.excited.promptInstruction ?? "", for: .excited)
        TestSupport.expectEqual(store.customInstruction(for: .excited), "")

        padKeepsWhatWasSaved()
        padMoves()
        everyCornerWritesSomethingDifferent()
        samplesShowEveryLevel()
    }

    private static func withStore(_ body: (WritingStyleStore, UserDefaults) -> Void) {
        let suite = "WritingStyleTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(WritingStyleStore(defaults: defaults), defaults)
    }

    /// Lo guardado antes del panel sale en su sitio y sigue haciendo lo mismo.
    private static func padKeepsWhatWasSaved() {
        withStore { store, defaults in
            defaults.set("veryCasual", forKey: "writing_style_personal")
            defaults.set("casual", forKey: "writing_style_work")
            defaults.set("excited", forKey: "writing_style_email")
            TestSupport.expectEqual(store.padPoint(for: .personal), StylePadPoint(column: 12, row: 8))
            TestSupport.expectEqual(store.padPoint(for: .work), StylePadPoint(column: 12, row: 4))
            TestSupport.expectEqual(store.padPoint(for: .other), StylePadPoint(column: 12, row: 0))
            TestSupport.expectEqual(store.style(for: .email), .excited)
            TestSupport.expectEqual(store.cleanup(for: .email), .clean)
            defaults.set(true, forKey: "preserve_exact_wording")
            TestSupport.expectEqual(store.cleanup(for: .email), .verbatim)
        }
    }

    private static func padMoves() {
        withStore { store, _ in
            store.setPadPoint(StylePadPoint(column: 2, row: 7), for: .work)
            TestSupport.expectEqual(store.padPoint(for: .work), StylePadPoint(column: 2, row: 7))
            TestSupport.expectEqual(store.style(for: .work), .veryCasual)
            TestSupport.expectEqual(store.cleanup(for: .work), .verbatim)
            TestSupport.expectEqual(store.cleanup(for: .personal), .clean)
            // Si el estilo cambia por otro lado, el punto no se queda en una zona que miente.
            store.setStyle(.formal, for: .work)
            TestSupport.expectEqual(store.padPoint(for: .work), StylePadPoint(column: 0, row: 0))
        }
        for style in WritingStyle.padStyles {
            for cleanup in CleanupLevel.allCases {
                let point = StylePadPoint(style: style, cleanup: cleanup)
                TestSupport.expect(point.style == style && point.cleanup == cleanup, "\(point) debe caer en su zona")
            }
        }
    }

    private static func everyCornerWritesSomethingDifferent() {
        let heard = "Eh, ¿puedes venir? Quedamos el martes, no, el jueves en en casa."
        func write(_ style: WritingStyle, _ cleanup: CleanupLevel) -> String {
            LocalTextFinisher.finish(heard: heard, style: style, cleanup: cleanup)
        }
        TestSupport.expectEqual(write(.formal, .verbatim), heard)
        TestSupport.expectEqual(
            write(.veryCasual, .verbatim), "eh, puedes venir? quedamos el martes, no, el jueves en en casa"
        )
        TestSupport.expectEqual(write(.formal, .noFillers), "¿Puedes venir? Quedamos el martes, no, el jueves en casa.")
        // «Tal cual» no parte párrafos, no obedece órdenes de formato ni toca una sola palabra.
        let long = "Eh, nueva línea, punto y aparte. " + String(repeating: "Luego luego dije que que no, perdón. ", count: 20)
        // Quitar muletillas tampoco parte párrafos ni obedece órdenes de formato.
        let withoutFillers = LocalTextFinisher.finish(heard: long, style: .formal, cleanup: .noFillers)
        TestSupport.expect(
            withoutFillers.hasPrefix("Nueva línea, punto y aparte.") && !withoutFillers.contains("\n"),
            "El centro solo quita muletillas y repeticiones"
        )
        for style in WritingStyle.padStyles {
            TestSupport.expectEqual(
                TranscriptWords.words(LocalTextFinisher.finish(heard: long, style: style, cleanup: .verbatim)),
                TranscriptWords.words(long)
            )
        }
    }

    private static func samplesShowEveryLevel() {
        TestSupport.expectEqual(LocalTranscriptCleaner.clean("Mmm, mide 10 mm."), "Mide 10 mm.")
        for (written, expected) in [
            ("Eh, oye, ven. Mira, eh, esto.\nMmm, vale.", "Oye, ven. Mira, esto.\nVale."),
            ("Está bien, ¿eh? Das ist eh egal.", "Está bien, ¿eh? Das ist eh egal."),
            ("Eh, iPhone nuevo. npm install.", "iPhone nuevo. npm install."),
            ("Mide 10 mm, más o menos.", "Mide 10 mm, más o menos."),
            ("Hola, eh. Vamos.", "Hola, eh. Vamos."),
        ] {
            TestSupport.expectEqual(LocalTranscriptCleaner.removePunctuatedFillers(written), expected)
        }
        let sample = "Quedamos en el bar, no, en el parque."
        TestSupport.expectEqual(LocalTextFinisher.finish(heard: sample, style: .formal, cleanup: .noFillers), sample)
        TestSupport.expectEqual(
            LocalTextFinisher.finish(heard: sample, style: .formal, cleanup: .clean), "Quedamos en el parque."
        )
    }
}
