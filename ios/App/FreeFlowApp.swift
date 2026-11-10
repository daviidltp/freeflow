import SwiftUI
import AVFoundation

@main
struct FreeFlowApp: App {
    @StateObject private var engine = FlowEngine.shared
    @StateObject private var dictionary = DictionaryStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var loggedIn = GroqAccount.isLoggedIn
    @State private var showReturnHint = false

    init() {
        Fonts.register()
        #if DEBUG
        DemoData.applyIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if DemoData.keyboardPreview {
                    KeyboardPreviewScreen()
                } else if loggedIn || DemoData.skipLogin {
                    MainView(onLogOut: { loggedIn = false })
                } else {
                    GroqLoginView(onLoggedIn: { loggedIn = true })
                }
                if showReturnHint {
                    ReturnHintView { showReturnHint = false }
                        .transition(.opacity)
                }
            }
            .environmentObject(engine)
            .environmentObject(dictionary)
            .onOpenURL(perform: handle)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                dictionary.startAutoSync()
            } else {
                dictionary.stopAutoSync()
                if phase == .background { dictionary.sync() }
            }
        }
    }

    /// freeflow://start la abre el teclado al pulsar Start sin sesión activa.
    private func handle(_ url: URL) {
        guard url.scheme == FlowShared.urlScheme, url.host == "start" || url.host == "session" else { return }
        let dictate = url.host == "start"
        guard GroqAccount.isLoggedIn else { return }
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                guard granted else { return }
                if dictate { FlowEngine.shared.beginDictation() } else { FlowEngine.shared.startSession() }
                guard FlowEngine.shared.sessionActive else { return }
                if !FlowEngine.shared.returnToHostApp() {
                    withAnimation { showReturnHint = true }
                }
            }
        }
    }
}

/// Se ve si no se ha podido volver solo a la app de antes.
struct ReturnHintView: View {
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.ink.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                BarsLogo(height: 56).foregroundStyle(Palette.inkText)
                Text("FreeFlow te escucha")
                    .font(Fonts.serif(30))
                    .foregroundStyle(Palette.inkText)
                Text("Toca ◀ arriba a la izquierda para volver y seguir dictando.")
                    .font(Fonts.sans(16))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.inkText.opacity(0.7))
                    .padding(.horizontal, 40)
                Spacer()
                Button("Quedarme en FreeFlow", action: onDismiss)
                    .font(Fonts.sans(15, weight: .medium))
                    .foregroundStyle(Palette.inkText.opacity(0.7))
                    .padding(.bottom, 30)
            }
            .frame(maxWidth: .infinity)
            Image(systemName: "arrow.up.left")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Palette.inkText)
                .padding(.leading, 18)
                .padding(.top, 4)
        }
    }
}
