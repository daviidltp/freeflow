import Foundation

/// Elegir modelo de voz y de limpieza desde Ajustes.
extension AppState {
    // MARK: Voz

    var cloudVoice: DictationModels.CloudVoice? {
        guard transcriptionEngine == .cloud else { return nil }
        return DictationModels.cloudVoice(model: transcriptionModel, configuration: committedAPIConfiguration)
    }

    func selectVoice(_ engine: TranscriptionEngine) {
        guard engine != transcriptionEngine else { return }
        // «Sin IA» se guarda en un sitio con Cohere y en otro con el resto: la elección va con él.
        let usesAI = usesAICleanup
        transcriptionEngine = engine
        setUsesAICleanup(usesAI)
    }

    /// Pasa a transcribir en la nube con esa opción. `false` si falta la clave: no cambia nada.
    @discardableResult
    func selectVoice(_ voice: DictationModels.CloudVoice) -> Bool {
        guard let configuration = DictationModels.configuration(
            committedAPIConfiguration,
            using: voice.provider,
            savedKey: AppSettingsStorage.load(account: Self.keyAccount(voice.provider)) ?? ""
        ) else { return false }
        if configuration != committedAPIConfiguration { replaceVoiceConfiguration(configuration) }
        transcriptionModel = voice.model
        // Deepgram transcribe mientras hablas; Groq no tiene ese modo y va por trozos.
        realtimeStreamingEnabled = voice.provider == .deepgram
        selectVoice(.cloud)
        return true
    }

    /// Comprueba la clave, la guarda y activa la opción que la necesitaba.
    @MainActor
    func selectVoice(_ voice: DictationModels.CloudVoice, key: String) async -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard await TranscriptionService.validateAPIKey(key, baseURL: voice.provider.url) else { return false }
        replaceVoiceConfiguration(
            DictationModels.configuration(committedAPIConfiguration, adding: key, for: voice.provider)
        )
        return selectVoice(voice)
    }

    /// Solo hay hueco para una clave de voz: la que se quita se guarda para no pedirla otra vez.
    private func replaceVoiceConfiguration(_ configuration: ValidatedAPIConfiguration) {
        let previous = committedAPIConfiguration
        if let provider = DictationModels.voiceProvider(previous), !previous.transcriptionAPIKey.isEmpty {
            AppSettingsStorage.save(previous.transcriptionAPIKey, account: Self.keyAccount(provider))
        }
        updateAPIConfiguration(
            apiKey: configuration.apiKey,
            baseURL: configuration.baseURL,
            transcriptionAPIURL: configuration.transcriptionAPIURL,
            transcriptionAPIKey: configuration.transcriptionAPIKey
        )
    }

    private static func keyAccount(_ provider: DictationModels.VoiceProvider) -> String {
        "saved_voice_key_\(provider.rawValue)"
    }

    // MARK: Limpieza

    /// Lo elegido, aunque ahora mismo falte la clave.
    var usesAICleanup: Bool {
        !preserveExactWording && (transcriptionEngine != .cohere || DictationReview.isEnabled)
    }

    var cleanupModels: [String] {
        DictationModels.cleanupModels(
            engine: transcriptionEngine,
            baseURL: committedAPIConfiguration.baseURL,
            apiKey: committedAPIConfiguration.apiKey,
            current: postProcessingModel
        )
    }

    /// El modelo que limpia ahora, o `nil` con «Sin IA».
    var activeCleanupModel: String? {
        DictationModels.activeCleanup(usesAI: usesAICleanup, models: cleanupModels, current: postProcessingModel)
    }

    /// `nil` es «Sin IA».
    func selectCleanup(_ model: String?) {
        if let model {
            postProcessingModel = model
            postProcessingFallbackModel = DictationModels.fallbackModel(
                postProcessingFallbackModel, for: model, baseURL: committedAPIConfiguration.baseURL
            )
        }
        setUsesAICleanup(model != nil)
    }

    private func setUsesAICleanup(_ enabled: Bool) {
        if transcriptionEngine == .cohere {
            preserveExactWording = false
            objectWillChange.send()
            DictationReview.isEnabled = enabled
            if !enabled { cancelLiveDictationReview() }
        } else {
            preserveExactWording = !enabled
        }
    }

    // MARK: Cambio de proveedor

    /// Tras guardar otro proveedor, deja modelos que ese proveedor tenga. Los de un servidor
    /// propio los escribe el usuario.
    func adoptModels(text: String?, voice: String?, movedFrom previous: ValidatedAPIConfiguration) {
        let current = committedAPIConfiguration
        if let text {
            postProcessingModel = text
            postProcessingFallbackModel = text
            contextModel = text
        } else if DictationModels.host(of: previous.baseURL) != DictationModels.host(of: current.baseURL) {
            postProcessingModel = DictationModels.cleanupModel(postProcessingModel, movedTo: current.baseURL)
            postProcessingFallbackModel = DictationModels.fallbackModel(
                DictationModels.cleanupModel(postProcessingFallbackModel, movedTo: current.baseURL),
                for: postProcessingModel,
                baseURL: current.baseURL
            )
            contextModel = DictationModels.cleanupModel(contextModel, movedTo: current.baseURL)
        }

        let voiceURL = DictationModels.voiceURL(current)
        if let voice {
            transcriptionModel = voice
        } else if DictationModels.host(of: DictationModels.voiceURL(previous)) != DictationModels.host(of: voiceURL) {
            let models = ModelConfiguration.transcriptionModels(forBaseURL: voiceURL)
            if !models.contains(transcriptionModel), let first = models.first { transcriptionModel = first }
            realtimeStreamingEnabled = DictationModels.isDeepgram(voiceURL)
        }
    }
}
