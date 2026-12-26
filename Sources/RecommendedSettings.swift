import Foundation

/// Los ajustes recomendados: los del autor de esta versión a 26-12-2026. Solo sirven para la
/// etiqueta «Recomendado»: ni cambian lo guardado ni son los valores de fábrica.
///
/// Fuera quedan las claves, el diccionario, los fragmentos, las apps y el panel de Estilo.
enum RecommendedSettings {
    // Dictado
    static let engine = TranscriptionEngine.cohere
    static let cleanupModel = "qwen/qwen3.8-27b"
    static let language = "es"
    static let outputLanguage = ""
    static let pastesWhereYouStarted = false
    static let preservesClipboard = true

    // Sonido
    static let microphoneID = MicrophoneSelectionCore.automaticID
    static let silencesMac = false
    static let alertVolume = 1.0

    // Isla
    static let islandStyle = IslandChipStyle.classic
    static let islandTheme = IslandThemePreference.dark
    static let islandAnchor = IslandAnchor.bottom
    static let showsTimer = false
    static let showsIdleIsland = true

    // Atajos
    static let holdShortcut = ShortcutBinding.disabled
    static let toggleShortcut = ShortcutBinding(
        keyCode: 60, keyDisplay: "Right Shift", modifiers: [], kind: .modifierKey, preset: nil,
        exactModifierKeyCodes: [60]
    )
    static let copyAgainShortcut = ShortcutBinding.disabled
    static let usesEditMode = false

    static func shortcut(for role: ShortcutRole) -> ShortcutBinding {
        switch role {
        case .hold: return holdShortcut
        case .toggle: return toggleShortcut
        case .copyAgain: return copyAgainShortcut
        }
    }

    // Aplicación
    static let autoCheckUpdates = false
    static let showsMenuBarIcon = true
    static let hidesDockIcon = DockIconPreference.defaultHidden

    // Avanzado y configuración inicial
    static let textProviderURL = DictationModels.groqURL
    static let voiceProviderURL = DictationModels.deepgramURL
    static let voiceModel = "nova-3"
    static let fallbackModel = AppState.defaultPostProcessingFallbackModel
    static let contextModel = AppState.defaultContextModel
    static let streamsAudio = true
    static let cleansWhileRecording = false
}
