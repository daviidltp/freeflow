import SwiftUI
import UIKit

/// El teclado de FreeFlow: números y símbolos, y arriba el botón para dictar.
/// No graba: le pide a la app de FreeFlow que lo haga y escribe el texto que devuelve.
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()
    private var host: UIHostingController<KeyboardRootView>?
    private var heightConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        // El teclado ya tiene su botón de dictar: así iOS quita su micro de abajo.
        hasDictationKey = true
        model.controller = self
        let root = KeyboardRootView(model: model)
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.host = host

        let height = view.heightAnchor.constraint(equalToConstant: model.preferredHeight)
        height.priority = .defaultHigh
        height.isActive = true
        heightConstraint = height
        model.onHeightChange = { [weak self] value in
            self?.heightConstraint?.constant = value
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.showsGlobe = needsInputModeSwitchKey
        model.hasFullAccess = hasFullAccess
        if hasFullAccess {
            FlowShared.defaults.set(true, forKey: "keyboard_full_access_seen")
        }
        model.startPolling()
        model.updateAutoShift()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.stopPolling()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.refreshUndo()
        model.updateAutoShift()
    }

    // MARK: - Abrir la app

    /// Las extensiones no pueden llamar a `UIApplication.open`, pero la app anfitriona
    /// está en la cadena de respuesta y atiende el mismo mensaje.
    func openContainingApp(path: String) {
        guard let url = URL(string: "\(FlowShared.urlScheme)://\(path)") else { return }
        rememberHostApp()
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        // Solo UIApplication abre otras apps desde un teclado; UIScene no lo hace.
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
        model.flashMessage("No se ha podido abrir FreeFlow. Ábrela tú una vez y vuelve.")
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

// MARK: - Modelo

@MainActor
final class KeyboardModel: ObservableObject {
    weak var controller: KeyboardViewController?

    @Published var sessionAlive = false
    @Published var state: FlowShared.State = .idle {
        didSet { if (oldValue == .idle) != (state == .idle) { onHeightChange?(preferredHeight) } }
    }
    @Published var level: Double = 0
    @Published var style = KeyboardStyle.current
    @Published var canUndo = false
    @Published var message: String?
    @Published var showsGlobe = false
    @Published var hasFullAccess = false
    @Published var symbolsPage = 0
    @Published var menuOpen = false { didSet { onHeightChange?(preferredHeight) } }
    @Published var mode: Mode = .letters { didSet { onHeightChange?(preferredHeight) } }
    @Published var shift: Shift = .off
    @Published var accentVariants: [String]?
    @Published var expanded = FlowShared.defaults.object(forKey: "keyboard_expanded") as? Bool ?? true
    var onHeightChange: ((CGFloat) -> Void)?

    enum Mode { case letters, symbols }
    enum Shift { case off, once, locked }

    static let accents: [String: [String]] = [
        "a": ["á", "à", "ä", "â"], "e": ["é", "è", "ë", "ê"], "i": ["í", "ì", "ï", "î"],
        "o": ["ó", "ò", "ö", "ô"], "u": ["ú", "ü", "ù", "û"], "n": ["ñ"], "c": ["ç"],
    ]

    var isUppercase: Bool { shift != .off }

    /// Completo: barra + 4 filas. Reducido: barra + 2 filas.
    /// Barra de arriba (52) + teclas. Completo: 4 filas; reducido: 2.
    var preferredHeight: CGFloat {
        let full = 52 + KeyGridView.height(rows: 4)
        return expanded || mode == .symbols || state != .idle || menuOpen ? full : 52 + KeyGridView.height(rows: 2)
    }

    private var timer: Timer?
    private var lastResultID: String?
    private var lastInserted: String?
    private var waitingForStart = false
    private var messageTask: Task<Void, Never>?

    init() {
        lastResultID = FlowShared.defaults.string(forKey: FlowShared.Key.resultID)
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
        let defaults = FlowShared.defaults
        sessionAlive = FlowShared.isSessionAlive
        let newState = FlowShared.state
        if waitingForStart {
            if newState == .listening || !sessionAlive { waitingForStart = false }
        } else {
            state = sessionAlive ? newState : .idle
        }
        if newState == .error, let error = defaults.string(forKey: FlowShared.Key.errorMessage) {
            flash(error)
            defaults.set(FlowShared.State.idle.rawValue, forKey: FlowShared.Key.state)
        }
        level = state == .listening ? FlowShared.readLevel() : 0

        if let id = defaults.string(forKey: FlowShared.Key.resultID), id != lastResultID {
            lastResultID = id
            if let text = defaults.string(forKey: FlowShared.Key.resultText), !text.isEmpty {
                insertDictation(text)
            }
        }
    }

    // MARK: Dictado

    func startTapped() {
        guard hasFullAccess else {
            flash("Activa «Permitir acceso completo» para FreeFlow en Ajustes")
            return
        }
        if sessionAlive {
            waitingForStart = true
            state = .listening
            FlowShared.send(.start)
        } else {
            controller?.openContainingApp(path: "start")
        }
    }

    func finishTapped() {
        state = .processing
        FlowShared.send(.stop)
    }

    func cancelTapped() {
        state = .idle
        FlowShared.send(.cancel)
    }

    func openApp() {
        menuOpen = false
        controller?.openContainingApp(path: "home")
    }

    /// El interruptor del menú: encender necesita abrir la app (iOS no deja encender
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

    func flashMessage(_ text: String) { flash(text) }

    private func flash(_ text: String) {
        message = text
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { self?.message = nil }
        }
    }

    // MARK: Teclas

    func type(_ text: String) {
        tick()
        proxy?.insertText(text)
    }

    func typeLetter(_ text: String) {
        type(text)
        if shift == .once { shift = .off }
    }

    /// Doble espacio pone punto, como el teclado de Apple.
    func space() {
        tick()
        guard let proxy else { return }
        if let before = proxy.documentContextBeforeInput, before.hasSuffix(" "),
           let previous = before.dropLast().last, previous.isLetter || previous.isNumber {
            proxy.deleteBackward()
            proxy.insertText(". ")
        } else {
            proxy.insertText(" ")
        }
        updateAutoShift()
    }

    func toggleShift() {
        shift = shift == .off ? .once : .off
    }

    func toggleExpanded() {
        expanded.toggle()
        FlowShared.defaults.set(expanded, forKey: "keyboard_expanded")
        onHeightChange?(preferredHeight)
    }

    /// Mayúscula automática al empezar frase, si el campo la quiere.
    func updateAutoShift() {
        guard shift != .locked, let proxy else { return }
        guard proxy.autocapitalizationType != UITextAutocapitalizationType.none else {
            if shift == .once { shift = .off }
            return
        }
        let before = proxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        let startOfSentence = trimmed.isEmpty || before.hasSuffix("\n")
            || ((trimmed.last.map { ".!?".contains($0) } ?? false) && before.last == " ")
        shift = startOfSentence ? .once : .off
    }

    func deleteBackward() {
        tick()
        proxy?.deleteBackward()
        updateAutoShift()
    }

    func returnKey() {
        tick()
        proxy?.insertText("\n")
        updateAutoShift()
    }

    func nextKeyboard() {
        controller?.advanceToNextInputMode()
    }

    func tick() {
        guard hasFullAccess, FlowShared.defaults.bool(forKey: FlowShared.Key.haptics) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
