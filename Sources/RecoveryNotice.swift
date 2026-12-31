import SwiftUI

struct RecoveryNotice: Identifiable {
    let id = UUID()
    let title: String
    var action: (() -> Void)?
    var history: (() -> Void)?
    var processingItem: UUID?

    var compact: Bool { history == nil && processingItem == nil }
    var duration: Double { processingItem != nil ? 60 : (compact || action == nil ? 5 : 12) }
    var radius: CGFloat { processingItem == nil ? 24 : 15 }
    var size: CGSize {
        if processingItem != nil { return CGSize(width: 84, height: 30) }
        if compact { return CGSize(width: 230, height: 48) }
        return CGSize(width: 370, height: action == nil ? 116 : 148)
    }
}

struct RecoveryContent: View {
    let notice: RecoveryNotice
    let close: () -> Void
    let isCurrent: () -> Bool
    @State private var progress: CGFloat = 0
    @State private var revealed = false
    @State private var inside = false
    @State private var hovering = false
    @State private var accepted = false
    private let ivory = Color(red: 0.92, green: 0.91, blue: 0.88)

    var body: some View {
        Group {
            if notice.processingItem != nil {
                HStack(spacing: 8) {
                    IslandWaveformView(levels: Array(repeating: 0, count: 10), isProcessing: true, isVertical: false)
                    IslandSpinner()
                }.accessibilityLabel("Transcribiendo")
            } else if notice.compact {
                compact
            } else {
                expanded
            }
        }
        .font(WisprFonts.figtree(14, weight: .medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .frame(width: notice.size.width, height: notice.size.height)
        .clipShape(RoundedRectangle(cornerRadius: notice.radius, style: .circular))
        .onHover { inside = $0 }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(notice.compact ? 450 : 160))
                withAnimation(.easeOut(duration: 0.26)) { revealed = true }
                let clock = ContinuousClock()
                var previous = clock.now
                var elapsed = 0.0
                while elapsed < notice.duration {
                    try await Task.sleep(for: .milliseconds(notice.processingItem == nil ? 33 : 1000))
                    let now = clock.now
                    if !(notice.compact ? hovering : inside) && !accepted {
                        let delta = previous.duration(to: now).components
                        elapsed += Double(delta.seconds) + Double(delta.attoseconds) / 1e18
                        progress = min(1, elapsed / notice.duration)
                    }
                    previous = now
                }
                close()
            } catch { return }
        }
        .task(id: accepted) {
            guard accepted else { return }
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            if isCurrent() { notice.action?() }
        }
    }

    private var compact: some View {
        HStack(spacing: 0) {
            Text(notice.title).lineLimit(1).fixedSize().blur(radius: revealed ? 0 : 3)
            Spacer(minLength: 0)
            Button {
                guard !accepted else { return }
                accepted = true
            } label: {
                Text("Deshacer")
                    .font(WisprFonts.figtree(13.5))
                    .lineLimit(1).fixedSize()
                    .blur(radius: revealed ? 0 : 5)
                    .opacity(accepted ? 0 : 1)
                    .overlay { if accepted { Image(systemName: "checkmark") } }
                    .padding(.horizontal, 7)
                    .frame(height: 32)
                    .background(.white.opacity(hovering ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 8))
            }.onHover { hovering = $0 }
        }
        .padding(.leading, 14).padding(.trailing, 12)
        .frame(height: 48)
        .background(Color(white: 0.09))
        .overlay(alignment: .bottom) {
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.18))
                Rectangle().fill(ivory).scaleEffect(x: progress, anchor: .leading)
            }
            .frame(height: 3).padding(.horizontal, 12)
        }
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if notice.action != nil {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(Color(red: 0.99, green: 0.79, blue: 0.29))
                }
                Text(notice.action == nil ? notice.title : "Puedes recuperar el dictado cancelado")
                    .font(WisprFonts.figtree(14, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.9)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .frame(width: 30, height: 30)
                        .overlay {
                            Circle().inset(by: 0.5).trim(from: 0, to: 1 - progress)
                                .stroke(.white.opacity(0.5), lineWidth: 1)
                                .rotationEffect(.degrees(-90))
                        }
                        .contentShape(Circle())
                }.accessibilityLabel("Cerrar")
            }
            if notice.action != nil {
                Text("El audio se ha guardado en el historial.")
                    .foregroundStyle(.white.opacity(0.62)).padding(.top, 12)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Spacer()
                if let action = notice.action { actionButton("Recuperar", action) }
                if let history = notice.history {
                    actionButton("Abrir historial") { close(); history() }
                }
            }
        }.padding(20)
    }

    private func actionButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(WisprFonts.figtree(14, weight: .semibold))
                .foregroundStyle(.black).padding(.horizontal, 12).frame(height: 32)
                .background(ivory, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
