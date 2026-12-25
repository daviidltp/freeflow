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

/// Decide dónde cortar el audio en directo para Cohere Transcribe 2 (ventana de 30 s):
/// espera al menos 10 s y una pausa de 0,6 s para no romper frases, y fuerza corte antes
/// de los 28 s eligiendo el instante más silencioso de los últimos 2 s.
struct CoherePauseChunker {
    static let sampleRate = 16_000
    static let frameSamples = 320 // 20 ms
    static let minimumChunkSamples = 10 * sampleRate
    static let maximumChunkSamples = 28 * sampleRate
    static let minimumPauseFrames = 30 // 0,6 s
    static let forceCutSearchFrames = 100 // últimos 2 s
    static let silenceFloor = 150.0
    static let silenceRatio = 0.12

    private var consumed = 0
    private var lastCut = 0
    private var peak = 0.0
    private var silentFrames = 0
    private var partial: [Int16] = []
    /// Ventana circular de los últimos frames (posición de fin de frame, RMS) para cortes forzados.
    private var recentFrames: [(endSample: Int, rms: Double)] = []

    /// Devuelve los puntos de corte (en muestras desde el inicio).
    mutating func append(_ samples: [Int16]) -> [Int] {
        partial.append(contentsOf: samples)
        var cuts: [Int] = []
        var offset = 0
        while partial.count - offset >= Self.frameSamples {
            var sum = 0.0
            for index in offset..<(offset + Self.frameSamples) {
                let value = Double(partial[index])
                sum += value * value
            }
            offset += Self.frameSamples
            consumed += Self.frameSamples
            let rms = (sum / Double(Self.frameSamples)).squareRoot()
            peak = max(peak, rms)
            recentFrames.append((consumed, rms))
            if recentFrames.count > Self.forceCutSearchFrames {
                recentFrames.removeFirst(recentFrames.count - Self.forceCutSearchFrames)
            }

            let isSilent = rms < max(Self.silenceFloor, Self.silenceRatio * peak)
            silentFrames = isSilent ? silentFrames + 1 : 0

            let elapsed = consumed - lastCut
            if elapsed >= Self.minimumChunkSamples, silentFrames >= Self.minimumPauseFrames {
                let cut = consumed - (silentFrames / 2) * Self.frameSamples
                if cut > lastCut {
                    cuts.append(cut)
                    lastCut = cut
                    peak = 0
                    silentFrames = 0
                    recentFrames.removeAll(keepingCapacity: true)
                }
            } else if elapsed >= Self.maximumChunkSamples {
                let bestCut = recentFrames
                    .filter { $0.endSample > lastCut + Self.minimumChunkSamples / 2 }
                    .min(by: { $0.rms < $1.rms })?
                    .endSample ?? consumed
                if bestCut > lastCut {
                    cuts.append(bestCut)
                    lastCut = bestCut
                    peak = 0
                    silentFrames = 0
                    recentFrames.removeAll { $0.endSample <= bestCut }
                }
            }
        }
        if offset > 0 {
            partial.removeFirst(offset)
        }
        return cuts
    }
}

/// Lanza el ayudante `freeflow-cohere` (Contents/Helpers) una sola vez, mantiene el modelo
/// mapeado en memoria (~210 MB reales con mmap) y recibe audio PCM16 en base64 sin tocar disco.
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

    private let queue = DispatchQueue(label: "app.freeflow.cohere")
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

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.state == .ready, let input = self.input else {
                    continuation.resume(throwing: LocalCohereError.notRunning)
                    return
                }
                let id = self.nextID
                self.nextID += 1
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
        var chunker = CoherePauseChunker()
        let cuts = chunker.append(samples)
        var texts: [String] = []
        var start = 0
        for cut in cuts {
            guard cut > start, cut <= samples.count else { continue }
            let slice = AudioUploadCompressor.trimSilence(Array(samples[start..<cut]))
            if slice.hasSpeech, slice.samples.count >= 4_000 {
                let text = try await transcribe(samples: slice.samples, language: language)
                if !text.isEmpty { texts.append(text) }
            }
            start = cut
        }
        if start < samples.count {
            let tail = AudioUploadCompressor.trimSilence(Array(samples[start...]))
            if tail.hasSpeech, tail.samples.count >= 4_000 {
                let text = try await transcribe(samples: tail.samples, language: language)
                if !text.isEmpty { texts.append(text) }
            }
        }
        return LocalTranscriptCleaner.healBoundarySplits(IncrementalTranscriber.join(texts))
    }

    static func normalizedLanguageCode(_ language: String?) -> String? {
        let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !trimmed.isEmpty, trimmed != "auto", trimmed != "multi" else { return nil }
        return trimmed
    }

    static func readSamples(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard file.processingFormat.sampleRate == Double(CoherePauseChunker.sampleRate),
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

/// Transcribe en el Mac con Cohere Transcribe 2 mientras hablas, cortando en las pausas.
/// Al soltar la tecla solo falta el último trozo (~0,3 s).
final class CohereIncrementalTranscriber: @unchecked Sendable {
    typealias ChunkTranscriber = @Sendable ([Int16], String?) async throws -> String

    static let minimumSpeechSamples = 4_000 // 0,25 s

    private let language: String?
    private let transcribeChunk: ChunkTranscriber
    private let lock = NSLock()
    private var chunker = CoherePauseChunker()
    private var pending: [Int16] = []
    private var pendingStart = 0
    private var chunkTasks: [Task<String, Error>] = []
    private var isClosed = false

    init(
        language: String?,
        transcribeChunk: @escaping ChunkTranscriber = { samples, lang in
            try await LocalCohereEngine.shared.transcribe(samples: samples, language: lang)
        }
    ) {
        self.language = language
        self.transcribeChunk = transcribeChunk
    }

    /// Llamado en la cola de captura de audio con muestras PCM16 a 16 kHz.
    func append(_ samples: [Int16]) {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        pending.append(contentsOf: samples)
        for cut in chunker.append(samples) {
            let count = cut - pendingStart
            guard count > 0, count <= pending.count else { continue }
            let audio = Array(pending.prefix(count))
            pending.removeFirst(count)
            pendingStart = cut
            let previous = chunkTasks.last
            let language = self.language
            let transcribeChunk = self.transcribeChunk
            let task = Task<String, Error> {
                // Serializa contra el ayudante manteniendo el orden de los trozos.
                _ = try? await previous?.value
                try Task.checkCancellation()
                let trimmed = AudioUploadCompressor.trimSilence(audio)
                guard trimmed.hasSpeech, trimmed.samples.count >= Self.minimumSpeechSamples else {
                    return ""
                }
                return try await transcribeChunk(trimmed.samples, language)
            }
            chunkTasks.append(task)
        }
        lock.unlock()
    }

    func cancel() {
        let tasks: [Task<String, Error>] = lock.withLock {
            isClosed = true
            pending = []
            return chunkTasks
        }
        tasks.forEach { $0.cancel() }
    }

    func finish() async throws -> String {
        let (tasks, trailingSamples): ([Task<String, Error>], [Int16]) = lock.withLock {
            isClosed = true
            let captured = pending
            pending = []
            return (chunkTasks, captured)
        }
        return try await withTaskCancellationHandler {
            var texts: [String] = []
            for task in tasks {
                texts.append(try await task.value)
            }
            try Task.checkCancellation()
            let trimmedTail = AudioUploadCompressor.trimSilence(trailingSamples)
            if trimmedTail.hasSpeech, trimmedTail.samples.count >= Self.minimumSpeechSamples {
                // Si el final superase 28 s (raro), se parte para respetar la ventana del modelo.
                var tailStart = 0
                let tailSamples = trimmedTail.samples
                while tailStart < tailSamples.count {
                    let end = min(tailStart + CoherePauseChunker.maximumChunkSamples, tailSamples.count)
                    let slice = Array(tailSamples[tailStart..<end])
                    if slice.count >= Self.minimumSpeechSamples {
                        texts.append(try await transcribeChunk(slice, language))
                    }
                    tailStart = end
                }
            }
            os_log(.info, log: cohereLog, "Cohere incremental finished with %d chunk(s)", tasks.count + 1)
            return LocalTranscriptCleaner.healBoundarySplits(IncrementalTranscriber.join(texts))
        } onCancel: {
            tasks.forEach { $0.cancel() }
        }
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
