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
    let recommended: Bool?
    @Binding var isOn: Bool

    init(_ title: String, icon: String, detail: String? = nil, recommended: Bool? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self.recommended = recommended
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, icon: icon, detail: detail) {
            if let recommended { RecommendedSwitchTag(isOn: isOn, recommended: recommended) }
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

// MARK: - Dictado

private struct DictationSettingsPage: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var parakeet = LocalParakeetEngine.shared
    @ObservedObject private var cohere = LocalCohereEngine.shared
    @ObservedObject private var usage = GroqUsageStore.shared
    /// Opción de la nube que espera su clave.
    @State private var pendingVoice: DictationModels.CloudVoice?
    /// Se ha elegido Cohere sin tener su modelo.
    @State private var wantsCohere = false
    @State private var pendingKey = ""
    @State private var isCheckingKey = false
    @State private var keyError: String?

    var body: some View {
        SettingsGroup {
            SettingsRow("Modelo de voz", icon: isVoiceLocal ? "laptopcomputer" : "cloud", detail: voiceDetail) {
                Dropdown("Modelo de voz", value: voiceValue, sections: [
                    DropdownSection(title: "En tu Mac", options: localVoices),
                    DropdownSection(title: "En la nube", options: cloudVoices),
                ])
            }
            if showsMissingModel {
                SettingsRowDivider()
                SettingsRow(
                    "Falta el modelo de Cohere",
                    icon: "arrow.down.circle",
                    detail: "En huggingface.co/handy-computer está \(LocalCohereEngine.defaultModelFileName) (1,4 GB). "
                        + "Guárdalo en la carpeta de modelos y vuelve a elegirlo."
                ) {
                    if appState.transcriptionEngine != .cohere {
                        Button("Cancelar") { wantsCohere = false }
                    }
                    Button("Abrir carpeta", action: LocalCohereEngine.openModelsFolder)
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
            // Lo que queda en Groq va subiendo solo.
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                SettingsRow("Modelo de limpieza", icon: "wand.and.stars", detail: cleanupDetail) {
                    Dropdown(
                        "Modelo de limpieza",
                        value: appState.activeCleanupModel.map(modelLabel) ?? "Sin IA",
                        sections: cleanupSections
                    )
                }
            }
        }

        SettingsGroup {
            SettingsRow("Idioma", icon: "globe") {
                Dropdown(
                    "Idioma",
                    value: Self.spokenLanguageLabel(appState.transcriptionLanguage),
                    options: AppState.transcriptionLanguageOptions.map { option in
                        DropdownOption(
                            title: Self.spokenLanguageLabel(option.code),
                            isSelected: appState.transcriptionLanguage == option.code,
                            isRecommended: option.code == RecommendedSettings.language
                        ) { appState.transcriptionLanguage = option.code }
                    }
                )
            }
            SettingsRowDivider()
            SettingsRow("Traducir a", icon: "character.bubble", detail: translationDetail) {
                Dropdown(
                    "Traducir a",
                    value: translationLabel,
                    options: ([("", "No traducir")] + Self.translationLanguages).map { language in
                        DropdownOption(
                            title: language.label,
                            isSelected: language.name.isEmpty ? !isTranslating : appState.outputLanguage == language.name,
                            isRecommended: language.name == RecommendedSettings.outputLanguage
                        ) { appState.outputLanguage = language.name }
                    }
                )
            }
        }

        SettingsGroup("Al terminar") {
            SettingsSwitchRow(
                "Pegar donde empezaste",
                icon: "text.cursor",
                detail: "Aunque cambies de app mientras hablas.",
                recommended: RecommendedSettings.pastesWhereYouStarted,
                isOn: $appState.originalFieldInsertionEnabled
            )
            SettingsRowDivider()
            SettingsSwitchRow(
                "Recuperar el portapapeles",
                icon: "doc.on.clipboard",
                detail: "Después de pegar, vuelve lo que tenías copiado.",
                recommended: RecommendedSettings.preservesClipboard,
                isOn: $appState.preserveClipboard
            )
        }
    }

    // MARK: Modelo de voz

    private var isVoiceLocal: Bool {
        appState.transcriptionEngine != .cloud
            && (appState.transcriptionEngine != .cohere || LocalCohereEngine.isModelAvailable)
    }

    private var configuration: ValidatedAPIConfiguration { appState.committedAPIConfiguration }

    private var localVoices: [DropdownOption] {
        let hasCohere = LocalCohereEngine.isModelAvailable
        let cohere = DropdownOption(
            title: "Cohere Transcribe 2",
            detail: hasCohere ? nil : "Falta el modelo en este Mac.",
            isSelected: appState.transcriptionEngine == .cohere,
            isRecommended: RecommendedSettings.engine == .cohere
        ) {
            select(nil)
            if hasCohere { appState.selectVoice(.cohere) } else { wantsCohere = true }
        }
        // Parakeet ya no se ofrece; solo se ve si es el que está puesto.
        guard appState.transcriptionEngine == .parakeet else { return [cohere] }
        return [cohere, DropdownOption(title: "Parakeet v3", isSelected: true) {}]
    }

    private var cloudVoices: [DropdownOption] {
        let voices = DictationModels.cloudVoices.map { voice in
            DropdownOption(title: voice.label, isSelected: appState.cloudVoice == voice) { select(voice) }
        }
        guard appState.transcriptionEngine == .cloud, appState.cloudVoice == nil else { return voices }
        return voices + [DropdownOption(title: voiceValue, isSelected: true) {}]
    }

    private var showsMissingModel: Bool {
        (wantsCohere || appState.transcriptionEngine == .cohere) && !LocalCohereEngine.isModelAvailable
    }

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
            guard LocalCohereEngine.isModelAvailable else {
                return DictationModels.voiceKey(configuration).isEmpty
                    ? "Sin el modelo no se puede dictar."
                    : "Mientras falte el modelo, tu voz se envía a \(cloud)."
            }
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

    private func select(_ voice: DictationModels.CloudVoice?) {
        pendingKey = ""
        keyError = nil
        pendingVoice = nil
        wantsCohere = false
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

    private var cleanupSections: [DropdownSection] {
        let none = DropdownSection(options: [
            DropdownOption(title: "Sin IA", isSelected: appState.activeCleanupModel == nil) { appState.selectCleanup(nil) },
        ])
        guard !appState.cleanupModels.isEmpty else { return [none] }
        let models = appState.cleanupModels.map { model in
            DropdownOption(
                title: modelLabel(model),
                detail: quotaDetail(model),
                isSelected: appState.activeCleanupModel == model,
                isRecommended: model == RecommendedSettings.cleanupModel
            ) { appState.selectCleanup(model) }
        }
        return [none, DropdownSection(title: DictationModels.providerName(for: appState.apiBaseURL), options: models)]
    }

    /// Última lectura de la cuota; solo la da Groq.
    private func reading(_ model: String) -> GroqRateLimitSnapshot? {
        DictationModels.isGroq(configuration.baseURL) ? usage.cleanup[model] : nil
    }

    private func paused(_ model: String) -> Bool {
        let host = URL(string: configuration.baseURL)?.host
        return LLMCooldownManager.shared.isInCooldownSync(TranscriptionService.cooldownKey(model: model, host: host))
    }

    private func quotaDetail(_ model: String) -> String? {
        if paused(model) { return "En pausa por el límite de uso." }
        guard DictationModels.isGroq(configuration.baseURL) else { return nil }
        return reading(model).map { DictationModels.quota($0) } ?? "Cuota aún sin consultar."
    }

    private var cleanupDetail: String {
        if configuration.apiKey.isEmpty { return "Para usar IA falta la clave, en Avanzado." }
        if appState.cleanupModels.isEmpty { return "Con Cohere solo se puede usar Groq. Ponlo en Avanzado." }
        if let model = appState.activeCleanupModel {
            let destination = "El texto se envía a \(DictationModels.providerName(for: configuration.baseURL))."
            let models = appState.transcriptionEngine == .cohere
                ? DictationReview.models(first: model)
                : PostProcessingService(
                    apiKey: "", baseURL: configuration.baseURL,
                    preferredModel: model, preferredFallbackModel: appState.postProcessingFallbackModel
                ).candidateCleanupModels()
            let candidates = models.filter { !$0.isEmpty }
            let blocked = candidates.filter { paused($0) }
            let available = candidates.filter { !blocked.contains($0) }
            let readings = available.compactMap { model in reading(model).map { (modelLabel(model), $0) } }
            let status = available.isEmpty ? "La limpieza con IA está en pausa." : destination
            let pause = blocked.isEmpty ? nil : "En pausa: " + blocked.map(modelLabel).joined(separator: ", ") + "."
            let quota = DictationModels.quota(readings)
                ?? (!available.isEmpty && DictationModels.isGroq(configuration.baseURL) ? "Cuota aún sin consultar." : nil)
            return [status, pause, quota].compactMap { $0 }.joined(separator: " ")
        }
        return "El texto se limpia en tu Mac, según elijas en Estilo."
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
                Dropdown("Micrófono", value: microphoneValue, options: [
                    option("Automático", id: MicrophoneSelectionCore.automaticID),
                    option("El del sistema", id: MicrophoneSelectionCore.systemDefaultID),
                ] + appState.availableMicrophones.map { option($0.name, id: $0.uid) })
            }
            SettingsRowDivider()
            SettingsSwitchRow(
                "Silenciar el Mac al dictar",
                icon: "speaker.slash",
                recommended: RecommendedSettings.silencesMac,
                isOn: $appState.dictationAudioInterruptionEnabled
            )
            SettingsRowDivider()
            SettingsRow("Sonidos de aviso", icon: "bell") {
                if alertVolume.wrappedValue != RecommendedSettings.alertVolume {
                    RecommendedTag(text: "Recomendado: al máximo")
                }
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

    private func option(_ name: String, id: String) -> DropdownOption {
        DropdownOption(
            title: name, isSelected: microphoneValue == name, isRecommended: id == RecommendedSettings.microphoneID
        ) { appState.selectedMicrophoneID = id }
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
                Dropdown("Aspecto", value: Self.label(for: style), options: IslandChipStyle.allCases.map { option in
                    DropdownOption(
                        title: Self.label(for: option),
                        isSelected: style == option,
                        isRecommended: option == RecommendedSettings.islandStyle
                    ) { style = option }
                })
            }
            if style != .classic {
                SettingsRowDivider()
                SettingsRow("Tema", icon: "circle.lefthalf.filled") {
                    Dropdown("Tema", value: Self.label(for: theme), options: IslandThemePreference.allCases.map { option in
                        DropdownOption(
                            title: Self.label(for: option),
                            isSelected: theme == option,
                            isRecommended: option == RecommendedSettings.islandTheme
                        ) { theme = option }
                    })
                }
            }
            SettingsRowDivider()
            SettingsRow("Posición", icon: "rectangle.center.inset.filled") {
                Dropdown("Posición", value: Self.label(for: anchor), options: [IslandAnchor.top, .bottom, .left, .right].map { option in
                    DropdownOption(
                        title: Self.label(for: option),
                        isSelected: anchor == option,
                        isRecommended: option == RecommendedSettings.islandAnchor
                    ) {
                            anchor = option
                            appState.overlayManager.applyAnchorChange()
                        }
                })
            }
            SettingsRowDivider()
            SettingsSwitchRow(
                "Cronómetro", icon: "timer", recommended: RecommendedSettings.showsTimer, isOn: $showRecordingTimer
            )
            SettingsRowDivider()
            SettingsSwitchRow(
                "Barrita en reposo",
                icon: "capsule",
                detail: "Al pasar el ratón se convierte en un botón para dictar.",
                recommended: RecommendedSettings.showsIdleIsland,
                isOn: $showIdleIsland
            )
            .onChange(of: showIdleIsland) { _ in appState.overlayManager.refreshIdleIsland() }
        }
    }

    private static func label(for style: IslandChipStyle) -> String {
        switch style {
        case .classic: return "Clásico"
        case .dots: return "Puntos"
        case .waves: return "Ondas grandes"
        }
    }

    private static func label(for theme: IslandThemePreference) -> String {
        switch theme {
        case .system: return "El del Mac"
        case .light: return "Claro"
        case .dark: return "Oscuro"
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
            SettingsRow("Dictar con el ratón", icon: "computermouse",
                        detail: "Pulsa para empezar y vuelve a pulsar para parar. Sustituye el clic habitual de ese botón.") {
                Dropdown("Botón del ratón", value: appState.mouseButton.title, sections: [
                    DropdownSection(options: DictationMouseButton.allCases.map { button in
                        DropdownOption(title: button.title, isSelected: appState.mouseButton == button) {
                            appState.mouseButton = button
                        }
                    })
                ])
            }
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
                Dropdown("Modo edición", value: editModeLabel, sections: editModeSections)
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
                    Text(capture.binding.map { ShortcutNames.spanish($0.displayName) } ?? "Pulsa el atajo…")
                        .font(WisprFonts.figtree(14, weight: .semibold))
                        .foregroundStyle(capture.binding == nil ? WisprPalette.mutedForeground : WisprPalette.foreground)
                    Button("Cancelar", action: stopCapture)
                    Button("Guardar", action: capture.finish)
                        .disabled(capture.binding == nil)
                }
            } else {
                Dropdown(title, value: ShortcutNames.spanish(selection.displayName), sections: [
                    DropdownSection(options: bindings(for: role).map { binding in
                        DropdownOption(
                            title: ShortcutNames.spanish(binding.selectionTitle),
                            isSelected: selection == binding,
                            isRecommended: binding == RecommendedSettings.shortcut(for: role)
                        ) { select(binding, for: role) }
                    }),
                    DropdownSection(options: [DropdownOption(title: "Grabar otro…") { startCapture(for: role) }]),
                ])
            }
        }
        SettingsRowError(message: errors[role])
    }

    /// Los de siempre, el recomendado y el que haya grabado la persona.
    private func bindings(for role: ShortcutRole) -> [ShortcutBinding] {
        let extra = [RecommendedSettings.shortcut(for: role), appState.savedCustomShortcut(for: role)].compactMap { $0 }
        return extra.reduce([.disabled] + ShortcutPreset.allCases.map(\.binding)) { list, binding in
            list.contains(binding) ? list : list + [binding]
        }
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

    private var editModeSections: [DropdownSection] {
        let modifiers = CommandModeManualModifier.allCases.map { modifier in
            DropdownOption(
                title: ShortcutNames.spanish(modifier.title),
                isSelected: appState.isCommandModeEnabled && appState.commandModeStyle == .manual
                    && appState.commandModeManualModifier == modifier
            ) {
                _ = appState.setCommandModeManualModifier(modifier)
                enableEditMode(.manual)
            }
        }
        return [
            DropdownSection(options: [
                DropdownOption(
                    title: "Desactivado",
                    isSelected: !appState.isCommandModeEnabled,
                    isRecommended: !RecommendedSettings.usesEditMode
                ) { _ = appState.setCommandModeEnabled(false) },
                DropdownOption(title: "Con tu atajo", isSelected: editModeLabel == "Con tu atajo") {
                    enableEditMode(.automatic)
                },
            ]),
            DropdownSection(title: "Con tu atajo y otra tecla", options: modifiers),
        ]
    }

    private func enableEditMode(_ style: CommandModeStyle) {
        _ = appState.setCommandModeStyle(style)
        _ = appState.setCommandModeEnabled(true)
    }

    private var editModeLabel: String {
        guard appState.isCommandModeEnabled else { return "Desactivado" }
        switch appState.commandModeStyle {
        case .automatic: return "Con tu atajo"
        case .manual: return "Con tu atajo + \(ShortcutNames.spanish(appState.commandModeManualModifier.title))"
        }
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
            SettingsSwitchRow(
                "Icono en la barra de menús",
                icon: "menubar.rectangle",
                recommended: RecommendedSettings.showsMenuBarIcon,
                isOn: $showMenuBarIcon
            )
            SettingsRowDivider()
            SettingsSwitchRow(
                "Ocultar del Dock al cerrar la ventana",
                icon: "dock.rectangle",
                recommended: RecommendedSettings.hidesDockIcon,
                isOn: $hideDockIconWhenClosed
            )
        }

        SettingsGroup {
            SettingsSwitchRow(
                "Buscar actualizaciones automáticamente",
                icon: "arrow.triangle.2.circlepath",
                recommended: RecommendedSettings.autoCheckUpdates,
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
                .disabled(updateManager.isChecking || !updateManager.updateStatus.allowsCheck)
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
        guard let build = info["FreeFlowBuildTag"] as? String ?? info["CFBundleVersion"] as? String,
              build != number, build != "v\(number)" else {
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
                Dropdown(
                    "Proveedor de limpieza",
                    value: textProvider.rawValue,
                    options: [Provider.groq, .cloudflare, .cerebras, .other].map { provider in
                        DropdownOption(
                            title: provider.rawValue,
                            isSelected: textProvider == provider,
                            isRecommended: provider == .groq && DictationModels.isGroq(RecommendedSettings.textProviderURL)
                        ) { useForText(provider) }
                    }
                )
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
                Dropdown(
                    "Proveedor de voz",
                    value: voiceProvider.rawValue,
                    options: ([.groq, .deepgram, .other] + (textProvider == .other ? [.same] : [])).map { provider in
                        DropdownOption(
                            title: provider.rawValue,
                            isSelected: voiceProvider == provider,
                            isRecommended: provider == .deepgram
                                && DictationModels.isDeepgram(RecommendedSettings.voiceProviderURL)
                        ) { useForVoice(provider) }
                    }
                )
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
