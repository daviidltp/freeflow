import CTranscribe
import Foundation

// freeflow-cohere <modelo.gguf>: transcribe audio en local con Cohere Transcribe 2.
//
// Protocolo por líneas JSON, el mismo que freeflow-parakeet:
// - Al arrancar escribe {"event":"loading"} y, con el modelo listo, {"event":"ready"}.
// - Entrada: {"id": 1, "pcm": "<PCM16 mono de 16 kHz en base64>", "language": "es"}.
//   Salida: {"id": 1, "words": [["Hola,", 120, 480], ...]}, cada palabra con su inicio y su fin
//   en milisegundos, o {"id": 1, "error": "..."}. El audio no toca el disco.
// - {"cancel": 1} corta esa petición, esté en cola o a medias; no se responde.
// - {"id": 2, "warm": true} transcribe un segundo de silencio para despertar la GPU.
// - Si no puede cargar el modelo escribe {"event":"error","message":"..."} y sale con código 1.

struct Request: Decodable {
    let id: Int?
    let cancel: Int?
    let pcm: String?
    let language: String?
    let warm: Bool?
}

struct HelperError: Error { let message: String }

func emit(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

final class Engine {
    private let model: OpaquePointer
    private let session: OpaquePointer

    init(path: String) throws {
        var load = transcribe_model_load_params()
        transcribe_model_load_params_init(&load)
        var model: OpaquePointer?
        guard transcribe_model_load_file(path, &load, &model) == TRANSCRIBE_OK, let model else {
            throw HelperError(message: "modelo no válido o incompleto")
        }
        var params = transcribe_session_params()
        transcribe_session_params_init(&params)
        var session: OpaquePointer?
        guard transcribe_session_init(model, &params, &session) == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            throw HelperError(message: "no hay memoria para la sesión")
        }
        self.model = model
        self.session = session
        transcribe_set_abort_callback(session, { _ in inbox.shouldAbort }, nil)
    }

    // ggml exige soltar los recursos de Metal antes de que el proceso termine.
    deinit {
        transcribe_session_free(session)
        transcribe_model_free(model)
    }

    /// `language` nil deja que el modelo elija el idioma. Un texto cortado (el modelo se ha
    /// quedado en bucle) es un error, para que la app use el motor de reserva.
    func transcribe(_ samples: [Float], language: String?) throws -> [[Any]] {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN
        params.timestamps = TRANSCRIBE_TIMESTAMPS_WORD
        func run(_ code: UnsafePointer<CChar>?) -> transcribe_status {
            params.language = code
            return samples.withUnsafeBufferPointer {
                transcribe_run(session, $0.baseAddress, Int32($0.count), &params)
            }
        }
        let status = language.map { $0.withCString { run($0) } } ?? run(nil)
        guard status == TRANSCRIBE_OK else {
            throw HelperError(message: "estado \(status.rawValue)")
        }
        return (0..<transcribe_n_words(session)).compactMap { index in
            var word = transcribe_word()
            transcribe_word_init(&word)
            guard transcribe_get_word(session, index, &word) == TRANSCRIBE_OK, let text = word.text else { return nil }
            return [String(cString: text).trimmingCharacters(in: .whitespaces), word.t0_ms, word.t1_ms]
        }
    }
}

func samples(fromBase64 text: String) -> [Float]? {
    guard let data = Data(base64Encoded: text), data.count >= 2 else { return nil }
    return data.withUnsafeBytes { raw in
        (0..<(data.count / 2)).map {
            Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32_768
        }
    }
}

/// Peticiones pendientes, compartidas entre el hilo que lee y el que calcula.
final class Inbox: @unchecked Sendable {
    private let condition = NSCondition()
    private var requests: [(id: Int, request: Request)] = []
    private var current: Int?
    private var isCurrentCancelled = false
    private var isClosed = false

    func push(_ id: Int, _ request: Request) {
        condition.withLock {
            requests.append((id, request))
            condition.signal()
        }
    }

    func cancel(_ id: Int) {
        condition.withLock {
            requests.removeAll { $0.id == id }
            if current == id { isCurrentCancelled = true }
        }
    }

    func close() {
        condition.withLock {
            isClosed = true
            condition.signal()
        }
    }

    func next() -> (id: Int, request: Request)? {
        condition.withLock {
            current = nil
            while requests.isEmpty, !isClosed { condition.wait() }
            guard !requests.isEmpty else { return nil }
            let next = requests.removeFirst()
            current = next.id
            isCurrentCancelled = false
            return next
        }
    }

    var shouldAbort: Bool { condition.withLock { isCurrentCancelled } }
}

let inbox = Inbox()

func serve(_ engine: Engine) {
    while let (id, request) = inbox.next() {
        // Tras contestar, devuelve al sistema la memoria que el cálculo deja reservada.
        defer { malloc_zone_pressure_relief(nil, 0) }
        if request.warm == true {
            _ = try? engine.transcribe([Float](repeating: 0, count: 16_000), language: "es")
            emit(["id": id, "words": []])
            continue
        }
        guard let pcm = request.pcm, let audio = samples(fromBase64: pcm) else {
            emit(["id": id, "error": "falta el audio"])
            continue
        }
        guard audio.count >= 1_600 else {
            emit(["id": id, "words": []])
            continue
        }
        let language = request.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isAutomatic = language.isEmpty || language == "auto" || language == "multi"
        do {
            let words = try engine.transcribe(audio, language: isAutomatic ? nil : language)
            emit(["id": id, "words": words])
        } catch let error as HelperError {
            if !inbox.shouldAbort { emit(["id": id, "error": error.message]) }
        } catch {
            emit(["id": id, "error": "\(error)"])
        }
    }
}

// La biblioteca escribe avisos en stderr; se silencian para no registrar nada del dictado.
transcribe_log_set({ _, _, _ in }, nil)
emit(["event": "loading"])
guard CommandLine.arguments.count > 1 else {
    emit(["event": "error", "message": "falta la ruta del modelo"])
    exit(1)
}
do {
    let engine = try Engine(path: CommandLine.arguments[1])
    emit(["event": "ready"])
    Thread.detachNewThread {
        let decoder = JSONDecoder()
        while let line = readLine() {
            guard let request = try? decoder.decode(Request.self, from: Data(line.utf8)) else { continue }
            if let id = request.cancel {
                inbox.cancel(id)
            } else if let id = request.id {
                inbox.push(id, request)
            }
        }
        inbox.close()
    }
    serve(engine)
} catch let error as HelperError {
    emit(["event": "error", "message": error.message])
    exit(1)
}
