import Foundation

// Piezas del Mac que los servicios compartidos mencionan pero que en el iPhone no
// existen: aquí siempre se transcribe con Groq y no hay contexto de pantalla.

enum TranscriptionEngine: String {
    case cloud
    case parakeet

    static let parakeetModelName = "parakeet-tdt-0.6b-v3"
}

final class LocalParakeetEngine {
    static let shared = LocalParakeetEngine()

    func transcribe(fileURL: URL) async throws -> String {
        throw TranscriptionError.transcriptionFailed("Local transcription is not available on iPhone.")
    }
}

struct AppContext {
    let appName: String?
    let bundleIdentifier: String?
    let windowTitle: String?
    let selectedText: String?
    let currentActivity: String
    let contextSystemPrompt: String?
    let contextPrompt: String?
    let screenshotDataURL: String?
    let screenshotMimeType: String?
    let screenshotError: String?

    var contextSummary: String { currentActivity }

    var summaryForPostProcessing: String {
        ContextInferenceFailure.usableSummary(currentActivity)
    }

    static let keyboard = AppContext(
        appName: nil, bundleIdentifier: nil, windowTitle: nil, selectedText: nil,
        currentActivity: "", contextSystemPrompt: nil, contextPrompt: nil,
        screenshotDataURL: nil, screenshotMimeType: nil, screenshotError: nil
    )
}
