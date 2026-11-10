import SwiftUI

struct SettingsScreen: View {
    let onLogOut: () -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var dictionary: DictionaryStore
    @State private var language = AppSettings.languageCode
    @State private var disableAfter = AppSettings.disableAfterMinutes
    @State private var haptics = FlowShared.defaults.bool(forKey: FlowShared.Key.haptics)
    @State private var confirmLogOut = false

    var body: some View {
        NavigationStack {
            Form {
                Section("General") {
                    Picker(selection: $language) {
                        ForEach(AppSettings.languages, id: \.code) { Text($0.name).tag($0.code) }
                    } label: {
                        row("Idioma", "En qué idioma dictas")
                    }
                    Picker(selection: $disableAfter) {
                        ForEach(AppSettings.disableOptions, id: \.minutes) { Text($0.label).tag($0.minutes) }
                    } label: {
                        row("Apagar el micrófono", "Cuándo se apaga FreeFlow si no dictas")
                    }
                    Toggle(isOn: $haptics) {
                        row("Vibración al teclear", "Notar cada tecla del teclado de FreeFlow")
                    }
                }
                Section {
                    Button("Sincronizar ahora") { dictionary.sync() }
                } header: {
                    Text("Sincronización con el Mac")
                } footer: {
                    Text("\(dictionary.syncStatus). Tu diccionario se sincroniza por iCloud Drive con FreeFlow en el Mac.")
                }
                Section("Cuenta de Groq") {
                    LabeledContent("Clave", value: GroqAccount.apiKey.map(GroqAccount.masked) ?? "—")
                    Button("Cerrar sesión en Groq", role: .destructive) { confirmLogOut = true }
                }
                Section {
                    LabeledContent("Versión", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .font(Fonts.sans(16))
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } }
            }
            .onChange(of: language) { _, value in AppSettings.languageCode = value }
            .onChange(of: disableAfter) { _, value in AppSettings.disableAfterMinutes = value }
            .onChange(of: haptics) { _, value in FlowShared.defaults.set(value, forKey: FlowShared.Key.haptics) }
            .confirmationDialog("¿Cerrar sesión en Groq?", isPresented: $confirmLogOut, titleVisibility: .visible) {
                Button("Cerrar sesión", role: .destructive, action: onLogOut)
            } message: {
                Text("Tendrás que pegar tu clave otra vez para dictar.")
            }
        }
    }
}

private func row(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(title).font(Fonts.sans(16, weight: .medium))
        Text(subtitle).font(Fonts.sans(13)).foregroundStyle(Palette.muted)
    }
    .padding(.vertical, 6)
}

struct KeyboardSetupView: View {
    static let readyKey = "keyboard_full_access_seen"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Configura el teclado de FreeFlow").font(Fonts.serif(34))
                    step(1, "Toca el botón de abajo para abrir FreeFlow en Ajustes.")
                    step(2, "Entra en Teclados y activa FreeFlow.")
                    step(3, "Activa Permitir acceso completo. El teclado lo necesita para hablar con esta app, que es la que usa el micrófono. Lo que escribes no se envía a ningún sitio.")
                    step(4, "En cualquier app, toca o mantén 🌐 y elige FreeFlow. Pulsa Dictar para hablar.")
                    Button("Abrir Ajustes") {
                        openURL(URL(string: UIApplication.openSettingsURLString)!)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 8)
                }
                .padding(22)
            }
            .background(Palette.background)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(Fonts.sans(14, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Palette.accentSoft, in: Circle())
            Text(text).font(Fonts.sans(16))
        }
    }
}
