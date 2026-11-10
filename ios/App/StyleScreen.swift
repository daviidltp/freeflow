import SwiftUI

struct StyleScreen: View {
    @State private var style = KeyboardStyle.current
    @State private var choosing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                (Text("Tu ").foregroundColor(Palette.foreground) + Text("estilo por defecto").foregroundColor(Palette.accent))
                    .font(Fonts.serif(34))
                    .padding(.top, 20)
                Text("FreeFlow usará este estilo en todos tus dictados. Puedes cambiarlo cuando quieras desde el teclado.")
                    .font(Fonts.sans(15))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 10)
                Button { choosing = true } label: {
                    StyleCard(style: style, selected: false, showsChevron: true)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 110)
        }
        .sheet(isPresented: $choosing) {
            StylePicker(current: style) { picked in
                style = picked
                KeyboardStyle.current = picked
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            style = KeyboardStyle.current
        }
    }
}

extension KeyboardStyle {
    /// Color del avatar de cada ejemplo, como en la referencia.
    var avatarColor: Color {
        switch self {
        case .formal: return Color(hex: 0xE3D2F7)
        case .casual: return Color(hex: 0xF5BDEB)
        case .veryCasual: return Color(hex: 0x5B2A86)
        case .excited: return Color(hex: 0x6B37A0)
        }
    }

    var avatarIsLight: Bool { self == .formal || self == .casual }

    var summary: String {
        switch self {
        case .formal: return "Mayúsculas y puntuación"
        case .casual: return "Mayúsculas y menos puntuación"
        case .veryCasual: return "sin mayúsculas ni punto final"
        case .excited: return "Mayúsculas y más exclamaciones"
        }
    }

    var example: String {
        switch self {
        case .formal: return "Hola, ¿te viene bien comer mañana? Podemos quedar a las 2 si te va bien."
        case .casual: return "Hola, te viene bien comer mañana? Podemos quedar a las 2 si te va bien"
        case .veryCasual: return "hola, te viene bien comer mañana? podemos quedar a las 2 si te va bien"
        case .excited: return "¡Hola! ¿Te viene bien comer mañana? ¡Podemos quedar a las 2 si te va bien!"
        }
    }
}

struct StyleCard: View {
    let style: KeyboardStyle
    let selected: Bool
    var showsChevron = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title).font(Fonts.sans(17, weight: .medium))
                    Text(style.summary).font(Fonts.sans(14)).foregroundStyle(Palette.muted)
                }
                Spacer()
                if showsChevron {
                    Image(systemName: "chevron.right").foregroundStyle(Palette.foreground)
                } else {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected ? Palette.accent : Palette.border)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Text("D")
                    .font(Fonts.sans(12, weight: .semibold))
                    .foregroundStyle(style.avatarIsLight ? Color(hex: 0x4A2A6A) : .white)
                    .frame(width: 24, height: 24)
                    .background(style.avatarColor, in: Circle())
                Text(style.example).font(Fonts.sans(13))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accentSoft.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
        .card(radius: 10)
        .foregroundStyle(Palette.foreground)
    }
}

struct StylePicker: View {
    let current: KeyboardStyle
    let onSave: (KeyboardStyle) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: KeyboardStyle

    init(current: KeyboardStyle, onSave: @escaping (KeyboardStyle) -> Void) {
        self.current = current
        self.onSave = onSave
        _picked = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(KeyboardStyle.allCases, id: \.self) { style in
                        Button { picked = style } label: {
                            StyleCard(style: style, selected: picked == style)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
            .background(Palette.background)
            .navigationTitle("Estilo por defecto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") { onSave(picked); dismiss() }.disabled(picked == current)
                }
            }
        }
    }
}
