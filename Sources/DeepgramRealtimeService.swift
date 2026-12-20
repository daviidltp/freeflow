import Foundation
import os.log

private let deepgramStreamLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "DeepgramRealtime")

enum DeepgramRealtimeError: LocalizedError, Equatable {
    case invalidURL
    case insecureScheme
    case notConnected
    case alreadyFinalizing
    case serverError(String)
    case closedBeforeFinalize
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Cannot derive a Deepgram WebSocket URL."
        case .insecureScheme: return "Deepgram realtime streaming requires https:// or wss://."
        case .notConnected: return "Deepgram realtime socket is not connected."
        case .alreadyFinalizing: return "Deepgram realtime finalization is already in progress."
        case .serverError(let message): return "Deepgram realtime error: \(message)"
        case .closedBeforeFinalize: return "Deepgram realtime socket closed before final transcript."
        case .timedOut: return "Deepgram realtime finalization timed out."
        }
    }
}

/// Abstraction over `URLSessionWebSocketTask` for deterministic unit testing.
protocol DeepgramWebSocketConnection: AnyObject, Sendable {
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    func resume()
    func sendData(_ data: Data) async throws
    func sendText(_ text: String) async throws
    func receiveText() async throws -> String
    func close()
}

private final class URLSessionDeepgramConnection: DeepgramWebSocketConnection, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    var closeCode: URLSessionWebSocketTask.CloseCode {
        task.closeCode
    }

    func resume() {
        task.resume()
    }

    func sendData(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receiveText() async throws -> String {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return text
        case .data(let data):
            return String(data: data, encoding: .utf8) ?? ""
        @unknown default:
            return ""
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// Streams 16 kHz mono PCM16 audio directly to Deepgram's Live WebSocket (`/v1/listen`)
/// while the user speaks. On stop, flushes remaining audio and sends `{"type":"CloseStream"}`
/// under a global deadline so Deepgram flushes pending speech (~60-150 ms on EU endpoint)
/// and always terminates cleanly with `from_finalize`, `Metadata`, or clean EOF.
final class DeepgramRealtimeService: @unchecked Sendable {
    struct Configuration: Sendable {
        let baseURL: String
        let apiKey: String
        let model: String
        let language: String?
        let vocabularyPrompt: String?
    }

    typealias ConnectionFactory = @Sendable (URLRequest) -> any DeepgramWebSocketConnection

    /// Batch incoming audio into ~100 ms frames (1,600 Int16 samples = 3,200 bytes).
    static let sendChunkBytes = 3_200
    /// Bound queued unsent audio (~30 s at 32 KB/s) so a stalled socket never grows unbounded.
    static let maximumQueuedBytes = 1_000_000
    static let keepAliveInterval: Duration = .seconds(4)
    static let defaultFinalizeTimeoutSeconds: TimeInterval = 4.0

    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private enum OutgoingFrame {
        case audio(Data)
        case text(String)
    }

    private let config: Configuration
    private let connectionFactory: ConnectionFactory
    private let onFinalTranscript: (@Sendable ([String]) -> Void)?
    private let stateQueue = DispatchQueue(label: "com.zachlatta.freeflow.deepgram.realtime")
    private var connection: (any DeepgramWebSocketConnection)?
    private var receiveTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var pendingAudio = Data()
    private var sendQueue: [OutgoingFrame] = []
    private var queuedBytes = 0
    private var writerWaiter: CheckedContinuation<Void, Never>?
    private var finalSegments: [String] = []
    private var closeStreamRequested = false
    private var closeStreamSending = false
    private var closeStreamSent = false
    private var receivedCloseAck = false
    private var completed = false
    private var terminated = false
    private var terminalError: Error?
    private var finalizeContinuation: CheckedContinuation<String, Error>?
    private var lastActivity = ContinuousClock.now

    let effectiveModel: String

    init(
        config: Configuration,
        connectionFactory: ConnectionFactory? = nil,
        onFinalTranscript: (@Sendable ([String]) -> Void)? = nil
    ) {
        self.config = config
        self.connectionFactory = connectionFactory ?? { request in
            URLSessionDeepgramConnection(task: Self.sharedSession.webSocketTask(with: request))
        }
        self.onFinalTranscript = onFinalTranscript
        let host = URL(string: config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host
        self.effectiveModel = TranscriptionService.effectiveModel(for: config.model, host: host)
    }

    static func listenWebSocketURL(
        baseURL: String,
        model: String,
        language: String?,
        keyterms: [String]
    ) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            throw DeepgramRealtimeError.invalidURL
        }
        switch components.scheme?.lowercased() {
        case "https", "wss":
            components.scheme = "wss"
        case "http", "ws":
            throw DeepgramRealtimeError.insecureScheme
        default:
            throw DeepgramRealtimeError.invalidURL
        }

        guard let base = components.url, base.host != nil else {
            throw DeepgramRealtimeError.invalidURL
        }
        var endpoint = base
        let lowerPath = endpoint.path.lowercased()
        if !lowerPath.hasSuffix("/listen") {
            if endpoint.path.isEmpty || endpoint.path == "/" {
                endpoint = endpoint.appendingPathComponent("v1")
            }
            endpoint = endpoint.appendingPathComponent("listen")
        }

        guard var finalComponents = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw DeepgramRealtimeError.invalidURL
        }
        let effective = TranscriptionService.effectiveModel(for: model, host: finalComponents.host)
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "model", value: effective),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "interim_results", value: "false"),
            URLQueryItem(name: "endpointing", value: "300"),
        ]

        let normalizedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalizedLanguage.isEmpty || normalizedLanguage == "multi" {
            queryItems.append(URLQueryItem(name: "language", value: "multi"))
        } else {
            queryItems.append(URLQueryItem(name: "language", value: normalizedLanguage))
        }

        if effective.lowercased().hasPrefix("nova-3") {
            for term in keyterms {
                queryItems.append(URLQueryItem(name: "keyterm", value: term))
            }
        }

        finalComponents.queryItems = queryItems
        if let encoded = finalComponents.percentEncodedQuery {
            finalComponents.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = finalComponents.url else {
            throw DeepgramRealtimeError.invalidURL
        }
        return url
    }

    func start() throws {
        let keyterms = TranscriptionService.deepgramKeyterms(from: config.vocabularyPrompt)
        let wsURL = try Self.listenWebSocketURL(
            baseURL: config.baseURL,
            model: config.model,
            language: config.language,
            keyterms: keyterms
        )

        var request = URLRequest(url: wsURL)
        request.setValue("Token \(config.apiKey)", forHTTPHeaderField: "Authorization")

        let conn = connectionFactory(request)
        conn.resume()

        let recv = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.receiveLoop(connection: conn)
        }
        let writer = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.writerLoop(connection: conn)
        }
        let keepAlive = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.keepAliveLoop()
        }

        var shouldCancelImmediately = false
        stateQueue.sync {
            if terminated {
                shouldCancelImmediately = true
            } else {
                self.connection = conn
                self.receiveTask = recv
                self.writerTask = writer
                self.keepAliveTask = keepAlive
                self.lastActivity = ContinuousClock.now
            }
        }
        if shouldCancelImmediately {
            recv.cancel()
            writer.cancel()
            keepAlive.cancel()
            conn.close()
        }
    }

    /// Appends 16 kHz mono Int16 PCM samples from `AudioRecorder.onRecordedSamples`.
    func appendPCM16(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let byteCount = samples.count * MemoryLayout<Int16>.size
        let incoming = samples.withUnsafeBufferPointer { buffer -> Data in
            guard let base = buffer.baseAddress else { return Data() }
            return Data(bytes: base, count: byteCount)
        }
        guard !incoming.isEmpty else { return }

        var wakeWriter: CheckedContinuation<Void, Never>?
        var overflow = false
        stateQueue.sync {
            guard !terminated, !closeStreamRequested, connection != nil else { return }
            pendingAudio.append(incoming)
            while pendingAudio.count >= Self.sendChunkBytes {
                let frame = Data(pendingAudio.prefix(Self.sendChunkBytes))
                pendingAudio.removeFirst(Self.sendChunkBytes)
                if queuedBytes + frame.count > Self.maximumQueuedBytes {
                    overflow = true
                    break
                }
                sendQueue.append(.audio(frame))
                queuedBytes += frame.count
            }
            if !sendQueue.isEmpty, let waiter = writerWaiter {
                writerWaiter = nil
                wakeWriter = waiter
            }
        }
        wakeWriter?.resume()
        if overflow {
            os_log(.error, log: deepgramStreamLog, "Deepgram realtime send queue overflow; falling back")
            terminate(with: .failure(DeepgramRealtimeError.closedBeforeFinalize))
        }
    }

    /// Flushes any trailing audio, enqueues `{"type":"CloseStream"}` on the FIFO writer,
    /// and awaits finalization under a single global timeout covering both sends and receive.
    func finalizeAndAwaitTranscript(timeoutSeconds: TimeInterval = defaultFinalizeTimeoutSeconds) async throws -> String {
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await self.requestCloseAndAwaitResult()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.1, timeoutSeconds) * 1_000_000_000))
                throw DeepgramRealtimeError.timedOut
            }
            do {
                guard let transcript = try await group.next() else {
                    throw DeepgramRealtimeError.closedBeforeFinalize
                }
                group.cancelAll()
                return transcript
            } catch {
                group.cancelAll()
                if (error as? DeepgramRealtimeError) != .alreadyFinalizing {
                    self.terminate(with: .failure(error))
                }
                throw error
            }
        }
    }

    func cancel() {
        terminate(with: .failure(CancellationError()))
    }

    // MARK: - FIFO writer, keep-alive, and receive loop

    private func requestCloseAndAwaitResult() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var immediate: Result<String, Error>?
                var wakeWriter: CheckedContinuation<Void, Never>?
                var keepAliveToCancel: Task<Void, Never>?

                stateQueue.sync {
                    if completed {
                        immediate = .success(Self.join(finalSegments))
                        return
                    }
                    if let terminalError {
                        immediate = .failure(terminalError)
                        return
                    }
                    guard connection != nil, !terminated else {
                        immediate = .failure(DeepgramRealtimeError.notConnected)
                        return
                    }
                    if closeStreamRequested {
                        immediate = .failure(DeepgramRealtimeError.alreadyFinalizing)
                        return
                    }
                    closeStreamRequested = true
                    keepAliveToCancel = keepAliveTask
                    keepAliveTask = nil

                    if !pendingAudio.isEmpty {
                        let tail = pendingAudio
                        pendingAudio.removeAll(keepingCapacity: false)
                        sendQueue.append(.audio(tail))
                        queuedBytes += tail.count
                    }
                    sendQueue.append(.text(#"{"type":"CloseStream"}"#))
                    if let waiter = writerWaiter {
                        writerWaiter = nil
                        wakeWriter = waiter
                    }
                    finalizeContinuation = continuation
                }

                keepAliveToCancel?.cancel()
                wakeWriter?.resume()
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func writerLoop(connection: any DeepgramWebSocketConnection) async {
        while !Task.isCancelled {
            let nextFrame = await dequeueNextFrame()
            guard let frame = nextFrame else { return }
            do {
                switch frame {
                case .audio(let data):
                    try await connection.sendData(data)
                case .text(let text):
                    let isCloseStream = text.contains("CloseStream")
                    if isCloseStream {
                        stateQueue.sync {
                            closeStreamSending = true
                        }
                    }
                    try await connection.sendText(text)
                    if isCloseStream {
                        var completedTranscript: String?
                        stateQueue.sync {
                            closeStreamSent = true
                            if receivedCloseAck && !terminated {
                                completedTranscript = Self.join(finalSegments)
                            }
                        }
                        if let completedTranscript {
                            terminate(with: .success(completedTranscript))
                            return
                        }
                    }
                }
                stateQueue.sync {
                    lastActivity = ContinuousClock.now
                }
            } catch {
                if !Task.isCancelled {
                    os_log(.error, log: deepgramStreamLog, "Deepgram realtime send failed")
                    terminate(with: .failure(error))
                }
                return
            }
        }
    }

    private func dequeueNextFrame() async -> OutgoingFrame? {
        while !Task.isCancelled {
            var immediate: OutgoingFrame?
            var shouldStop = false
            stateQueue.sync {
                if terminated {
                    shouldStop = true
                } else if !sendQueue.isEmpty {
                    let frame = sendQueue.removeFirst()
                    if case .audio(let data) = frame {
                        queuedBytes = max(0, queuedBytes - data.count)
                    }
                    immediate = frame
                }
            }
            if shouldStop { return nil }
            if let immediate { return immediate }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumeNow = false
                stateQueue.sync {
                    if terminated || !sendQueue.isEmpty {
                        resumeNow = true
                    } else {
                        writerWaiter = continuation
                    }
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        }
        return nil
    }

    private func keepAliveLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            var wakeWriter: CheckedContinuation<Void, Never>?
            stateQueue.sync {
                guard !terminated, !closeStreamRequested, connection != nil else { return }
                let elapsed = lastActivity.duration(to: .now)
                guard elapsed >= Self.keepAliveInterval else { return }
                lastActivity = ContinuousClock.now
                sendQueue.append(.text(#"{"type":"KeepAlive"}"#))
                if let waiter = writerWaiter {
                    writerWaiter = nil
                    wakeWriter = waiter
                }
            }
            wakeWriter?.resume()
        }
    }

    private func receiveLoop(connection: any DeepgramWebSocketConnection) async {
        while !Task.isCancelled {
            do {
                let text = try await connection.receiveText()
                if !text.isEmpty {
                    handleServerMessage(text)
                }
            } catch {
                // Only treat socket close as a valid completion when CloseStream was sent AND the
                // peer closed with a confirmed normal WebSocket close frame (1000). Any transport
                // error (e.g. networkConnectionLost / closeCode == .invalid) fails so REST recovers.
                let isNormalClosure = connection.closeCode == .normalClosure
                let cleanCloseAfterSend: Bool = stateQueue.sync {
                    closeStreamSent && !terminated && isNormalClosure
                }
                if cleanCloseAfterSend {
                    let transcript = stateQueue.sync { Self.join(finalSegments) }
                    terminate(with: .success(transcript))
                } else {
                    terminate(with: .failure(DeepgramRealtimeError.closedBeforeFinalize))
                }
                return
            }
        }
    }

    struct ParsedEvent: Equatable {
        let transcript: String
        let isFinal: Bool
        let fromFinalize: Bool
        let isMetadata: Bool
        let errorMessage: String?
    }

    static func parseServerEvent(_ text: String) -> ParsedEvent? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return nil
        }
        if type == "Error" {
            let msg = (json["description"] as? String) ?? (json["message"] as? String) ?? "server error"
            return ParsedEvent(transcript: "", isFinal: false, fromFinalize: false, isMetadata: false, errorMessage: msg)
        }
        if type == "Metadata" {
            return ParsedEvent(transcript: "", isFinal: false, fromFinalize: false, isMetadata: true, errorMessage: nil)
        }
        guard type == "Results" else { return nil }
        let isFinal = (json["is_final"] as? Bool) ?? false
        let fromFinalize = (json["from_finalize"] as? Bool) ?? false
        var transcript = ""
        if let channel = json["channel"] as? [String: Any],
           let alternatives = channel["alternatives"] as? [[String: Any]],
           let first = alternatives.first?["transcript"] as? String {
            transcript = first.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ParsedEvent(transcript: transcript, isFinal: isFinal, fromFinalize: fromFinalize, isMetadata: false, errorMessage: nil)
    }

    private func handleServerMessage(_ text: String) {
        guard let event = Self.parseServerEvent(text) else { return }
        if let errorMessage = event.errorMessage {
            os_log(.error, log: deepgramStreamLog, "Deepgram realtime server error")
            terminate(with: .failure(DeepgramRealtimeError.serverError(errorMessage)))
            return
        }

        var completedTranscript: String?
        var segmentsSnapshot: [String]?
        stateQueue.sync {
            guard !terminated else { return }
            if event.isFinal && !event.transcript.isEmpty {
                finalSegments.append(event.transcript)
                if !closeStreamRequested {
                    segmentsSnapshot = finalSegments
                }
            }
            if event.fromFinalize || event.isMetadata {
                if closeStreamSent {
                    completedTranscript = Self.join(finalSegments)
                } else if closeStreamSending {
                    // CloseStream is on the wire (all prior audio frames were already sent);
                    // finish as soon as sendText("CloseStream") returns cleanly.
                    receivedCloseAck = true
                }
            }
        }
        if let completedTranscript {
            terminate(with: .success(completedTranscript))
        } else if let segmentsSnapshot {
            onFinalTranscript?(segmentsSnapshot)
        }
    }

    /// Single idempotent terminal transition: extracts and clears all tasks, socket,
    /// writer waiter, and continuation under `stateQueue`, then cancels/resumes outside.
    private func terminate(with result: Result<String, Error>) {
        var conn: (any DeepgramWebSocketConnection)?
        var recv: Task<Void, Never>?
        var writer: Task<Void, Never>?
        var keepAlive: Task<Void, Never>?
        var waiter: CheckedContinuation<Void, Never>?
        var cont: CheckedContinuation<String, Error>?

        stateQueue.sync {
            guard !terminated else { return }
            terminated = true
            switch result {
            case .success:
                completed = true
            case .failure(let error):
                if terminalError == nil { terminalError = error }
            }
            conn = connection
            connection = nil
            recv = receiveTask
            receiveTask = nil
            writer = writerTask
            writerTask = nil
            keepAlive = keepAliveTask
            keepAliveTask = nil
            waiter = writerWaiter
            writerWaiter = nil
            cont = finalizeContinuation
            finalizeContinuation = nil
            pendingAudio.removeAll(keepingCapacity: false)
            sendQueue.removeAll(keepingCapacity: false)
            queuedBytes = 0
        }

        keepAlive?.cancel()
        writer?.cancel()
        recv?.cancel()
        waiter?.resume()
        conn?.close()
        if let cont {
            cont.resume(with: result)
        }
    }

    static func join(_ segments: [String]) -> String {
        segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
