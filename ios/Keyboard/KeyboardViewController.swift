import KeyboardKit
import SwiftUI
import UIKit

/// El teclado de FreeFlow. Las teclas son las de KeyboardKit (versión libre, MIT),
/// que imitan el teclado de Apple: toques, globos, tildes, mayúsculas y borrado.
/// Encima va la barra de FreeFlow para dictar.
///
/// El teclado no graba: le pide a la app de FreeFlow que lo haga y escribe el
/// texto que devuelve.
final class KeyboardViewController: KeyboardInputViewController {
    let model = FlowKeyboardModel()

    override func viewDidLoad() {
        // El teclado ya tiene su botón de dictar: así iOS quita su micro de abajo.
        hasDictationKey = true
        model.controller = self
        super.viewDidLoad()
        services.layoutService = FreeFlowLayoutService(model: model)
        services.actionHandler = FreeFlowActionHandler(controller: self, model: model)
    }

    override func viewWillSetupKeyboardView() {
        setupKeyboardView { [weak self] controller in
            FreeFlowKeyboardView(controller: controller, model: self?.model ?? FlowKeyboardModel())
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasDictationKey = true
        model.showsGlobe = needsInputModeSwitchKey
        model.hasFullAccess = hasFullAccess
        if hasFullAccess {
            FlowShared.defaults.set(true, forKey: "keyboard_full_access_seen")
        }
        model.startPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.stopPolling()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.refreshUndo()
    }

    // MARK: - Abrir la app

    /// Las extensiones no pueden llamar a `UIApplication.open`, pero UIApplication
    /// está en la cadena de respuesta y atiende el mismo mensaje.
    func openContainingApp(path: String) {
        guard let url = URL(string: "\(FlowShared.urlScheme)://\(path)") else { return }
        rememberHostApp()
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: selector),
               let implementation = current.method(for: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(implementation, to: OpenURL.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
        model.flash("No se ha podido abrir FreeFlow. Ábrela tú una vez y vuelve.")
    }

    /// Apunta en qué app se está escribiendo para que FreeFlow pueda volver a ella.
    private func rememberHostApp() {
        var bundleID: String?
        let key = "_hostBundleID"
        if let parent, parent.responds(to: NSSelectorFromString(key)) {
            bundleID = parent.value(forKey: key) as? String
        }
        if bundleID == "<null>" { bundleID = nil }
        FlowShared.defaults.set(bundleID ?? "", forKey: FlowShared.Key.hostBundleID)
    }
}

// MARK: - Distribución

/// QWERTY español con Ñ, o una sola fila de puntuación en el modo reducido.
/// Añade la tecla de encoger/ampliar a la fila de abajo, como Granola.
final class FreeFlowLayoutService: KeyboardLayoutService {
    private weak var model: FlowKeyboardModel?
    private let full = KeyboardLayout.iPhoneLayoutService(alphabeticInputSet: .init(rows: [
        .init(chars: "qwertyuiop"),
        .init(chars: "asdfghjklñ"),
        .init(chars: "zxcvbnm"),
    ]), numericInputSet: .numeric(currency: "€"), symbolicInputSet: .symbolic(currencies: "$£¥"))
    private let compact = KeyboardLayout.iPhoneLayoutService(alphabeticInputSet: .init(rows: [
        .init(chars: "@.,?!'"),
    ]), numericInputSet: .numeric(currency: "€"), symbolicInputSet: .symbolic(currencies: "$£¥"))

    static let resizeAction = KeyboardAction.custom(named: "resize")

    init(model: FlowKeyboardModel) {
        self.model = model
    }

    func keyboardLayout(for context: KeyboardContext) -> KeyboardLayout {
        let expanded = MainActor.assumeIsolated { model?.showsFullKeyboard ?? true }
        let isAlphabetic: Bool = if case .alphabetic = context.keyboardType { true } else { false }
        let useCompact = !expanded && isAlphabetic
        var layout = (useCompact ? compact : full).keyboardLayout(for: context)
        guard let lastRow = layout.itemRows.indices.last,
              let reference = layout.itemRows[lastRow].first else { return layout }
        let resize = KeyboardLayout.Item(
            action: Self.resizeAction,
            size: reference.size,
            alignment: reference.alignment,
            edgeInsets: reference.edgeInsets
        )
        layout.itemRows.insert(resize, before: .space, inRow: lastRow)
        return layout
    }
}

/// Las acciones de KeyboardKit, más la tecla de encoger/ampliar.
final class FreeFlowActionHandler: KeyboardAction.StandardActionHandler {
    private weak var model: FlowKeyboardModel?

    init(controller: KeyboardController, model: FlowKeyboardModel) {
        self.model = model
        super.init(
            controller: controller,
            keyboardContext: controller.state.keyboardContext,
            keyboardBehavior: controller.services.keyboardBehavior,
            autocompleteContext: controller.state.autocompleteContext,
            autocompleteService: controller.services.autocompleteService,
            emojiContext: controller.state.emojiContext,
            feedbackContext: controller.state.feedbackContext,
            feedbackService: controller.services.feedbackService,
            spaceDragGestureHandler: controller.services.spaceDragGestureHandler
        )
    }

    override func handle(_ gesture: Keyboard.Gesture, on action: KeyboardAction) {
        if action == FreeFlowLayoutService.resizeAction {
            if gesture == .release { MainActor.assumeIsolated { model?.toggleExpanded() } }
            return
        }
        super.handle(gesture, on: action)
    }
}

// MARK: - Modelo

@MainActor
final class FlowKeyboardModel: ObservableObject {
    weak var controller: KeyboardViewController?

    @Published var sessionAlive = false
    @Published var state: FlowShared.State = .idle
    @Published var level: Double = 0
    @Published var style = KeyboardStyle.current
    @Published var canUndo = false
    @Published var message: String?
    @Published var showsGlobe = false
    @Published var hasFullAccess = false
    @Published var menuOpen = false
    @Published var stylePickerOpen = false
    @Published var expanded = FlowShared.defaults.object(forKey: "keyboard_expanded") as? Bool ?? true

    /// Al escuchar o con el menú abierto se usa siempre el teclado completo,
    /// para que haya sitio.
    var showsFullKeyboard: Bool { expanded || state != .idle || menuOpen }

    private var timer: Timer?
    private var lastResultID: String?
    private var lastInserted: String?
    private var waitingSince: Date?
    private var messageTask: Task<Void, Never>?

    init() {
        lastResultID = FlowShared.readStatus().resultID
    }

    var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func startPolling() {
        style = KeyboardStyle.current
        poll()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let status = FlowShared.readStatus()
        let alive = status.isSessionAlive
        if alive != sessionAlive { sessionAlive = alive }
        if let since = waitingSince {
            // Tras pulsar Dictar, se espera a que la app confirme (máx. 2 s).
            if status.state == .listening || Date().timeIntervalSince(since) > 2 { waitingSince = nil }
        } else {
            var newState = alive ? status.state : .idle
            if newState == .error { newState = .idle }
            if newState != state { state = newState }
        }
        if status.state == .error, let error = status.error, error != message {
            flash(error)
        }
        let newLevel = state == .listening ? FlowShared.readLevel() : 0
        if newLevel != level { level = newLevel }

        if let id = status.resultID, id != lastResultID {
            lastResultID = id
            if let text = status.resultText, !text.isEmpty { insertDictation(text) }
        }
    }

    // MARK: Dictado

    func startTapped() {
        guard hasFullAccess else {
            flash("Activa «Permitir acceso completo» para FreeFlow en Ajustes")
            return
        }
        // Se lee el estado justo ahora, no el del último sondeo.
        if FlowShared.readStatus().isSessionAlive {
            waitingSince = Date()
            state = .listening
            FlowShared.send(.start)
        } else {
            controller?.openContainingApp(path: "start")
        }
    }

    func finishTapped() {
        waitingSince = nil
        state = .processing
        FlowShared.send(.stop)
    }

    func cancelTapped() {
        waitingSince = nil
        state = .idle
        FlowShared.send(.cancel)
    }

    func openApp() {
        menuOpen = false
        controller?.openContainingApp(path: "home")
    }

    /// Interruptor del menú: encender necesita abrir la app (iOS no deja encender
    /// el micrófono desde segundo plano); apagar se hace desde aquí.
    func setSession(_ on: Bool) {
        if on {
            guard hasFullAccess else {
                flash("Activa «Permitir acceso completo» para FreeFlow en Ajustes")
                return
            }
            controller?.openContainingApp(path: "session")
        } else {
            FlowShared.send(.endSession)
            sessionAlive = false
        }
    }

    func choose(_ newStyle: KeyboardStyle) {
        style = newStyle
        KeyboardStyle.current = newStyle
        stylePickerOpen = false
    }

    func toggleExpanded() {
        expanded.toggle()
        FlowShared.defaults.set(expanded, forKey: "keyboard_expanded")
    }

    private func insertDictation(_ text: String) {
        guard let proxy else { return }
        var insert = text
        if let before = proxy.documentContextBeforeInput, let last = before.last,
           !last.isWhitespace, !(insert.first?.isWhitespace ?? true) {
            insert = " " + insert
        }
        proxy.insertText(insert)
        lastInserted = insert
        canUndo = true
    }

    func undo() {
        guard let proxy, let lastInserted,
              proxy.documentContextBeforeInput?.hasSuffix(lastInserted) == true else {
            canUndo = false
            return
        }
        for _ in 0..<lastInserted.count { proxy.deleteBackward() }
        self.lastInserted = nil
        canUndo = false
    }

    func refreshUndo() {
        guard let lastInserted else { canUndo = false; return }
        canUndo = proxy?.documentContextBeforeInput?.hasSuffix(lastInserted) == true
    }

    func flash(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { self?.message = nil }
        }
    }
}
