import Foundation
import os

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

        // Deepgram realtime WebSocket URL derivation, TLS enforcement, '+' encoding, and event parsing.
        let wsURL = try? DeepgramRealtimeService.listenWebSocketURL(
            baseURL: "https://api.eu.deepgram.com/v1",
            model: "whisper-large-v3",
            language: "es",
            keyterms: ["Cutmax", "C++"]
        )
        TestSupport.expectEqual(wsURL?.scheme, "wss")
        TestSupport.expectEqual(wsURL?.host, "api.eu.deepgram.com")
        TestSupport.expectEqual(wsURL?.path, "/v1/listen")
        TestSupport.expect(wsURL?.absoluteString.contains("model=nova-3") == true, "WS maps whisper model to nova-3")
        TestSupport.expect(wsURL?.absoluteString.contains("encoding=linear16") == true, "WS sends linear16")
        TestSupport.expect(wsURL?.absoluteString.contains("sample_rate=16000") == true, "WS sends 16kHz")
        TestSupport.expect(wsURL?.absoluteString.contains("keyterm=C%2B%2B") == true, "WS percent-encodes '+'")

        let wsAlreadyListen = try? DeepgramRealtimeService.listenWebSocketURL(
            baseURL: "https://api.eu.deepgram.com/v1/listen",
            model: "nova-3",
            language: "es",
            keyterms: []
        )
        TestSupport.expectEqual(wsAlreadyListen?.path, "/v1/listen")

        for insecure in ["http://api.eu.deepgram.com/v1", "ws://api.eu.deepgram.com/v1"] {
            do {
                _ = try DeepgramRealtimeService.listenWebSocketURL(
                    baseURL: insecure,
                    model: "nova-3",
                    language: "es",
                    keyterms: []
                )
                TestSupport.expect(false, "Insecure scheme \(insecure) must be rejected for Deepgram")
            } catch let error as DeepgramRealtimeError {
                TestSupport.expectEqual(error, .insecureScheme)
            } catch {
                TestSupport.expect(false, "Unexpected error for insecure scheme: \(error)")
            }
        }

        let dgEvent = DeepgramRealtimeService.parseServerEvent(
            #"{"type":"Results","is_final":true,"from_finalize":true,"channel":{"alternatives":[{"transcript":" Hola mundo. "}]}}"#
        )
        TestSupport.expectEqual(
            dgEvent,
            DeepgramRealtimeService.ParsedEvent(transcript: "Hola mundo.", isFinal: true, fromFinalize: true, isMetadata: false, errorMessage: nil)
        )
        let dgMeta = DeepgramRealtimeService.parseServerEvent(#"{"type":"Metadata","request_id":"abc"}"#)
        TestSupport.expectEqual(dgMeta?.isMetadata, true)
        let dgErr = DeepgramRealtimeService.parseServerEvent(#"{"type":"Error","description":"bad key"}"#)
        TestSupport.expectEqual(dgErr?.errorMessage, "bad key")

        await testDeepgramRealtimeLifecycle()
    }

    private final class MockDeepgramConnection: DeepgramWebSocketConnection, @unchecked Sendable {
        enum SentItem: Equatable {
            case audio(Int)
            case text(String)
        }

        private let lock = NSLock()
        private(set) var sent: [SentItem] = []
        private(set) var closed = false
        private var _closeCode: URLSessionWebSocketTask.CloseCode = .invalid
        private var incoming: [Result<String, Error>] = []
        private var receiveWaiter: CheckedContinuation<String, Error>?
        var blockSends = false
        var sendDelayNanoseconds: UInt64 = 0
        var onCloseStream: ((MockDeepgramConnection) -> Void)?

        var closeCode: URLSessionWebSocketTask.CloseCode {
            lock.withLock { _closeCode }
        }

        func setCloseCode(_ code: URLSessionWebSocketTask.CloseCode) {
            lock.withLock { _closeCode = code }
        }

        func push(_ result: Result<String, Error>) {
            let waiter: CheckedContinuation<String, Error>? = lock.withLock {
                if let w = receiveWaiter {
                    receiveWaiter = nil
                    return w
                }
                incoming.append(result)
                return nil
            }
            waiter?.resume(with: result)
        }

        func resume() {}

        func sendData(_ data: Data) async throws {
            if blockSends {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } else if sendDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: sendDelayNanoseconds)
            }
            lock.withLock { sent.append(.audio(data.count)) }
        }

        func sendText(_ text: String) async throws {
            if blockSends {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let callback: ((MockDeepgramConnection) -> Void)? = lock.withLock {
                sent.append(.text(text))
                return text.contains("CloseStream") ? onCloseStream : nil
            }
            callback?(self)
        }

        func receiveText() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<String, Error>? = lock.withLock {
                    if !incoming.isEmpty { return incoming.removeFirst() }
                    if closed { return .failure(URLError(.networkConnectionLost)) }
                    receiveWaiter = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        }

        func close() {
            let waiter: CheckedContinuation<String, Error>? = lock.withLock {
                closed = true
                let w = receiveWaiter
                receiveWaiter = nil
                return w
            }
            waiter?.resume(throwing: URLError(.cancelled))
        }
    }

    private static func testDeepgramRealtimeLifecycle() async {
        // 1. Short audio (<100ms) flushed in FIFO order before CloseStream; Metadata resolves without from_finalize.
        let shortConn = MockDeepgramConnection()
        shortConn.onCloseStream = { conn in
            conn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Hola corto."}]}}"#))
            conn.push(.success(#"{"type":"Metadata","duration":0.05}"#))
        }
        let shortService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in shortConn }
        )
        do {
            try shortService.start()
            shortService.appendPCM16(Array(repeating: 500, count: 400)) // 800 bytes (< 3200 chunk)
            let text = try await shortService.finalizeAndAwaitTranscript(timeoutSeconds: 2)
            TestSupport.expectEqual(text, "Hola corto.")
            TestSupport.expectEqual(shortConn.sent, [.audio(800), .text(#"{"type":"CloseStream"}"#)])
            TestSupport.expect(shortConn.closed, "Connection closed after Metadata completion")
        } catch {
            TestSupport.expect(false, "Short stream test failed: \(error)")
        }

        // 2. Blocked send respects global timeout and closes the socket immediately.
        let stuckConn = MockDeepgramConnection()
        stuckConn.blockSends = true
        let stuckService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in stuckConn }
        )
        do {
            try stuckService.start()
            stuckService.appendPCM16(Array(repeating: 100, count: 200))
            _ = try await stuckService.finalizeAndAwaitTranscript(timeoutSeconds: 0.15)
            TestSupport.expect(false, "Blocked send should have timed out")
        } catch let error as DeepgramRealtimeError {
            TestSupport.expectEqual(error, .timedOut)
            TestSupport.expect(stuckConn.closed, "Timed-out connection is closed immediately")
        } catch {
            TestSupport.expect(false, "Unexpected error on blocked send: \(error)")
        }

        // 3. Server error closes resources immediately and surfaces error.
        let errConn = MockDeepgramConnection()
        let errService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in errConn }
        )
        do {
            try errService.start()
            errConn.push(.success(#"{"type":"Error","description":"invalid audio"}"#))
            try? await Task.sleep(nanoseconds: 50_000_000)
            TestSupport.expect(errConn.closed, "Server error releases socket immediately")
            _ = try await errService.finalizeAndAwaitTranscript(timeoutSeconds: 1)
            TestSupport.expect(false, "Finalize after server error must throw")
        } catch let error as DeepgramRealtimeError {
            TestSupport.expectEqual(error, .serverError("invalid audio"))
        } catch {
            TestSupport.expect(false, "Unexpected error on server error: \(error)")
        }

        // 4. Full 100ms chunks + residual tail flushed in FIFO order before CloseStream; confirmed normalClosure resolves accumulated segments.
        let liveSnapshots = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        let chunkConn = MockDeepgramConnection()
        chunkConn.onCloseStream = { conn in
            conn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Segunda parte."}]}}"#))
            conn.setCloseCode(.normalClosure)
            conn.push(.failure(URLError(.networkConnectionLost))) // clean WebSocket normalClosure EOF after CloseStream
        }
        let chunkService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in chunkConn },
            onFinalTranscript: { snapshot in
                liveSnapshots.withLock { $0.append(snapshot) }
            }
        )
        do {
            try chunkService.start()
            chunkService.appendPCM16(Array(repeating: 400, count: 2000)) // 4000 bytes -> 3200 chunk + 800 tail
            chunkConn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Primera parte."}]}}"#))
            try? await Task.sleep(nanoseconds: 30_000_000)
            let observedSnapshots = liveSnapshots.withLock { $0 }
            TestSupport.expectEqual(observedSnapshots, [["Primera parte."]])
            let text = try await chunkService.finalizeAndAwaitTranscript(timeoutSeconds: 2)
            TestSupport.expectEqual(text, "Primera parte. Segunda parte.")
            TestSupport.expectEqual(chunkConn.sent, [.audio(3200), .audio(800), .text(#"{"type":"CloseStream"}"#)])
        } catch {
            TestSupport.expect(false, "Chunked FIFO + normalClosure test failed: \(error)")
        }

        // 4b. Transport drop AFTER CloseStream (closeCode != .normalClosure) must fail with closedBeforeFinalize (never accept partial text).
        let dropAfterConn = MockDeepgramConnection()
        dropAfterConn.onCloseStream = { conn in
            conn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Solo la mitad"}]}}"#))
            // closeCode stays .invalid -> unexpected transport drop
            conn.push(.failure(URLError(.networkConnectionLost)))
        }
        let dropAfterService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in dropAfterConn }
        )
        do {
            try dropAfterService.start()
            dropAfterService.appendPCM16(Array(repeating: 400, count: 400))
            _ = try await dropAfterService.finalizeAndAwaitTranscript(timeoutSeconds: 2)
            TestSupport.expect(false, "Transport drop after CloseStream must fail so REST can recover")
        } catch let error as DeepgramRealtimeError {
            TestSupport.expectEqual(error, .closedBeforeFinalize)
        } catch {
            TestSupport.expect(false, "Unexpected error on transport drop after CloseStream: \(error)")
        }

        // 4c. Metadata/from_finalize arriving while audio is still queued must NOT complete early before CloseStream is actually sent.
        let earlyMetaConn = MockDeepgramConnection()
        earlyMetaConn.sendDelayNanoseconds = 40_000_000
        earlyMetaConn.onCloseStream = { conn in
            conn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Completo tras cola."}]}}"#))
            conn.push(.success(#"{"type":"Metadata","duration":0.2}"#))
        }
        let earlyMetaService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in earlyMetaConn }
        )
        do {
            try earlyMetaService.start()
            earlyMetaService.appendPCM16(Array(repeating: 400, count: 2000)) // 3200 chunk + 800 tail queued
            let finalizeTask = Task { try await earlyMetaService.finalizeAndAwaitTranscript(timeoutSeconds: 2) }
            // Send a premature Metadata while the first audio chunk is still in flight (before CloseStream).
            earlyMetaConn.push(.success(#"{"type":"Results","is_final":true,"from_finalize":true,"channel":{"alternatives":[{"transcript":"Temprano"}]}}"#))
            earlyMetaConn.push(.success(#"{"type":"Metadata","duration":0.01}"#))
            let text = try await finalizeTask.value
            TestSupport.expectEqual(earlyMetaConn.sent, [.audio(3200), .audio(800), .text(#"{"type":"CloseStream"}"#)])
            TestSupport.expectEqual(text, "Temprano Completo tras cola.")
        } catch {
            TestSupport.expect(false, "Early Metadata while audio queued test failed: \(error)")
        }

        // 5. Premature drop before CloseStream is sent must fail with closedBeforeFinalize (never partial success).
        let dropConn = MockDeepgramConnection()
        let dropService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in dropConn }
        )
        do {
            try dropService.start()
            dropConn.push(.success(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Parcial"}]}}"#))
            dropConn.push(.failure(URLError(.networkConnectionLost)))
            try? await Task.sleep(nanoseconds: 50_000_000)
            _ = try await dropService.finalizeAndAwaitTranscript(timeoutSeconds: 1)
            TestSupport.expect(false, "Premature disconnect must not succeed with partial transcript")
        } catch let error as DeepgramRealtimeError {
            TestSupport.expectEqual(error, .closedBeforeFinalize)
        } catch {
            TestSupport.expect(false, "Unexpected error on premature drop: \(error)")
        }

        // 6. Concurrent second finalize throws alreadyFinalizing without aborting the first caller.
        let concConn = MockDeepgramConnection()
        let concService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in concConn }
        )
        do {
            try concService.start()
            let firstTask = Task { try await concService.finalizeAndAwaitTranscript(timeoutSeconds: 2) }
            try? await Task.sleep(nanoseconds: 40_000_000)
            do {
                _ = try await concService.finalizeAndAwaitTranscript(timeoutSeconds: 2)
                TestSupport.expect(false, "Second concurrent finalize must fail with alreadyFinalizing")
            } catch let error as DeepgramRealtimeError {
                TestSupport.expectEqual(error, .alreadyFinalizing)
            }
            concConn.push(.success(#"{"type":"Results","is_final":true,"from_finalize":true,"channel":{"alternatives":[{"transcript":"Intacto"}]}}"#))
            let firstResult = try await firstTask.value
            TestSupport.expectEqual(firstResult, "Intacto")
        } catch {
            TestSupport.expect(false, "Concurrent finalize test failed: \(error)")
        }

        // 7. Explicit cancel during finalize wakes continuation with CancellationError and closes socket.
        let cancelConn = MockDeepgramConnection()
        let cancelService = DeepgramRealtimeService(
            config: .init(baseURL: "https://api.eu.deepgram.com/v1", apiKey: "test-key", model: "nova-3", language: "es", vocabularyPrompt: nil),
            connectionFactory: { _ in cancelConn }
        )
        do {
            try cancelService.start()
            let task = Task { try await cancelService.finalizeAndAwaitTranscript(timeoutSeconds: 2) }
            try? await Task.sleep(nanoseconds: 40_000_000)
            cancelService.cancel()
            _ = try await task.value
            TestSupport.expect(false, "Cancelled finalize must throw CancellationError")
        } catch is CancellationError {
            TestSupport.expect(cancelConn.closed, "Cancelled stream closes socket immediately")
        } catch {
            TestSupport.expect(false, "Unexpected error on cancel: \(error)")
        }

        // 8. Synchronous cooldown check covers both in-memory and persisted daily cooldowns.
        let cooldownManager = LLMCooldownManager()
        let memModelKey = "api.eu.deepgram.com::nova-3-mem-test-\(UUID().uuidString)"
        TestSupport.expect(!cooldownManager.isInCooldownSync(memModelKey), "Fresh model not in cooldown")
        await cooldownManager.setCooldown(memModelKey, retryAfterSeconds: 30, persist: false)
        TestSupport.expect(cooldownManager.isInCooldownSync(memModelKey), "In-memory cooldown visible synchronously")

        let persistedModelKey = "api.eu.deepgram.com::nova-3-daily-test-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: LLMCooldownManager.udKey(for: persistedModelKey)) }
        TestSupport.expect(!cooldownManager.isInCooldownSync(persistedModelKey), "Fresh persisted model not in cooldown")
        await cooldownManager.setCooldown(persistedModelKey, retryAfterSeconds: 120, persist: true)
        TestSupport.expect(cooldownManager.isInCooldownSync(persistedModelKey), "Persisted daily cooldown visible synchronously")
        let freshManager = LLMCooldownManager()
        TestSupport.expect(freshManager.isInCooldownSync(persistedModelKey), "Persisted cooldown visible across instances")
    }
}
