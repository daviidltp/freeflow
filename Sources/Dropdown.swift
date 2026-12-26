import AppKit
import SwiftUI

struct DropdownOption {
    let title: String
    var detail: String?
    var isSelected = false
    var isRecommended = false
    var isEnabled = true
    let action: () -> Void
}

struct DropdownSection {
    var title: String?
    let options: [DropdownOption]
}

/// Desplegable de la app: el valor elegido y una lista flotante. Sustituye a los menús de macOS,
/// que no admiten la etiqueta «Recomendado». La ventana que lo contenga necesita `dropdownHost()`.
struct Dropdown: View {
    enum Style {
        /// Valor suelto a la derecha de una fila de Ajustes.
        case row
        /// Con borde, dentro de un formulario.
        case field
    }

    let label: String
    let value: String
    let style: Style
    let sections: [DropdownSection]

    @State private var isOpen = false
    @AccessibilityFocusState private var isFocused: Bool

    /// `label` es el nombre que lee VoiceOver.
    init(_ label: String, value: String, style: Style = .row, sections: [DropdownSection]) {
        self.label = label
        self.value = value
        self.style = style
        self.sections = sections
    }

    init(_ label: String, value: String, style: Style = .row, options: [DropdownOption]) {
        self.init(label, value: value, style: style, sections: [DropdownSection(options: options)])
    }

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 8) {
                Text(value)
                    .font(WisprFonts.figtree(style == .row ? 14 : 13, weight: style == .row ? .semibold : .medium))
                    .foregroundStyle(WisprPalette.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WisprPalette.mutedForeground)
            }
            .padding(.horizontal, style == .field ? 10 : 0)
            .padding(.vertical, style == .field ? 6 : 4)
            .background {
                if style == .field {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(WisprPalette.card)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(WisprPalette.border, lineWidth: 1)
                        )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 320, alignment: style == .row ? .trailing : .leading)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityFocused($isFocused)
        .anchorPreference(key: DropdownKey.self, value: .bounds) { anchor in
            isOpen ? DropdownPresentation(anchor: anchor, label: label, sections: sections, close: close) : nil
        }
    }

    private func close() {
        isOpen = false
        isFocused = true
    }
}

/// Etiqueta de los valores recomendados.
struct RecommendedTag: View {
    var text = "Recomendado"

    var body: some View {
        Text(text)
            .font(WisprFonts.figtree(11, weight: .medium))
            .foregroundStyle(WisprPalette.mutedForeground)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(WisprPalette.foreground.opacity(0.07)))
    }
}

/// Para un interruptor: la etiqueta solo sale si está al revés de lo recomendado.
struct RecommendedSwitchTag: View {
    let isOn: Bool
    let recommended: Bool

    var body: some View {
        if isOn != recommended {
            RecommendedTag(text: recommended ? "Recomendado: activado" : "Recomendado: desactivado")
        }
    }
}

// MARK: - Lista

private struct DropdownPresentation {
    let anchor: Anchor<CGRect>
    let label: String
    let sections: [DropdownSection]
    let close: () -> Void
}

private struct DropdownKey: PreferenceKey {
    static let defaultValue: DropdownPresentation? = nil

    static func reduce(value: inout DropdownPresentation?, nextValue: () -> DropdownPresentation?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Dibuja aquí la lista abierta, por encima de todo: así no la recortan ni las tarjetas ni el
    /// desplazamiento. Va en la raíz de cada ventana u hoja que tenga desplegables.
    func dropdownHost() -> some View {
        overlayPreferenceValue(DropdownKey.self) { presentation in
            GeometryReader { proxy in
                if let presentation {
                    // Pulsar fuera cierra la lista sin activar lo que haya debajo.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: presentation.close)
                        .accessibilityHidden(true)
                    DropdownPlacement(trigger: proxy[presentation.anchor]) {
                        DropdownList(presentation: presentation)
                    }
                }
            }
        }
    }
}

private struct DropdownPlacement: Layout {
    let trigger: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let list = subviews.first else { return }
        let frame = DropdownCore.frame(
            trigger: trigger, ideal: list.sizeThatFits(.unspecified), container: bounds.size
        )
        list.place(
            at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
            proposal: ProposedViewSize(frame.size)
        )
    }
}

private struct DropdownList: View {
    let presentation: DropdownPresentation

    @State private var highlighted: Int?
    @State private var isHovering = false
    @State private var monitor: Any?
    @State private var window: NSWindow?
    @State private var typed = ""
    @State private var lastKey = Date.distantPast
    @AccessibilityFocusState private var voiceOverIndex: Int?

    private var options: [DropdownOption] { presentation.sections.flatMap(\.options) }

    var body: some View {
        ScrollViewReader { scroll in
            // Sin barra: la de siempre visible le quitaría sitio a las filas.
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(presentation.sections.indices, id: \.self) { index in
                        section(index)
                    }
                }
                .padding(5)
            }
            .onAppear {
                highlighted = options.firstIndex(where: \.isSelected)
                if let highlighted { scroll.scrollTo(highlighted, anchor: .center) }
                voiceOverIndex = highlighted ?? 0
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { event in
                    handle(event, scroll: scroll) ? nil : event
                }
            }
        }
        .background(WindowReader(window: $window))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WisprPalette.card))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WisprPalette.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .onHover { isHovering = $0 }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if notification.object as? NSWindow === window { presentation.close() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.label)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, presentation.close)
    }

    // MARK: Filas

    @ViewBuilder
    private func section(_ index: Int) -> some View {
        let section = presentation.sections[index]
        let first = presentation.sections[..<index].reduce(0) { $0 + $1.options.count }
        if index > 0 {
            Rectangle()
                .fill(WisprPalette.border)
                .frame(height: 1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
        }
        if let title = section.title {
            Text(title)
                .font(WisprFonts.figtree(12, weight: .semibold))
                .foregroundStyle(WisprPalette.mutedForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .accessibilityAddTraits(.isHeader)
        }
        ForEach(section.options.indices, id: \.self) { offset in
            row(section.options[offset], index: first + offset)
                .id(first + offset)
        }
    }

    private func row(_ option: DropdownOption, index: Int) -> some View {
        Button { choose(index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(option.isSelected ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(WisprFonts.figtree(13, weight: option.isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    if let detail = option.detail {
                        Text(detail)
                            .font(WisprFonts.figtree(12))
                            .foregroundStyle(WisprPalette.mutedForeground)
                    }
                }
                Spacer(minLength: 12)
                if option.isRecommended { RecommendedTag() }
            }
            .foregroundStyle(WisprPalette.foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(highlighted == index ? WisprPalette.backgroundTertiary : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!option.isEnabled)
        .opacity(option.isEnabled ? 1 : 0.45)
        .onHover { inside in
            // Al moverse con las flechas la lista se desplaza bajo un ratón quieto: ese no cuenta.
            if inside, option.isEnabled, Date().timeIntervalSince(lastKey) > 0.3 { highlighted = index }
        }
        .accessibilityAddTraits(option.isSelected ? .isSelected : [])
        .accessibilityFocused($voiceOverIndex, equals: index)
    }

    private func choose(_ index: Int) {
        guard options.indices.contains(index), options[index].isEnabled else { return }
        presentation.close()
        options[index].action()
    }

    // MARK: Teclado

    /// `true` si el evento es para la lista. Fuera de ella no se desplaza nada mientras está abierta.
    private func handle(_ event: NSEvent, scroll: ScrollViewProxy) -> Bool {
        guard let window, event.window === window else { return false }
        if event.type == .scrollWheel { return !isHovering }
        // Los atajos de la app y los de VoiceOver siguen su camino.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let enabled = options.map(\.isEnabled)
        switch event.keyCode {
        case 53, 48: presentation.close() // Esc, tabulador
        case 36, 76: if let highlighted { choose(highlighted) } // Intro
        case 49 where typed.isEmpty: if let highlighted { choose(highlighted) } // Espacio
        case 125: highlight(DropdownCore.move(from: highlighted, by: 1, enabled: enabled), scroll)
        case 126: highlight(DropdownCore.move(from: highlighted, by: -1, enabled: enabled), scroll)
        case 115, 116: highlight(DropdownCore.move(from: nil, by: 1, enabled: enabled), scroll) // Inicio
        case 119, 121: highlight(DropdownCore.move(from: nil, by: -1, enabled: enabled), scroll) // Fin
        default: type(event.characters ?? "", enabled: enabled, scroll)
        }
        return true
    }

    private func highlight(_ index: Int?, _ scroll: ScrollViewProxy) {
        guard let index else { return }
        typed = ""
        show(index, scroll)
    }

    /// Escribir el principio de una opción salta a ella, como en cualquier lista del Mac.
    private func type(_ characters: String, enabled: [Bool], _ scroll: ScrollViewProxy) {
        guard characters.rangeOfCharacter(from: .alphanumerics.union(.whitespaces)) != nil else { return }
        typed = Date().timeIntervalSince(lastKey) < 1 ? typed + characters : characters
        if let index = DropdownCore.match(typed, titles: options.map(\.title), enabled: enabled) {
            show(index, scroll)
        }
        lastKey = Date()
    }

    private func show(_ index: Int, _ scroll: ScrollViewProxy) {
        lastKey = Date()
        highlighted = index
        voiceOverIndex = index
        scroll.scrollTo(index)
    }
}

/// La ventana en la que está la lista, para no quedarse con las teclas de otra.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
