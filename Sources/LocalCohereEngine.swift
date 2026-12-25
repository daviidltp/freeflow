import AVFoundation
import Foundation
import os.log

private let cohereLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "LocalCohere")

enum LocalCohereError: LocalizedError, Equatable {
    case helperMissing
    case modelMissing(String)
    case notRunning
    case loadFailed(String)
    case transcriptionFailed(String)

    var errorDescription: String? {
        switch self {
        case .helperMissing:
            return "No se encuentra el transcriptor local de Cohere en la app."
        case let .modelMissing(path):
            return "No se encuentra el modelo de Cohere en \(path)."
        case .notRunning:
            return "El transcriptor local de Cohere se ha cerrado."
        case let .loadFailed(message):
            return "No se pudo cargar Cohere: \(message)"
        case let .transcriptionFailed(message):
            return "Cohere no pudo transcribir: \(message)"
        }
    }
}

/// Lanza el ayudante `freeflow-cohere` (Contents/Helpers) una sola vez, mantiene el modelo
/// mapeado desde el disco (ocupa memoria al dictar y macOS la recupera después) y recibe audio PCM16 en base64 sin tocar disco.
/// Todo su estado mutable se toca solo desde `queue` (y `status`, solo en el hilo principal).
final class LocalCohereEngine: ObservableObject, @unchecked Sendable {
    static let shared = LocalCohereEngine()
    static let modelPathStorageKey = "cohere_model_path"
    static let defaultModelFileName = "cohere-transcribe-2.0-Q4_K_M.gguf"
    static let defaultSSDModelPath = "/Volumes/SSD/Models/freeflow/\(defaultModelFileName)"

    enum Status: Equatable {
        case stopped
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var status: Status = .stopped

    private let queue = DispatchQueue(label: "app.freeflow.cohere", qos: .userInteractive)
    private var state: Status = .stopped
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []

    private var helperURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/freeflow-cohere")
    }

    /// Rutas candidatas del modelo GGUF: ajuste explícito, SSD externo y Application Support.
    static func candidateModelURLs(defaults: UserDefaults = .standard) -> [URL] {
        var candidates: [URL] = []
        if let custom = defaults.string(forKey: modelPathStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            candidates.append(URL(fileURLWithPath: (custom as NSString).expandingTildeInPath))
        }
        candidates.append(URL(fileURLWithPath: defaultSSDModelPath))
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(
                support
                    .appendingPathComponent("FreeFlow/Models", isDirectory: true)
                    .appendingPathComponent(defaultModelFileName)
            )
        }
        return candidates
    }

    static func resolvedModelURL(defaults: UserDefaults = .standard) -> URL? {
        candidateModelURLs(defaults: defaults).first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static var isModelAvailable: Bool {
        resolvedModelURL() != nil
    }

    func warmUp() {
        queue.async { self.startIfNeeded() }
    }

    /// Despierta la GPU Metal al empezar a dictar para que el primer trozo responda al instante.
    func prewarm() {
        queue.async {
            self.startIfNeeded()
            guard self.state == .ready, let input = self.input else { return }
            let id = self.nextID
            self.nextID += 1
            guard var data = try? JSONSerialization.data(withJSONObject: ["id": id, "warm": true]) else { return }
            data.append(0x0A)
            input.write(data)
        }
    }

    func stop() {
        queue.async {
            self.process?.terminate()
        }
    }

    func transcribe(samples: [Int16], language: String?) async throws -> String {
        guard samples.count >= 4_000 else { return "" } // < 0,25 s
        try await waitUntilReady()
        let pcmBase64 = samples.withUnsafeBufferPointer { buffer -> String in
            guard let base = buffer.baseAddress else { return "" }
            return Data(bytes: base, count: samples.count * MemoryLayout<Int16>.size).base64EncodedString()
        }
        guard !pcmBase64.isEmpty else { return "" }
        let normalizedLanguage = Self.normalizedLanguageCode(language)

        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            try await send(pcmBase64, language: normalizedLanguage, token: token)
        } onCancel: {
            queue.async { self.cancelRequest(token) }
        }
    }

    /// Identifica una petición para poder cortarla a medias. Solo se toca en `queue`.
    private final class CancellationToken: @unchecked Sendable {
        var id: Int?
        var isCancelled = false
    }

    /// Solo en `queue`. El ayudante deja de calcular y la GPU queda libre para lo siguiente.
    private func cancelRequest(_ token: CancellationToken) {
        token.isCancelled = true
        guard let id = token.id, let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
        guard var data = try? JSONSerialization.data(withJSONObject: ["cancel": id]) else { return }
        data.append(0x0A)
        input?.write(data)
    }

    private func send(_ pcmBase64: String, language normalizedLanguage: String?, token: CancellationToken) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !token.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard self.state == .ready, let input = self.input else {
                    continuation.resume(throwing: LocalCohereError.notRunning)
                    return
                }
                let id = self.nextID
                self.nextID += 1
                token.id = id
                self.pending[id] = continuation
                var request: [String: Any] = ["id": id, "pcm": pcmBase64]
                if let normalizedLanguage {
                    request["language"] = normalizedLanguage
                }
                guard var data = try? JSONSerialization.data(withJSONObject: request) else {
                    self.pending[id] = nil
                    continuation.resume(throwing: LocalCohereError.transcriptionFailed("petición no válida"))
                    return
                }
                data.append(0x0A)
                input.write(data)
            }
        }
    }

    /// Transcribe un WAV 16 kHz mono PCM16 troceándolo con el mismo criterio de pausas
    /// para no superar nunca la ventana de 30 s del modelo (usado en reintentos).
    func transcribe(fileURL: URL, language: String?) async throws -> String {
        let samples = try Self.readSamples(fileURL)
        guard !samples.isEmpty else { return "" }
        let transcriber = CohereLiveTranscriber(language: language) { samples, language in
            try await self.transcribe(samples: samples, language: language)
        }
        return try await transcriber.transcribeWhole(samples)
    }

    static func normalizedLanguageCode(_ language: String?) -> String? {
        let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !trimmed.isEmpty, trimmed != "auto", trimmed != "multi" else { return nil }
        return trimmed
    }

    static func readSamples(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard file.processingFormat.sampleRate == Double(CohereLiveTranscriber.sampleRate),
              file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw LocalCohereError.transcriptionFailed("formato de audio inesperado")
        }
        try file.read(into: buffer)
        guard let samples = buffer.int16ChannelData?[0] else {
            throw LocalCohereError.transcriptionFailed("audio ilegible")
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
    }

    // MARK: - Proceso

    private func waitUntilReady() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.startIfNeeded()
                switch self.state {
                case .ready:
                    continuation.resume()
                case let .failed(message):
                    continuation.resume(throwing: LocalCohereError.loadFailed(message))
                case .loading, .stopped:
                    self.readyWaiters.append(continuation)
                }
            }
        }
    }

    /// Solo en `queue`.
    private func startIfNeeded() {
        guard process == nil else { return }
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            setState(.failed(LocalCohereError.helperMissing.localizedDescription))
            failReadyWaiters(LocalCohereError.helperMissing)
            return
        }
        guard let modelURL = Self.resolvedModelURL() else {
            let error = LocalCohereError.modelMissing(Self.defaultSSDModelPath)
            setState(.failed(error.localizedDescription))
            failReadyWaiters(error)
            return
        }

        let process = Process()
        process.executableURL = helperURL
        process.arguments = [modelURL.path]
        process.qualityOfService = .userInteractive
        // El motor fija el modelo en memoria mientras se usa; pasado este rato macOS puede recuperarla.
        process.environment = ProcessInfo.processInfo.environment
            .merging(["GGML_METAL_RESIDENCY_KEEP_ALIVE_S": "15"]) { _, new in new }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.queue.async { self.consume(data) }
        }
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            self.queue.async { self.handleTermination(of: finished) }
        }

        do {
            try process.run()
        } catch {
            setState(.failed(error.localizedDescription))
            failReadyWaiters(LocalCohereError.loadFailed(error.localizedDescription))
            return
        }
        self.process = process
        input = stdinPipe.fileHandleForWriting
        buffer = Data()
        setState(.loading)
    }

    private func handleTermination(of finished: Process) {
        guard finished === process else { return }
        (finished.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        input = nil
        let error: Error
        if case let .failed(message) = state {
            error = LocalCohereError.loadFailed(message)
        } else {
            error = LocalCohereError.notRunning
            setState(.stopped)
        }
        failReadyWaiters(error)
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(throwing: error)
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            handle(object)
        }
    }

    private func handle(_ object: [String: Any]) {
        if let event = object["event"] as? String {
            switch event {
            case "loading":
                setState(.loading)
            case "ready":
                setState(.ready)
                let waiters = readyWaiters
                readyWaiters.removeAll()
                waiters.forEach { $0.resume() }
            case "error":
                let message = object["message"] as? String ?? "error desconocido"
                setState(.failed(message))
                failReadyWaiters(LocalCohereError.loadFailed(message))
            default:
                break
            }
            return
        }
        guard let id = object["id"] as? Int, let continuation = pending.removeValue(forKey: id) else { return }
        if let text = object["text"] as? String {
            continuation.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            let message = object["error"] as? String ?? "error desconocido"
            continuation.resume(throwing: LocalCohereError.transcriptionFailed(message))
        }
    }

    private func failReadyWaiters(_ error: Error) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
    }

    private func setState(_ newState: Status) {
        state = newState
        DispatchQueue.main.async { self.status = newState }
    }
}

/// Une dos trozos transcritos que comparten unos segundos de audio. Busca las palabras que
/// aparecen en ambos y empalma por el medio: así se descartan el final del primero y el
/// principio del segundo, que es donde el modelo inventa puntos y mayúsculas.
enum CohereChunkJoiner {
    static let minimumMatchingWords = 2
    static let maximumUnmatchedWords = 6

    /// `nil` si no hay coincidencia fiable; quien llama debe transcribir el trozo sin solape.
    static func join(_ previous: String, _ next: String, overlapSeconds: Double) -> String? {
        let previousWords = previous.split(whereSeparator: \.isWhitespace).map(String.init)
        let nextWords = next.split(whereSeparator: \.isWhitespace).map(String.init)
        // Al hablar muy deprisa se dicen unas 4,5 palabras por segundo.
        let reach = Int(overlapSeconds * 4.5) + 8
        let tail = previousWords.suffix(reach).map(key)
        let head = nextWords.prefix(reach + maximumUnmatchedWords).map(key)
        guard !tail.isEmpty, !head.isEmpty else { return nil }

        // Lo repetido debería acabar justo en el corte y empezar con el trozo nuevo. Cada palabra
        // que sobra resta, para que una repetición al hablar («la que tenía, o sea, la que tengo»)
        // no gane por ser más larga y se coma lo de en medio.
        var best = (score: -Double.infinity, length: 0, tailStart: 0, headStart: 0)
        var lengths = [Int](repeating: 0, count: head.count + 1)
        for tailIndex in tail.indices {
            var diagonal = 0
            for headIndex in head.indices {
                let above = lengths[headIndex + 1]
                let isMatch = !tail[tailIndex].isEmpty && tail[tailIndex] == head[headIndex]
                lengths[headIndex + 1] = isMatch ? diagonal + 1 : 0
                diagonal = above
                let length = lengths[headIndex + 1]
                let headStart = headIndex - length + 1
                let unmatchedTail = tail.count - 1 - tailIndex
                guard length >= minimumMatchingWords, headStart <= maximumUnmatchedWords,
                      unmatchedTail <= maximumUnmatchedWords else { continue }
                let score = Double(length) - 0.5 * Double(headStart + unmatchedTail)
                if score >= best.score {
                    best = (score, length, tailIndex - length + 1, headStart)
                }
            }
        }
        guard best.length > 0 else { return nil }

        let middle = best.length / 2
        let kept = previousWords.count - tail.count + best.tailStart + middle
        return (previousWords.prefix(kept) + nextWords.dropFirst(best.headStart + middle))
            .joined(separator: " ")
    }

    private static func key(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// Si el motor local (Cohere) falla —SSD desconectado, modelo ausente o error del ayudante—,
/// recurre automáticamente al servicio en la nube configurado para no perder el dictado.
enum LocalEngineCloudFallback {
    struct Result: Equatable {
        let text: String
        let localFailure: String?
    }

    static func transcribe(
        cloudAvailable: Bool,
        local: () async throws -> String,
        cloud: () async throws -> String
    ) async throws -> Result {
        do {
            return Result(text: try await local(), localFailure: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard cloudAvailable else { throw error }
            let localError = error
            do {
                return Result(text: try await cloud(), localFailure: localError.localizedDescription)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw localError
            }
        }
    }
}
