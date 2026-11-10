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
                VStack(spacing: 6) {
                    TopBar(model: model)
                    SymbolKeys(model: model)
                }
            }
        }
        .padding(.horizontal, 3)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            if let message = model.message {
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.85), in: Capsule())
                    .padding(.top, 4)
                    .transition(.opacity)
            }
        }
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
            Spacer()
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
                        Text("Start").font(.system(size: 17, weight: .medium))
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
                Text(model.state == .processing ? "Processing" : "Listening")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.state == .processing ? KeyColors.text.opacity(0.5) : KeyColors.text)
                if model.state == .listening {
                    Text("iPhone microphone").font(.system(size: 14)).foregroundStyle(KeyColors.text.opacity(0.85))
                }
            }
            .padding(.top, 12)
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

private struct SymbolKeys: View {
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
        VStack(spacing: 9) {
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
            HStack(spacing: 6) {
                if model.showsGlobe {
                    SpecialKey(systemImage: "globe", width: 44, action: model.nextKeyboard)
                }
                SpecialKey(label: "ABC", width: 72, action: model.nextKeyboard)
                CharacterKey(text: "FreeFlow", isSpace: true) { model.type(" ") }
                SpecialKey(systemImage: "return.left", width: 72, action: model.returnKey)
            }
        }
        .padding(.horizontal, 3)
    }

    private func row(_ keys: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                CharacterKey(text: key) { model.type(key) }
            }
        }
    }
}

private struct CharacterKey: View {
    let text: String
    var isSpace = false
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        Text(text)
            .font(.system(size: isSpace ? 16 : 22))
            .foregroundStyle(KeyColors.text)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(pressed ? KeyColors.special : KeyColors.key, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressed { pressed = true } }
                    .onEnded { _ in pressed = false; action() }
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
            .frame(width: width, height: 42)
            .background(KeyColors.special, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
        }
        .buttonStyle(.plain)
    }
}

/// Borrar: un toque borra uno; mantenido, borra seguido.
private struct DeleteKey: View {
    @ObservedObject var model: KeyboardModel
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 18))
            .foregroundStyle(KeyColors.text)
            .frame(width: 48, height: 42)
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
