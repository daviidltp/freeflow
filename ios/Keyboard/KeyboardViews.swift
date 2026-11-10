import SwiftUI
import UIKit

private enum KeyColors {
    static let key = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let special = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.27, alpha: 1) : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1) })
    static let text = Color(UIColor { $0.userInterfaceStyle == .dark ? .white : .black })
    static let pill = Color(UIColor { $0.userInterfaceStyle == .dark ? .white : .white })
    static let pillText = Color.black
    static let muted = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.35, alpha: 1) : UIColor(white: 0.8, alpha: 1) })
}

struct KeyboardRootView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            switch model.state {
            case .listening, .processing:
                ListeningPanel(model: model)
            case .idle, .error:
                VStack(spacing: 8) {
                    TopBar(model: model)
                    KeyArea(model: model)
                }
            }
        }
        .padding(.horizontal, 3)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: model.state)
        .animation(.easeInOut(duration: 0.2), value: model.message)
    }
}

// MARK: - Barra de arriba

private struct TopBar: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        HStack(spacing: 10) {
            Button(action: model.openApp) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 40, height: 40)
            }
            if model.canUndo {
                Button(action: model.undo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 36, height: 40)
                }
            }
            if let message = model.message {
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(KeyColors.text.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
            } else {
                Spacer()
            }
            if model.sessionAlive {
                StyleMenu(model: model)
                Button(action: model.startTapped) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(KeyColors.pillText)
                        .frame(width: 42, height: 42)
                        .background(KeyColors.pill, in: Circle())
                }
            } else {
                Button(action: model.startTapped) {
                    HStack(spacing: 8) {
                        Text("Dictar").font(.system(size: 17, weight: .medium))
                        BarsMark().frame(width: 20, height: 18)
                    }
                    .foregroundStyle(KeyColors.pillText)
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .background(KeyColors.pill, in: Capsule())
                }
            }
        }
        .foregroundStyle(KeyColors.text)
        .padding(.horizontal, 6)
        .frame(height: 48)
    }
}

private struct StyleMenu: View {
    @ObservedObject var model: KeyboardModel
    var dimmed = false

    var body: some View {
        Menu {
            ForEach(KeyboardStyle.allCases, id: \.self) { style in
                Button {
                    model.choose(style)
                } label: {
                    if style == model.style { Label(style.title, systemImage: "checkmark") } else { Text(style.title) }
                }
            }
        } label: {
            Text(model.style.title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(dimmed ? KeyColors.text.opacity(0.35) : KeyColors.pillText)
                .padding(.horizontal, 18)
                .frame(height: 42)
                .background(dimmed ? KeyColors.muted.opacity(0.5) : KeyColors.pill, in: Capsule())
        }
        .disabled(dimmed)
    }
}

private struct BarsMark: View {
    private let bars: [CGFloat] = [0.55, 0.85, 0.45, 1, 0.65]
    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: geo.size.width * 0.1) {
                ForEach(bars.indices, id: \.self) { index in
                    Capsule().frame(width: geo.size.width * 0.12, height: geo.size.height * bars[index])
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - Escuchando

private struct ListeningPanel: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: model.cancelTapped) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(KeyColors.text)
                        .frame(width: 42, height: 42)
                        .background(KeyColors.special, in: Circle())
                }
                Spacer()
                StyleMenu(model: model, dimmed: true)
                Button(action: model.finishTapped) {
                    Group {
                        if model.state == .processing {
                            ProgressView().tint(KeyColors.pillText)
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 18, weight: .bold))
                        }
                    }
                    .foregroundStyle(KeyColors.pillText)
                    .frame(width: 42, height: 42)
                    .background(KeyColors.pill.opacity(model.state == .processing ? 0.6 : 1), in: Circle())
                }
                .disabled(model.state == .processing)
            }
            .padding(.horizontal, 6)
            .frame(height: 48)

            Spacer()
            Waveform(level: model.level, active: model.state == .listening)
                .frame(height: 56)
            VStack(spacing: 2) {
                Text(model.state == .processing ? "Procesando" : "Escuchando")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.state == .processing ? KeyColors.text.opacity(0.5) : KeyColors.text)
                if model.state == .listening {
                    Text("Micrófono del iPhone").font(.system(size: 14)).foregroundStyle(KeyColors.text.opacity(0.85))
                }
            }
            .padding(.top, 12)
            if let message = model.message {
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(KeyColors.text.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
            }
            Spacer()
            Spacer()
        }
    }
}

private struct Waveform: View {
    let level: Double
    let active: Bool
    private let count = 11
    @State private var phase = 0.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { index in
                    let center = abs(Double(index) - Double(count - 1) / 2) / (Double(count - 1) / 2)
                    let shape = 1 - center * 0.55
                    let wobble = 0.75 + 0.25 * sin(t * 9 + Double(index) * 1.3)
                    let height = active ? max(6, 56 * level * shape * wobble) : 6
                    Capsule()
                        .fill(KeyColors.text.opacity(active ? 1 : 0.4))
                        .frame(width: 5, height: height)
                }
            }
            .animation(.easeOut(duration: 0.08), value: level)
        }
    }
}

// MARK: - Teclas

/// Teclado completo (QWERTY con Ñ) o reducido (solo puntuación), como el de Granola.
private struct KeyArea: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 10) {
                if model.mode == .symbols {
                    SymbolRows(model: model)
                } else if model.expanded {
                    LetterRows(model: model)
                } else {
                    CompactRow(model: model)
                }
                BottomRow(model: model)
            }
            if let variants = model.accentVariants {
                AccentStrip(variants: variants, model: model)
            }
        }
        .padding(.horizontal, 3)
    }
}

private struct LetterRows: View {
    @ObservedObject var model: KeyboardModel
    private let rows = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l", "ñ"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    var body: some View {
        GeometryReader { geo in
            // Todas las letras miden lo mismo, como en el teclado de Apple.
            let keyWidth = (geo.size.width - 9 * 6) / 10
            VStack(spacing: 10) {
                letterRow(rows[0], width: keyWidth)
                letterRow(rows[1], width: keyWidth)
                HStack(spacing: 0) {
                    ShiftKey(model: model).frame(width: keyWidth * 1.3)
                    Spacer(minLength: 6)
                    letterRow(rows[2], width: keyWidth)
                    Spacer(minLength: 6)
                    DeleteKey(model: model, width: keyWidth * 1.3)
                }
            }
        }
        .frame(height: 3 * 44 + 2 * 10)
    }

    private func letterRow(_ keys: [String], width: CGFloat) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                let shown = model.isUppercase ? key.uppercased() : key
                CharacterKey(text: shown, onLongPress: KeyboardModel.accents[key].map { variants in
                    { model.accentVariants = variants.map { model.isUppercase ? $0.uppercased() : $0 } }
                }) {
                    model.typeLetter(shown)
                }
                .frame(width: width)
            }
        }
    }
}

private struct CompactRow: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        HStack(spacing: 6) {
            ShiftKey(model: model).frame(width: 48)
            ForEach(["@", ".", ",", "?", "!", "'"], id: \.self) { key in
                CharacterKey(text: key) { model.type(key) }
            }
            DeleteKey(model: model)
        }
    }
}

private struct SymbolRows: View {
    @ObservedObject var model: KeyboardModel
    private let pages: [[[String]]] = [
        [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
         ["-", "/", ":", ";", "(", ")", "€", "&", "@", "\""],
         [".", ",", "?", "!", "'"]],
        [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
         ["_", "\\", "|", "~", "<", ">", "$", "£", "¥", "•"],
         [".", ",", "?", "!", "'"]],
    ]

    var body: some View {
        let page = pages[model.symbolsPage]
        VStack(spacing: 10) {
            row(page[0])
            row(page[1])
            HStack(spacing: 6) {
                SpecialKey(label: model.symbolsPage == 0 ? "#+=" : "123", width: 48) {
                    model.symbolsPage = 1 - model.symbolsPage
                }
                Spacer(minLength: 6)
                ForEach(page[2], id: \.self) { key in
                    CharacterKey(text: key) { model.type(key) }.frame(width: 44)
                }
                Spacer(minLength: 6)
                DeleteKey(model: model)
            }
        }
    }

    private func row(_ keys: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                CharacterKey(text: key) { model.type(key) }
            }
        }
    }
}

private struct BottomRow: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        HStack(spacing: 6) {
            SpecialKey(label: model.mode == .symbols ? "ABC" : "123", width: 50) {
                model.mode = model.mode == .symbols ? .letters : .symbols
                model.symbolsPage = 0
            }
            SpecialKey(systemImage: model.showsGlobe ? "globe" : "face.smiling", width: 44, action: model.nextKeyboard)
            SpecialKey(systemImage: model.expanded ? "keyboard.chevron.compact.down" : "keyboard", width: 44) {
                model.toggleExpanded()
            }
            CharacterKey(text: "", isSpace: true) { model.space() }
            SpecialKey(systemImage: "return.left", width: 76, action: model.returnKey)
        }
    }
}

/// Fila con las variantes con tilde de una letra mantenida.
private struct AccentStrip: View {
    let variants: [String]
    @ObservedObject var model: KeyboardModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(variants, id: \.self) { variant in
                Button {
                    model.typeLetter(variant)
                    model.accentVariants = nil
                } label: {
                    Text(variant)
                        .font(.system(size: 24))
                        .foregroundStyle(KeyColors.text)
                        .frame(width: 44, height: 46)
                        .background(KeyColors.key, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Button { model.accentVariants = nil } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KeyColors.text)
                    .frame(width: 36, height: 46)
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .background(KeyColors.special, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
    }
}

private struct ShiftKey: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        let icon: String = switch model.shift {
        case .off: "shift"
        case .once: "shift.fill"
        case .locked: "capslock.fill"
        }
        Image(systemName: icon)
            .font(.system(size: 18))
            .foregroundStyle(KeyColors.text)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(KeyColors.special, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.shift = .locked }
            .onTapGesture { model.toggleShift() }
    }
}

private struct CharacterKey: View {
    let text: String
    var isSpace = false
    var onLongPress: (() -> Void)? = nil
    let action: () -> Void
    @State private var pressed = false
    @State private var longPressFired = false
    @State private var longPressTask: Task<Void, Never>?

    var body: some View {
        Text(text)
            .font(.system(size: isSpace ? 16 : 23))
            .foregroundStyle(KeyColors.text)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(pressed ? KeyColors.special : KeyColors.key, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        longPressFired = false
                        if let onLongPress {
                            longPressTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                guard !Task.isCancelled else { return }
                                longPressFired = true
                                onLongPress()
                            }
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        longPressTask?.cancel()
                        if !longPressFired { action() }
                    }
            )
    }
}

private struct SpecialKey: View {
    var label: String? = nil
    var systemImage: String? = nil
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 18)) }
                else { Text(label ?? "").font(.system(size: 16)) }
            }
            .foregroundStyle(KeyColors.text)
            .frame(width: width, height: 44)
            .background(KeyColors.special, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
        }
        .buttonStyle(.plain)
    }
}

/// Borrar: un toque borra uno; mantenido, borra seguido.
private struct DeleteKey: View {
    @ObservedObject var model: KeyboardModel
    var width: CGFloat = 48
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18))
            .foregroundStyle(KeyColors.text)
            .frame(width: width, height: 44)
            .background(KeyColors.special, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard repeatTask == nil else { return }
                        model.deleteBackward()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            while !Task.isCancelled {
                                model.deleteBackward()
                                try? await Task.sleep(nanoseconds: 90_000_000)
                            }
                        }
                    }
                    .onEnded { _ in
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
            )
    }
}
