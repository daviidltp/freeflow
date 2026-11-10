import SwiftUI
import AVFoundation

enum MainTab: Hashable {
    case home, dictionary, style
}

struct MainView: View {
    let onLogOut: () -> Void

    @EnvironmentObject private var engine: FlowEngine
    @State private var tab: MainTab = .home
    @State private var menuOpen = false
    @State private var showSettings = false
    @State private var showKeyboardSetup = false

    var body: some View {
        ZStack(alignment: .leading) {
            TabView(selection: $tab) {
                Tab("Inicio", systemImage: "house", value: .home) {
                    screen(title: nil) { HomeView(showKeyboardSetup: $showKeyboardSetup) }
                }
                Tab("Diccionario", systemImage: "character.book.closed", value: .dictionary) {
                    screen(title: "Diccionario") { DictionaryScreen() }
                }
                Tab("Estilo", systemImage: "textformat.size", value: .style) {
                    screen(title: "Estilo") { StyleScreen() }
                }
            }
            .tint(Palette.accent)

            if menuOpen {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(duration: 0.3)) { menuOpen = false } }
                    .transition(.opacity)
                SideMenu(
                    openSettings: { closeMenu { showSettings = true } },
                    openKeyboardSetup: { closeMenu { showKeyboardSetup = true } }
                )
                .transition(.move(edge: .leading))
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsScreen(onLogOut: {
                showSettings = false
                engine.stopSession()
                GroqAccount.logOut()
                onLogOut()
            })
        }
        .sheet(isPresented: $showKeyboardSetup) { KeyboardSetupView() }
    }

    private func closeMenu(then action: @escaping () -> Void) {
        withAnimation(.spring(duration: 0.3)) { menuOpen = false }
        action()
    }

    /// Cada pestaña: barra de navegación nativa con el título centrado, el menú a la
    /// izquierda y, en Inicio, el interruptor de la sesión a la derecha.
    private func screen<Content: View>(title: String?, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            withAnimation(.spring(duration: 0.3)) { menuOpen = true }
                        } label: {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(Palette.foreground)
                        }
                        .accessibilityLabel("Menú")
                    }
                    ToolbarItem(placement: .principal) {
                        if let title {
                            Text(title).font(Fonts.sans(17, weight: .semibold))
                        } else {
                            HStack(spacing: 6) {
                                BarsLogo(height: 16)
                                Text("FreeFlow").font(Fonts.sans(19, weight: .semibold))
                            }
                        }
                    }
                    if title == nil {
                        if #available(iOS 26.0, *) {
                            ToolbarItem(placement: .topBarTrailing) { sessionToggle }
                                .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .topBarTrailing) { sessionToggle }
                        }
                    }
                }
                .toolbarBackground(Palette.background, for: .navigationBar)
        }
        .foregroundStyle(Palette.foreground)
    }

    private var sessionToggle: some View {
        Toggle("Micrófono", isOn: Binding(
            get: { engine.sessionActive },
            set: { on in
                if on {
                    AVAudioApplication.requestRecordPermission { granted in
                        if granted { Task { @MainActor in engine.startSession() } }
                    }
                } else {
                    engine.stopSession()
                }
            }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        .tint(Palette.teal)
        .fixedSize()
    }
}

// MARK: - Menú lateral

struct SideMenu: View {
    let openSettings: () -> Void
    let openKeyboardSetup: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 44, weight: .light))
                .padding(.bottom, 12)
            Text("Cuenta de Groq").font(Fonts.sans(16, weight: .semibold))
            Text(GroqAccount.apiKey.map(GroqAccount.masked) ?? "Sin conectar")
                .font(Fonts.sans(14))
                .foregroundStyle(Palette.muted)
                .padding(.top, 2)

            Divider().padding(.vertical, 22)
            menuRow("keyboard", "Configurar el teclado", action: openKeyboardSetup)
            menuRow("chart.bar", "Uso de Groq", external: true) {
                openURL(URL(string: "https://console.groq.com/dashboard/usage")!)
            }
            Divider().padding(.vertical, 22)
            menuRow("gearshape", "Ajustes", action: openSettings)
            Spacer()
            Text("FreeFlow para iPhone").font(Fonts.sans(12)).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .frame(width: 300, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.card.ignoresSafeArea())
        .foregroundStyle(Palette.foreground)
    }

    private func menuRow(_ icon: String, _ title: String, external: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17)).frame(width: 22)
                Text(title).font(Fonts.sans(16))
                Spacer()
                if external {
                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
