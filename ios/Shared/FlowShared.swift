import Foundation

/// Lo que comparten la app y el teclado a través del App Group.
///
/// El teclado de iOS no puede usar el micrófono, así que la app graba en segundo
/// plano y el teclado le manda órdenes (empezar, terminar, cancelar). La app
/// responde con su estado, el nivel de audio y el texto final.
///
/// Todo va por archivos pequeños del App Group y no por UserDefaults: entre dos
/// procesos, las preferencias a veces llegan tarde o no se refrescan, y eso hacía
/// que el teclado creyera que la app estaba apagada.
enum FlowShared {
    static let appGroup = "group.com.davidlopez.freeflow"
    static let urlScheme = "freeflow"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    enum Key {
        static let style = "flow_style"
        static let hostBundleID = "flow_host_bundle_id"
        static let haptics = "flow_keyboard_haptics"
    }

    enum DarwinName {
        static let command = "com.davidlopez.freeflow.command"
        static let state = "com.davidlopez.freeflow.state"
    }

    enum State: String, Codable {
        case idle, listening, processing, error
    }

    enum Command: String, Codable {
        case start, stop, cancel, endSession
    }

    // MARK: - Archivos

    /// En la raíz del contenedor del App Group iOS no deja escribir: los archivos
    /// van en Library/Caches/ipc.
    private static let folder: URL? = {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let folder = root.appendingPathComponent("Library/Caches/ipc", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static func url(_ name: String) -> URL? {
        folder?.appendingPathComponent(name)
    }

    private static func write<T: Encodable>(_ value: T, to name: String) {
        guard let url = url(name), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let url = url(name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: - Estado de la app (lo escribe la app, lo lee el teclado)

    struct Status: Codable {
        var heartbeat: Double = 0
        var state: State = .idle
        var error: String?
        var resultID: String?
        var resultText: String?

        /// La sesión está viva si la app ha dado señales en los últimos 3 segundos.
        var isSessionAlive: Bool {
            heartbeat > 0 && Date().timeIntervalSince1970 - heartbeat < 3
        }
    }

    static func readStatus() -> Status { read(Status.self, from: "status.json") ?? Status() }
    static func writeStatus(_ status: Status) {
        write(status, to: "status.json")
        postDarwin(DarwinName.state)
    }

    // MARK: - Órdenes del teclado (las escribe el teclado, las lee la app)

    struct Order: Codable {
        var id: String
        var command: Command
        /// Estilo elegido en el teclado, para que la app no lo lea de las preferencias.
        var style: String
    }

    static func send(_ command: Command) {
        write(Order(id: UUID().uuidString, command: command, style: KeyboardStyle.current.rawValue), to: "order.json")
        postDarwin(DarwinName.command)
    }

    static func readOrder() -> Order? { read(Order.self, from: "order.json") }

    // MARK: - Tiempos de cada dictado (para medir qué tarda)

    struct Timing: Codable {
        var date: Date
        var audioSeconds: Double
        var transcribeMs: Int
        var cleanupMs: Int
        var totalMs: Int
    }

    static func logTiming(_ timing: Timing) {
        var list = read([Timing].self, from: "timings.json") ?? []
        list.append(timing)
        write(Array(list.suffix(30)), to: "timings.json")
    }

    // MARK: - Nivel del micrófono

    static func writeLevel(_ level: Float) {
        guard let url = url("level.bin") else { return }
        var value = level
        try? Data(bytes: &value, count: MemoryLayout<Float>.size).write(to: url)
    }

    static func readLevel() -> Double {
        guard let url = url("level.bin"), let data = try? Data(contentsOf: url),
              data.count == MemoryLayout<Float>.size else { return 0 }
        return Double(data.withUnsafeBytes { $0.load(as: Float.self) })
    }

    // MARK: - Avisos Darwin

    static func postDarwin(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil, nil, true
        )
    }

    static func observeDarwin(_ name: String, _ handler: @escaping () -> Void) {
        DarwinObserver.shared.add(name: name, handler: handler)
    }
}

/// Escucha notificaciones Darwin, que sí cruzan entre la app y la extensión.
final class DarwinObserver {
    static let shared = DarwinObserver()
    private var handlers: [String: [() -> Void]] = [:]
    private let lock = NSLock()

    func add(name: String, handler: @escaping () -> Void) {
        lock.lock()
        let isFirst = handlers[name] == nil
        handlers[name, default: []].append(handler)
        lock.unlock()
        guard isFirst else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let me = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
                me.fire(name.rawValue as String)
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func fire(_ name: String) {
        lock.lock()
        let list = handlers[name] ?? []
        lock.unlock()
        DispatchQueue.main.async { list.forEach { $0() } }
    }
}

/// Estilos que se eligen desde el teclado. Coinciden con `WritingStyle` del Mac.
enum KeyboardStyle: String, CaseIterable {
    case formal, casual, veryCasual, excited

    var title: String {
        switch self {
        case .formal: return "Formal."
        case .casual: return "Casual"
        case .veryCasual: return "muy casual"
        case .excited: return "¡Entusiasta!"
        }
    }

    static var current: KeyboardStyle {
        get { KeyboardStyle(rawValue: FlowShared.defaults.string(forKey: FlowShared.Key.style) ?? "") ?? .veryCasual }
        set { FlowShared.defaults.set(newValue.rawValue, forKey: FlowShared.Key.style) }
    }
}
