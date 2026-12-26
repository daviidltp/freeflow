import SwiftUI
import AVFoundation
import ServiceManagement

/// Páginas de Ajustes, de lo que más se toca a lo que menos.
enum SettingsPage: CaseIterable, Hashable {
    case dictation
    case sound
    case island
    case shortcuts
    case app
    case advanced

    var title: String {
        switch self {
        case .dictation: return "Dictado"
        case .sound: return "Sonido"
        case .island: return "Isla"
        case .shortcuts: return "Atajos"
        case .app: return "Aplicación"
        case .advanced: return "Avanzado"
        }
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 28) {
                PageHeader("Ajustes")
                PageTabBar(SettingsPage.allCases, selection: $appState.selectedSettingsPage, title: \.title)
            }
            .padding(.top, 36)
            .modifier(SettingsColumn())

            // Sin barra: la de siempre visible estrecharía las tarjetas respecto a las pestañas.
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    switch appState.selectedSettingsPage {
                    case .dictation: DictationSettingsPage()
                    case .sound: SoundSettingsPage()
                    case .island: IslandSettingsPage()
                    case .shortcuts: ShortcutSettingsPage()
                    case .app: AppSettingsPage()
                    case .advanced: AdvancedSettingsPage()
                    }
                }
                .padding(.vertical, 24)
                .modifier(SettingsColumn())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Mismo ancho y mismos márgenes para la cabecera y las filas.
private struct SettingsColumn: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 40)
    }
}

private struct SettingsSwitchRow: View {
    let title: String
    let icon: String
    let detail: String?
    @Binding var isOn: Bool

    init(_ title: String, icon: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, icon: icon, detail: detail) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// Aviso de error bajo una fila, alineado con su título.
private struct SettingsRowError: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(WisprFonts.figtree(12))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 34)
                .padding(.bottom, 12)
        }
    }
}

/// Nombre corto de un modelo, sin el proveedor delante.
private func modelLabel(_ id: String) -> String {
    let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "Whisper large-v3" }
    if trimmed.hasPrefix("whisper-") { return "Whisper " + trimmed.dropFirst("whisper-".count) }
    return String(trimmed.split(separator: "/").last ?? Substring(trimmed))
}

/// Opción de un menú, marcada si es la elegida.
private struct SettingsMenuItem: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    init(_ title: String, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Toggle(title, isOn: Binding(get: { isSelected }, set: { _ in action() }))
    }
}

// MARK: - Dictado

private struct DictationSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var parakeet = LocalParakeetEngine.shared
    @ObservedObject private var cohere = LocalCohereEngine.shared
    /// Opción de la nube que espera su clave.
    @State private var pendingVoice: DictationModels.CloudVoice?
    @State private var pendingKey = ""
    @State private var isCheckingKey = false
    @State private var keyError: String?

    var body: some View {
        SettingsGroup {
            SettingsRow("Modelo de voz", icon: isVoiceLocal ? "laptopcomputer" : "cloud", detail: voiceDetail) {
                SettingsMenu(voiceValue) {
                    Section("En tu Mac") {
                        SettingsMenuItem(
                            LocalCohereEngine.isModelAvailable ? "Cohere Transcribe 2" : "Cohere Transcribe 2 (falta descargarlo)",
                            isSelected: appState.transcriptionEngine == .cohere
                        ) { select(.cohere) }
                            .disabled(!LocalCohereEngine.isModelAvailable)
                        if appState.transcriptionEngine == .parakeet {
                            SettingsMenuItem("Parakeet v3", isSelected: true) {}
                        }
                    }
                    Section("En la nube") {
                        ForEach(DictationModels.cloudVoices) { voice in
                            SettingsMenuItem(voice.label, isSelected: appState.cloudVoice == voice) { select(voice) }
                        }
                        if appState.transcriptionEngine == .cloud, appState.cloudVoice == nil {
                            SettingsMenuItem(voiceValue, isSelected: true) {}
                        }
                    }
                }
            }
            if let voice = voiceNeedingKey {
                SettingsRowDivider()
                SettingsRow("Clave de \(voice.provider.name)", icon: "key", detail: "Se crea en \(voice.provider.keysPage).") {
                    SecureField("Clave de \(voice.provider.name)", text: $pendingKey, prompt: Text(""))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .onSubmit { activate(voice) }
                    if pendingVoice != nil {
                        Button("Cancelar") { select(nil) }
                    }
                    Button(isCheckingKey ? "Comprobando…" : "Usar") { activate(voice) }
                        .disabled(pendingKey.isEmpty || isCheckingKey)
                }
                SettingsRowError(message: keyError)
            }
            SettingsRowDivider()
            SettingsRow("Modelo de limpieza", icon: "wand.and.stars", detail: cleanupDetail) {
                SettingsMenu(appState.activeCleanupModel.map(modelLabel) ?? "Sin IA") {
                    SettingsMenuItem("Sin IA", isSelected: appState.activeCleanupModel == nil) { appState.selectCleanup(nil) }
                    if !appState.cleanupModels.isEmpty {
                        Section(DictationModels.providerName(for: appState.apiBaseURL)) {
                            ForEach(appState.cleanupModels, id: \.self) { model in
                                SettingsMenuItem(modelLabel(model), isSelected: appState.activeCleanupModel == model) {
                                    appState.selectCleanup(model)
                                }
                            }
                        }
                    }
                }
            }
        }

        SettingsGroup {
            SettingsRow("Idioma", icon: "globe") {
                SettingsMenu(Self.spokenLanguageLabel(appState.transcriptionLanguage)) {
                    ForEach(AppState.transcriptionLanguageOptions, id: \.code) { option in
                        SettingsMenuItem(
                            Self.spokenLanguageLabel(option.code),
                            isSelected: appState.transcriptionLanguage == option.code
                        ) { appState.transcriptionLanguage = option.code }
                    }
                }
            }
            SettingsRowDivider()
            SettingsRow("Traducir a", icon: "character.bubble", detail: translationDetail) {
                SettingsMenu(translationLabel) {
                    SettingsMenuItem("No traducir", isSelected: !isTranslating) { appState.outputLanguage = "" }
                    ForEach(Self.translationLanguages, id: \.name) { language in
                        SettingsMenuItem(language.label, isSelected: appState.outputLanguage == language.name) {
                            appState.outputLanguage = language.name
                        }
                    }
                }
            }
        }

        SettingsGroup("Al terminar") {
            SettingsSwitchRow(
                "Pegar donde empezaste",
                icon: "text.cursor",
                detail: "Aunque cambies de app mientras hablas.",
                isOn: $appState.originalFieldInsertionEnabled
            )
            SettingsRowDivider()
            SettingsSwitchRow(
                "Recuperar el portapapeles",
                icon: "doc.on.clipboard",
                detail: "Después de pegar, vuelve lo que tenías copiado.",
                isOn: $appState.preserveClipboard
            )
            SettingsRowDivider()
            SettingsSwitchRow(
                "Decir «press enter» para enviar",
                icon: "return",
                isOn: $appState.isPressEnterVoiceCommandEnabled
            )
        }
    }

    // MARK: Modelo de voz

    private var isVoiceLocal: Bool { appState.transcriptionEngine != .cloud }

    private var configuration: ValidatedAPIConfiguration { appState.committedAPIConfiguration }

    private var voiceValue: String {
        switch appState.transcriptionEngine {
        case .cohere: return "Cohere Transcribe 2"
        case .parakeet: return "Parakeet v3"
        case .cloud: return appState.cloudVoice?.label ?? modelLabel(appState.transcriptionModel)
        }
    }

    private var voiceDetail: String {
        let cloud = DictationModels.providerName(for: DictationModels.voiceURL(configuration))
        switch appState.transcriptionEngine {
        case .cloud:
            return "Tu voz se envía a \(cloud)."
        case .cohere:
            guard LocalCohereEngine.isModelAvailable else { return "Falta descargar el modelo en tu Mac." }
            if case let .failed(message) = cohere.status { return "No se pudo cargar: \(message)" }
            if cohere.status == .loading { return "Tu voz se queda en el Mac. Cargando el modelo…" }
            return "Tu voz se queda en el Mac."
                + (DictationModels.voiceKey(configuration).isEmpty ? "" : " Si el modelo falla, va a \(cloud).")
        case .parakeet:
            if case let .failed(message) = parakeet.status { return "No se pudo cargar: \(message)" }
            return parakeet.status == .loading
                ? "Tu voz se queda en el Mac. Cargando el modelo…"
                : "Tu voz se queda en el Mac."
        }
    }

    /// La que se acaba de elegir o, si se quedó sin clave, la que ya estaba en uso.
    private var voiceNeedingKey: DictationModels.CloudVoice? {
        if let pendingVoice { return pendingVoice }
        return DictationModels.voiceKey(configuration).isEmpty ? appState.cloudVoice : nil
    }

    private func select(_ engine: TranscriptionEngine) {
        select(nil)
        appState.selectVoice(engine)
    }

    private func select(_ voice: DictationModels.CloudVoice?) {
        pendingKey = ""
        keyError = nil
        pendingVoice = nil
        if let voice, !appState.selectVoice(voice) { pendingVoice = voice }
    }

    private func activate(_ voice: DictationModels.CloudVoice) {
        guard !pendingKey.isEmpty, !isCheckingKey else { return }
        isCheckingKey = true
        keyError = nil
        Task { @MainActor in
            let valid = await appState.selectVoice(voice, key: pendingKey)
            isCheckingKey = false
            if valid {
                pendingVoice = nil
                pendingKey = ""
            } else {
                keyError = "\(voice.provider.name) no ha aceptado la clave."
            }
        }
    }

    // MARK: Modelo de limpieza

    private var cleanupDetail: String {
        if configuration.apiKey.isEmpty { return "Para usar IA falta la clave, en Avanzado." }
        if appState.cleanupModels.isEmpty { return "Con Cohere solo se puede usar Groq. Ponlo en Avanzado." }
        if appState.activeCleanupModel != nil {
            return "El texto se envía a \(DictationModels.providerName(for: configuration.baseURL))."
        }
        return appState.transcriptionEngine == .cohere ? "Las muletillas se quitan en tu Mac." : "Se pega lo que se ha oído."
    }

    // MARK: Idiomas

    private var isTranslating: Bool {
        !appState.outputLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var translationDetail: String? {
        guard isTranslating else { return nil }
        if configuration.apiKey.isEmpty { return "Falta la clave, en Avanzado." }
        return "El texto se envía a \(DictationModels.providerName(for: configuration.baseURL))."
    }

    private var translationLabel: String {
        guard isTranslating else { return "No traducir" }
        return Self.translationLanguages.first { $0.name == appState.outputLanguage }?.label ?? appState.outputLanguage
    }

    /// El nombre en inglés es el que se guarda y se manda al modelo.
    private static let translationLanguages: [(name: String, label: String)] = [
        ("English", "Inglés"),
        ("Spanish", "Español"),
        ("French", "Francés"),
        ("German", "Alemán"),
        ("Portuguese", "Portugués"),
        ("Chinese (Simplified)", "Chino simplificado"),
        ("Chinese (Traditional)", "Chino tradicional"),
        ("Japanese", "Japonés"),
        ("Korean", "Coreano"),
    ]

    private static func spokenLanguageLabel(_ code: String) -> String {
        guard !code.isEmpty else { return "Detectar" }
        let name = Locale(identifier: "es").localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

// MARK: - Sonido

private struct SoundSettingsPage: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        SettingsGroup {
            SettingsRow("Micrófono", icon: "mic") {
                SettingsMenu(microphoneValue) {
                    option("Automático", id: MicrophoneSelectionCore.automaticID)
                    option("El del sistema", id: MicrophoneSelectionCore.systemDefaultID)
                    ForEach(appState.availableMicrophones) { device in
                        option(device.name, id: device.uid)
                    }
                }
            }
            SettingsRowDivider()
            SettingsSwitchRow(
                "Silenciar el Mac al dictar",
                icon: "speaker.slash",
                isOn: $appState.dictationAudioInterruptionEnabled
            )
            SettingsRowDivider()
            SettingsRow("Sonidos de aviso", icon: "bell") {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.slash.fill")
                    Slider(value: alertVolume, in: 0...1) { isEditing in
                        if !isEditing { appState.playAlertSound(named: "Tink") }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Volumen de los sonidos de aviso")
                    .frame(width: 180)
                    Image(systemName: "speaker.wave.3.fill")
                }
                .font(.system(size: 12))
                .foregroundStyle(WisprPalette.mutedForeground)
            }
        }
        .onAppear { appState.refreshAvailableMicrophones() }
    }

    /// Un solo mando para encenderlos y para el volumen: a cero, apagados.
    private var alertVolume: Binding<Double> {
        Binding(
            get: { appState.alertSoundsEnabled ? Double(appState.soundVolume) : 0 },
            set: { value in
                let volume = Float((value * 10).rounded() / 10)
                if volume > 0, appState.soundVolume != volume { appState.soundVolume = volume }
                if appState.alertSoundsEnabled != (volume > 0) { appState.alertSoundsEnabled = volume > 0 }
            }
        )
    }

    private func option(_ name: String, id: String) -> some View {
        SettingsMenuItem(name, isSelected: microphoneValue == name) { appState.selectedMicrophoneID = id }
    }

    private var microphoneValue: String {
        let id = appState.selectedMicrophoneID
        if MicrophoneSelectionCore.isAutomatic(id) { return "Automático" }
        return appState.availableMicrophones.first { $0.uid == id }?.name ?? "El del sistema"
    }
}

// MARK: - Isla

private struct IslandSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @AppStorage(IdleIslandPreference.storageKey) private var showIdleIsland = true
    @AppStorage(RecordingTimerPreference.storageKey) private var showRecordingTimer = RecordingTimerPreference.defaultEnabled
    @AppStorage(IslandThemePreference.storageKey) private var theme = IslandThemePreference.system
    @AppStorage(IslandAnchor.storageKey) private var anchor = IslandAnchor.bottom
    @AppStorage(IslandChipStyle.storageKey) private var style = IslandChipStyle.classic

    var body: some View {
        SettingsGroup {
            SettingsRow("Aspecto", icon: "waveform.path") {
                SettingsMenu(style == .dots ? Self.label(for: theme) : "Clásico") {
                    SettingsMenuItem("Clásico", isSelected: style == .classic) { style = .classic }
                    ForEach(IslandThemePreference.allCases) { option in
                        SettingsMenuItem(Self.label(for: option), isSelected: style == .dots && theme == option) {
                            theme = option
                            style = .dots
                        }
                    }
                }
            }
            SettingsRowDivider()
            SettingsRow("Posición", icon: "rectangle.center.inset.filled") {
                SettingsMenu(Self.label(for: anchor)) {
                    ForEach([IslandAnchor.top, .bottom, .left, .right], id: \.self) { option in
                        SettingsMenuItem(Self.label(for: option), isSelected: anchor == option) {
                            anchor = option
                            appState.overlayManager.applyAnchorChange()
                        }
                    }
                }
            }
            SettingsRowDivider()
            SettingsSwitchRow("Cronómetro", icon: "timer", isOn: $showRecordingTimer)
            SettingsRowDivider()
            SettingsSwitchRow(
                "Barrita en reposo",
                icon: "capsule",
                detail: "Al pasar el ratón se convierte en un botón para dictar.",
                isOn: $showIdleIsland
            )
            .onChange(of: showIdleIsland) { _ in appState.overlayManager.refreshIdleIsland() }
        }
    }

    /// El tema solo cambia los puntos, así que va dentro del aspecto.
    private static func label(for theme: IslandThemePreference) -> String {
        switch theme {
        case .system: return "Puntos"
        case .light: return "Puntos claros"
        case .dark: return "Puntos oscuros"
        }
    }

    private static func label(for anchor: IslandAnchor) -> String {
        switch anchor {
        case .top: return "Arriba"
        case .bottom: return "Abajo"
        case .left: return "Izquierda"
        case .right: return "Derecha"
        }
    }
}

// MARK: - Atajos

private struct ShortcutSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var capture = ShortcutCapture()
    @State private var capturingRole: ShortcutRole?
    @State private var errors: [ShortcutRole: String] = [:]

    var body: some View {
        SettingsGroup {
            row("Mantener para dictar", icon: "hand.tap", role: .hold, selection: appState.holdShortcut)
            SettingsRowDivider()
            row("Pulsar para empezar y parar", icon: "record.circle", role: .toggle, selection: appState.toggleShortcut)
            SettingsRowDivider()
            row("Pegar otra vez", icon: "arrow.uturn.down", detail: "El último dictado.", role: .copyAgain, selection: appState.copyAgainShortcut)
            if appState.usesFnShortcut {
                SettingsRowDivider()
                SettingsRow(
                    "Si Fn abre los emojis",
                    icon: "info.circle",
                    detail: "En Ajustes del Sistema, Teclado, elige que la tecla Fn no haga nada."
                ) { EmptyView() }
            }
        }
        .onDisappear(perform: stopCapture)

        SettingsGroup {
            SettingsRow("Modo edición", icon: "pencil", detail: "Selecciona un texto y di qué quieres cambiar.") {
                SettingsMenu(editModeLabel) {
                    SettingsMenuItem("Desactivado", isSelected: !appState.isCommandModeEnabled) {
                        _ = appState.setCommandModeEnabled(false)
                    }
                    SettingsMenuItem("Con tu atajo", isSelected: editModeLabel == "Con tu atajo") { enableEditMode(.automatic) }
                    Section("Con tu atajo y otra tecla") {
                        ForEach(CommandModeManualModifier.allCases) { modifier in
                            SettingsMenuItem(
                                Self.spanish(modifier.title),
                                isSelected: appState.isCommandModeEnabled && appState.commandModeStyle == .manual
                                    && appState.commandModeManualModifier == modifier
                            ) {
                                _ = appState.setCommandModeManualModifier(modifier)
                                enableEditMode(.manual)
                            }
                        }
                    }
                }
            }
            SettingsRowError(message: appState.commandModeManualModifierValidationMessage)
        }
    }

    // MARK: Filas

    @ViewBuilder
    private func row(
        _ title: String,
        icon: String,
        detail: String? = nil,
        role: ShortcutRole,
        selection: ShortcutBinding
    ) -> some View {
        SettingsRow(title, icon: icon, detail: detail) {
            if capturingRole == role {
                HStack(spacing: 10) {
                    Text(capture.binding.map { Self.spanish($0.displayName) } ?? "Pulsa el atajo…")
                        .font(WisprFonts.figtree(14, weight: .semibold))
                        .foregroundStyle(capture.binding == nil ? WisprPalette.mutedForeground : WisprPalette.foreground)
                    Button("Cancelar", action: stopCapture)
                    Button("Guardar", action: capture.finish)
                        .disabled(capture.binding == nil)
                }
            } else {
                SettingsMenu(Self.spanish(selection.displayName)) {
                    SettingsMenuItem("Desactivado", isSelected: selection.isDisabled) { select(.disabled, for: role) }
                    ForEach(ShortcutPreset.allCases) { preset in
                        SettingsMenuItem(Self.spanish(preset.title), isSelected: selection == preset.binding) {
                            select(preset.binding, for: role)
                        }
                    }
                    if let saved = appState.savedCustomShortcut(for: role) {
                        SettingsMenuItem(Self.spanish(saved.displayName), isSelected: selection == saved) {
                            select(saved, for: role)
                        }
                    }
                    Divider()
                    Button("Grabar otro…") { startCapture(for: role) }
                }
            }
        }
        SettingsRowError(message: errors[role])
    }

    private func select(_ binding: ShortcutBinding, for role: ShortcutRole) {
        errors[role] = appState.setShortcut(binding, for: role)
    }

    private func startCapture(for role: ShortcutRole) {
        errors[role] = nil
        capturingRole = role
        appState.suspendHotkeyMonitoringForShortcutCapture()
        capture.start { binding in
            if let binding { select(binding, for: role) }
            stopCapture()
        }
    }

    private func stopCapture() {
        capture.stop()
        guard capturingRole != nil else { return }
        capturingRole = nil
        appState.resumeHotkeyMonitoringAfterShortcutCapture()
    }

    // MARK: Modo edición

    private func enableEditMode(_ style: CommandModeStyle) {
        _ = appState.setCommandModeStyle(style)
        _ = appState.setCommandModeEnabled(true)
    }

    private var editModeLabel: String {
        guard appState.isCommandModeEnabled else { return "Desactivado" }
        switch appState.commandModeStyle {
        case .automatic: return "Con tu atajo"
        case .manual: return "Con tu atajo + \(Self.spanish(appState.commandModeManualModifier.title))"
        }
    }

    /// Los nombres de tecla se guardan en inglés; aquí solo se traducen para verlos.
    private static func spanish(_ name: String) -> String {
        [
            ("Disabled", "Desactivado"),
            ("Right Cmd", "Cmd derecha"),
            ("Right Ctrl", "Ctrl derecha"),
            ("Right Option", "Opción derecha"),
            ("Right Shift", "Mayús derecha"),
            ("Option", "Opción"),
            ("Shift", "Mayús"),
            ("Space", "Espacio"),
        ].reduce(name) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

// MARK: - Aplicación

private struct AppSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("show_menu_bar_icon") private var showMenuBarIcon = true
    @AppStorage(DockIconPreference.storageKey) private var hideDockIconWhenClosed = DockIconPreference.defaultHidden
    @ObservedObject private var updateManager = UpdateManager.shared
    @State private var hasMicrophone = true

    var body: some View {
        // Solo salen los permisos que faltan; con todo concedido, el grupo no existe.
        Group {
            if !missingPermissions.isEmpty {
                SettingsGroup("Permisos que faltan") {
                    ForEach(Array(missingPermissions.enumerated()), id: \.element.title) { index, permission in
                        if index > 0 { SettingsRowDivider() }
                        SettingsRow(permission.title, icon: permission.icon, detail: permission.detail) {
                            Button("Dar acceso", action: permission.request)
                        }
                    }
                }
            }
        }
        .onAppear {
            hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            appState.refreshLaunchAtLoginStatus()
        }

        SettingsGroup {
            SettingsSwitchRow("Abrir al iniciar sesión", icon: "power", isOn: $appState.launchAtLogin)
            if SMAppService.mainApp.status == .requiresApproval {
                SettingsRowDivider()
                SettingsRow("Falta aprobarlo en Ajustes del Sistema", icon: "exclamationmark.triangle") {
                    Button("Abrir ajustes") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                    }
                }
            }
            SettingsRowDivider()
            SettingsSwitchRow("Icono en la barra de menús", icon: "menubar.rectangle", isOn: $showMenuBarIcon)
            SettingsRowDivider()
            SettingsSwitchRow("Ocultar del Dock al cerrar la ventana", icon: "dock.rectangle", isOn: $hideDockIconWhenClosed)
        }

        SettingsGroup {
            SettingsSwitchRow(
                "Buscar actualizaciones automáticamente",
                icon: "arrow.triangle.2.circlepath",
                isOn: Binding(
                    get: { updateManager.autoCheckEnabled },
                    set: { updateManager.autoCheckEnabled = $0 }
                )
            )
            SettingsRowDivider()
            SettingsRow("Versión \(version)", icon: "info.circle") {
                Button(updateManager.isChecking ? "Buscando…" : "Buscar ahora") {
                    Task { await updateManager.checkForUpdates(userInitiated: true) }
                }
                .disabled(updateManager.isChecking || updateManager.updateStatus != .idle)
            }
            if updateManager.updateAvailable {
                SettingsRowDivider()
                updateRow
            }
        }
    }

    // MARK: Permisos

    private struct Permission {
        let title: String
        let icon: String
        var detail: String?
        let request: () -> Void
    }

    private var missingPermissions: [Permission] {
        var missing: [Permission] = []
        if !hasMicrophone {
            missing.append(Permission(title: "Micrófono", icon: "mic") {
                appState.requestMicrophoneAccess { hasMicrophone = $0 }
            })
        }
        if !appState.hasAccessibility {
            missing.append(Permission(title: "Accesibilidad", icon: "hand.raised", detail: "Para pegar el texto.") {
                appState.openAccessibilitySettings()
            })
        }
        // El dictado normal no captura la pantalla.
        if !appState.hasScreenRecordingPermission,
           appState.isCommandModeEnabled || ScreenAnalysisPreference.load(from: .standard) {
            missing.append(Permission(title: "Grabación de pantalla", icon: "camera.viewfinder", detail: "Para el modo edición.") {
                appState.requestScreenCapturePermission()
            })
        }
        return missing
    }

    // MARK: Actualizaciones

    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let number = info["CFBundleShortVersionString"] as? String ?? "desconocida"
        guard let build = info["FreeFlowBuildTag"] as? String ?? info["CFBundleVersion"] as? String, build != number else {
            return number
        }
        return "\(number) (\(build))"
    }

    @ViewBuilder
    private var updateRow: some View {
        switch updateManager.updateStatus {
        case .downloading:
            SettingsRow("Descargando la actualización", icon: "arrow.down.circle") {
                ProgressView(value: updateManager.downloadProgress ?? 0)
                    .frame(width: 120)
                Button("Cancelar") { updateManager.cancelDownload() }
            }
        case .installing:
            SettingsRow("Instalando la actualización", icon: "arrow.down.circle") {
                ProgressView().controlSize(.small)
            }
        case .readyToRelaunch:
            SettingsRow("Reiniciando", icon: "arrow.down.circle") {
                ProgressView().controlSize(.small)
            }
        case .error(let message):
            SettingsRow("No se ha podido actualizar", icon: "exclamationmark.triangle", detail: message) {
                Button("Reintentar") {
                    updateManager.updateStatus = .idle
                    install()
                }
            }
        case .idle:
            SettingsRow(
                updateManager.latestReleaseVersion.isEmpty
                    ? "Hay una versión nueva"
                    : "Versión \(updateManager.latestReleaseVersion) disponible",
                icon: "arrow.down.circle"
            ) {
                Button("Novedades") { updateManager.showReleaseNotes() }
                Button("Actualizar", action: install)
            }
        }
    }

    private func install() {
        if let release = updateManager.latestRelease {
            updateManager.downloadAndInstall(release: release)
        }
    }
}

// MARK: - Avanzado

/// Proveedores y claves. Los modelos se eligen en Dictado, salvo los de un servidor propio.
private struct AdvancedSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @State private var draft = APIConfigurationDraft()
    @State private var textModel = ""
    @State private var voiceModel = ""
    @State private var usesOtherText = false
    @State private var usesOtherVoice = false
    @State private var isSaving = false
    @State private var error: String?
    @State private var saved: ValidatedAPIConfiguration?

    var body: some View {
        SettingsGroup("Limpieza") {
            SettingsRow("Proveedor", icon: "server.rack") {
                SettingsMenu(textProvider.rawValue) {
                    ForEach([Provider.groq, .cloudflare, .cerebras, .other], id: \.self) { provider in
                        SettingsMenuItem(provider.rawValue, isSelected: textProvider == provider) { useForText(provider) }
                    }
                }
            }
            if textProvider == .cloudflare {
                SettingsRowDivider()
                field("ID de cuenta", icon: "person.crop.circle", text: Binding(
                    get: { DictationModels.cloudflareAccount(in: draft.baseURL) ?? "" },
                    set: { draft.baseURL = DictationModels.cloudflareURL(account: $0) }
                ))
            }
            if textProvider == .other {
                SettingsRowDivider()
                field("URL", icon: "link", text: $draft.baseURL)
                SettingsRowDivider()
                field("Modelo", icon: "wand.and.stars", text: $textModel)
            }
            SettingsRowDivider()
            keyField(text: $draft.apiKey)
        }
        .disabled(isSaving)
        .onAppear(perform: load)
        .onDisappear { draft.dismiss() }
        .onChange(of: appState.committedAPIConfiguration) { draft.reconcile($0) }
        .onChange(of: draft.configuration) { _ in error = nil }

        SettingsGroup("Voz en la nube") {
            SettingsRow(
                "Proveedor",
                icon: "server.rack",
                detail: appState.transcriptionEngine == .cohere ? "Solo si falla el modelo de tu Mac." : nil
            ) {
                SettingsMenu(voiceProvider.rawValue) {
                    ForEach([Provider.groq, .deepgram, .other], id: \.self) { provider in
                        SettingsMenuItem(provider.rawValue, isSelected: voiceProvider == provider) { useForVoice(provider) }
                    }
                    if textProvider == .other {
                        SettingsMenuItem(Provider.same.rawValue, isSelected: voiceProvider == .same) { useForVoice(.same) }
                    }
                }
            }
            if voiceProvider == .other {
                SettingsRowDivider()
                field("URL", icon: "link", text: $draft.transcriptionAPIURL)
            }
            if voiceProvider == .other || voiceProvider == .same {
                SettingsRowDivider()
                field("Modelo", icon: "waveform", text: $voiceModel)
            }
            // Sin dirección propia, la voz usa la clave de la limpieza.
            if voiceProvider == .other || !draft.transcriptionAPIURL.isEmpty {
                SettingsRowDivider()
                keyField(text: $draft.transcriptionAPIKey)
            }
        }
        .disabled(isSaving)

        HStack(spacing: 12) {
            Spacer()
            if let error {
                Text(error).foregroundStyle(.red)
            } else if !hasChanges, draft.showsSavedSuccess(saved, committed: appState.committedAPIConfiguration) {
                Text("Guardado").foregroundStyle(WisprPalette.mutedForeground)
            }
            Button(isSaving ? "Comprobando…" : "Guardar", action: save)
                .buttonStyle(WisprPrimaryButtonStyle())
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.4)
        }
        .font(WisprFonts.figtree(13))
    }

    // MARK: Filas

    private func field(_ title: String, icon: String, text: Binding<String>) -> some View {
        SettingsRow(title, icon: icon) {
            TextField(title, text: text, prompt: Text(""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
        }
    }

    private func keyField(text: Binding<String>) -> some View {
        SettingsRow("Clave", icon: "key") {
            SecureField("Clave", text: text, prompt: Text(""))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
        }
    }

    // MARK: Proveedores

    private enum Provider: String {
        case groq = "Groq"
        case cloudflare = "Cloudflare"
        case cerebras = "Cerebras"
        case deepgram = "Deepgram"
        case same = "El mismo"
        case other = "Otro"
    }

    private var textProvider: Provider {
        if usesOtherText { return .other }
        if draft.baseURL == DictationModels.groqURL { return .groq }
        if DictationModels.cloudflareAccount(in: draft.baseURL) != nil { return .cloudflare }
        return draft.baseURL == DictationModels.cerebrasURL ? .cerebras : .other
    }

    private var voiceProvider: Provider {
        if usesOtherVoice { return .other }
        switch DictationModels.voiceProvider(draft.configuration) {
        case .deepgram: return .deepgram
        case .groq: return .groq
        case nil: return draft.transcriptionAPIURL.isEmpty ? .same : .other
        }
    }

    private func useForText(_ provider: Provider) {
        guard provider != textProvider else { return }
        let committed = appState.committedAPIConfiguration
        // La voz por Groq iba con la clave de la limpieza: se queda con ella al cambiar de proveedor.
        if draft.transcriptionAPIURL.isEmpty, DictationModels.isGroq(draft.baseURL) {
            draft.transcriptionAPIURL = DictationModels.groqURL
            draft.transcriptionAPIKey = draft.apiKey
        }
        usesOtherText = provider == .other
        switch provider {
        case .groq: draft.baseURL = DictationModels.groqURL
        case .cloudflare: draft.baseURL = DictationModels.cloudflareURL(account: "")
        case .cerebras: draft.baseURL = DictationModels.cerebrasURL
        default: draft.baseURL = ""
        }
        // La clave de un proveedor nunca se envía a otro.
        draft.apiKey = ""
        if DictationModels.host(of: committed.baseURL) == DictationModels.host(of: draft.baseURL) {
            draft.baseURL = committed.baseURL
            draft.apiKey = committed.apiKey
        }
    }

    private func useForVoice(_ provider: Provider) {
        guard provider != voiceProvider else { return }
        let committed = appState.committedAPIConfiguration
        usesOtherVoice = provider == .other
        switch provider {
        case .deepgram: draft.transcriptionAPIURL = DictationModels.deepgramURL
        case .groq: draft.transcriptionAPIURL = DictationModels.isGroq(draft.baseURL) ? "" : DictationModels.groqURL
        default: draft.transcriptionAPIURL = ""
        }
        draft.transcriptionAPIKey = ""
        if !draft.transcriptionAPIURL.isEmpty,
           DictationModels.host(of: committed.transcriptionAPIURL) == DictationModels.host(of: draft.transcriptionAPIURL) {
            draft.transcriptionAPIURL = committed.transcriptionAPIURL
            draft.transcriptionAPIKey = committed.transcriptionAPIKey
        }
    }

    // MARK: Guardar

    private var ownTextModel: String? { textProvider == .other ? textModel : nil }

    private var ownVoiceModel: String? {
        voiceProvider == .other || voiceProvider == .same ? voiceModel : nil
    }

    private var hasChanges: Bool {
        draft.configuration != appState.committedAPIConfiguration
            || (ownTextModel ?? appState.postProcessingModel) != appState.postProcessingModel
            || (ownVoiceModel ?? appState.transcriptionModel) != appState.transcriptionModel
    }

    private var canSave: Bool {
        hasChanges && !isSaving && !draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func load() {
        draft.present(appState.committedAPIConfiguration)
        textModel = appState.postProcessingModel
        voiceModel = appState.transcriptionModel
    }

    private func save() {
        let previous = appState.committedAPIConfiguration
        let newTextModel = ownTextModel
        let newVoiceModel = ownVoiceModel
        guard draft.configuration != previous else {
            appState.adoptModels(text: newTextModel, voice: newVoiceModel, movedFrom: previous)
            saved = previous
            return
        }
        let submission = draft.submission
        isSaving = true
        error = nil
        saved = nil

        Task { @MainActor in
            let valid = await APIConfigurationSaveFlow.validateAndApply(
                apiKey: submission.configuration.apiKey,
                baseURL: submission.configuration.baseURL,
                transcriptionAPIURL: submission.configuration.transcriptionAPIURL,
                transcriptionAPIKey: submission.configuration.transcriptionAPIKey
            ) { configuration in
                draft.accept(configuration, for: submission)
                appState.updateAPIConfiguration(
                    apiKey: configuration.apiKey,
                    baseURL: configuration.baseURL,
                    transcriptionAPIURL: configuration.transcriptionAPIURL,
                    transcriptionAPIKey: configuration.transcriptionAPIKey
                )
                appState.adoptModels(text: newTextModel, voice: newVoiceModel, movedFrom: previous)
                saved = configuration
            }
            isSaving = false
            if !valid { error = "No se ha podido validar. Revisa la clave y el proveedor." }
        }
    }
}
