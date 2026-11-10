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
                    Picker("Language", selection: $language) {
                        ForEach(AppSettings.languages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    Picker("Turn off FreeFlow", selection: $disableAfter) {
                        ForEach(AppSettings.disableOptions, id: \.minutes) { Text($0.label).tag($0.minutes) }
                    }
                    Toggle("Keyboard haptics", isOn: $haptics)
                }
                Section {
                    Button("Sync dictionary now") { dictionary.sync() }
                } header: {
                    Text("Mac sync")
                } footer: {
                    Text("\(dictionary.syncStatus). Your words sync through iCloud Drive with FreeFlow on your Mac.")
                }
                Section("Groq account") {
                    LabeledContent("API key", value: GroqAccount.apiKey.map(GroqAccount.masked) ?? "—")
                    Button("Log out of Groq", role: .destructive) { confirmLogOut = true }
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .font(Fonts.sans(16))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: language) { _, value in AppSettings.languageCode = value }
            .onChange(of: disableAfter) { _, value in AppSettings.disableAfterMinutes = value }
            .onChange(of: haptics) { _, value in FlowShared.defaults.set(value, forKey: FlowShared.Key.haptics) }
            .confirmationDialog("Log out of Groq?", isPresented: $confirmLogOut, titleVisibility: .visible) {
                Button("Log out", role: .destructive, action: onLogOut)
            } message: {
                Text("You'll need to paste your key again to dictate.")
            }
        }
    }
}

struct KeyboardSetupView: View {
    static let readyKey = "keyboard_full_access_seen"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Set up the FreeFlow keyboard").font(Fonts.serif(34))
                    step(1, "Tap the button below to open FreeFlow in Settings.")
                    step(2, "Go to Keyboards and turn on FreeFlow.")
                    step(3, "Turn on Allow Full Access. FreeFlow needs it to talk to this app, which is the one that uses the microphone. What you type is never sent anywhere.")
                    step(4, "In any app, hold or tap 🌐 and choose FreeFlow. Tap Start to dictate.")
                    Button("Open Settings") {
                        openURL(URL(string: UIApplication.openSettingsURLString)!)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 8)
                }
                .padding(22)
            }
            .background(Palette.background)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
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
