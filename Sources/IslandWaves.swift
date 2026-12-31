import AppKit
import AVFoundation
import SwiftUI
import os

/// Medidas de la isla grande de ondas, calcadas de la ventana de grabación de Superwhisper.
enum IslandWaves {
    static let size = CGSize(width: 429, height: 122)
    static let cornerRadius: CGFloat = 24
    static let barCount = 98
    static let barPitch: CGFloat = 4
    static let barWidth: CGFloat = 2
    static let minBarHeight: CGFloat = 2
    static let maxBarHeight: CGFloat = 50
    static let waveCenterY: CGFloat = 44
    static let footerHeight: CGFloat = 36
    static let footerInset: CGFloat = 7
    /// Cada cuánto cambia la forma y lo que tardan las barras en llegar a ella.
    static let refresh: TimeInterval = 0.1
}

/// Convierte el sonido del micro en la forma de la onda: 98 puntos repartidos por la última
/// décima de segundo. Con el pico de cada tramo, en vez de un punto, salen bloques macizos.
final class IslandWaveModel: Sendable {
    private struct State {
        var pending: [Float] = []
        var isListening = false
        var sink: (@Sendable ([Float]) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func onBars(_ sink: (@Sendable ([Float]) -> Void)?) {
        state.withLock { $0.sink = sink }
    }

    /// Deja la onda plana. Al procesar deja de escuchar, para que un trozo de audio
    /// que llegue tarde no la levante.
    func reset(listening: Bool) {
        let sink = state.withLock { state in
            state.pending.removeAll(keepingCapacity: true)
            state.isListening = listening
            return state.sink
        }
        sink?(Array(repeating: 0, count: IslandWaves.barCount))
    }

    func push(_ samples: [Float], sampleRate: Double) {
        let ready: (bars: [Float], sink: @Sendable ([Float]) -> Void)? = state.withLock { state in
            guard state.isListening, let sink = state.sink else { return nil }
            state.pending.append(contentsOf: samples)
            guard Double(state.pending.count) >= sampleRate * IslandWaves.refresh else { return nil }
            let bars = Self.bars(state.pending)
            state.pending.removeAll(keepingCapacity: true)
            return (bars, sink)
        }
        if let ready { ready.sink(ready.bars) }
    }

    /// La fuerza es fija, medida en Superwhisper con el mismo audio: si se adaptara al volumen,
    /// hablar flojo se vería igual que hablar fuerte y el ruido de fondo levantaría la onda.
    static func bars(_ samples: [Float]) -> [Float] {
        let count = IslandWaves.barCount
        guard samples.count >= count else { return Array(repeating: 0, count: count) }
        return (0..<count).map { index in
            let edge = min(1, (Float(min(index, count - 1 - index)) + 0.5) / 12)
            return min(1, max(0, abs(samples[index * samples.count / count]) - 0.002) * 50 * edge)
        }
    }
}

/// Las 98 barras. Core Animation las mueve de una forma a la siguiente, así que la app solo
/// trabaja diez veces por segundo.
final class IslandWaveLayerView: NSView {
    private var bars: [CALayer] = []
    private let model: IslandWaveModel

    init(model: IslandWaveModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        bars = (0..<IslandWaves.barCount).map { index in
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.bounds = CGRect(x: 0, y: 0, width: IslandWaves.barWidth, height: IslandWaves.minBarHeight)
            bar.position = CGPoint(
                x: CGFloat(index) * IslandWaves.barPitch + IslandWaves.barWidth / 2,
                y: IslandWaves.maxBarHeight / 2
            )
            bar.opacity = 0.4
            layer?.addSublayer(bar)
            return bar
        }
        model.onBars { [weak self] levels in
            DispatchQueue.main.async { self?.show(levels) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var color: CGColor = .black {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bars.forEach { $0.backgroundColor = color }
            CATransaction.commit()
        }
    }

    func show(_ levels: [Float]) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(IslandWaves.refresh)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        for (bar, level) in zip(bars, levels) {
            let height = max(IslandWaves.minBarHeight, IslandWaves.maxBarHeight * CGFloat(level))
            bar.bounds.size.height = height
            bar.opacity = 0.4 + 0.6 * pow(level, 0.8)
        }
        CATransaction.commit()
    }
}

private struct IslandWaveView: NSViewRepresentable {
    let model: IslandWaveModel
    let dark: Bool

    func makeNSView(context: Context) -> IslandWaveLayerView {
        let view = IslandWaveLayerView(model: model)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: IslandWaveLayerView, context: Context) {
        view.color = dark ? .white : .black
    }
}

/// La isla grande: la onda arriba y, debajo, cómo parar o cancelar.
struct IslandWavesChip: View {
    @ObservedObject var state: RecordingOverlayState
    let dark: Bool
    let onStop: () -> Void
    let onCancel: () -> Void

    private var isToggle: Bool { state.recordingTriggerMode == .toggle }
    private var secondary: Color { dark ? .white.opacity(0.55) : .black.opacity(0.45) }

    var body: some View {
        VStack(spacing: 0) {
            IslandWaveView(model: state.waves, dark: dark)
                .frame(
                    width: CGFloat(IslandWaves.barCount - 1) * IslandWaves.barPitch + IslandWaves.barWidth,
                    height: IslandWaves.maxBarHeight
                )
                .padding(.top, IslandWaves.waveCenterY - IslandWaves.maxBarHeight / 2)
            Spacer(minLength: 0)
            footer
        }
        .frame(width: IslandWaves.size.width, height: IslandWaves.size.height)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if state.phase == .transcribing {
                IslandSpinner()
                    .colorMultiply(dark ? .white : .black)
            } else if state.isCommandMode {
                Image(systemName: "pencil").font(.system(size: 13, weight: .semibold))
            } else {
                Image(systemName: "waveform").font(.system(size: 14, weight: .semibold))
            }
            if state.phase == .recording, state.showsRecordingTimer, let start = state.recordingStartedAt {
                IslandElapsedTimeView(start: start)
            }
            Spacer(minLength: 0)
            if state.phase == .recording {
                if isToggle {
                    Button(action: onStop) { hint("Parar", key: state.stopShortcutLabel) }
                        .buttonStyle(.plain).help("Terminar y pegar")
                    Button(action: onCancel) { hint("Cancelar", key: "esc") }
                        .buttonStyle(.plain).help("Cancelar")
                } else {
                    hint("Suelta para parar", key: state.stopShortcutLabel)
                }
            }
        }
        .foregroundStyle(secondary)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: IslandWaves.footerHeight)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 8, bottomLeadingRadius: 17,
                bottomTrailingRadius: 17, topTrailingRadius: 8, style: .circular
            )
                .fill(dark ? Color.white.opacity(0.13) : Color(white: 0.957))
        )
        .padding(.horizontal, IslandWaves.footerInset)
        .padding(.bottom, IslandWaves.size.height - 116)
    }

    private func hint(_ title: String, key: String) -> some View {
        HStack(spacing: 7) {
            Text(title).font(WisprFonts.figtree(13))
            if !key.isEmpty {
                Text(key)
                    .font(WisprFonts.figtree(11, weight: .semibold))
                    .foregroundStyle(dark ? Color.white.opacity(0.9) : Color.black.opacity(0.85))
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(dark ? Color.white.opacity(0.16) : Color(white: 0.863)))
            }
        }
        .lineLimit(1)
        .contentShape(Rectangle())
    }
}
