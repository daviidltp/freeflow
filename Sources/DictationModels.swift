import Foundation

/// Qué modelos de voz y de limpieza se pueden elegir con cada configuración, y qué hay que
/// guardar para que funcionen. No toca nada: `AppState+DictationModels` aplica el resultado.
enum DictationModels {
    // MARK: Proveedores

    static let groqURL = APIConfigurationSaveFlow.defaultBaseURL
    static let deepgramURL = "https://api.eu.deepgram.com/v1"
    static let cerebrasURL = "https://api.cerebras.ai/v1"

    static func cloudflareURL(account: String) -> String {
        "https://api.cloudflare.com/client/v4/accounts/\(account.trimmingCharacters(in: .whitespacesAndNewlines))/ai/v1"
    }

    static func cloudflareAccount(in url: String) -> String? {
        guard host(of: url) == "api.cloudflare.com" else { return nil }
        let parts = url.components(separatedBy: "/accounts/")
        return parts.count == 2 ? parts[1].components(separatedBy: "/").first : ""
    }

    static func host(of url: String) -> String? {
        URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
    }

    static func isGroq(_ url: String) -> Bool { host(of: url) == "api.groq.com" }
    static func isDeepgram(_ url: String) -> Bool { TranscriptionService.isDeepgramHost(host(of: url)) }

    static func providerName(for url: String) -> String {
        if isGroq(url) { return "Groq" }
        if isDeepgram(url) { return "Deepgram" }
        if cloudflareAccount(in: url) != nil { return "Cloudflare" }
        guard let host = host(of: url) else { return "tu proveedor" }
        return host.hasSuffix("cerebras.ai") ? "Cerebras" : host
    }

    // MARK: Voz

    enum VoiceProvider: String {
        case deepgram
        case groq

        var name: String { self == .deepgram ? "Deepgram" : "Groq" }
        var url: String { self == .deepgram ? DictationModels.deepgramURL : DictationModels.groqURL }
        /// Dónde se crea la clave.
        var keysPage: String { self == .deepgram ? "console.deepgram.com" : "console.groq.com" }
    }

    struct CloudVoice: Equatable, Identifiable {
        let provider: VoiceProvider
        let model: String
        let label: String

        var id: String { model }
    }

    static let cloudVoices = [
        CloudVoice(provider: .deepgram, model: "nova-3", label: "Deepgram en directo"),
        CloudVoice(provider: .groq, model: "whisper-large-v3", label: "Whisper large-v3"),
        CloudVoice(provider: .groq, model: "whisper-large-v3-turbo", label: "Whisper large-v3 turbo"),
    ]

    /// Dirección a la que se manda la voz: la suya o, si no tiene, la del texto.
    static func voiceURL(_ configuration: ValidatedAPIConfiguration) -> String {
        configuration.transcriptionAPIURL.isEmpty ? configuration.baseURL : configuration.transcriptionAPIURL
    }

    /// La clave que se usaría para la voz. La del texto solo vale si el proveedor es el mismo.
    static func voiceKey(_ configuration: ValidatedAPIConfiguration) -> String {
        if !configuration.transcriptionAPIKey.isEmpty { return configuration.transcriptionAPIKey }
        return host(of: voiceURL(configuration)) == host(of: configuration.baseURL) ? configuration.apiKey : ""
    }

    static func voiceProvider(_ configuration: ValidatedAPIConfiguration) -> VoiceProvider? {
        let url = voiceURL(configuration)
        if isDeepgram(url) { return .deepgram }
        return isGroq(url) ? .groq : nil
    }

    /// La opción del menú que corresponde a lo guardado, o `nil` si es un modelo o un servidor propio.
    static func cloudVoice(model: String, configuration: ValidatedAPIConfiguration) -> CloudVoice? {
        let url = voiceURL(configuration)
        let effective = TranscriptionService.effectiveModel(for: model, host: host(of: url))
        return cloudVoices.first { $0.provider == voiceProvider(configuration) && $0.model == effective }
    }

    /// La configuración con la que ese proveedor puede transcribir, o `nil` si falta su clave.
    static func configuration(
        _ current: ValidatedAPIConfiguration,
        using provider: VoiceProvider,
        savedKey: String
    ) -> ValidatedAPIConfiguration? {
        if voiceProvider(current) == provider, !voiceKey(current).isEmpty { return current }
        let sharesTextKey = provider == .groq && isGroq(current.baseURL) && !current.apiKey.isEmpty
        guard sharesTextKey || !savedKey.isEmpty else { return nil }
        return ValidatedAPIConfiguration(
            apiKey: current.apiKey,
            baseURL: current.baseURL,
            transcriptionAPIURL: sharesTextKey ? "" : provider.url,
            transcriptionAPIKey: sharesTextKey ? "" : savedKey
        )
    }

    /// Guarda una clave recién escrita. Si la limpieza también va por Groq y no tenía, vale para las dos.
    static func configuration(
        _ current: ValidatedAPIConfiguration,
        adding key: String,
        for provider: VoiceProvider
    ) -> ValidatedAPIConfiguration {
        let servesText = provider == .groq && isGroq(current.baseURL) && current.apiKey.isEmpty
        return ValidatedAPIConfiguration(
            apiKey: servesText ? key : current.apiKey,
            baseURL: current.baseURL,
            transcriptionAPIURL: servesText ? "" : provider.url,
            transcriptionAPIKey: servesText ? "" : key
        )
    }

    // MARK: Limpieza

    /// Modelos de limpieza que funcionan con esta voz y este proveedor. Vacío: solo «Sin IA».
    static func cleanupModels(engine: TranscriptionEngine, baseURL: String, apiKey: String, current: String) -> [String] {
        guard !apiKey.isEmpty else { return [] }
        // Lo de Cohere ya viene limpio del Mac y solo se repasa, con los modelos probados para eso.
        if engine == .cohere { return isGroq(baseURL) ? DictationReview.models : [] }
        let hasOwnList = isGroq(baseURL) || cloudflareAccount(in: baseURL) != nil
            || host(of: baseURL)?.hasSuffix("cerebras.ai") == true
        // «safeguard» clasifica contenido; no sirve para limpiar texto.
        let models = hasOwnList
            ? ModelConfiguration.llmModels(forBaseURL: baseURL).filter { !$0.contains("safeguard") }
            : []
        return models.contains(current) || current.isEmpty ? models : [current] + models
    }

    /// El modelo que limpia de verdad, o `nil` si no interviene ninguna IA.
    static func activeCleanup(usesAI: Bool, models: [String], current: String) -> String? {
        guard usesAI else { return nil }
        return models.contains(current) ? current : models.first
    }

    /// Lo que queda de un modelo de Groq. Los usos vuelven de uno en uno, no todos a medianoche.
    static func quota(_ snapshot: GroqRateLimitSnapshot, at now: Date = Date()) -> String {
        let remaining = snapshot.remaining(at: now)
        let left = "\(remaining == 1 ? "Queda" : "Quedan") \(remaining) de \(snapshot.limitRequests) usos."
        let minutes = Int(snapshot.secondsPerRequest / 60)
        return remaining < snapshot.limitRequests && minutes > 1 ? left + " Vuelve uno cada \(minutes) minutos." : left
    }

    /// Lo mismo para la fila cerrada, con los modelos que se van a usar: «Quedan 3 usos en A y 88 en B.»
    /// Sin lectura de un modelo, no sale.
    static func quota(_ readings: [(model: String, snapshot: GroqRateLimitSnapshot)], at now: Date = Date()) -> String? {
        guard let first = readings.first else { return nil }
        let remaining = first.snapshot.remaining(at: now)
        let others = readings.dropFirst().map { " y \($0.snapshot.remaining(at: now)) en \($0.model)" }.joined()
        return (remaining == 1 ? "Queda 1 uso" : "Quedan \(remaining) usos") + " en \(first.model)\(others)."
    }

    /// Primer modelo al cambiar de proveedor: el que ya había, si también lo tiene.
    static func cleanupModel(_ current: String, movedTo baseURL: String) -> String {
        let models = ModelConfiguration.llmModels(forBaseURL: baseURL)
        if models.contains(current) { return current }
        let fast = "@cf/meta/llama-3.1-8b-instruct-fast"
        return models.contains(fast) ? fast : models.first ?? current
    }

    /// Modelo de reserva: el que ya había, salvo que sea el mismo que limpia.
    static func fallbackModel(_ current: String, for primary: String, baseURL: String) -> String {
        guard current == primary else { return current }
        return ModelConfiguration.llmModels(forBaseURL: baseURL).first { $0 != primary } ?? current
    }
}
