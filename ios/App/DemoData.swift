import SwiftUI

/// Datos de ejemplo para revisar el diseño en el simulador. Solo se activan con
/// argumentos de arranque (-demo, -empty, -keyboard) y nunca en la app instalada.
enum DemoData {
    static var arguments: [String] { ProcessInfo.processInfo.arguments }
    static var skipLogin: Bool {
        #if DEBUG
        arguments.contains("-demo") || arguments.contains("-empty")
        #else
        false
        #endif
    }
    static var keyboardPreview: Bool {
        #if DEBUG
        arguments.contains("-keyboard")
        #else
        false
        #endif
    }

    static func applyIfRequested() {
        let defaults = FlowShared.defaults
        if arguments.contains("-empty") {
            defaults.removeObject(forKey: "dictation_history")
            defaults.set("", forKey: DictionarySync.vocabularyStorageKey)
            defaults.set("", forKey: DictionarySync.replacementsStorageKey)
            UserDefaults.standard.set(false, forKey: "setup_card_dismissed")
            UserDefaults.standard.set(false, forKey: "dictionary_intro_dismissed")
            defaults.set(false, forKey: KeyboardSetupView.readyKey)
        }
        guard arguments.contains("-demo") else { return }
        defaults.removeObject(forKey: "dictation_history")
        let now = Date()
        let samples: [(Double, String, Double)] = [
            (-600, "vale, mañana te paso el documento con los cambios y lo revisamos juntos por la tarde", 8),
            (-4_000, "Recuérdame comprar pan, leche y café cuando salga del gimnasio.", 6),
            (-90_000, "oye, ¿te viene bien que quedemos el jueves a las seis en la biblioteca para avanzar el trabajo?", 9),
            (-95_000, "He terminado la primera parte de la memoria, te la mando esta noche.", 5),
            (-260_000, "mejor y más barato que el anterior, merece la pena", 4),
        ]
        for (offset, text, seconds) in samples.reversed() {
            DictationHistory.add(text: text, seconds: seconds, date: now.addingTimeInterval(offset))
        }
        defaults.set("Cutmax\nBudky\nClaude\nFreeFlow\nGroq", forKey: DictionarySync.vocabularyStorageKey)
        defaults.set("btw => by the way", forKey: DictionarySync.replacementsStorageKey)
        defaults.set(true, forKey: KeyboardSetupView.readyKey)
    }
}

/// Muestra el teclado dentro de la app para poder verlo en el simulador.
struct KeyboardPreviewScreen: View {
    @StateObject private var idle = KeyboardModel()
    @StateObject private var compact = KeyboardModel()
    @StateObject private var listening = KeyboardModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                frame(idle, height: idle.preferredHeight)
                frame(compact, height: 176)
                frame(listening, height: 282)
            }
            .padding(.vertical, 20)
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onAppear {
            idle.hasFullAccess = true
            compact.expanded = false
            listening.state = .listening
            listening.level = 0.7
            listening.sessionAlive = true
        }
    }

    private func frame(_ model: KeyboardModel, height: CGFloat) -> some View {
        KeyboardRootView(model: model)
            .frame(height: height)
            .background(Color(white: 0.17))
    }
}
