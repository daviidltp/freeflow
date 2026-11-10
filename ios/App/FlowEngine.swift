import AVFoundation
import Foundation
import UIKit

/// El motor de dictado del iPhone.
///
/// Mantiene el micrófono abierto en segundo plano mientras dura la "sesión Flow"
/// (iOS no deja empezar a grabar desde segundo plano ni desde un teclado), y solo
/// guarda el audio entre la orden de empezar y la de terminar que manda el teclado.
@MainActor
final class FlowEngine: ObservableObject {
    static let shared = FlowEngine()

    @Published private(set) var sessionActive = false
    @Published private(set) var state: FlowShared.State = .idle
    @Published private(set) var lastError: String?

    private let audioEngine = AVAudioEngine()
    private let capture = SampleBuffer()
    private var heartbeatTimer: Timer?
    private var idleDeadline: Date?
    private var lastCommandID: String?
    private var processingTask: Task<Void, Never>?
    /// Lo que la app publica para el teclado (status.json).
    private var status = FlowShared.Status()
    /// Estilo de la última orden del teclado.
    private var orderStyle: KeyboardStyle?

    private init() {
        FlowShared.observeDarwin(FlowShared.DarwinName.command) { [weak self] in
            Task { @MainActor in self?.handleCommand() }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                guard let self, raw == AVAudioSession.InterruptionType.ended.rawValue, self.sessionActive else { return }
                try? self.startAudio()
            }
        }
        lastCommandID = FlowShared.readOrder()?.id
        setState(.idle)
    }

    // MARK: - Sesión

    func startSession() {
        guard !sessionActive else { touchIdleDeadline(); return }
        do {
            try startAudio()
            sessionActive = true
            lastError = nil
            touchIdleDeadline()
            beat()
            heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } catch {
            lastError = "No se ha podido encender el micrófono: \(error.localizedDescription)"
            setState(.error, error: lastError)
        }
    }

    func stopSession() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        capture.stop()
        sessionActive = false
        status.heartbeat = 0
        FlowShared.writeStatus(status)
        if state == .listening { setState(.idle) }
    }

    private func startAudio() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let input = audioEngine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        capture.configure(inputFormat: format)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [capture] buffer, _ in
            capture.append(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func tick() {
        handleCommand() // por si se perdió algún aviso Darwin
        beat()
        if state == .idle, let idleDeadline, Date() > idleDeadline {
            stopSession()
        }
    }

    private func beat() {
        status.heartbeat = Date().timeIntervalSince1970
        FlowShared.writeStatus(status)
    }

    private func touchIdleDeadline() {
        let minutes = AppSettings.disableAfterMinutes
        idleDeadline = minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : nil
    }

    // MARK: - Órdenes del teclado

    private func handleCommand() {
        guard let order = FlowShared.readOrder(), order.id != lastCommandID else { return }
        lastCommandID = order.id
        orderStyle = KeyboardStyle(rawValue: order.style)
        switch order.command {
        case .start: beginDictation()
        case .stop: finishDictation()
        case .cancel: cancelDictation()
        case .endSession: stopSession()
        }
    }

    func beginDictation() {
        if !sessionActive { startSession() }
        guard sessionActive else { return }
        processingTask?.cancel()
        touchIdleDeadline()
        DictationSound.play(.start)
        capture.start()
        setState(.listening)
    }

    func cancelDictation() {
        capture.stop()
        processingTask?.cancel()
        touchIdleDeadline()
        setState(.idle)
    }

    func finishDictation() {
        guard state == .listening else { return }
        let samples = capture.stop()
        DictationSound.play(.stop)
        touchIdleDeadline()
        guard samples.count > 16_000 / 4 else { setState(.idle); return }
        setState(.processing)
        processingTask = Task { [weak self] in
            await self?.process(samples: samples)
        }
    }

    // MARK: - Transcripción

    private func process(samples: [Float]) async {
        guard let apiKey = GroqAccount.apiKey else {
            setState(.error, error: "Entra con tu cuenta de Groq en la app de FreeFlow.")
            return
        }
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let shared = FlowShared.defaults
        let vocabulary = shared.string(forKey: DictionarySync.vocabularyStorageKey) ?? ""
        let rules = shared.string(forKey: DictionarySync.replacementsStorageKey) ?? ""
        let language = AppSettings.languageCode
        let startedAt = Date()
        let seconds = Double(samples.count) / 16_000

        do {
            try WAVWriter.write(samples: samples, sampleRate: 16_000, to: fileURL)
            // Turbo: mucho más rápido que whisper-large-v3 y casi igual de preciso.
            let transcription = try TranscriptionService(
                apiKey: apiKey,
                transcriptionModel: "whisper-large-v3-turbo",
                language: language.isEmpty ? nil : language,
                vocabularyPrompt: VocabularyReplacements.transcriptionPrompt(fromVocabulary: vocabulary)
            )
            let raw = try await transcription.transcribe(fileURL: fileURL)
            let transcribedAt = Date()
            try Task.checkCancellation()

            var text = raw
            let style = WritingStyle(rawValue: (orderStyle ?? KeyboardStyle.current).rawValue) ?? .formal
            do {
                let result = try await PostProcessingService(apiKey: apiKey).postProcess(
                    transcript: raw,
                    context: .keyboard,
                    customVocabulary: vocabulary,
                    dictationLanguage: AppSettings.languageName(for: language),
                    styleInstruction: WritingStylePrompt.instruction(for: style, group: .personal)
                )
                text = result.transcript
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Si la limpieza falla, mejor el texto en bruto que nada.
            }
            try Task.checkCancellation()
            let cleanedAt = Date()
            FlowShared.logTiming(.init(
                date: startedAt,
                audioSeconds: seconds,
                transcribeMs: Int(transcribedAt.timeIntervalSince(startedAt) * 1000),
                cleanupMs: Int(cleanedAt.timeIntervalSince(transcribedAt) * 1000),
                totalMs: Int(cleanedAt.timeIntervalSince(startedAt) * 1000)
            ))

            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "EMPTY" { text = "" }
            text = VocabularyReplacements.apply(text, rules: rules)
            text = VocabularyReplacements.restoreCasing(text, vocabulary: vocabulary)

            guard !text.isEmpty else { setState(.idle); return }
            DictationHistory.add(text: text, seconds: seconds, date: startedAt)
            status.resultText = text
            status.resultID = UUID().uuidString
            setState(.idle)
        } catch is CancellationError {
            return
        } catch {
            setState(.error, error: error.localizedDescription)
        }
    }

    private func setState(_ newState: FlowShared.State, error: String? = nil) {
        state = newState
        status.state = newState
        status.error = error
        if sessionActive { status.heartbeat = Date().timeIntervalSince1970 }
        if newState != .listening { FlowShared.writeLevel(0) }
        FlowShared.writeStatus(status)
        // El error se enseña una vez en el teclado y se vuelve a reposo.
        if newState == .error {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if self?.state == .error { self?.setState(.idle) }
            }
        }
    }

    // MARK: - Volver a la app de antes

    /// Tras arrancar desde el teclado, intenta volver a la app donde se estaba escribiendo.
    /// Devuelve false si no se sabe cuál era; entonces se usa la flecha "◀" de iOS.
    func returnToHostApp() -> Bool {
        guard let bundleID = FlowShared.defaults.string(forKey: FlowShared.Key.hostBundleID),
              !bundleID.isEmpty,
              let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type
        else { return false }
        let defaultSelector = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: defaultSelector),
              let workspace = workspaceClass.perform(defaultSelector)?.takeUnretainedValue() as? NSObject
        else { return false }
        let openSelector = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: openSelector) else { return false }
        workspace.perform(openSelector, with: bundleID)
        return true
    }
}

/// Los mismos sonidos de empezar y terminar que FreeFlow en el Mac.
@MainActor
enum DictationSound {
    enum Kind: String {
        case start = "dictation-start"
        case stop = "dictation-stop"
    }

    private static var players: [Kind: AVAudioPlayer] = [:]

    static func play(_ kind: Kind) {
        if players[kind] == nil,
           let url = Bundle.main.url(forResource: kind.rawValue, withExtension: "wav", subdirectory: "Sounds") {
            players[kind] = try? AVAudioPlayer(contentsOf: url)
            players[kind]?.volume = 0.6
            players[kind]?.prepareToPlay()
        }
        players[kind]?.currentTime = 0
        players[kind]?.play()
    }
}

/// Recoge el audio del micrófono convertido a 16 kHz mono, solo mientras se dicta.
final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recording = false
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var lastLevelWrite = Date.distantPast

    func configure(inputFormat: AVAudioFormat) {
        lock.lock(); defer { lock.unlock() }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        samples.removeAll(keepingCapacity: true)
        recording = true
    }

    @discardableResult
    func stop() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        recording = false
        let result = samples
        samples.removeAll()
        return result
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let isRecording = recording
        let converter = self.converter
        lock.unlock()
        guard isRecording, let converter else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))

        lock.lock()
        if recording { samples.append(contentsOf: chunk) }
        lock.unlock()

        // Nivel para las barras del teclado, unas 20 veces por segundo.
        let now = Date()
        if now.timeIntervalSince(lastLevelWrite) > 0.05, !chunk.isEmpty {
            lastLevelWrite = now
            let rms = sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count))
            let level = min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40))
            FlowShared.writeLevel(level)
        }
    }
}

enum WAVWriter {
    static func write(samples: [Float], sampleRate: Int, to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let byteCount = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
        data.reserveCapacity(data.count + byteCount)
        for sample in samples {
            append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
        }
        try data.write(to: url)
    }
}
