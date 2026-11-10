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
                if model.menuOpen {
                    MenuPanel(model: model)
                } else {
                    VStack(spacing: 0) {
                        TopBar(model: model)
                        KeyArea(model: model)
                    }
                }
            }
        }
        .padding(.top, 4)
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
            Button { model.menuOpen = true } label: {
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
                    let wobble = 0.6 + 0.4 * sin(t * 7 + Double(index) * 1.3)
                    // Siempre se mueve un poco al escuchar, y crece con la voz.
                    let height = active ? max(6, (10 + 46 * level) * shape * wobble) : 6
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

private struct KeyArea: UIViewRepresentable {
    @ObservedObject var model: KeyboardModel

    func makeUIView(context: Context) -> KeyGridView {
        let view = KeyGridView()
        view.model = model
        return view
    }

    func updateUIView(_ view: KeyGridView, context: Context) {
        view.model = model
        view.configure(mode: model.mode, symbolsPage: model.symbolsPage, expanded: model.expanded,
                       shift: model.shift, showsGlobe: model.showsGlobe)
    }
}

// MARK: - Menú (como el de Wispr Flow)

private struct MenuPanel: View {
    @ObservedObject var model: KeyboardModel
    @State private var page = 0

    var body: some View {
        let cards = StatCards.items(DictationHistory.stats)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                circleButton("xmark") { model.menuOpen = false }
                Spacer()
                Button { model.menuOpen = false } label: {
                    Text("ABC")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(KeyColors.pillText)
                        .frame(width: 52, height: 42)
                        .background(KeyColors.pill, in: Circle())
                }
                circleButton("gearshape") { model.openApp() }
                Toggle("", isOn: Binding(get: { model.sessionAlive }, set: { model.setSession($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Color(red: 0.18, green: 0.45, blue: 0.40))
                    .padding(.horizontal, 10)
                    .frame(height: 42)
                    .background(KeyColors.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(.horizontal, 8)
            .frame(height: 52)

            TabView(selection: $page) {
                ForEach(cards.indices, id: \.self) { index in
                    VStack(spacing: 8) {
                        Text(cards[index].big)
                            .font(.custom("EB Garamond", size: 54))
                            .foregroundStyle(cards[index].orange ? Color(red: 0.95, green: 0.70, blue: 0.40) : Color(red: 0.23, green: 0.62, blue: 0.48))
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text(cards[index].small)
                            .font(.system(size: 16))
                            .foregroundStyle(KeyColors.text)
                    }
                    .padding(.horizontal, 16)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 7) {
                ForEach(cards.indices, id: \.self) { index in
                    Circle()
                        .fill(index == page ? KeyColors.text : KeyColors.text.opacity(0.3))
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.bottom, 10)
        }
    }

    private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(KeyColors.pillText)
                .frame(width: 42, height: 42)
                .background(KeyColors.pill, in: Circle())
        }
    }
}
