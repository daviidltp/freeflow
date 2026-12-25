import Foundation

/// Una palabra y cuándo suena, en segundos.
struct TimedWord: Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double

    func shifted(by seconds: Double) -> TimedWord {
        TimedWord(text: text, start: start + seconds, end: end + seconds)
    }
}

/// Transcribe en el Mac mientras hablas, adelantando trabajo en cada pausa: al soltar la tecla
/// el texto suele estar ya hecho y la espera no depende de lo que dure el dictado.
///
/// - En cuanto callas un instante transcribe lo que lleva la ventana (borrador).
/// - En una pausa clara da por bueno ese borrador y abre otra ventana que repite unos segundos,
///   para que el modelo tenga contexto. Los dos textos se unen por el instante de cada palabra.
/// - Al soltar reutiliza el borrador si ya cubre todo lo dicho; si no, solo transcribe la ventana.
final class CohereLiveTranscriber: @unchecked Sendable {
    typealias ChunkTranscriber = @Sendable ([Int16], String?) async throws -> [TimedWord]

    static let sampleRate = 16_000
    static let frameSamples = 320 // 20 ms
    /// Pausa que dispara un borrador y pausa que cierra la ventana.
    static let draftPauseFrames = 7 // 0,14 s
    static let closingPauseFrames = 23 // 0,46 s
    static let minimumClosingFrames = 8 * 50
    /// Sin pausas, la ventana se corta por el instante más silencioso al llegar aquí.
    static let maximumWindowFrames = 14 * 50
    /// Hablando seguido se renueva el borrador cada 2,5 s.
    static let refreshFrames = 125
    private static let minimumNewFrames = 5
    /// La ventana siguiente empieza entre 3,6 y 2,4 s antes del corte.
    private static let overlapFrames = (longest: 180, shortest: 120)
    /// En un corte sin pausa, una palabra solo se da por buena si después suena todo esto.
    private static let forcedCutMargin = 100 // 2 s
    static let silenceFloor: Float = 150
    private static let silenceRatio: Float = 0.10
    /// El pico decae para que un golpe fuerte no deje sordo al detector.
    private static let peakDecay: Float = 0.998

    private struct Draft {
        let endFrame: Int
        let words: [TimedWord]
    }

    private struct Job {
        let id: Int
        let endFrame: Int
        let task: Task<[TimedWord], Error>
    }

    private let language: String?
    private let transcribeChunk: ChunkTranscriber
    private let lock = NSLock()

    // Todo lo que sigue, solo con `lock` tomado. Los frames se cuentan desde el inicio del dictado.
    private var samples: [Int16] = []
    private var firstStoredFrame = 0
    private var energies: [Float] = []
    private var analyzedSamples = 0
    private var peak: Float = 0
    private var lastSpeechFrame = -1
    private var windowStart = 0
    private var committed: [TimedWord] = []
    private var committedEnd = 0
    private var draft: Draft?
    private var job: Job?
    private var nextJobID = 1
    private var failure: Error?
    private var isClosed = false

    init(
        language: String?,
        transcribeChunk: @escaping ChunkTranscriber = { samples, language in
            try await LocalCohereEngine.shared.transcribe(samples: samples, language: language)
        }
    ) {
        self.language = language
        self.transcribeChunk = transcribeChunk
    }

    /// Llamado en la cola de captura con muestras PCM16 a 16 kHz.
    func append(_ newSamples: [Int16]) {
        lock.withLock {
            guard !isClosed else { return }
            samples.append(contentsOf: newSamples)
            analyze()
            advance()
        }
    }

    func cancel() {
        lock.withLock {
            isClosed = true
            job?.task.cancel()
            job = nil
            samples = []
        }
    }

    /// Texto completo. Lanza el error del motor para que la app recurra a la reserva.
    func finish() async throws -> String {
        let running: Job? = lock.withLock {
            isClosed = true
            guard let job else { return nil }
            // Un borrador que no llega al final ya no sirve: se corta para no hacer cola.
            if job.endFrame <= lastAudibleFrame() {
                job.task.cancel()
                self.job = nil
                return nil
            }
            return job
        }
        return try await withTaskCancellationHandler {
            if let running {
                complete(running, with: await running.task.result)
            }
            try Task.checkCancellation()
            if let failure = lock.withLock({ failure }) { throw failure }
            let words = try await lastWords()
            return LocalTranscriptCleaner.healBoundarySplits(words.map(\.text).joined(separator: " "))
        } onCancel: {
            self.cancel()
        }
    }

    /// Un audio ya grabado, troceado con las mismas reglas (reintentos).
    func transcribeWhole(_ whole: [Int16]) async throws -> String {
        var start = 0
        while start < whole.count {
            let end = min(start + Self.sampleRate / 5, whole.count)
            append(Array(whole[start..<end]))
            // Aquí no hay prisa: cada trabajo termina antes de seguir.
            while let next = lock.withLock({ job }) {
                complete(next, with: await next.task.result)
                try Task.checkCancellation()
            }
            start = end
        }
        return try await finish()
    }

    // MARK: - Con `lock` tomado

    private var frameCount: Int { energies.count }

    private func analyze() {
        let stored = firstStoredFrame * Self.frameSamples
        while analyzedSamples + Self.frameSamples <= stored + samples.count {
            let start = analyzedSamples - stored
            var sum: Float = 0
            for index in start..<(start + Self.frameSamples) {
                let value = Float(samples[index])
                sum += value * value
            }
            let rms = (sum / Float(Self.frameSamples)).squareRoot()
            peak = max(rms, peak * Self.peakDecay)
            if rms > max(Self.silenceFloor, Self.silenceRatio * peak) {
                lastSpeechFrame = energies.count
            }
            energies.append(rms)
            analyzedSamples += Self.frameSamples
        }
    }

    /// Último frame que podría llevar voz, sin fiarse del pico: ante la duda se transcribe.
    private func lastAudibleFrame() -> Int {
        let start = max(windowStart, committedEnd)
        guard start < energies.count else { return -1 }
        return energies[start...].lastIndex { $0 > Self.silenceFloor } ?? -1
    }

    private func advance() {
        guard !isClosed, job == nil, failure == nil, lastSpeechFrame >= 0 else { return }
        let silence = frameCount - 1 - lastSpeechFrame
        let window = frameCount - windowStart
        let fresh = lastSpeechFrame + 1 - (draft?.endFrame ?? windowStart)
        if let draft, silence >= Self.closingPauseFrames, window >= Self.minimumClosingFrames,
           draft.endFrame > lastSpeechFrame {
            commit(draft, at: draft.endFrame)
            lastSpeechFrame = -1
        } else if let draft, window >= Self.maximumWindowFrames, let cut = forcedCut(in: draft) {
            commit(draft, at: cut)
        } else if (silence >= Self.draftPauseFrames && fresh > Self.minimumNewFrames) || fresh > Self.refreshFrames {
            startDraft()
        }
    }

    /// El hueco más largo entre las últimas palabras que ya tienen margen detrás.
    private func forcedCut(in draft: Draft) -> Int? {
        let limit = Self.seconds(draft.endFrame - Self.forcedCutMargin)
        let words = draft.words.filter { $0.start >= Self.seconds(committedEnd) && $0.end < limit }
        let gaps = zip(words, words.dropFirst()).map { (length: $1.start - $0.end, middle: ($0.end + $1.start) / 2) }
        // Solo la segunda mitad: cortar pronto dejaría la ventana casi igual de larga.
        guard let longest = gaps.suffix((gaps.count + 1) / 2).max(by: { $0.length < $1.length }) else { return nil }
        return Int(longest.middle * Double(Self.sampleRate / Self.frameSamples))
    }

    private func quietestFrame(in range: Range<Int>) -> Int {
        let bounded = range.clamped(to: 0..<max(energies.count, 1))
        return bounded.min { energies[$0] < energies[$1] } ?? max(0, range.lowerBound)
    }

    private func commit(_ finished: Draft, at cut: Int) {
        let end = Self.seconds(cut)
        committed = join(finished.words).filter { ($0.start + $0.end) / 2 < end }
        committedEnd = cut
        draft = nil
        windowStart = max(windowStart, quietestFrame(
            in: max(0, cut - Self.overlapFrames.longest)..<max(1, cut - Self.overlapFrames.shortest)
        ))
        // Solo se guarda el audio que aún puede hacer falta.
        let removable = (windowStart - firstStoredFrame) * Self.frameSamples
        if removable > 0 {
            samples.removeFirst(removable)
            firstStoredFrame = windowStart
        }
    }

    /// Lo ya cerrado más lo que suena desde el corte.
    private func join(_ words: [TimedWord]) -> [TimedWord] {
        Self.join(committed, words, at: Self.seconds(committedEnd))
    }

    static func join(_ before: [TimedWord], _ after: [TimedWord], at cut: Double) -> [TimedWord] {
        guard let last = before.last else { return after }
        var rest = after.filter { ($0.start + $0.end) / 2 >= cut }[...]
        // Una palabra justo en el corte puede salir en los dos lados.
        if let first = rest.first, first.start < last.end + 0.05, key(first.text) == key(last.text) {
            rest = rest.dropFirst()
        }
        return before + rest
    }

    private static func key(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func seconds(_ frame: Int) -> Double {
        Double(frame * frameSamples) / Double(sampleRate)
    }

    private func startDraft() {
        let window = audio(from: windowStart)
        let offset = Self.seconds(windowStart)
        let id = nextJobID
        nextJobID += 1
        let language = self.language
        let transcribeChunk = self.transcribeChunk
        let task = Task { try await transcribeChunk(window, language).map { $0.shifted(by: offset) } }
        let job = Job(id: id, endFrame: frameCount, task: task)
        self.job = job
        Task { [weak self] in
            let result = await task.result
            self?.complete(job, with: result)
        }
    }

    private func audio(from startFrame: Int) -> [Int16] {
        Array(samples.dropFirst(max(0, (startFrame - firstStoredFrame) * Self.frameSamples)))
    }

    // MARK: - Resultados

    private func complete(_ finished: Job, with result: Result<[TimedWord], Error>) {
        lock.withLock {
            // `finish` y el aviso del propio trabajo pueden llegar los dos: vale el primero.
            guard job?.id == finished.id else { return }
            job = nil
            switch result {
            case let .failure(error):
                if !(error is CancellationError) { failure = error }
            case let .success(words):
                draft = Draft(endFrame: finished.endFrame, words: words)
                advance()
            }
        }
    }

    private func lastWords() async throws -> [TimedWord] {
        let (reusable, window, offset): ([TimedWord]?, [Int16], Double) = lock.withLock {
            let audible = lastAudibleFrame()
            if audible < 0 || (draft == nil && lastSpeechFrame < 0 && !committed.isEmpty) {
                return (committed, [], 0)
            }
            if let draft, draft.endFrame > audible {
                return (join(draft.words), [], 0)
            }
            return (nil, audio(from: windowStart), Self.seconds(windowStart))
        }
        if let reusable { return reusable }
        let words = try await transcribeChunk(window, language).map { $0.shifted(by: offset) }
        return lock.withLock { join(words) }
    }
}
