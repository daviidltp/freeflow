import SwiftUI
import AppKit

/// Panel de Estilo de un tipo de app: la cuadrícula, una conversación que enseña qué hace cada
/// punto y las apps en las que vale.
struct StylePanel: View {
    let group: StyleGroup
    @ObservedObject var store: WritingStyleStore

    static let width: CGFloat = 518

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                StylePad(point: Binding(
                    get: { store.padPoint(for: group) },
                    set: { store.setPadPoint($0, for: group) }
                ))
                // Cada tipo de app empieza por el ejemplo que más se le parece.
                StyleSampleCarousel(point: store.padPoint(for: group), first: StyleGroup.allCases.firstIndex(of: group) ?? 0)
                    .id(group)
            }
            .modifier(StylePanelCard())

            StyleAppsRow(group: group, store: store)
                .modifier(StylePanelCard())
        }
        .frame(width: Self.width)
    }
}

private struct StylePanelCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(WisprPalette.card))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(WisprPalette.border, lineWidth: 1)
            )
    }
}

private enum StylePanelColor {
    static let pad = dynamic(light: 0xF5F4F0, dark: 0x2A2A29)
    static let gridDot = dynamic(light: 0xC5C0B3, dark: 0x5B5B59)
    static let point = Color(hex: 0xF0853C)
    static let mine = Color(hex: 0x3478F6)
    static let theirs = dynamic(light: 0xEEEBE3, dark: 0x3A3A39)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }
}

// MARK: - Cuadrícula

/// Se arrastra o se pulsa en cualquier sitio. Al soltar, el punto cae en el hueco más cercano.
struct StylePad: View {
    @Binding var point: StylePadPoint
    /// Dónde está el ratón mientras se arrastra, en puntos de la cuadrícula.
    @State private var drag: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 235, height: 190)
    private static let spacing: CGFloat = 12.6
    private static let origin = CGPoint(
        x: (size.width - spacing * CGFloat(StylePadPoint.columns - 1)) / 2,
        y: (size.height - spacing * CGFloat(StylePadPoint.rows - 1)) / 2
    )

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(StylePanelColor.pad)
            StylePadGrid(position: drag ?? CGPoint(x: point.column, y: point.row), origin: Self.origin, spacing: Self.spacing)
            label("Formal").position(x: Self.size.width / 2, y: 18)
            label("Casual").position(x: Self.size.width / 2, y: Self.size.height - 18)
            label("Tal cual").rotationEffect(.degrees(-90)).position(x: 22, y: Self.size.height / 2)
            label("Limpio").rotationEffect(.degrees(90)).position(x: Self.size.width - 22, y: Self.size.height / 2)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let position = Self.position(at: value.location)
                    // El primer toque lleva el punto hasta el ratón; después lo sigue sin retraso.
                    withAnimation(drag == nil && !reduceMotion ? .easeOut(duration: 0.14) : nil) { drag = position }
                    point = Self.nearest(to: position)
                }
                .onEnded { value in
                    point = Self.nearest(to: Self.position(at: value.location))
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8)) { drag = nil }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estilo del texto")
        .accessibilityValue(point.spokenDescription)
        .accessibilityAction(named: "Más formal") { move(style: -1) }
        .accessibilityAction(named: "Más casual") { move(style: 1) }
        .accessibilityAction(named: "Más tal cual") { move(cleanup: -1) }
        .accessibilityAction(named: "Más limpio") { move(cleanup: 1) }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(WisprFonts.figtree(14, weight: .medium))
            .foregroundStyle(WisprPalette.mutedForeground)
            .fixedSize()
    }

    private static func position(at location: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max((location.x - origin.x) / spacing, 0), CGFloat(StylePadPoint.columns - 1)),
            y: min(max((location.y - origin.y) / spacing, 0), CGFloat(StylePadPoint.rows - 1))
        )
    }

    private static func nearest(to position: CGPoint) -> StylePadPoint {
        StylePadPoint(column: Int(position.x.rounded()), row: Int(position.y.rounded()))
    }

    private func move(style: Int = 0, cleanup: Int = 0) {
        let styles = WritingStyle.padStyles, levels = CleanupLevel.allCases
        let row = (styles.firstIndex(of: point.style) ?? 0) + style
        let column = (levels.firstIndex(of: point.cleanup) ?? 0) + cleanup
        guard styles.indices.contains(row), levels.indices.contains(column) else { return }
        point = StylePadPoint(style: styles[row], cleanup: levels[column])
    }
}

/// Los puntos cercanos al elegido crecen y se tiñen. `Animatable` para que el halo lo acompañe.
private struct StylePadGrid: View, Animatable {
    var position: CGPoint
    let origin: CGPoint
    let spacing: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(position.x, position.y) }
        set { position = CGPoint(x: newValue.first, y: newValue.second) }
    }

    var body: some View {
        ZStack {
            Canvas { context, _ in
                for column in 0..<StylePadPoint.columns {
                    for row in 0..<StylePadPoint.rows {
                        let distance = hypot(CGFloat(column) - position.x, CGFloat(row) - position.y)
                        let glow = max(0, 1 - distance / 2.6)
                        let diameter = 2 + 3.4 * glow
                        let center = CGPoint(x: origin.x + CGFloat(column) * spacing, y: origin.y + CGFloat(row) * spacing)
                        let dot = Path(ellipseIn: CGRect(
                            x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter
                        ))
                        context.fill(dot, with: .color(StylePanelColor.gridDot))
                        if glow > 0 { context.fill(dot, with: .color(StylePanelColor.point.opacity(Double(glow)))) }
                    }
                }
            }
            Circle()
                .fill(StylePanelColor.point)
                .frame(width: 14, height: 14)
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                .position(x: origin.x + position.x * spacing, y: origin.y + position.y * spacing)
        }
    }
}

private extension StylePadPoint {
    var spokenDescription: String {
        let tone: String
        switch style {
        case .casual: tone = "casual"
        case .veryCasual: tone = "muy casual"
        case .formal, .excited: tone = "formal"
        }
        switch cleanup {
        case .verbatim: return "\(tone), tal cual"
        case .noFillers: return "\(tone), sin muletillas"
        case .clean: return "\(tone), limpio"
        }
    }
}

// MARK: - Ejemplos

/// Conversaciones de ejemplo. Lo dictado pasa por la misma limpieza que un dictado de verdad.
struct StyleSample {
    let first: String
    let reply: String
    let second: String

    static let all = [
        StyleSample(
            first: "Hola, eh, ¿quedamos hoy?",
            reply: "¡Sí! ¿Dónde?",
            second: "Nos vemos en el bar, no, en el parque."
        ),
        StyleSample(
            first: "Eh, la demo pasa al martes, no, al jueves.",
            reply: "Vale. ¿Aviso al equipo?",
            second: "Sí, mmm, y y diles que falta revisar los textos."
        ),
        StyleSample(
            first: "Hola, Marta. Eh, te paso el presupuesto el lunes, no, el viernes.",
            reply: "Perfecto, lo espero.",
            second: "Gracias, eh, un un saludo."
        ),
    ]
}

private struct StyleSampleCarousel: View {
    let point: StylePadPoint
    @State private var index: Int

    init(point: StylePadPoint, first: Int) {
        self.point = point
        _index = State(initialValue: first % StyleSample.all.count)
    }

    var body: some View {
        let sample = StyleSample.all[index]
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                bubble(written(sample.first), isMine: true)
                bubble(sample.reply, isMine: false)
                bubble(written(sample.second), isMine: true)
            }
            Spacer(minLength: 0)
            HStack {
                arrow("chevron.left", label: "Ejemplo anterior", step: -1)
                Spacer()
                HStack(spacing: 5) {
                    ForEach(StyleSample.all.indices, id: \.self) { item in
                        Circle()
                            .fill(item == index ? WisprPalette.mutedForeground : StylePanelColor.gridDot.opacity(0.5))
                            .frame(width: 5, height: 5)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Ejemplo \(index + 1) de \(StyleSample.all.count)")
                Spacer()
                arrow("chevron.right", label: "Ejemplo siguiente", step: 1)
            }
        }
        .frame(width: 235, height: StylePad.size.height)
    }

    private func written(_ heard: String) -> String {
        LocalTextFinisher.finish(heard: heard, style: point.style, cleanup: point.cleanup)
    }

    private func bubble(_ text: String, isMine: Bool) -> some View {
        let color = isMine ? StylePanelColor.mine : StylePanelColor.theirs
        return Text(text)
            .font(WisprFonts.figtree(13.5))
            .foregroundStyle(isMine ? Color.white : WisprPalette.foreground)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: isMine ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color))
            .background(ChatBubbleTail(isOnRight: isMine).fill(color))
            .padding(.leading, isMine ? 12 : 0)
    }

    private func arrow(_ icon: String, label: String, step: Int) -> some View {
        Button {
            index = (index + step + StyleSample.all.count) % StyleSample.all.count
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WisprPalette.foreground)
                .frame(width: 30, height: 30)
                .background(Circle().fill(WisprPalette.card))
                .overlay(Circle().strokeBorder(WisprPalette.border, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// El pico de la burbuja, por fuera de su borde de abajo.
private struct ChatBubbleTail: Shape {
    let isOnRight: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX - 22, y: rect.maxY - 1))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - 7, y: rect.maxY + 5), control: CGPoint(x: rect.maxX - 14, y: rect.maxY + 1))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - 6, y: rect.maxY - 4), control: CGPoint(x: rect.maxX - 9, y: rect.maxY + 1))
        path.closeSubpath()
        guard !isOnRight else { return path }
        return path.applying(CGAffineTransform(translationX: rect.minX + rect.maxX, y: 0).scaledBy(x: -1, y: 1))
    }
}

// MARK: - Apps

/// Apps en las que vale este estilo: pulsar una la quita y el «+» añade otra.
private struct StyleAppsRow: View {
    let group: StyleGroup
    @ObservedObject var store: WritingStyleStore

    private var apps: [(id: String, name: String, icon: NSImage)] {
        store.bundleIdentifiers(for: group).compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return (id, FileManager.default.displayName(atPath: url.path), NSWorkspace.shared.icon(forFile: url.path))
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(group == .other ? "El resto de apps" : "Apps")
                .font(WisprFonts.figtree(14, weight: .medium))
                .foregroundStyle(WisprPalette.foreground)
            Spacer(minLength: 12)
            ForEach(apps, id: \.id) { app in
                Button { store.remove(bundleIdentifier: app.id, from: group) } label: {
                    Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Quitar \(app.name)")
                .accessibilityLabel("Quitar \(app.name)")
            }
            Button(action: addApp) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WisprPalette.foreground)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(StylePanelColor.pad))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Añadir una app")
            .accessibilityLabel("Añadir una app")
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.title = "Elige una app"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier else { return }
        store.add(bundleIdentifier: id, to: group)
    }
}
