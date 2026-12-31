import SwiftUI
import AppKit

/// Accept the very first click while the editor remains the foreground app.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - State

enum RecordingHover {
    case cancel, center, finish
}

final class RecordingOverlayState: ObservableObject {
    @Published var recoveryHover = false
    @Published var folding = false
    @Published var recovery: RecoveryNotice?
    @Published var phase: OverlayPhase = .idle
    @Published var recordingStartedAt: ContinuousClock.Instant?
    @Published var showsRecordingTimer = RecordingTimerPreference.defaultEnabled
    @Published var audioLevel: Float = 0.0
    /// Últimos niveles de audio, para dibujar la onda desplazándose como en Wispr.
    @Published var levelHistory: [Float] = Array(repeating: 0, count: WisprIsland.barCount)
    @Published var recordingTriggerMode: RecordingTriggerMode = .hold
    @Published var isCommandMode = false
    @Published var updateVersion: String = ""
    @Published var errorMessage: String?
    @Published var toastID: UUID?
    @Published var recordingHover: RecordingHover?
    var showsControls: Bool { phase == .recording && recordingTriggerMode == .toggle }
    @Published var idleHover = false
    @Published var isDragging = false
    @Published var anchor: IslandAnchor = .bottom
    /// Tamaño de la forma negra/gris dentro del panel; el panel se anima hacia el mismo tamaño.
    @Published var shapeSize = CGSize(width: 40, height: 8)
    @Published var shortcutLabel = "fn"
    /// Simulación del indicador de puntos; vive aquí para que siga entre grabar y procesar.
    let dotScope = DotScopeSimulation()
    let waves = IslandWaveModel()
    /// Tecla que para el dictado en curso.
    @Published var stopShortcutLabel = "fn"
    /// La transcripción ha terminado y se está reproduciendo la animación de cierre.
    @Published var isFinishing = false
}

enum OverlayPhase {
    /// Barrita en reposo (sin dictado en curso).
    case idle
    case initializing
    case recording
    case transcribing
    case recovery
    case feedback
    case updateAvailable
}

// MARK: - NSScreen Helpers

extension NSScreen {
    /// CoreGraphics display identifier for this screen, or nil if the
    /// device description is missing the key (vanishingly rare). Stable
    /// across screen-arrangement changes for as long as the display is
    /// connected, which is what the overlay picker stores in UserDefaults.
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

// MARK: - Island metrics

/// Medidas de la isla flotante (alineadas con Wispr Flow): pill compacto de 30 pt de alto,
/// borde fino gris oscuro y 10 barras blancas de 2 pt.
enum WisprIsland {
    static let barCount = 10
    static let barWidth: CGFloat = 2
    static let barSpacing: CGFloat = 2
    static let waveformWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    static let controlInset: CGFloat = 5
    static let maxBarHeight: CGFloat = 12
    static let minBarHeight: CGFloat = 2
    static let bottomMargin: CGFloat = 10
    /// Hueco del panel entre su borde y la isla, para que quepa la sombra de la onda grande.
    static let stagePadding: CGFloat = 10
    static let border = WisprPalette.vast900
    /// Azul de la onda mientras se procesa (reservado para estilos que lo usen).
    static let processingBlue = Color(.sRGB, red: 0.56, green: 0.72, blue: 1.0, opacity: 1)
}

// MARK: - Manager

/// Un único panel persistente: la barrita en reposo es el mismo elemento que se expande
/// a botón de dictado al pasar el ratón y a chip con la onda cuando hablas.
final class RecordingOverlayManager {
    private var panel: NSPanel?
    private let overlayState = RecordingOverlayState()
    private var lockedOverlayWidth: CGFloat?
    private var dropTargetsPanel: NSPanel?
    private var dropHighlight: IslandAnchor?
    private var finishWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    private var mouseMonitors: [Any] = []
    private var hoverFallbackTimer: Timer?
    private var lastLevelUpdate: ContinuousClock.Instant?
    private var hoverExitWork: DispatchWorkItem?

    var onStopButtonPressed: (() -> Void)?
    var onCancelButtonPressed: (() -> Void)?
    var onUpdateOverlayPressed: (() -> Void)?
    var onIdleDictatePressed: (() -> Void)?
    var stopShortcutLabel: (RecordingTriggerMode) -> String = { _ in "fn" }
    var idleShortcutLabel: () -> String = { "fn" } {
        didSet { overlayState.shortcutLabel = idleShortcutLabel() }
    }

    /// The screen the island should appear on. The user picks one of
    /// three modes in Settings, stored in UserDefaults under
    /// `overlay_display_id`:
    ///
    /// - `0` (default) — Active window: follows focus across monitors via
    ///   NSScreen.main.
    /// - `-1` — Primary display: always NSScreen.screens.first.
    /// - any positive integer — specific NSScreen displayID. Falls back to
    ///   primary if that display is unplugged.
    private var targetScreen: NSScreen? {
        let savedID = UserDefaults.standard.integer(forKey: "overlay_display_id")
        switch savedID {
        case 0:
            return NSScreen.main ?? NSScreen.screens.first
        case -1:
            return NSScreen.screens.first ?? NSScreen.main
        default:
            if let match = NSScreen.screens.first(where: { Int($0.displayID ?? 0) == savedID }) {
                return match
            }
            return NSScreen.screens.first ?? NSScreen.main
        }
    }

    private var isActive: Bool { overlayState.phase != .idle }

    /// El panel solo captura el ratón cuando hay algo que pulsar; mientras dictas en modo
    /// "mantener" deja pasar los clics.
    private var panelAcceptsMouse: Bool {
        switch overlayState.phase {
        case .recovery: return !overlayState.folding && overlayState.recovery?.processingItem == nil
        case .idle, .updateAvailable: return true
        case .recording:
            return overlayState.showsControls
        default: return false
        }
    }

    // MARK: Public API

    func showInitializing(mode: RecordingTriggerMode = .hold, isCommandMode: Bool = false) {
        DispatchQueue.main.async {
            self.cancelFinishing()
            self.lockedOverlayWidth = nil
            self.overlayState.recordingTriggerMode = mode
            self.overlayState.stopShortcutLabel = self.stopShortcutLabel(mode)
            self.overlayState.isCommandMode = isCommandMode
            self.overlayState.recordingStartedAt = nil
            self.overlayState.phase = .initializing
            self.resetLevels()
            self.showOverlayPanel(animated: true)
        }
    }

    func showRecording(
        mode: RecordingTriggerMode = .hold,
        isCommandMode: Bool = false,
        startedAt: ContinuousClock.Instant = .now,
        showsRecordingTimer: Bool
    ) {
        DispatchQueue.main.async {
            self.cancelFinishing()
            self.lockedOverlayWidth = nil
            self.overlayState.recordingTriggerMode = mode
            self.overlayState.stopShortcutLabel = self.stopShortcutLabel(mode)
            self.overlayState.isCommandMode = isCommandMode
            self.beginRecordingTimer(startedAt: startedAt, showsRecordingTimer: showsRecordingTimer)
            self.overlayState.phase = .recording
            self.resetLevels()
            self.showOverlayPanel(animated: true)
        }
    }

    func transitionToRecording(
        mode: RecordingTriggerMode = .hold,
        isCommandMode: Bool = false,
        startedAt: ContinuousClock.Instant = .now,
        showsRecordingTimer: Bool
    ) {
        DispatchQueue.main.async {
            self.cancelFinishing()
            self.lockedOverlayWidth = nil
            self.overlayState.recordingTriggerMode = mode
            self.overlayState.stopShortcutLabel = self.stopShortcutLabel(mode)
            self.overlayState.isCommandMode = isCommandMode
            self.beginRecordingTimer(startedAt: startedAt, showsRecordingTimer: showsRecordingTimer)
            self.overlayState.dotScope.restart()
            self.overlayState.phase = .recording
            self.applyLayout(animated: true)
        }
    }

    private func beginRecordingTimer(startedAt: ContinuousClock.Instant, showsRecordingTimer: Bool) {
        overlayState.showsRecordingTimer = showsRecordingTimer
        overlayState.recordingStartedAt = startedAt
    }

    private func resetLevels() {
        overlayState.dotScope.restart()
        overlayState.waves.reset(listening: true)
        overlayState.audioLevel = 0
        overlayState.levelHistory = Array(repeating: 0, count: WisprIsland.barCount)
    }

    func setRecordingTriggerMode(_ mode: RecordingTriggerMode, animated: Bool) {
        DispatchQueue.main.async {
            self.overlayState.recordingTriggerMode = mode
            self.overlayState.stopShortcutLabel = self.stopShortcutLabel(mode)
            self.applyLayout(animated: animated)
        }
    }

    func updateAudioLevel(_ level: Float) {
        DispatchQueue.main.async {
            // La onda no necesita más de ~30 actualizaciones por segundo; así SwiftUI no redibuja de más.
            let now = ContinuousClock.now
            if let last = self.lastLevelUpdate, last.duration(to: now) < .milliseconds(33) { return }
            self.lastLevelUpdate = now
            self.overlayState.audioLevel = level
            var history = self.overlayState.levelHistory
            history.append(level)
            if history.count > WisprIsland.barCount {
                history.removeFirst(history.count - WisprIsland.barCount)
            }
            self.overlayState.levelHistory = history
        }
    }

    func showTranscribing() {
        DispatchQueue.main.async {
            self.cancelFinishing()
            // Al procesar, la isla se ajusta a su contenido (onda corta + spinner)
            // en vez de conservar el largo que tenía grabando con botones y cronómetro.
            self.lockedOverlayWidth = nil
            self.overlayState.waves.reset(listening: false)
            self.overlayState.phase = .transcribing
            self.showOverlayPanel(animated: true)
        }
    }

    func showFailureIndicator() {
        DispatchQueue.main.async {
            self.cancelFinishing()
            self.lockedOverlayWidth = nil
            self.overlayState.phase = .feedback
            self.showOverlayPanel(animated: true)
        }
    }

    /// Maximum length of an in-pill error message. Anything longer is
    /// truncated with an ellipsis to keep the pill from stretching across
    /// the screen; the full text remains available in `os_log` for
    /// forensic review.
    private static let maxToastMessageLength = 90

    /// Surface a transient error in the island. The pill resizes to
    /// fit the message (subject to the truncation cap), holds for a few
    /// seconds, then goes back to the idle bar.
    func showError(_ message: String) {
        let truncated: String = {
            if message.count <= Self.maxToastMessageLength { return message }
            let cutoff = message.index(message.startIndex, offsetBy: Self.maxToastMessageLength - 1)
            return String(message[..<cutoff]) + "…"
        }()
        DispatchQueue.main.async { [self] in
            self.cancelFinishing()
            let toastID = UUID()
            self.overlayState.errorMessage = truncated
            self.overlayState.toastID = toastID
            self.lockedOverlayWidth = nil
            self.overlayState.phase = .feedback
            self.showOverlayPanel(animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                guard let self else { return }
                guard self.overlayState.phase == .feedback,
                      self.overlayState.errorMessage == truncated,
                      self.overlayState.toastID == toastID else {
                    return
                }
                self.overlayState.errorMessage = nil
                self.overlayState.toastID = nil
                self.dismissAll()
            }
        }
    }

    func showUpdateAvailable(version: String) {
        DispatchQueue.main.async {
            self.cancelFinishing()
            self.lockedOverlayWidth = nil
            self.overlayState.isCommandMode = false
            self.overlayState.updateVersion = version
            self.overlayState.phase = .updateAvailable
            self.showOverlayPanel(animated: true)
        }
    }

    /// Recoloca la isla tras cambiar su posición desde los ajustes.
    func applyAnchorChange() {
        DispatchQueue.main.async {
            guard self.panel != nil else { return }
            self.applyLayout(animated: true)
        }
    }

    /// La simulación del indicador de puntos, para pasarle el volumen del micro.
    var dotScope: DotScopeSimulation { overlayState.dotScope }
    /// La onda grande, para pasarle el sonido del micro.
    var waves: IslandWaveModel { overlayState.waves }

    func dismiss() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Si estaba procesando, primero la animación de terminar (como en Hex) y luego se cierra.
            if self.overlayState.phase == .transcribing, !self.overlayState.isFinishing,
               IslandChipStyle.current == .dots {
                self.overlayState.isFinishing = true
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.finishWork = nil
                    self.endFinishing()
                    self.dismissAll()
                }
                self.finishWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + dotScopeDoneDuration, execute: work)
                return
            }
            guard !self.overlayState.isFinishing else { return }
            self.dismissAll()
        }
    }

    /// Corta la animación de terminar si empieza otra cosa (por ejemplo, otro dictado).
    private func cancelFinishing() {
        finishWork?.cancel()
        finishWork = nil
        endFinishing()
    }

    private func endFinishing() {
        guard overlayState.isFinishing else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { overlayState.isFinishing = false }
    }

    /// Muestra u oculta la barrita en reposo según el ajuste. No toca un dictado en curso.
    func refreshIdleIsland() {
        DispatchQueue.main.async {
            guard !self.isActive else { return }
            if IdleIslandPreference.isEnabled {
                self.showOverlayPanel(animated: false)
            } else {
                self.closePanel(animated: false)
            }
        }
    }

    // MARK: Panel

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true

        overlayState.shortcutLabel = idleShortcutLabel()
        let root = WisprIslandView(
            state: overlayState,
            onStopButtonPressed: { [weak self] in self?.onStopButtonPressed?() },
            onCancelButtonPressed: { [weak self] in self?.onCancelButtonPressed?() },
            onUpdateOverlayPressed: { [weak self] in self?.onUpdateOverlayPressed?() },
            onIdlePress: { [weak self] in self?.onIdleDictatePressed?() },
            onDragChanged: { [weak self] in self?.idleDragChanged() },
            onDragEnded: { [weak self] in self?.idleDragEnded() },
            closeRecovery: { [weak self] in self?.dismissRecovery() }
        )
        let hosting = IslandHostingView(rootView: root)
        // El panel tiene tamaño fijo: sin esto, SwiftUI recalcula el tamaño mínimo de la ventana
        // en cada ciclo de dibujo.
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        startHoverTracking()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.applyLayout(animated: false) }
        }
        return panel
    }

    private func showOverlayPanel(animated: Bool) {
        if overlayState.phase != .recovery { overlayState.recovery = nil }
        if panel == nil {
            let created = makePanel()
            panel = created
            applyLayout(animated: false)
            created.alphaValue = 0
            created.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                created.animator().alphaValue = 1
            }
        } else {
            applyLayout(animated: animated)
            panel?.alphaValue = 1
            panel?.orderFrontRegardless()
        }
    }

    private func closePanel(animated: Bool) {
        stopHoverTracking()
        hideDropTargets()
        guard let closing = panel else { return }
        panel = nil
        overlayState.idleHover = false
        overlayState.isDragging = false
        let finish = {
            // orderOut alone leaves the panel retained in NSApp.windows with its
            // SwiftUI hierarchy mounted — repeatForever animations keep flushing
            // Core Animation forever. Unmount and close so the panel deallocates.
            closing.orderOut(nil)
            closing.contentView = nil
            closing.close()
        }
        guard animated else { finish(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            closing.animator().alphaValue = 0
        }, completionHandler: finish)
    }

    private func dismissAll() {
        lockedOverlayWidth = nil
        overlayState.recordingStartedAt = nil
        overlayState.isCommandMode = false
        overlayState.updateVersion = ""
        overlayState.recovery = nil
        overlayState.phase = .idle
        overlayState.idleHover = false
        if IdleIslandPreference.isEnabled {
            applyLayout(animated: true)
        } else {
            closePanel(animated: true)
        }
    }

    // MARK: Layout

    /// Medidas del escenario transparente donde vive la isla. Tiene tamaño fijo por anclaje:
    /// la forma se anima dentro de él, así el panel nunca cambia de tamaño mientras se abre o cierra.
    private func stageSize(for anchor: IslandAnchor) -> CGSize {
        anchor.isVertical ? CGSize(width: 480, height: 300) : CGSize(width: 480, height: 180)
    }

    private func stageFrame(on screen: NSScreen) -> NSRect {
        let anchor = IslandAnchor.current
        let visible = screen.visibleFrame
        let size = stageSize(for: anchor)
        let inset = WisprIsland.bottomMargin - WisprIsland.stagePadding
        if overlayState.isDragging {
            let mouse = NSEvent.mouseLocation
            return NSRect(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2, width: size.width, height: size.height)
        }
        switch anchor {
        case .bottom:
            return NSRect(x: screen.frame.midX - size.width / 2, y: visible.minY + inset, width: size.width, height: size.height)
        case .top:
            return NSRect(x: screen.frame.midX - size.width / 2, y: visible.maxY - inset - size.height, width: size.width, height: size.height)
        case .left:
            return NSRect(x: visible.minX + inset, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        case .right:
            return NSRect(x: visible.maxX - size.width - inset, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    /// Tamaño que debe tener la forma visible en el estado actual.
    private func shapeSize() -> CGSize {
        let anchor = IslandAnchor.current
        switch overlayState.phase {
        case .recovery:
            if overlayState.folding {
                return anchor.isVertical ? CGSize(width: 8, height: 40) : CGSize(width: 40, height: 8)
            }
            return overlayState.recovery?.size ?? .zero
        case .idle:
            if overlayState.isDragging { return CGSize(width: 44, height: 28) }
            if overlayState.idleHover { return anchor.isVertical ? CGSize(width: 30, height: 50) : CGSize(width: 50, height: 30) }
            return anchor.isVertical ? CGSize(width: 8, height: 40) : CGSize(width: 40, height: 8)
        case .initializing where IslandChipStyle.current == .waves,
             .recording where IslandChipStyle.current == .waves,
             .transcribing where IslandChipStyle.current == .waves:
            return IslandWaves.size
        default:
            // En los laterales la isla se pone en vertical (salvo avisos con texto, que no caben).
            let isTextPhase = overlayState.phase == .feedback || overlayState.phase == .updateAvailable
            let width = overlayWidth + (overlayState.showsControls ? 52 : 0)
            if anchor.isVertical && !isTextPhase {
                return CGSize(width: overlayHeight, height: width)
            }
            return CGSize(width: width, height: overlayHeight)
        }
    }

    /// Dónde queda la forma dentro del escenario, en coordenadas de pantalla.
    private func shapeScreenRect(stage: NSRect, shape: CGSize) -> NSRect {
        if overlayState.isDragging {
            return NSRect(x: stage.midX - shape.width / 2, y: stage.midY - shape.height / 2, width: shape.width, height: shape.height)
        }
        let stage = stage.insetBy(dx: WisprIsland.stagePadding, dy: WisprIsland.stagePadding)
        switch IslandAnchor.current {
        case .bottom:
            return NSRect(x: stage.midX - shape.width / 2, y: stage.minY, width: shape.width, height: shape.height)
        case .top:
            return NSRect(x: stage.midX - shape.width / 2, y: stage.maxY - shape.height, width: shape.width, height: shape.height)
        case .left:
            return NSRect(x: stage.minX, y: stage.midY - shape.height / 2, width: shape.width, height: shape.height)
        case .right:
            return NSRect(x: stage.maxX - shape.width, y: stage.midY - shape.height / 2, width: shape.width, height: shape.height)
        }
    }

    func showRecovery(_ title: String, recover: (() -> Void)? = nil, history: @escaping () -> Void) {
        presentRecovery(RecoveryNotice(title: title, action: recover, history: history))
    }

    func showUndo(_ undo: @escaping () -> Void) {
        presentRecovery(RecoveryNotice(title: "Dictado cancelado", action: undo))
    }

    func showRecoveryProgress(itemID: UUID) {
        presentRecovery(RecoveryNotice(title: "", processingItem: itemID))
    }

    func endProgress(itemID: UUID) {
        if overlayState.recovery?.processingItem == itemID { dismissRecovery() }
    }

    func dismissRecovery() {
        guard overlayState.phase == .recovery else { return }
        dismissAll()
    }

    private func presentRecovery(_ notice: RecoveryNotice) {
        cancelFinishing()
        overlayState.recoveryHover = false
        overlayState.folding = notice.compact && overlayState.phase == .recording
        overlayState.recovery = notice
        overlayState.phase = .recovery
        overlayState.idleHover = false
        showOverlayPanel(animated: true)
        let id = notice.id
        if overlayState.folding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                guard let self, self.overlayState.recovery?.id == id else { return }
                self.overlayState.folding = false
                self.applyLayout(animated: true)
            }
        }
    }

    private func applyLayout(animated: Bool) {
        guard let panel, let screen = targetScreen else { return }
        let stage = stageFrame(on: screen)
        overlayState.anchor = IslandAnchor.current
        let size = shapeSize()
        if animated {
            overlayState.shapeSize = size
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { overlayState.shapeSize = size }
        }
        if panel.frame != stage { panel.setFrame(stage, display: true) }
        updateMouseGating()
    }

    /// El escenario es mucho más grande que la forma: solo captura el ratón sobre la forma
    /// (con margen) y cuando hay algo que pulsar; en el resto deja pasar los clics.
    private func updateMouseGating() {
        guard let panel, let screen = targetScreen else { return }
        let ignores: Bool
        if panelAcceptsMouse {
            let rect = shapeScreenRect(stage: stageFrame(on: screen), shape: shapeSize())
            let point = NSEvent.mouseLocation
            var hitRect = rect.insetBy(dx: -8, dy: -8)
            if overlayState.phase == .recovery, overlayState.recovery?.compact == true {
                if overlayState.recoveryHover {
                    let dx: CGFloat = overlayState.anchor == .right ? -40 : 40
                    hitRect = hitRect.union(hitRect.offsetBy(dx: dx, dy: 0))
                }
                let inside = hitRect.contains(point)
                if overlayState.recoveryHover != inside { overlayState.recoveryHover = inside }
            }
            ignores = !hitRect.contains(point)
            var hover: RecordingHover?
            if overlayState.showsControls, IslandChipStyle.current != .waves, rect.contains(point) {
                let vertical = overlayState.anchor.isVertical
                let offset = vertical ? rect.maxY - point.y : point.x - rect.minX
                let length = vertical ? rect.height : rect.width
                hover = offset < 26 ? .cancel : (offset > length - 26 ? .finish : .center)
            }
            if overlayState.recordingHover != hover { overlayState.recordingHover = hover }
        } else {
            ignores = true
        }
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    private var overlayHeight: CGFloat {
        switch overlayState.phase {
        case .recording, .transcribing:
            return IslandChipStyle.current == .dots ? CGFloat(DotScopeTuning.height) : 30
        case .initializing, .feedback:
            return 30
        default: return 34
        }
    }

    private var overlayWidth: CGFloat {
        if let lockedOverlayWidth, overlayState.phase == .transcribing {
            return lockedOverlayWidth
        }

        switch overlayState.phase {
        case .recovery: return overlayState.recovery?.size.width ?? 0
        case .feedback:
            guard let msg = overlayState.errorMessage, !msg.isEmpty else { return 64 }
            // ~6.8 pt por carácter más 56 pt de icono y márgenes, entre 180 y 460 pt.
            return min(460, max(180, CGFloat(msg.count) * 6.8 + 56))
        case .updateAvailable:
            return 168
        case .transcribing:
            if IslandChipStyle.current == .classic {
                // Onda atenuada + spinner blanco a la derecha (84 × 30 pt, como Wispr Flow).
                return 84
            }
            // El marco no cambia: es la propia placa de puntos la que se estrecha al procesar.
            return CGFloat(DotScopeTuning.width)
        case .idle, .initializing, .recording:
            if overlayState.phase == .recording, IslandChipStyle.current == .dots {
                // La isla es la placa de puntos; el cronómetro y el lápiz se añaden a su lado.
                var width = CGFloat(DotScopeTuning.width)
                if overlayState.showsRecordingTimer || overlayState.isCommandMode { width += 20 + 6 }
                if overlayState.showsRecordingTimer { width += 34 }
                if overlayState.isCommandMode { width += 12 }
                if overlayState.showsRecordingTimer && overlayState.isCommandMode { width += 8 }
                return width
            }
            // Ancho del contenido central sin los controles.
            var width: CGFloat = overlayState.showsControls
                ? WisprIsland.waveformWidth + 2 * WisprIsland.controlInset
                : 73
            if overlayState.phase == .recording {
                if overlayState.showsRecordingTimer { width += 38 }
                if overlayState.isCommandMode { width += 20 }
            }
            return width
        }
    }

    // MARK: Hover and drag (idle bar)

    /// Detecta el ratón por su posición en pantalla, no con onHover de SwiftUI (que se disparaba
    /// varias veces al cambiar el tamaño y abría y cerraba la isla). Se reacciona a los eventos de
    /// movimiento del ratón, sin temporizador, para no gastar CPU cuando el ratón está quieto.
    private func startHoverTracking() {
        stopHoverTracking()
        let handler: (NSEvent) -> Void = { [weak self] _ in self?.mouseMoved() }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler) {
            mouseMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { event in
            handler(event)
            return event
        }) {
            mouseMonitors.append(local)
        }
        // Red de seguridad por si macOS no entrega los eventos globales: 8 comprobaciones por segundo.
        let timer = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in self?.mouseMoved() }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        hoverFallbackTimer = timer
    }

    private func stopHoverTracking() {
        mouseMonitors.forEach { NSEvent.removeMonitor($0) }
        mouseMonitors.removeAll()
        hoverFallbackTimer?.invalidate()
        hoverFallbackTimer = nil
        hoverExitWork?.cancel()
        hoverExitWork = nil
    }

    /// Zona sensible: la barrita con margen; abierta, el chip y el texto "Dictate".
    private func hotRect(on screen: NSScreen) -> NSRect {
        let anchor = IslandAnchor.current
        let barSize = anchor.isVertical ? CGSize(width: 20, height: 52) : CGSize(width: 52, height: 20)
        let openSize = anchor.isVertical ? CGSize(width: 170, height: 64) : CGSize(width: 150, height: 90)
        let open = overlayState.idleHover
        return shapeScreenRect(stage: stageFrame(on: screen), shape: open ? openSize : barSize)
            .insetBy(dx: open ? -6 : -2, dy: open ? -6 : -2)
    }

    private func mouseMoved() {
        guard panel != nil, let screen = targetScreen else { return }
        updateMouseGating()
        guard overlayState.phase == .idle, !overlayState.isDragging else { return }
        let inside = hotRect(on: screen).contains(NSEvent.mouseLocation)
        if inside {
            hoverExitWork?.cancel()
            hoverExitWork = nil
            if !overlayState.idleHover {
                overlayState.shortcutLabel = idleShortcutLabel()
                overlayState.idleHover = true
                applyLayout(animated: true)
            }
        } else if overlayState.idleHover, hoverExitWork == nil {
            // ~130 ms fuera antes de cerrar, y se vuelve a comprobar por si el ratón regresó.
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hoverExitWork = nil
                guard self.overlayState.idleHover, self.overlayState.phase == .idle,
                      let screen = self.targetScreen,
                      !self.hotRect(on: screen).contains(NSEvent.mouseLocation) else { return }
                self.overlayState.idleHover = false
                self.applyLayout(animated: true)
            }
            hoverExitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: work)
        }
    }

    private func nearestAnchor(to point: NSPoint, on screen: NSScreen) -> IslandAnchor {
        let visible = screen.visibleFrame
        let targets: [(IslandAnchor, NSPoint)] = [
            (.bottom, NSPoint(x: screen.frame.midX, y: visible.minY + 30)),
            (.top, NSPoint(x: screen.frame.midX, y: visible.maxY - 30)),
            (.left, NSPoint(x: visible.minX + 30, y: visible.midY)),
            (.right, NSPoint(x: visible.maxX - 30, y: visible.midY)),
        ]
        return targets.min { hypot($0.1.x - point.x, $0.1.y - point.y) < hypot($1.1.x - point.x, $1.1.y - point.y) }?.0 ?? .bottom
    }

    private func idleDragChanged() {
        guard overlayState.phase == .idle, let screen = targetScreen else { return }
        if !overlayState.isDragging {
            overlayState.isDragging = true
            overlayState.idleHover = false
            showDropTargets(on: screen)
        }
        applyLayout(animated: false)
        let highlight = nearestAnchor(to: NSEvent.mouseLocation, on: screen)
        if highlight != dropHighlight {
            dropHighlight = highlight
            updateDropTargets(on: screen)
        }
    }

    private func idleDragEnded() {
        guard overlayState.isDragging, let screen = targetScreen else { return }
        IslandAnchor.current = nearestAnchor(to: NSEvent.mouseLocation, on: screen)
        overlayState.isDragging = false
        hideDropTargets()
        applyLayout(animated: true)
    }

    private func showDropTargets(on screen: NSScreen) {
        let created = dropTargetsPanel ?? NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = false
        created.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        created.ignoresMouseEvents = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isReleasedWhenClosed = false
        created.setFrame(screen.frame, display: true)
        dropTargetsPanel = created
        updateDropTargets(on: screen)
        created.alphaValue = 0
        created.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            created.animator().alphaValue = 1
        }
    }

    private func updateDropTargets(on screen: NSScreen) {
        guard let dropTargetsPanel else { return }
        let view = IslandDropTargetsView(screenSize: screen.frame.size, highlighted: dropHighlight)
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
        dropTargetsPanel.contentView = hosting
    }

    private func hideDropTargets() {
        dropHighlight = nil
        guard let closing = dropTargetsPanel else { return }
        dropTargetsPanel = nil
        closing.orderOut(nil)
        closing.contentView = nil
        closing.close()
    }
}

// MARK: - Island View

struct WisprIslandView: View {
    @ObservedObject var state: RecordingOverlayState
    let onStopButtonPressed: () -> Void
    let onCancelButtonPressed: () -> Void
    let onUpdateOverlayPressed: () -> Void
    let onIdlePress: () -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void
    var closeRecovery: () -> Void = {}

    private let spring = Animation.spring(response: 0.3, dampingFraction: 0.82)
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage(IslandThemePreference.storageKey) private var themeRaw = IslandThemePreference.system.rawValue

    private var isDarkChip: Bool {
        (IslandThemePreference(rawValue: themeRaw) ?? .system).isDark(system: systemScheme)
    }

    private var chipPalette: DotScopePalette { DotScopePalette.forDark(isDarkChip) }

    private var isIdle: Bool { state.phase == .idle }

    /// Grabando o procesando, la isla es justo la placa de puntos, sin margen.
    @AppStorage(IslandChipStyle.storageKey) private var chipStyleRaw = IslandChipStyle.classic.rawValue

    private var showsDotScope: Bool {
        (IslandChipStyle(rawValue: chipStyleRaw) ?? .classic) == .dots
            && (state.phase == .recording || state.phase == .transcribing)
    }

    private var showsWaves: Bool {
        guard IslandChipStyle(rawValue: chipStyleRaw) == .waves else { return false }
        switch state.phase {
        case .initializing, .recording, .transcribing: return true
        default: return false
        }
    }

    /// Dónde se ancla la forma dentro del panel: pegada al borde del anclaje, para que crezca
    /// hacia dentro de la pantalla y la barrita y el chip compartan el mismo borde.
    private var containerAlignment: Alignment {
        if state.isDragging { return .center }
        switch state.anchor {
        case .bottom: return .bottom
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var isVerticalLayout: Bool {
        guard state.anchor.isVertical, !showsWaves else { return false }
        switch state.phase {
        case .initializing, .recording, .transcribing: return true
        default: return false
        }
    }

    private var isCollapsedBar: Bool { isIdle && !state.idleHover && !state.isDragging }

    var body: some View {
        ZStack(alignment: containerAlignment) {
            Color.clear
            ZStack {
                if state.phase == .recovery, let notice = state.recovery {
                    RecoveryContent(notice: notice, close: {
                        if state.recovery?.id == notice.id { closeRecovery() }
                    }, isCurrent: { state.recovery?.id == notice.id })
                        .id(notice.id)
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(notice.compact ? 0.44 : 0.15)),
                            removal: .opacity.animation(.easeOut(duration: 0.10))
                        ))
                } else {
                    interactiveShape
                        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.075))))
                }
            }
                .frame(width: state.shapeSize.width, height: state.shapeSize.height)
                .background {
                    RoundedRectangle(cornerRadius: state.recovery?.radius ?? 15, style: .circular)
                        .fill(Color.black.opacity(state.phase == .recovery ? 1 : 0))
                }
                .contentShape(RoundedRectangle(cornerRadius: state.phase == .recovery ? 16 : showsWaves ? IslandWaves.cornerRadius : state.shapeSize.height / 2))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .onChanged { _ in if isIdle { onDragChanged() } }
                        .onEnded { _ in if isIdle { onDragEnded() } }
                )
                .overlay(alignment: state.anchor == .right ? .leading : .trailing) {
                    if state.phase == .recovery, state.recovery?.compact == true, state.recoveryHover {
                        Button(action: closeRecovery) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 32, height: 32)
                                .background(Color(white: 0.21), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cerrar")
                        .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1))
                        .offset(x: state.anchor == .right ? -38 : 38)
                    }
                }
                .overlay(alignment: tooltipAlignment) {
                    if (isIdle && state.idleHover && !state.isDragging) || (state.showsControls && state.recordingHover != nil && !showsWaves) {
                        tooltip
                            .offset(tooltipOffset)
                            .transition(.opacity)
                    }
                }
                .padding(state.isDragging ? 0 : WisprIsland.stagePadding)
        }
        .animation(resizeAnimation, value: state.shapeSize)
        .animation(.easeInOut(duration: 0.2), value: state.phase)
        .animation(.easeInOut(duration: 0.2), value: state.idleHover)
    }

    private var resizeAnimation: Animation {
        guard state.phase == .recovery else { return spring }
        return state.folding ? .easeOut(duration: 0.095) : .spring(response: 0.38, dampingFraction: 0.81)
    }

    @ViewBuilder
    private var interactiveShape: some View {
        if state.showsControls && !showsWaves {
            IslandStack(isVertical: isVerticalLayout, spacing: 0) {
                recordingButton(cancel: true)
                shape
                    .frame(width: isVerticalLayout ? nil : max(0, state.shapeSize.width - 52),
                           height: isVerticalLayout ? max(0, state.shapeSize.height - 52) : nil)
                recordingButton(cancel: false)
            }
            .background(Capsule().fill(Color.black))
            .overlay(Capsule().strokeBorder(WisprIsland.border, lineWidth: 1).allowsHitTesting(false))
        } else {
            shape
        }
    }

    private func recordingButton(cancel: Bool) -> some View {
        let hovered = state.recordingHover == (cancel ? .cancel : .finish)
        return Button(action: cancel ? onCancelButtonPressed : onStopButtonPressed) {
            Image(systemName: cancel ? "xmark" : "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(cancel ? Color.white : Color.black)
                .frame(width: 19, height: 19)
                .background(Circle().fill(Color.white.opacity(cancel ? (hovered ? 0.44 : 0.22) : 1)))
                .scaleEffect(hovered ? 1.1 : 1)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cancel ? "Cancelar" : "Terminar y pegar")
    }

    private var pillInnerPadding: CGFloat {
        if isIdle { return 0 }
        if state.showsControls { return WisprIsland.controlInset }
        if state.phase == .transcribing { return 11 }
        return 14
    }

    private var pillBackground: Color {
        if isCollapsedBar { return Color.black.opacity(0.5) }
        if isIdle && state.idleHover { return WisprPalette.vast900 }
        return Color.black
    }

    private var pillBorderColor: Color {
        if isCollapsedBar { return Color.white.opacity(0.5) }
        if isIdle && state.idleHover { return WisprPalette.vast700 }
        if state.phase == .feedback { return WisprPalette.red.opacity(0.85) }
        return WisprIsland.border
    }

    @ViewBuilder
    private var shape: some View {
        if showsDotScope {
            dotScopeChip
        } else if showsWaves {
            wavesChip
        } else {
            ZStack {
                Capsule(style: .continuous)
                    .fill(pillBackground)
                if !state.showsControls {
                    Capsule(style: .continuous)
                        .strokeBorder(pillBorderColor, lineWidth: 1)
                }
                content
                    .padding(isVerticalLayout ? .vertical : .horizontal, pillInnerPadding)
                    .transition(.opacity)
            }
        }
    }

    private var wavesChip: some View {
        let plate = RoundedRectangle(cornerRadius: IslandWaves.cornerRadius, style: .circular)
        return IslandWavesChip(
            state: state,
            dark: isDarkChip,
            onStop: onStopButtonPressed,
            onCancel: onCancelButtonPressed
        )
        .frame(width: state.shapeSize.width, height: state.shapeSize.height, alignment: .bottom)
        .background(plate.fill(isDarkChip ? Color(white: 0.04) : Color(white: 0.914)))
        .clipShape(plate)
        .overlay(plate.strokeBorder(isDarkChip ? Color.white.opacity(0.16) : Color.black.opacity(0.22), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
        .transition(.opacity)
    }

    private var dotScopeStage: DotScopeStage {
        switch state.phase {
        case .recording: return .recording
        default: return state.isFinishing ? .done : .processing
        }
    }

    private var showsRecordingExtras: Bool {
        state.phase == .recording && (state.isCommandMode || (state.showsRecordingTimer && state.recordingStartedAt != nil))
    }

    /// Grabando y procesando es una sola vista: la misma simulación pasa de un estado a otro sin
    /// cortes, y la propia placa se estrecha al procesar y se recoge al terminar, como en Hex.
    private var dotScopeChip: some View {
        IslandStack(isVertical: isVerticalLayout, spacing: 6) {
            if showsRecordingExtras {
                HStack(spacing: 8) {
                    if state.isCommandMode {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    if state.showsRecordingTimer, let start = state.recordingStartedAt {
                        IslandElapsedTimeView(start: start)
                    }
                }
                .foregroundStyle(isDarkChip ? Color.white.opacity(0.9) : Color.black.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(height: CGFloat(DotScopeTuning.height))
                .background(Capsule(style: .continuous).fill(chipPalette.plate))
                .overlay(Capsule(style: .continuous).strokeBorder(chipPalette.rim, lineWidth: 1))
                .transition(.opacity)
            }
            DotScopeView(
                simulation: state.dotScope,
                stage: dotScopeStage,
                vertical: isVerticalLayout,
                dark: isDarkChip
            )
            .sized()
        }
    }

    /// El texto "Dictate fn" va encima de la barra abajo, y hacia dentro de la pantalla en los laterales.
    private var tooltipAlignment: Alignment {
        switch state.anchor {
        case .bottom: return .top
        case .top: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    /// Separación del texto respecto a la forma: encima abajo, hacia dentro de la pantalla en los laterales.
    private var tooltipOffset: CGSize {
        switch state.anchor {
        case .bottom: return CGSize(width: 0, height: -(34 + 8))
        case .top: return CGSize(width: 0, height: 34 + 8)
        case .left: return CGSize(width: state.shapeSize.width + 10, height: 0)
        case .right: return CGSize(width: -(state.shapeSize.width + 10), height: 0)
        }
    }

    private var tooltip: some View {
        HStack(spacing: 4) {
            if isIdle {
                Text("Dictar")
                if !state.shortcutLabel.isEmpty { Text(state.shortcutLabel).fontWeight(.bold) }
            } else if state.recordingHover == .cancel {
                Text("Cancelar")
            } else if state.recordingHover == .center && !state.stopShortcutLabel.isEmpty {
                Text("Pulsa")
                Text(state.stopShortcutLabel).fontWeight(.bold)
                Text("para terminar y pegar")
            } else {
                Text("Terminar y pegar")
            }
        }
        .font(WisprFonts.figtree(14, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: 430)
        .fixedSize()
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().strokeBorder(WisprIsland.border, lineWidth: 1))
    }

    @ViewBuilder
    private var content: some View {
        switch state.phase {
        case .recovery: EmptyView()
        case .idle:
            if state.isDragging {
                IslandMiniWaveformIcon(isVertical: state.anchor.isVertical)
            } else if state.idleHover {
                Button(action: onIdlePress) {
                    IslandMiniWaveformIcon(isVertical: state.anchor.isVertical)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start dictation")
            } else {
                Color.clear
            }
        case .feedback:
            if let message = state.errorMessage {
                IslandErrorView(message: message)
            } else {
                IslandFailureIcon()
            }
        case .updateAvailable:
            IslandUpdateView(onPress: onUpdateOverlayPressed)
        case .initializing:
            IslandDotsView(isVertical: isVerticalLayout)
        case .transcribing:
            // Procesando (estilo Wispr Flow): onda blanca atenuada al 40 % + spinner circular blanco.
            IslandStack(isVertical: isVerticalLayout, spacing: 8) {
                IslandWaveformView(levels: state.levelHistory, isProcessing: true, isVertical: isVerticalLayout)
                IslandSpinner()
            }
        case .recording:
            IslandStack(isVertical: isVerticalLayout, spacing: 6) {
                if state.isCommandMode {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                if state.showsRecordingTimer, let start = state.recordingStartedAt {
                    IslandElapsedTimeView(start: start)
                        .foregroundStyle(.white.opacity(0.9))
                }
                IslandWaveformView(levels: state.levelHistory, isVertical: isVerticalLayout)
                    .frame(maxWidth: isVerticalLayout ? nil : .infinity, maxHeight: isVerticalLayout ? .infinity : nil)
            }
        }
    }
}

/// HStack o VStack según la orientación de la isla.
struct IslandStack<Content: View>: View {
    let isVertical: Bool
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if isVertical {
            VStack(spacing: spacing) { content }
        } else {
            HStack(spacing: spacing) { content }
        }
    }
}

/// Mini onda de 5 barras blancas del pill en reposo al pasar el ratón (como en Wispr Flow).
private struct IslandMiniWaveformIcon: View {
    var isVertical = false
    private let heights: [CGFloat] = [4, 8, 12, 8, 4]

    var body: some View {
        IslandStack(isVertical: isVertical, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white)
                    .frame(width: isVertical ? h : 2, height: isVertical ? 2 : h)
            }
        }
    }
}

// MARK: - Waveform

/// Barras blancas de 2 pt que se desplazan con el historial reciente del micrófono.
struct IslandWaveformView: View {
    let levels: [Float]
    var isProcessing = false
    var isVertical = false

    var body: some View {
        IslandStack(isVertical: isVertical, spacing: WisprIsland.barSpacing) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(opacity(index)))
                    .frame(
                        width: isVertical ? height(for: level) : WisprIsland.barWidth,
                        height: isVertical ? WisprIsland.barWidth : height(for: level)
                    )
            }
        }
        .frame(width: isVertical ? WisprIsland.maxBarHeight : nil, height: isVertical ? nil : WisprIsland.maxBarHeight)
        .animation(.easeOut(duration: 0.09), value: levels)
    }

    private func height(for level: Float) -> CGFloat {
        let amplitude = CGFloat(min(max(level, 0), 1))
        return WisprIsland.minBarHeight + (WisprIsland.maxBarHeight - WisprIsland.minBarHeight) * amplitude
    }

    private func opacity(_ index: Int) -> Double {
        let fade = 0.45 + 0.55 * edgeFade(index)
        // Al procesar, la onda queda congelada en blanco al 40 % (como en Wispr Flow).
        return isProcessing ? fade * 0.4 : fade
    }

    /// Las barras de los extremos se atenúan un poco.
    private func edgeFade(_ index: Int) -> Double {
        let center = Double(levels.count - 1) / 2
        guard center > 0 else { return 1 }
        return 1 - pow(abs(Double(index) - center) / center, 2) * 0.8
    }
}

/// Indicador de progreso circular de la isla (13 pt, blanco).
struct IslandSpinner: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Circle()
                .trim(from: 0.12, to: 0.85)
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees((time * 420).truncatingRemainder(dividingBy: 360)))
                .frame(width: 13, height: 13)
        }
        .frame(width: 13, height: 13)
    }
}

/// Tres puntos de carga mientras arranca el micrófono.
struct IslandDotsView: View {
    var isVertical = false
    @State private var activeDot = 0
    @State private var timer: Timer?

    var body: some View {
        IslandStack(isVertical: isVertical, spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(.white.opacity(activeDot == index ? 0.95 : 0.3))
                    .frame(width: 4, height: 4)
                    .animation(.easeInOut(duration: 0.3), value: activeDot)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { _ in
                DispatchQueue.main.async { activeDot = (activeDot + 1) % 3 }
            }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }
}

struct IslandElapsedTimeView: View {
    let start: ContinuousClock.Instant

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let seconds = max(0, start.duration(to: .now).components.seconds)
            Text(String(format: "%lld:%02lld", seconds / 60, seconds % 60))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .fixedSize()
                .accessibilityLabel("Recording duration")
                .accessibilityValue("\(seconds / 60) minutes, \(seconds % 60) seconds")
        }
    }
}

private struct IslandFailureIcon: View {
    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(WisprPalette.red))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Aviso de error dentro de la isla: icono rojo y mensaje.
private struct IslandErrorView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(WisprPalette.red)
            Text(message)
                .font(WisprFonts.figtree(12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private struct IslandUpdateView: View {
    let onPress: () -> Void

    var body: some View {
        Button(action: onPress) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text("Hay una versión nueva")
                    .font(WisprFonts.figtree(12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Waveform (prueba de micrófono en Setup)

struct WaveformBar: View {
    let amplitude: CGFloat

    private let minHeight: CGFloat = 2
    private let maxHeight: CGFloat = 22

    var body: some View {
        Capsule()
            .fill(.white)
            .frame(width: 3, height: minHeight + (maxHeight - minHeight) * amplitude)
    }
}

struct WaveformView: View {
    let audioLevel: Float
    var showsActivityPulse = false

    private static let barCount = 9
    private static let multipliers: [CGFloat] = [0.35, 0.55, 0.75, 0.9, 1.0, 0.9, 0.75, 0.55, 0.35]
    private static let centerIndex = CGFloat((barCount - 1) / 2)

    var body: some View {
        Group {
            if showsActivityPulse {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                    waveformBars(pulseTime: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                waveformBars(pulseTime: nil)
            }
        }
        .frame(height: 24)
    }

    private func waveformBars(pulseTime: TimeInterval?) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<Self.barCount, id: \.self) { index in
                WaveformBar(amplitude: barAmplitude(for: index, pulseTime: pulseTime))
                    .animation(
                        .spring(
                            response: barResponse(for: index),
                            dampingFraction: 0.88
                        )
                        .delay(barDelay(for: index)),
                        value: audioLevel
                    )
            }
        }
    }

    private func barAmplitude(for index: Int, pulseTime: TimeInterval?) -> CGFloat {
        let level = CGFloat(max(audioLevel, 0))
        let baseAmplitude = min(level * Self.multipliers[index], 1.0)

        guard let pulseTime else { return baseAmplitude }

        let travelingWave = CGFloat(0.5 + 0.5 * sin((pulseTime * 6.2) - Double(index) * 0.78))
        let shimmer = CGFloat(0.5 + 0.5 * sin((pulseTime * 3.1) + Double(index) * 0.5))
        let pulse = travelingWave * 0.22 + shimmer * 0.06

        let saturationRelief = baseAmplitude * (0.74 + pulse)
        let quietPulse = (1.0 - baseAmplitude) * (0.04 + pulse * 0.28)
        return min(saturationRelief + quietPulse, 1.0)
    }

    private func barResponse(for index: Int) -> Double {
        let distance = abs(CGFloat(index) - Self.centerIndex)
        let normalizedDistance = distance / Self.centerIndex
        return 0.18 + Double(normalizedDistance) * 0.06
    }

    private func barDelay(for index: Int) -> Double {
        let distance = abs(CGFloat(index) - Self.centerIndex)
        return Double(distance) * 0.01
    }
}

