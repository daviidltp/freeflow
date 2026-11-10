import SwiftUI

/// Pantalla de entrada: sin cuenta de Groq no se puede dictar.
struct GroqLoginView: View {
    let onLoggedIn: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 8) {
                    BarsLogo(height: 22)
                    Text("FreeFlow").font(Fonts.sans(22, weight: .semibold))
                }
                .padding(.top, 40)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Entra con Groq")
                        .font(Fonts.serif(40))
                    Text("FreeFlow transcribe y limpia tu voz con tu propia cuenta de Groq. Empezar es gratis.")
                        .font(Fonts.sans(16))
                        .foregroundStyle(Palette.muted)
                }

                VStack(alignment: .leading, spacing: 14) {
                    step(1, "Abre la consola de Groq e inicia sesión.")
                    Button {
                        openURL(GroqAccount.keysURL)
                    } label: {
                        Label("Abrir console.groq.com", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(PrimaryButtonStyle(soft: true))

                    step(2, "Toca «Create API Key», cópiala y pégala aquí.")
                    HStack {
                        SecureField("gsk_…", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(Fonts.sans(16))
                        Button("Pegar") {
                            if let text = UIPasteboard.general.string {
                                key = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        .font(Fonts.sans(14, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                    }
                    .padding(14)
                    .card()
                }

                if let error {
                    Text(error)
                        .font(Fonts.sans(14))
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await logIn() }
                } label: {
                    if checking { ProgressView().tint(Palette.inkText) } else { Text("Continuar") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(key.isEmpty || checking)
                .opacity(key.isEmpty ? 0.5 : 1)

                Text("Tu clave se guarda en el llavero del iPhone y solo se envía a Groq.")
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 40)
        }
        .background(Palette.background.ignoresSafeArea())
        .foregroundStyle(Palette.foreground)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(Fonts.sans(13, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Palette.tertiary, in: Circle())
            Text(text).font(Fonts.sans(15))
        }
    }

    private func logIn() async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        error = nil
        let valid = await TranscriptionService.validateAPIKey(trimmed)
        checking = false
        if valid {
            GroqAccount.save(trimmed)
            onLoggedIn()
        } else {
            error = "Groq no ha aceptado esa clave. Revísala y vuelve a probar."
        }
    }
}
