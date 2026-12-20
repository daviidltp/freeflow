import Foundation

private actor ValidationRequestRecorder {
    private(set) var requests: [URLRequest] = []

    func append(_ request: URLRequest) {
        requests.append(request)
    }
}

enum TranscriptionServiceTests {
    @MainActor
    static func run() async {
        let prompt = "Glosario: Claude, Codex, Drive, bro, Railway, Superwall, Cutmax, Budgy."
        TestSupport.expect(TranscriptionService.looksLikePromptEcho("Glosario, Codax, Codax, Dive, Codax, Dive, Codax.", prompt: prompt), "echo with Glosario")
        TestSupport.expect(TranscriptionService.looksLikePromptEcho("Glosario y Puddy.", prompt: prompt), "short Glosario echo")
        TestSupport.expect(TranscriptionService.looksLikePromptEcho("Codex, Drive, Railway.", prompt: prompt), "list of vocabulary terms")
        TestSupport.expect(!TranscriptionService.looksLikePromptEcho("Abre Codex y mira el Drive de Cutmax, bro.", prompt: prompt), "normal sentence with terms")
        TestSupport.expect(!TranscriptionService.looksLikePromptEcho("Hola.", prompt: prompt), "normal short dictation")
        TestSupport.expect(!TranscriptionService.looksLikePromptEcho("Codex", prompt: prompt), "single term is not enough")
        TestSupport.expectEqual(
            TranscriptionService.preferredTranscript(original: "Solo la mitad.", retry: "Solo la mitad y también el resto de lo dicho."),
            "Solo la mitad y también el resto de lo dicho."
        )
        TestSupport.expectEqual(
            TranscriptionService.preferredTranscript(original: "Abre Codex y mira el Drive.", retry: "Abre codes."),
            "Abre Codex y mira el Drive."
        )
        let recorder = ValidationRequestRecorder()
        let savedCredential = "saved-main-credential"
        let savedBaseURL = "https://saved-provider.invalid/v1"
        let savedTranscriptionCredential = "saved-transcription-credential"
        let savedTranscriptionURL = "https://saved-transcription.invalid/v1"
        let draftTranscriptionCredential = "draft-transcription-credential"
        let draftTranscriptionURL = "https://draft-transcription.invalid/v1"
        var persistedCredential = savedCredential
        var persistedBaseURL = savedBaseURL
        var persistedTranscriptionCredential = savedTranscriptionCredential
        var persistedTranscriptionURL = savedTranscriptionURL
        var applyCount = 0
        let valid = await APIConfigurationSaveFlow.validateAndApply(
            apiKey: savedCredential,
            baseURL: savedBaseURL,
            transcriptionAPIURL: draftTranscriptionURL,
            transcriptionAPIKey: draftTranscriptionCredential,
            validator: { key, baseURL in
                await TranscriptionService.validateAPIKey(key, baseURL: baseURL) { request in
                    await recorder.append(request)
                    let status = request.url?.host == "saved-provider.invalid" ? 200 : 401
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: status,
                        httpVersion: nil,
                        headerFields: nil
                    )!
                    return (Data(), response)
                }
            }
        ) { configuration in
            applyCount += 1
            persistedCredential = configuration.apiKey
            persistedBaseURL = configuration.baseURL
            persistedTranscriptionCredential = configuration.transcriptionAPIKey
            persistedTranscriptionURL = configuration.transcriptionAPIURL
        }
        let requests = await recorder.requests
        TestSupport.expect(!valid && requests.count == 2, "Main and effective transcription pairs are validated before persistence")
        let draftRequest = requests.first { $0.url?.host == "draft-transcription.invalid" }
        TestSupport.expect(draftRequest?.url?.absoluteString == "https://draft-transcription.invalid/v1/models", "Draft transcription endpoint is validated before it is saved")
        let authorization = draftRequest?.value(forHTTPHeaderField: "Authorization")
        TestSupport.expect(authorization == "Bearer \(draftTranscriptionCredential)", "Draft transcription endpoint receives only its paired draft credential")
        TestSupport.expect(authorization != "Bearer \(savedTranscriptionCredential)", "Saved transcription credential never reaches the draft endpoint")
        TestSupport.expect(applyCount == 0, "Failed validation does not cross the shared draft-to-persisted boundary")
        TestSupport.expect(persistedCredential == savedCredential && persistedBaseURL == savedBaseURL, "Failed transcription validation preserves the existing main API configuration")
        TestSupport.expect(persistedTranscriptionCredential == savedTranscriptionCredential && persistedTranscriptionURL == savedTranscriptionURL, "Failed transcription validation preserves the existing transcription override pair")

        var fallbackApplied: ValidatedAPIConfiguration?
        let fallbackValid = await APIConfigurationSaveFlow.validateAndApply(
            apiKey: savedCredential,
            baseURL: savedBaseURL,
            transcriptionAPIURL: "",
            transcriptionAPIKey: "",
            validator: { _, _ in true }
        ) { fallbackApplied = $0 }
        TestSupport.expect(fallbackValid && fallbackApplied?.transcriptionAPIURL.isEmpty == true && fallbackApplied?.transcriptionAPIKey.isEmpty == true, "Empty transcription overrides preserve fallback semantics without a partial override")

        // Deepgram EU host detection, keyterm extraction, listen URL, auth/token validation, and JSON parsing.
        TestSupport.expect(TranscriptionService.isDeepgramHost("api.eu.deepgram.com"), "EU Deepgram host detected")
        TestSupport.expect(TranscriptionService.isDeepgramHost("api.deepgram.com"), "Global Deepgram host detected")
        TestSupport.expect(!TranscriptionService.isDeepgramHost("api.groq.com"), "Groq is not Deepgram")

        let keyterms = TranscriptionService.deepgramKeyterms(from: "Glosario: Cutmax, Budgy, T3 code, Cutmax.")
        TestSupport.expectEqual(keyterms, ["Cutmax", "Budgy", "T3 code"])

        let listenURL = TranscriptionService.deepgramListenURL(
            baseURL: URL(string: "https://api.eu.deepgram.com/v1")!,
            model: "nova-3",
            language: "es",
            keyterms: ["Cutmax", "T3 code", "C++"]
        )
        let listenComponents = URLComponents(url: listenURL, resolvingAgainstBaseURL: false)!
        TestSupport.expectEqual(listenComponents.path, "/v1/listen")
        let queryPairs = (listenComponents.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }
        TestSupport.expect(queryPairs.contains("model=nova-3"), "Deepgram model param")
        TestSupport.expect(queryPairs.contains("language=es"), "Deepgram explicit Spanish language")
        TestSupport.expect(queryPairs.contains("keyterm=Cutmax"), "Deepgram keyterm Cutmax")
        TestSupport.expect(queryPairs.contains("keyterm=T3 code"), "Deepgram multi-word keyterm")
        TestSupport.expect(listenURL.absoluteString.contains("keyterm=C%2B%2B"), "Plus signs are explicitly percent-encoded")

        let alreadyListenURL = TranscriptionService.deepgramListenURL(
            baseURL: URL(string: "https://api.eu.deepgram.com/v1/listen")!,
            model: "nova-3",
            language: nil,
            keyterms: []
        )
        TestSupport.expectEqual(URLComponents(url: alreadyListenURL, resolvingAgainstBaseURL: false)?.path, "/v1/listen")

        // Credential isolation: different transcription host with empty key must fail without sending main key.
        let leakRecorder = ValidationRequestRecorder()
        let crossHostValid = await APIConfigurationSaveFlow.validateAndApply(
            apiKey: "primary-groq-key",
            baseURL: "https://api.groq.com/openai/v1",
            transcriptionAPIURL: "https://api.eu.deepgram.com/v1",
            transcriptionAPIKey: "",
            validator: { key, baseURL in
                await TranscriptionService.validateAPIKey(key, baseURL: baseURL) { request in
                    await leakRecorder.append(request)
                    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(), response)
                }
            }
        ) { _ in }
        let leakRequests = await leakRecorder.requests
        TestSupport.expect(!crossHostValid, "Cross-host transcription override requires its own API key")
        TestSupport.expectEqual(leakRequests.count, 0)

        let deepgramJSON = Data(#"{"results":{"channels":[{"alternatives":[{"transcript":" Hola desde Deepgram. "}]}]}}"#.utf8)
        let parsedDG = try? TranscriptionService.parseDeepgramTranscript(deepgramJSON)
        TestSupport.expectEqual(parsedDG, "Hola desde Deepgram.")

        let dgRecorder = ValidationRequestRecorder()
        let dgValid = await TranscriptionService.validateAPIKey("dg-secret", baseURL: "https://api.eu.deepgram.com/v1") { request in
            await dgRecorder.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        let dgReq = (await dgRecorder.requests).first
        TestSupport.expect(dgValid, "Deepgram validation succeeds on 200")
        TestSupport.expectEqual(dgReq?.url?.absoluteString, "https://api.eu.deepgram.com/v1/auth/token")
        TestSupport.expectEqual(dgReq?.value(forHTTPHeaderField: "Authorization"), "Token dg-secret")

        // Deepgram URL ending in /v1/listen validates against /v1/auth/token (not /v1/listen/auth/token).
        let dgListenRecorder = ValidationRequestRecorder()
        let dgListenValid = await TranscriptionService.validateAPIKey("dg-secret", baseURL: "https://api.eu.deepgram.com/v1/listen") { request in
            await dgListenRecorder.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        let dgListenReq = (await dgListenRecorder.requests).first
        TestSupport.expect(dgListenValid, "Deepgram /v1/listen validation succeeds")
        TestSupport.expectEqual(dgListenReq?.url?.absoluteString, "https://api.eu.deepgram.com/v1/auth/token")

        // Cooldown keys are isolated by host, and Deepgram resolves effective model before cooldown lookup.
        TestSupport.expectEqual(TranscriptionService.effectiveModel(for: "whisper-large-v3", host: "api.eu.deepgram.com"), "nova-3")
        TestSupport.expectEqual(TranscriptionService.cooldownKey(model: "whisper-large-v3", host: "api.groq.com"), "whisper-large-v3")
        TestSupport.expectEqual(TranscriptionService.cooldownKey(model: "nova-3", host: "api.eu.deepgram.com"), "api.eu.deepgram.com::nova-3")
        TestSupport.expect(
            TranscriptionService.cooldownKey(model: "model-x", host: "api.groq.com")
                != TranscriptionService.cooldownKey(model: "model-x", host: "api.cloudflare.com"),
            "Cooldown keys are scoped per provider host"
        )

        // Cloudflare Workers AI token validation routes to /ai/models/search instead of 405 /ai/v1/models.
        let cfRecorder = ValidationRequestRecorder()
        let cfValid = await TranscriptionService.validateAPIKey(
            "cf-secret",
            baseURL: "https://api.cloudflare.com/client/v4/accounts/abc123/ai/v1"
        ) { request in
            await cfRecorder.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        let cfReq = (await cfRecorder.requests).first
        TestSupport.expect(cfValid, "Cloudflare validation succeeds on 200")
        TestSupport.expectEqual(
            cfReq?.url?.absoluteString,
            "https://api.cloudflare.com/client/v4/accounts/abc123/ai/models/search?per_page=1"
        )
        TestSupport.expectEqual(cfReq?.value(forHTTPHeaderField: "Authorization"), "Bearer cf-secret")
    }
}
