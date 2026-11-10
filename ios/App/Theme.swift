import SwiftUI
import UIKit
import CoreText

/// Paleta y tipografías de FreeFlow (las mismas que la app del Mac).
enum Palette {
    static let background = dynamic(light: 0xF4F2F5, dark: 0x1A1A1A)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x202020)
    static let tertiary = dynamic(light: 0xEAE7EC, dark: 0x2A2A29)
    static let foreground = dynamic(light: 0x1A1A1A, dark: 0xE9E8E1)
    static let muted = dynamic(light: 0x736E62, dark: 0x9D9C98)
    static let border = dynamic(light: 0xE4E0E8, dark: 0x30302F)
    static let accent = Color(hex: 0x9B6BB5)
    static let accentSoft = dynamic(light: 0xEBD8FB, dark: 0x3A2C47)
    static let lumen = dynamic(light: 0xFFFFEB, dark: 0x2A2A22)
    static let teal = dynamic(light: 0x2D5B5E, dark: 0x8FC9BE)
    static let orange = dynamic(light: 0xE8902C, dark: 0xF2B266)
    static let statBlue = dynamic(light: 0xE6E8EE, dark: 0x262A2E)
    static let statRose = dynamic(light: 0xEEE8EA, dark: 0x2E2829)
    static let ink = dynamic(light: 0x1A1A1A, dark: 0xE9E8E1)
    static let inkText = dynamic(light: 0xFFFFFF, dark: 0x1A1A1A)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(UIColor(hex: hex))
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum Fonts {
    static func register() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        for url in urls { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Figtree", size: size).weight(weight)
    }

    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("EB Garamond", size: size).weight(weight)
    }
}

/// El logo de barras de FreeFlow.
struct BarsLogo: View {
    var height: CGFloat = 18
    private let bars: [CGFloat] = [0.55, 0.85, 0.45, 1, 0.65]

    var body: some View {
        HStack(alignment: .bottom, spacing: height * 0.12) {
            ForEach(bars.indices, id: \.self) { index in
                Capsule().frame(width: height * 0.14, height: height * bars[index])
            }
        }
        .frame(height: height, alignment: .bottom)
    }
}

struct CardStyle: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content
            .background(Palette.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func card(radius: CGFloat = 22) -> some View { modifier(CardStyle(radius: radius)) }
}

struct PrimaryButtonStyle: ButtonStyle {
    var soft = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Fonts.sans(16, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(soft ? Palette.foreground : Palette.inkText)
            .background(
                soft ? Palette.accentSoft : Palette.ink,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
