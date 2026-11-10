import Foundation

/// Lo que comparten la app y el teclado a través del App Group.
///
/// El teclado de iOS no puede usar el micrófono, así que la app graba en segundo
/// plano y el teclado le manda órdenes (empezar, terminar, cancelar). La app
/// responde con su estado, el nivel de audio y el texto final.
enum FlowShared {
    static let appGroup = "group.com.davidlopez.freeflow"
    static let urlScheme = "freeflow"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    enum Key {
        static let heartbeat = "flow_heartbeat"
        static let state = "flow_state"
        static let level = "flow_level"
        static let command = "flow_command"
        static let commandID = "flow_command_id"
        static let resultText = "flow_result_text"
        static let resultID = "flow_result_id"
        static let errorMessage = "flow_error"
        static let style = "flow_style"
        static let hostBundleID = "flow_host_bundle_id"
        static let haptics = "flow_keyboard_haptics"
    }

    enum DarwinName {
        static let command = "com.davidlopez.freeflow.command"
        static let state = "com.davidlopez.freeflow.state"
    }

    enum State: String {
        case idle, listening, processing, error
    }

    enum Command: String {
        case start, stop, cancel, endSession
    }

    /// Nivel del micrófono (0-1). Va por un archivo del App Group y no por las
    /// preferencias, que entre procesos a veces llegan tarde o no se refrescan.
    private static let levelURL = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
        .appendingPathComponent("level.bin")

    static func writeLevel(_ level: Float) {
        guard let levelURL else { return }
        var value = level
        try? Data(bytes: &value, count: MemoryLayout<Float>.size).write(to: levelURL)
    }

    static func readLevel() -> Double {
        guard let levelURL, let data = try? Data(contentsOf: levelURL),
              data.count == MemoryLayout<Float>.size else { return 0 }
        return Double(data.withUnsafeBytes { $0.load(as: Float.self) })
    }

    /// La sesión está viva si la app ha dado señales en los últimos 3 segundos.
    static var isSessionAlive: Bool {
        let beat = defaults.double(forKey: Key.heartbeat)
        return beat > 0 && Date().timeIntervalSince1970 - beat < 3
    }

    static var state: State {
        State(rawValue: defaults.string(forKey: Key.state) ?? "") ?? .idle
    }

    static func send(_ command: Command) {
        let defaults = defaults
        defaults.set(command.rawValue, forKey: Key.command)
        defaults.set(UUID().uuidString, forKey: Key.commandID)
        postDarwin(DarwinName.command)
    }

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
