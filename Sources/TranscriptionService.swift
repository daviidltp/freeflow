import Foundation
import os.log

private let transcriptionLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "Transcription")

struct ValidatedAPIConfiguration: Equatable, Sendable {
    let apiKey: String
    let baseURL: String
    let transcriptionAPIURL: String
    let transcriptionAPIKey: String
}

enum APIConfigurationSaveFlow {
    static let defaultBaseURL = "https://api.groq.com/openai/v1"

    @MainActor
    static func validateAndApply(
        apiKey: String,
        baseURL: String,
        transcriptionAPIURL: String,
        transcriptionAPIKey: String,
        validator: @escaping @Sendable (String, String) async -> Bool = { key, url in
            await TranscriptionService.validateAPIKey(key, baseURL: url)
        },
        apply: (ValidatedAPIConfiguration) -> Void
    ) async -> Bool {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBaseURL = trimmedBaseURL.isEmpty ? defaultBaseURL : trimmedBaseURL
        let trimmedTranscriptionURL = transcriptionAPIURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTranscriptionKey = transcriptionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTranscriptionURL = trimmedTranscriptionURL.isEmpty ? resolvedBaseURL : trimmedTranscriptionURL
        let mainHost = URL(string: resolvedBaseURL)?.host?.lowercased()
        let transcriptionHost = URL(string: effectiveTranscriptionURL)?.host?.lowercased()
        if let mainHost, let transcriptionHost, mainHost != transcriptionHost, trimmedTranscriptionKey.isEmpty {
            // Never transmit the primary provider's API key to a different transcription host.
            return false
        }
        let effectiveTranscriptionKey = trimmedTranscriptionKey.isEmpty ? key : trimmedTranscriptionKey
        guard await validator(key, resolvedBaseURL) else { return false }
        if effectiveTranscriptionURL != resolvedBaseURL || effectiveTranscriptionKey != key {
            guard await validator(effectiveTranscriptionKey, effectiveTranscriptionURL) else { return false }
        }
        apply(ValidatedAPIConfiguration(
            apiKey: key,
            baseURL: resolvedBaseURL,
            transcriptionAPIURL: trimmedTranscriptionURL,
            transcriptionAPIKey: trimmedTranscriptionKey
        ))
        return true
    }
}

class TranscriptionService {
    private static let modelsSupportingVerboseJSON: Set<String> = [
        // OpenAI's Whisper model supports segment metadata. The newer
        // gpt-4o-transcribe family only supports the plain JSON format.
        "whisper-1",
        // Groq's hosted Whisper models support verbose_json and expose the
        // segment metadata used by the hallucination filter below.
        "whisper-large-v3",
        "whisper-large-v3-turbo"
    ]

    private let apiKey: String
    private let baseURL: URL
    let transcriptionModel: String
    private let language: String?
    private let vocabularyPrompt: String?
    let engine: TranscriptionEngine
    private let effectiveModelLock = NSLock()
    private var _effectiveTranscriptionModel: String
    var effectiveTranscriptionModel: String {
        effectiveModelLock.withLock { _effectiveTranscriptionModel }
    }
    var supportsCompressedUpload: Bool {
        Self.supportsCompressedUpload(host: baseURL.host)
    }
    private var transcriptionResponseFormat: String {
        Self.responseFormat(forModel: transcriptionModel)
    }
    private var transcriptionTimeoutSeconds: TimeInterval {
        let override = UserDefaults.standard.double(forKey: "transcription_timeout_seconds")
        return override > 0 ? override : 20
    }

    init(
        apiKey: String,
        baseURL: String = "https://api.groq.com/openai/v1",
        transcriptionModel: String = "whisper-large-v3",
        language: String? = nil,
        vocabularyPrompt: String? = nil,
        engine: TranscriptionEngine = .cloud
    ) throws {
        self.engine = engine
        self.apiKey = apiKey
        self.baseURL = try Self.normalizedBaseURL(from: baseURL)
        let trimmedModel = transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if engine == .parakeet {
            self.transcriptionModel = TranscriptionEngine.parakeetModelName
        } else if engine == .cohere {
            self.transcriptionModel = TranscriptionEngine.cohereModelName
        } else {
            self.transcriptionModel = trimmedModel.isEmpty ? "whisper-large-v3" : trimmedModel
        }
        self._effectiveTranscriptionModel = self.transcriptionModel
        let trimmedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = (trimmedLanguage?.isEmpty == false) ? trimmedLanguage : nil
        self.vocabularyPrompt = vocabularyPrompt
    }

    static func responseFormat(forModel model: String) -> String {
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return modelsSupportingVerboseJSON.contains(normalizedModel) ? "verbose_json" : "json"
    }

    /// Namespaces cooldown keys by provider host so a rate-limited model on one provider
    /// (e.g. Groq) never blocks another provider (e.g. Deepgram, Cloudflare, Cerebras).
    /// Groq keeps bare model names for backwards compatibility with existing Settings cooldown badges.
    static func cooldownKey(model: String, host: String?) -> String {
        let normalizedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalizedHost.isEmpty || normalizedHost == "api.groq.com" {
            return model
        }
        return "\(normalizedHost)::\(model)"
    }

    static func effectiveModel(for model: String, host: String?) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDeepgramHost(host) {
            return (trimmed.isEmpty || trimmed.lowercased().hasPrefix("whisper-")) ? "nova-3" : trimmed
        }
        return trimmed.isEmpty ? "whisper-large-v3" : trimmed
    }

    static func isDeepgramHost(_ host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
            return false
        }
        return host == "deepgram.com" || host.hasSuffix(".deepgram.com")
    }

    /// AAC/M4A compression is enabled only for hosted providers verified to accept audio/mp4;
    /// custom and local OpenAI-compatible servers keep receiving standard 16 kHz mono WAV.
    static func supportsCompressedUpload(host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
            return false
        }
        return host == "api.groq.com"
            || isDeepgramHost(host)
            || host == "api.openai.com"
            || host == "api.mistral.ai"
    }

    /// Extracts clean individual keyterms for Deepgram Nova-3 boosting (capped safely below 500 tokens).
    static func deepgramKeyterms(from vocabularyPrompt: String?, maxTerms: Int = 60) -> [String] {
        guard let raw = vocabularyPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        var stripped = raw
        for prefix in ["Glosario:", "Glossary:", "Vocabulary:"] {
            if stripped.lowercased().hasPrefix(prefix.lowercased()) {
                stripped = String(stripped.dropFirst(prefix.count))
                break
            }
        }
        var seen = Set<String>()
        var result: [String] = []
        var estimatedWords = 0
        for part in stripped.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" }) {
            let term = part.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            let wordCount = term.split(whereSeparator: { $0.isWhitespace }).count
            guard result.count < maxTerms, estimatedWords + wordCount <= 200 else { break }
            result.append(term)
            estimatedWords += wordCount
        }
        return result
    }

    static func deepgramListenURL(
        baseURL: URL,
        model: String,
        language: String?,
        keyterms: [String]
    ) -> URL {
        var endpoint = baseURL
        let lowerPath = endpoint.path.lowercased()
        if lowerPath.hasSuffix("/listen") {
            // Caller already supplied the full .../listen path.
        } else {
            if endpoint.path.isEmpty || endpoint.path == "/" {
                endpoint = endpoint.appendingPathComponent("v1")
            }
            endpoint = endpoint.appendingPathComponent("listen")
        }

        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = (normalizedModel.isEmpty || normalizedModel.lowercased().hasPrefix("whisper-"))
            ? "nova-3"
            : normalizedModel

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "model", value: effectiveModel),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
        ]

        let normalizedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalizedLanguage.isEmpty || normalizedLanguage == "multi" {
            queryItems.append(URLQueryItem(name: "language", value: "multi"))
        } else {
            queryItems.append(URLQueryItem(name: "language", value: normalizedLanguage))
        }

        if effectiveModel.lowercased().hasPrefix("nova-3") {
            for term in keyterms {
                queryItems.append(URLQueryItem(name: "keyterm", value: term))
            }
        }

        components.queryItems = queryItems
        // URLComponents leaves '+' unencoded in query values, which servers may decode as space (e.g. "C++").
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url ?? endpoint
    }

    static func parseDeepgramTranscript(_ data: Data) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [String: Any],
              let channels = results["channels"] as? [[String: Any]],
              let firstChannel = channels.first,
              let alternatives = firstChannel["alternatives"] as? [[String: Any]],
              let transcript = alternatives.first?["transcript"] as? String else {
            throw TranscriptionError.pollFailed("Invalid Deepgram response")
        }
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Validate API key by hitting a lightweight endpoint
    static func validateAPIKey(
        _ key: String,
        baseURL: String = "https://api.groq.com/openai/v1",
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await LLMAPITransport.data(for: request)
        }
    ) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let baseURL = try? normalizedBaseURL(from: baseURL) else { return false }

        var request: URLRequest
        if isDeepgramHost(baseURL.host) {
            var authBase = baseURL
            if authBase.path.lowercased().hasSuffix("/listen") {
                authBase = authBase.deletingLastPathComponent()
            }
            if authBase.path.isEmpty || authBase.path == "/" {
                authBase = authBase.appendingPathComponent("v1")
            }
            request = URLRequest(url: authBase.appendingPathComponent("auth").appendingPathComponent("token"))
            request.setValue("Token \(trimmed)", forHTTPHeaderField: "Authorization")
        } else if baseURL.host?.lowercased() == "api.cloudflare.com",
                  baseURL.path.lowercased().hasSuffix("/ai/v1") {
            // Cloudflare's /ai/v1/models returns 405; /ai/models/search validates the Workers AI token cleanly.
            let searchURL = baseURL
                .deletingLastPathComponent()
                .appendingPathComponent("models")
                .appendingPathComponent("search")
            var comps = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "per_page", value: "1")]
            request = URLRequest(url: comps.url ?? searchURL)
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        } else {
            request = URLRequest(url: baseURL.appendingPathComponent("models"))
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10

        do {
            let (_, response) = try await transport(request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return status == 200
        } catch {
            return false
        }
    }

    /// Límite de Groq para el `prompt` de transcripción.
    static let maximumPromptCharacters = 896
    /// Cuánto texto previo se pasa como pista al transcribir por trozos.
    static let maximumPreviousTextCharacters = 200

    /// Pista para un trozo: el glosario y el final de lo ya transcrito, como hace
    /// Whisper entre ventanas, sin pasar del límite del proveedor.
    static func prompt(vocabulary: String?, previousText: String?) -> String? {
        let vocabulary = vocabulary?.isEmpty == false ? vocabulary : nil
        let previous = (previousText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let room = min(maximumPreviousTextCharacters, maximumPromptCharacters - (vocabulary.map { $0.count + 1 } ?? 0))
        guard !previous.isEmpty, room > 0 else { return vocabulary }
        var tail = String(previous.suffix(room))
        if tail.count < previous.count, let space = tail.firstIndex(of: " ") {
            tail = String(tail[tail.index(after: space)...])
        }
        guard !tail.isEmpty else { return vocabulary }
        return vocabulary.map { $0 + " " + tail } ?? tail
    }

    // Upload audio file, submit for transcription, return text
    func transcribe(fileURL: URL, previousText: String? = nil) async throws -> String {
        guard !Task.isCancelled else {
            throw CancellationError()
        }
        // En local no hay red que se cuelgue; la primera vez puede tardar en cargar el modelo.
        if engine == .parakeet {
            return try await LocalParakeetEngine.shared.transcribe(fileURL: fileURL)
        }
        if engine == .cohere {
            return try await LocalCohereEngine.shared.transcribe(fileURL: fileURL, language: language)
        }
        let payload = try AudioUploadCompressor.preparePayload(
            fileURL: fileURL,
            compressToM4A: supportsCompressedUpload
        )
        guard !payload.data.isEmpty else { return "" }
        return try await transcribe(
            audioData: payload.data,
            fileName: payload.fileName,
            audioSeconds: payload.audioSeconds,
            previousText: previousText
        )
    }

    // Upload pre-encoded audio bytes directly from memory (no disk round-trip).
    func transcribe(
        audioData: Data,
        fileName: String,
        audioSeconds: Double,
        previousText: String? = nil
    ) async throws -> String {
        guard !Task.isCancelled else {
            throw CancellationError()
        }

        let timeoutSeconds = transcriptionTimeoutSeconds
        let raceState = TranscriptionTimeoutRaceState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                raceState.setContinuation(continuation)

                let transcriptionTask = Task { [weak self] in
                    do {
                        guard let self else {
                            throw TranscriptionError.transcriptionFailed("Transcription service deallocated")
                        }
                        let result = try await self.transcribeAudio(
                            audioData: audioData,
                            fileName: fileName,
                            audioSeconds: audioSeconds,
                            previousText: previousText
                        )
                        raceState.finish(.success(result))
                    } catch {
                        raceState.finish(.failure(Self.transcriptionTimeoutErrorIfNeeded(
                            error,
                            timeoutSeconds: timeoutSeconds
                        )))
                    }
                }

                let timeoutTask = Task {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                        raceState.finish(.failure(TranscriptionError.transcriptionTimedOut(timeoutSeconds)))
                    } catch is CancellationError {
                    } catch {
                        raceState.finish(.failure(error))
                    }
                }

                raceState.setTasks([transcriptionTask, timeoutTask])
            }
        } onCancel: {
            raceState.cancel()
        }
    }

    /// Modelo Whisper alternativo en Groq con cubo de cuota diaria independiente (100 req/día cada uno).
    static func fallbackTranscriptionModel(for model: String, host: String?) -> String? {
        guard host?.lowercased() == "api.groq.com" else { return nil }
        switch model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "whisper-large-v3-turbo":
            return "whisper-large-v3"
        case "whisper-large-v3":
            return "whisper-large-v3-turbo"
        default:
            return nil
        }
    }

    // Send audio payload for transcription and return text, failing over between Groq Whisper
    // models on HTTP 429 while respecting active cooldowns so exhausted buckets fail fast.
    private func transcribeAudio(
        audioData: Data,
        fileName: String,
        audioSeconds: Double,
        previousText: String?
    ) async throws -> String {
        let primaryModel = Self.effectiveModel(for: transcriptionModel, host: baseURL.host)
        var candidates = [primaryModel]
        if let fallbackModel = Self.fallbackTranscriptionModel(for: primaryModel, host: baseURL.host),
           !candidates.contains(fallbackModel) {
            candidates.append(fallbackModel)
        }

        var availableCandidates: [String] = []
        for candidate in candidates {
            let key = Self.cooldownKey(model: candidate, host: baseURL.host)
            if !(await LLMCooldownManager.shared.isInCooldown(key)) {
                availableCandidates.append(candidate)
            }
        }
        guard !availableCandidates.isEmpty else {
            throw TranscriptionError.submissionFailed(Self.friendlyHTTPMessage(status: 429, host: baseURL.host))
        }

        for (index, model) in availableCandidates.enumerated() {
            let key = Self.cooldownKey(model: model, host: baseURL.host)
            if index > 0, await LLMCooldownManager.shared.isInCooldown(key) {
                continue
            }
            do {
                let text = try await transcribeAudio(
                    audioData: audioData,
                    fileName: fileName,
                    audioSeconds: audioSeconds,
                    previousText: previousText,
                    model: model
                )
                effectiveModelLock.withLock { _effectiveTranscriptionModel = model }
                return text
            } catch TranscriptionError.rateLimited {
                if index + 1 < availableCandidates.count {
                    os_log(.info, log: transcriptionLog, "transcription model %{public}@ rate-limited; failing over", model)
                    continue
                }
                throw TranscriptionError.submissionFailed(Self.friendlyHTTPMessage(status: 429, host: baseURL.host))
            }
        }
        throw TranscriptionError.submissionFailed(Self.friendlyHTTPMessage(status: 429, host: baseURL.host))
    }

    private func transcribeAudio(
        audioData: Data,
        fileName: String,
        audioSeconds: Double,
        previousText: String?,
        model: String
    ) async throws -> String {
        if Self.isDeepgramHost(baseURL.host) {
            return try await transcribeAudioWithDeepgram(
                audioData: audioData,
                fileName: fileName,
                audioSeconds: audioSeconds,
                model: model
            )
        }

        let prompt = Self.prompt(vocabulary: vocabularyPrompt, previousText: previousText)
        let first = try await transcribeAudioWithURLSession(
            audioData: audioData,
            fileName: fileName,
            audioSeconds: audioSeconds,
            model: model,
            vocabularyPrompt: prompt
        )
        guard let prompt else { return first.text }
        // Whisper a veces repite la pista (glosario o texto anterior) en vez de
        // transcribir. Si pasa, se vuelve a pedir sin la pista.
        if Self.looksLikePromptEcho(first.text, prompt: prompt) {
            os_log(.info, log: transcriptionLog, "transcript looks like an echo of the vocabulary prompt; retrying without it")
            return try await transcribeAudioWithURLSession(
                audioData: audioData,
                fileName: fileName,
                audioSeconds: audioSeconds,
                model: model,
                vocabularyPrompt: nil
            ).text
        }
        // Con la pista, Whisper a veces se salta un trozo largo de lo dicho. Se pide otra vez
        // sin ella y se queda la versión que conserva más texto.
        if first.skippedSpeech {
            os_log(.info, log: transcriptionLog, "transcript looks like it skipped speech; retrying without the vocabulary prompt")
            guard let retry = try? await transcribeAudioWithURLSession(
                audioData: audioData,
                fileName: fileName,
                audioSeconds: audioSeconds,
                model: model,
                vocabularyPrompt: nil
            ) else {
                return first.text
            }
            return Self.preferredTranscript(original: first.text, retry: retry.text)
        }
        return first.text
    }

    /// Cuándo repetir una transcripción que tarda: solo ante atascos reales (>1,2 s)
    /// para no duplicar peticiones ni consumir el doble de cuota diaria en respuestas normales.
    static func hedgeDelay(audioSeconds: Double) -> TimeInterval {
        1.2 + 0.02 * max(0, audioSeconds)
    }

    /// Compatibilidad con callers que pasan bytes de PCM16 a 16 kHz.
    static func hedgeDelay(audioBytes: Int) -> TimeInterval {
        hedgeDelay(audioSeconds: Double(audioBytes) / 32_000)
    }

    /// Entre la transcripción original y la repetida sin pista, la que conserva más palabras.
    static func preferredTranscript(original: String, retry: String) -> String {
        TranscriptionResponseParser.wordCount(retry) > TranscriptionResponseParser.wordCount(original) ? retry : original
    }

    /// Si `text` es la pista de vocabulario repetida: menciona "Glosario" o casi todas sus
    /// palabras son términos del vocabulario (con alguna letra cambiada, como "Codax").
    static func looksLikePromptEcho(_ text: String, prompt: String) -> Bool {
        func words(_ value: String) -> [String] {
            value
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        let spoken = words(text)
        guard !spoken.isEmpty else { return false }
        if spoken.contains("glosario") || spoken.contains("glossary") { return true }
        let terms = Set(words(prompt))
        let fillers: Set<String> = ["y", "e", "o", "and", "or", "de", "la", "el"]
        let content = spoken.filter { !fillers.contains($0) }
        guard content.count >= 2 else { return false }
        let matches = content.filter { word in
            terms.contains(word) || terms.contains { term in
                term.count >= 4 && word.count == term.count && zip(term, word).filter { $0 != $1 }.count <= 1
            }
        }
        return Double(matches.count) / Double(content.count) >= 0.75
    }

    private func transcribeAudioWithDeepgram(
        audioData: Data,
        fileName: String,
        audioSeconds: Double,
        model: String,
        includeKeyterms: Bool = true
    ) async throws -> String {
        let keyterms = includeKeyterms ? Self.deepgramKeyterms(from: vocabularyPrompt) : []
        let url = Self.deepgramListenURL(
            baseURL: baseURL,
            model: model,
            language: language,
            keyterms: keyterms
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = transcriptionTimeoutSeconds
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(audioContentType(for: fileName), forHTTPHeaderField: "Content-Type")

        do {
            let sentRequest = request
            let (data, response) = try await HedgedRequest.run(
                after: Self.hedgeDelay(audioSeconds: audioSeconds),
                isUsable: { HedgedRequest.isUsableHTTPResponse($0) },
                shouldStopBeforeHedge: { HedgedRequest.isRateLimitedHTTPResponse($0) }
            ) {
                try await LLMAPITransport.upload(for: sentRequest, from: audioData)
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw TranscriptionError.submissionFailed("No response from server")
            }
            guard httpResponse.statusCode == 200 else {
                if httpResponse.statusCode == 429 {
                    let cooldown = LLMCooldownManager.rateLimitCooldown(from: httpResponse)
                    let key = Self.cooldownKey(model: model, host: baseURL.host)
                    await LLMCooldownManager.shared.setCooldown(key, retryAfterSeconds: cooldown.seconds, persist: cooldown.isDaily)
                    throw TranscriptionError.rateLimited(model)
                }
                if httpResponse.statusCode == 400, includeKeyterms, !keyterms.isEmpty,
                   let responseText = String(data: data, encoding: .utf8)?.lowercased(),
                   responseText.contains("keyterm") {
                    os_log(.info, log: transcriptionLog, "Deepgram rejected keyterms (HTTP 400); retrying without keyterms")
                    return try await transcribeAudioWithDeepgram(
                        audioData: audioData,
                        fileName: fileName,
                        audioSeconds: audioSeconds,
                        model: model,
                        includeKeyterms: false
                    )
                }
                os_log(
                    .error,
                    log: transcriptionLog,
                    "Deepgram upload returned HTTP %ld for host %{public}@ (bytes=%{public}lld)",
                    httpResponse.statusCode,
                    baseURL.host ?? "unknown",
                    Int64(audioData.count)
                )
                throw TranscriptionError.submissionFailed(Self.friendlyHTTPMessage(
                    status: httpResponse.statusCode,
                    host: baseURL.host
                ))
            }
            return try Self.parseDeepgramTranscript(data)
        } catch {
            let nsError = error as NSError
            os_log(
                .error,
                log: transcriptionLog,
                "Deepgram upload failed for host %{public}@ (bytes=%{public}lld): domain=%{public}@ code=%ld",
                baseURL.host ?? "unknown",
                Int64(audioData.count),
                nsError.domain,
                nsError.code
            )
            throw error
        }
    }

    private func transcribeAudioWithURLSession(
        audioData: Data,
        fileName: String,
        audioSeconds: Double,
        model: String,
        vocabularyPrompt: String?
    ) async throws -> (text: String, skippedSpeech: Bool) {
        let url = baseURL
            .appendingPathComponent("audio")
            .appendingPathComponent("transcriptions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = transcriptionTimeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let body = makeMultipartBody(
            audioData: audioData,
            fileName: fileName,
            model: model,
            responseFormat: Self.responseFormat(forModel: model),
            language: language,
            vocabularyPrompt: vocabularyPrompt,
            boundary: boundary
        )

        do {
            let request = request
            let (data, response) = try await HedgedRequest.run(
                after: Self.hedgeDelay(audioSeconds: audioSeconds),
                isUsable: { HedgedRequest.isUsableHTTPResponse($0) },
                shouldStopBeforeHedge: { HedgedRequest.isRateLimitedHTTPResponse($0) }
            ) {
                try await LLMAPITransport.upload(for: request, from: body)
            }
            return try await validateTranscriptionResponse(
                data: data,
                response: response,
                fileName: fileName,
                byteCount: Int64(audioData.count),
                model: model
            )
        } catch {
            let nsError = error as NSError
            os_log(
                .error,
                log: transcriptionLog,
                "URLSession upload failed for host %{public}@ (bytes=%{public}lld): domain=%{public}@ code=%ld",
                baseURL.host ?? "unknown",
                Int64(audioData.count),
                nsError.domain,
                nsError.code
            )
            throw error
        }
    }

    private func validateTranscriptionResponse(
        data: Data,
        response: URLResponse,
        fileName: String,
        byteCount: Int64,
        model: String
    ) async throws -> (text: String, skippedSpeech: Bool) {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranscriptionError.submissionFailed("No response from server")
        }

        GroqUsageStore.shared.record(response: httpResponse, host: baseURL.host)

        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 429 {
                let cooldown = LLMCooldownManager.rateLimitCooldown(from: httpResponse)
                let key = Self.cooldownKey(model: model, host: baseURL.host)
                await LLMCooldownManager.shared.setCooldown(key, retryAfterSeconds: cooldown.seconds, persist: cooldown.isDaily)
                throw TranscriptionError.rateLimited(model)
            }
            os_log(
                .error,
                log: transcriptionLog,
                "URLSession upload returned HTTP %ld for host %{public}@ (bytes=%{public}lld)",
                httpResponse.statusCode,
                baseURL.host ?? "unknown",
                byteCount
            )
            throw TranscriptionError.submissionFailed(Self.friendlyHTTPMessage(
                status: httpResponse.statusCode,
                host: baseURL.host
            ))
        }

        return (try parseTranscript(from: data), TranscriptionResponseParser.looksLikeSkippedSpeech(data))
    }
    private func audioContentType(for fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".wav") {
            return "audio/wav"
        }
        if lower.hasSuffix(".flac") {
            return "audio/flac"
        }
        if lower.hasSuffix(".mp3") {
            return "audio/mpeg"
        }
        if lower.hasSuffix(".m4a") {
            return "audio/mp4"
        }
        return "audio/mp4"
    }

    private func makeMultipartBody(
        audioData: Data,
        fileName: String,
        model: String,
        responseFormat: String,
        language: String?,
        vocabularyPrompt: String?,
        boundary: String
    ) -> Data {
        var body = Data()

        func append(_ value: String) {
            body.append(Data(value.utf8))
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append("\(model)\r\n")

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
        append("\(responseFormat)\r\n")

        if let language, !language.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            append("\(language)\r\n")
        }

        if let vocabularyPrompt, !vocabularyPrompt.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"prompt\"\r\n\r\n")
            append("\(vocabularyPrompt)\r\n")
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n")
        append("Content-Type: \(audioContentType(for: fileName))\r\n\r\n")
        body.append(audioData)
        append("\r\n")
        append("--\(boundary)--\r\n")

        return body
    }

    /// Map a non-200 HTTP status into a one-line user-readable message.
    /// Used for transcription submission failures so the menu bar shows
    /// "Invalid API key for api.openai.com" instead of raw JSON.
    static func friendlyHTTPMessage(status: Int, host: String?) -> String {
        let provider = host ?? "the provider"
        switch status {
        case 401:
            return "Invalid API key for \(provider). Open Settings to fix it."
        case 403:
            return "Key lacks permission for this endpoint at \(provider) (HTTP 403). Check the key's scopes."
        case 404:
            return "Endpoint not found at \(provider) (HTTP 404). Base URL is likely wrong for this provider."
        case 413:
            return "Audio file too large for \(provider) (HTTP 413). Try a shorter recording."
        case 400:
            return "Provider rejected the request (HTTP 400). Check your model name and Base URL in Settings."
        case 429:
            return "Rate limit reached at \(provider) (HTTP 429). Wait a moment and try again."
        case 500..<600:
            return "Provider error at \(provider) (HTTP \(status)). Try again in a moment."
        default:
            return "Request failed at \(provider) (HTTP \(status))."
        }
    }

    private static func transcriptionTimeoutErrorIfNeeded(
        _ error: Error,
        timeoutSeconds: TimeInterval
    ) -> Error {
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return TranscriptionError.transcriptionTimedOut(timeoutSeconds)
        }
        return error
    }

    private static func normalizedBaseURL(from baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.invalidBaseURL("Provider URL is empty.")
        }

        guard var components = URLComponents(string: trimmed) else {
            throw TranscriptionError.invalidBaseURL("Provider URL is malformed.")
        }

        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw TranscriptionError.invalidBaseURL("Provider URL must use http or https.")
        }

        guard let host = components.host, !host.isEmpty else {
            throw TranscriptionError.invalidBaseURL("Provider URL must include a host.")
        }

        components.scheme = scheme
        if components.path == "/" {
            components.path = ""
        } else {
            components.path = components.path.replacingOccurrences(
                of: "/+$",
                with: "",
                options: .regularExpression
            )
        }

        guard let normalizedURL = components.url else {
            throw TranscriptionError.invalidBaseURL("Provider URL is malformed.")
        }

        return normalizedURL
    }

    private func parseTranscript(from data: Data) throws -> String {
        do {
            return try TranscriptionResponseParser.parse(data)
        } catch TranscriptionResponseParsingError.invalidResponse {
            throw TranscriptionError.pollFailed("Invalid response")
        }
    }
}

enum TranscriptionError: LocalizedError {
    case invalidBaseURL(String)
    case uploadFailed(String)
    case submissionFailed(String)
    case rateLimited(String)
    case transcriptionFailed(String)
    case transcriptionTimedOut(TimeInterval)
    case pollFailed(String)
    case audioPreparationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let msg): return "Invalid provider URL: \(msg)"
        case .uploadFailed(let msg): return "Upload failed: \(msg)"
        case .submissionFailed(let msg): return "Submission failed: \(msg)"
        case .rateLimited(let model): return "Rate limit reached for \(model) (HTTP 429). Wait a moment and try again."
        case .transcriptionTimedOut(let seconds): return "Transcription timed out after \(Int(seconds))s"
        case .transcriptionFailed(let msg): return "Transcription failed: \(msg)"
        case .pollFailed(let msg): return "Polling failed: \(msg)"
        case .audioPreparationFailed(let msg): return "Audio preparation failed: \(msg)"
        }
    }
}

private final class TranscriptionTimeoutRaceState {
    private let lock = NSLock()
    private var didFinish = false
    private var continuation: CheckedContinuation<String, Error>?
    private var tasks: [Task<Void, Never>] = []

    func setContinuation(_ continuation: CheckedContinuation<String, Error>) {
        lock.lock()
        if didFinish {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }

        self.continuation = continuation
        lock.unlock()
    }

    func setTasks(_ tasks: [Task<Void, Never>]) {
        lock.lock()
        if didFinish {
            lock.unlock()
            tasks.forEach { $0.cancel() }
            return
        }

        self.tasks = tasks
        lock.unlock()
    }

    func finish(_ result: Result<String, Error>) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }

        didFinish = true
        let continuation = self.continuation
        self.continuation = nil
        let tasks = self.tasks
        self.tasks = []
        lock.unlock()

        tasks.forEach { $0.cancel() }

        switch result {
        case .success(let value):
            continuation?.resume(returning: value)
        case .failure(let error):
            continuation?.resume(throwing: error)
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }
}

private struct PreparedUploadAudio {
    let fileURL: URL
    let deleteOnCleanup: Bool

    func cleanup() {
        guard deleteOnCleanup else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
