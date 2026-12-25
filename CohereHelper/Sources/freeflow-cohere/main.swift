import CTranscribe
import Foundation

// freeflow-cohere <modelo.gguf>: transcribe audio en local con Cohere Transcribe 2.
//
// Protocolo por líneas JSON, el mismo que freeflow-parakeet:
// - Al arrancar escribe {"event":"loading"} y, con el modelo listo, {"event":"ready"}.
// - Entrada: {"id": 1, "pcm": "<PCM16 mono de 16 kHz en base64>", "language": "es"}.
//   Salida: {"id": 1, "text": "..."} o {"id": 1, "error": "..."}. El audio no toca el disco.
// - {"id": 2, "warm": true} transcribe un segundo de silencio para despertar la GPU.
// - Si no puede cargar el modelo escribe {"event":"error","message":"..."} y sale con código 1.

struct Request: Decodable {
    let id: Int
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
    }

    // ggml exige soltar los recursos de Metal antes de que el proceso termine.
    deinit {
        transcribe_session_free(session)
        transcribe_model_free(model)
    }

    /// `language` nil deja que el modelo elija el idioma. Un texto cortado (el modelo se ha
    /// quedado en bucle) es un error, para que la app use el motor de reserva.
    func transcribe(_ samples: [Float], language: String?) throws -> String {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.transcript_style = TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN
        params.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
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
        return String(cString: transcribe_full_text(session))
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

func serve(_ engine: Engine) {
    let decoder = JSONDecoder()
    while let line = readLine() {
        guard let request = try? decoder.decode(Request.self, from: Data(line.utf8)) else { continue }
        if request.warm == true {
            _ = try? engine.transcribe([Float](repeating: 0, count: 16_000), language: "es")
            emit(["id": request.id, "text": ""])
            continue
        }
        guard let pcm = request.pcm, let audio = samples(fromBase64: pcm) else {
            emit(["id": request.id, "error": "falta el audio"])
            continue
        }
        guard audio.count >= 1_600 else {
            emit(["id": request.id, "text": ""])
            continue
        }
        let normalizedLanguage: String? = {
            let trimmed = request.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard !trimmed.isEmpty, trimmed != "auto", trimmed != "multi" else { return nil }
            return trimmed
        }()
        do {
            emit(["id": request.id, "text": try engine.transcribe(audio, language: normalizedLanguage)])
        } catch let error as HelperError {
            emit(["id": request.id, "error": error.message])
        } catch {
            emit(["id": request.id, "error": "\(error)"])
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
    serve(engine)
} catch let error as HelperError {
    emit(["event": "error", "message": error.message])
    exit(1)
}
