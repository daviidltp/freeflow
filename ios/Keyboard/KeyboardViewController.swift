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

        let height = view.heightAnchor.constraint(equalToConstant: 268)
        height.priority = .defaultHigh
        height.isActive = true
        heightConstraint = height
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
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

    /// Las extensiones no pueden llamar a `UIApplication.open`, pero la app anfitriona
    /// está en la cadena de respuesta y atiende el mismo mensaje.
    func openContainingApp(path: String) {
        guard let url = URL(string: "\(FlowShared.urlScheme)://\(path)") else { return }
        rememberHostApp()
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector), let implementation = current.method(for: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(implementation, to: OpenURL.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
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
    @Published var state: FlowShared.State = .idle
    @Published var level: Double = 0
    @Published var style = KeyboardStyle.current
    @Published var canUndo = false
    @Published var message: String?
    @Published var showsGlobe = false
    @Published var hasFullAccess = false
    @Published var symbolsPage = 0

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
        level = state == .listening ? defaults.double(forKey: FlowShared.Key.level) : 0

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
            flash("Turn on Allow Full Access for FreeFlow in Settings")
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
        controller?.openContainingApp(path: "home")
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

    func deleteBackward() {
        tick()
        proxy?.deleteBackward()
    }

    func returnKey() {
        tick()
        proxy?.insertText("\n")
    }

    func nextKeyboard() {
        controller?.advanceToNextInputMode()
    }

    private func tick() {
        guard hasFullAccess, FlowShared.defaults.bool(forKey: FlowShared.Key.haptics) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
