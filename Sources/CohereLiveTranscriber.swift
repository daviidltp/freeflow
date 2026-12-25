import Foundation

/// Transcribe en el Mac mientras hablas, adelantando trabajo en cada pausa: al soltar la tecla
/// el texto suele estar ya hecho y la espera no depende de lo que dure el dictado.
///
/// - En cuanto callas un instante alarga el borrador: transcribe solo lo nuevo, repitiendo unos
///   segundos, y empalma los dos textos por las palabras repetidas.
/// - En una pausa clara repasa la ventana entera, la da por buena y abre otra con el mismo solape,
///   para que el modelo no parta frases.
/// - Al soltar reutiliza el borrador si ya cubre todo lo dicho; si no, solo falta el final.
final class CohereLiveTranscriber: @unchecked Sendable {
    typealias ChunkTranscriber = @Sendable ([Int16], String?) async throws -> String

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
    /// Lo que repite cada alargue del borrador.
    private static let tailOverlapFrames = (longest: 120, shortest: 75)
    static let silenceFloor: Float = 150
    private static let silenceRatio: Float = 0.10
    /// El pico decae para que un golpe fuerte no deje sordo al detector.
    private static let peakDecay: Float = 0.998

    private struct Draft {
        let endFrame: Int
        let text: String
        /// La ventana se ha transcrito de una vez, sin alargues.
        let isWhole: Bool
    }

    private enum Purpose {
        case draft
        /// Alarga `base` con lo dicho después.
        case extend(base: String, overlapSeconds: Double)
        /// Corte sin pausa: el texto llega hasta `endFrame` y se da por bueno.
        case forcedCut
        /// El solape no casó: transcribe el trozo sin repetir nada.
        case withoutOverlap
    }

    private struct Job {
        let id: Int
        let endFrame: Int
        let purpose: Purpose
        let task: Task<String, Error>

        var isDraft: Bool {
            switch purpose {
            case .draft, .extend: return true
            case .forcedCut, .withoutOverlap: return false
            }
        }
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
    private var committed = ""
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
            // Un borrador que no llega al final ya no sirve, y repasar uno que ya llega tampoco:
            // se cortan para no hacer cola.
            let audible = lastAudibleFrame()
            if job.isDraft, job.endFrame <= audible || (draft?.endFrame ?? 0) > audible {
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
            // Un corte forzado puede encadenar el reintento sin solape.
            while let next = lock.withLock({ job }) {
                complete(next, with: await next.task.result)
            }
            try Task.checkCancellation()
            if let failure = lock.withLock({ failure }) { throw failure }
            return LocalTranscriptCleaner.healBoundarySplits(try await lastText())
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
        if (silence >= Self.draftPauseFrames && fresh > Self.minimumNewFrames) || fresh > Self.refreshFrames {
            startDraft()
        } else if let draft, silence >= Self.closingPauseFrames, window >= Self.minimumClosingFrames,
                  draft.endFrame > lastSpeechFrame {
            if draft.isWhole {
                commit(draft.text, at: frameCount, speechEnded: true)
            } else {
                start(.draft, from: windowStart, to: frameCount)
            }
        } else if draft != nil, window >= Self.maximumWindowFrames {
            let cut = quietestFrame(in: (frameCount - 125)..<(frameCount - 10))
            start(.forcedCut, from: windowStart, to: cut)
        }
    }

    private func startDraft() {
        guard let tail = unfinishedTail() else {
            start(.draft, from: windowStart, to: frameCount)
            return
        }
        start(.extend(base: tail.draft, overlapSeconds: tail.overlapSeconds), from: tail.startFrame, to: frameCount)
    }

    private func quietestFrame(in range: Range<Int>) -> Int {
        let bounded = range.clamped(to: 0..<max(energies.count, 1))
        return bounded.min { energies[$0] < energies[$1] } ?? max(0, range.lowerBound)
    }

    private func commit(_ text: String, at cut: Int, speechEnded: Bool) {
        guard let joined = join(committed, text) else {
            start(.withoutOverlap, from: committedEnd, to: cut)
            return
        }
        accept(joined, at: cut, speechEnded: speechEnded)
    }

    private func accept(_ text: String, at cut: Int, speechEnded: Bool) {
        committed = text
        committedEnd = cut
        draft = nil
        windowStart = quietestFrame(
            in: max(0, cut - Self.overlapFrames.longest)..<max(1, cut - Self.overlapFrames.shortest)
        )
        if speechEnded { lastSpeechFrame = -1 }
        // Solo se guarda el audio que aún puede hacer falta.
        let removable = (windowStart - firstStoredFrame) * Self.frameSamples
        if removable > 0 {
            samples.removeFirst(removable)
            firstStoredFrame = windowStart
        }
    }

    private func join(_ before: String, _ text: String) -> String? {
        guard !before.isEmpty, windowStart < committedEnd else {
            return IncrementalTranscriber.join([before, text])
        }
        guard !text.isEmpty else { return before }
        let seconds = Double((committedEnd - windowStart) * Self.frameSamples) / Double(Self.sampleRate)
        return CohereChunkJoiner.join(before, text, overlapSeconds: seconds)
    }

    private func audio(from startFrame: Int, to endFrame: Int?) -> [Int16] {
        let lower = max(0, (startFrame - firstStoredFrame) * Self.frameSamples)
        let upper = endFrame.map { ($0 - firstStoredFrame) * Self.frameSamples } ?? samples.count
        guard lower < min(upper, samples.count) else { return [] }
        return Array(samples[lower..<min(upper, samples.count)])
    }

    private func start(_ purpose: Purpose, from startFrame: Int, to endFrame: Int) {
        let chunk = audio(from: startFrame, to: endFrame)
        let id = nextJobID
        nextJobID += 1
        let language = self.language
        let transcribeChunk = self.transcribeChunk
        let task = Task { try await transcribeChunk(chunk, language) }
        let job = Job(id: id, endFrame: endFrame, purpose: purpose, task: task)
        self.job = job
        Task { [weak self] in
            let result = await task.result
            self?.complete(job, with: result)
        }
    }

    // MARK: - Resultados

    private func complete(_ finished: Job, with result: Result<String, Error>) {
        lock.withLock {
            // `finish` y el aviso del propio trabajo pueden llegar los dos: vale el primero.
            guard job?.id == finished.id else { return }
            job = nil
            switch result {
            case let .failure(error):
                if !(error is CancellationError) { failure = error }
            case let .success(text):
                switch finished.purpose {
                case .draft:
                    draft = Draft(endFrame: finished.endFrame, text: text, isWhole: true)
                case let .extend(base, overlapSeconds):
                    guard let whole = Self.extend(base, with: text, overlapSeconds: overlapSeconds) else {
                        start(.draft, from: windowStart, to: finished.endFrame)
                        return
                    }
                    draft = Draft(endFrame: finished.endFrame, text: whole, isWhole: false)
                case .forcedCut:
                    commit(text, at: finished.endFrame, speechEnded: false)
                case .withoutOverlap:
                    accept(
                        IncrementalTranscriber.join([committed, text]),
                        at: finished.endFrame,
                        speechEnded: lastSpeechFrame < finished.endFrame
                    )
                }
                advance()
            }
        }
    }

    /// Un borrador que se queda corto y desde dónde transcribir lo que le falta.
    private struct Tail {
        let draft: String
        let overlapSeconds: Double
        let startFrame: Int
    }

    private static func extend(_ draft: String, with ending: String, overlapSeconds: Double) -> String? {
        ending.isEmpty ? nil : CohereChunkJoiner.join(draft, ending, overlapSeconds: overlapSeconds)
    }

    private func lastText() async throws -> String {
        let (reusable, tail, ending, window): (String?, Tail?, [Int16], [Int16]) = lock.withLock {
            let audible = lastAudibleFrame()
            if audible < 0 || (draft == nil && lastSpeechFrame < 0 && !committed.isEmpty) {
                return (committed, nil, [], [])
            }
            if let draft, draft.endFrame > audible, let joined = join(committed, draft.text) {
                return (joined, nil, [], [])
            }
            let tail = unfinishedTail()
            return (
                nil, tail, tail.map { audio(from: $0.startFrame, to: nil) } ?? [], audio(from: windowStart, to: nil)
            )
        }
        if let reusable { return reusable }
        if let tail {
            let text = try await transcribeChunk(ending, language)
            if let whole = Self.extend(tail.draft, with: text, overlapSeconds: tail.overlapSeconds),
               let joined = lock.withLock({ join(committed, whole) }) {
                return joined
            }
            try Task.checkCancellation()
        }
        let text = try await transcribeChunk(window, language)
        let (joined, rest): (String?, [Int16]) = lock.withLock {
            let joined = join(committed, text)
            return (joined, joined == nil ? audio(from: committedEnd, to: nil) : [])
        }
        if let joined { return joined }
        try Task.checkCancellation()
        return IncrementalTranscriber.join([lock.withLock { committed }, try await transcribeChunk(rest, language)])
    }

    /// Solo con `lock` tomado.
    private func unfinishedTail() -> Tail? {
        guard let draft, !draft.text.isEmpty else { return nil }
        let earliest = max(windowStart, draft.endFrame - Self.tailOverlapFrames.longest)
        let latest = draft.endFrame - Self.tailOverlapFrames.shortest
        guard latest > earliest else { return nil }
        let start = quietestFrame(in: earliest..<latest)
        return Tail(
            draft: draft.text,
            overlapSeconds: Double((draft.endFrame - start) * Self.frameSamples) / Double(Self.sampleRate),
            startFrame: start
        )
    }
}
