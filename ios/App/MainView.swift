import SwiftUI
import AVFoundation

enum MainTab: String, CaseIterable {
    case home, dictionary, style

    var title: String {
        switch self {
        case .home: return "Home"
        case .dictionary: return "Dictionary"
        case .style: return "Style"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .dictionary: return "character.book.closed"
        case .style: return "textformat.size"
        }
    }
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
            VStack(spacing: 0) {
                header
                ZStack(alignment: .bottom) {
                    Group {
                        switch tab {
                        case .home: HomeView(showKeyboardSetup: $showKeyboardSetup)
                        case .dictionary: DictionaryScreen()
                        case .style: StyleScreen()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    tabBar
                }
            }
            .background(Palette.background.ignoresSafeArea())
            .foregroundStyle(Palette.foreground)
            .disabled(menuOpen)

            if menuOpen {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(duration: 0.3)) { menuOpen = false } }
                SideMenu(
                    openSettings: { menuOpen = false; showSettings = true },
                    openKeyboardSetup: { menuOpen = false; showKeyboardSetup = true }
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

    private var header: some View {
        HStack {
            Button { withAnimation(.spring(duration: 0.3)) { menuOpen = true } } label: {
                Image(systemName: "line.3.horizontal").font(.system(size: 20, weight: .medium))
            }
            Spacer()
            if tab == .home {
                HStack(spacing: 6) {
                    BarsLogo(height: 18)
                    Text("FreeFlow").font(Fonts.sans(20, weight: .semibold))
                }
            } else {
                Text(tab.title).font(Fonts.sans(18, weight: .medium))
            }
            Spacer()
            Toggle("", isOn: Binding(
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
            .tint(Palette.teal)
            .scaleEffect(0.85)
            .opacity(tab == .home ? 1 : 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .medium))
                        Text(item.title).font(Fonts.sans(11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(tab == item ? Palette.accent : Palette.foreground)
                    .background(tab == item ? Palette.tertiary : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.border))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        .padding(.horizontal, 40)
        .padding(.bottom, 6)
    }
}

// MARK: - Menú lateral

struct SideMenu: View {
    let openSettings: () -> Void
    let openKeyboardSetup: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 40, weight: .light))
            VStack(alignment: .leading, spacing: 4) {
                Text("Groq account").font(Fonts.sans(16, weight: .semibold))
                Text(GroqAccount.apiKey.map(GroqAccount.masked) ?? "Not connected")
                    .font(Fonts.sans(14))
                    .foregroundStyle(Palette.muted)
            }
            Divider()
            menuRow("keyboard", "Set up the keyboard", action: openKeyboardSetup)
            menuRow("chart.bar", "Groq usage") { openURL(URL(string: "https://console.groq.com/dashboard/usage")!) }
            Divider()
            menuRow("gearshape", "Settings", action: openSettings)
            Spacer()
            Text("FreeFlow for iPhone").font(Fonts.sans(12)).foregroundStyle(Palette.muted)
        }
        .padding(24)
        .padding(.top, 30)
        .frame(width: 290, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.card.ignoresSafeArea())
        .foregroundStyle(Palette.foreground)
    }

    private func menuRow(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 22)
                Text(title).font(Fonts.sans(16))
            }
        }
        .buttonStyle(.plain)
    }
}
