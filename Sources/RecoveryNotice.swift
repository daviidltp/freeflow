import AppKit
import SwiftUI

/// Non-activating so dismissing the notice never changes the insertion target.
final class RecoveryNotice {
    private var panel: NSPanel?
    private var processingItem: UUID?
    private var timeout: DispatchWorkItem?

    func dismiss() {
        processingItem = nil
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(_ title: String, recover: (() -> Void)? = nil, history: @escaping () -> Void) {
        present(seconds: recover == nil ? 5 : 12, content: VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(WisprFonts.figtree(14, weight: .semibold))
                Spacer()
                Button { [weak self] in self?.dismiss() } label: {
                    Image(systemName: "xmark.circle").padding(3)
                }.buttonStyle(.plain).accessibilityLabel("Cerrar")
            }
            if recover != nil {
                Text("Audio guardado en el historial. Al recuperarlo se copiará el texto.")
                    .font(WisprFonts.figtree(13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Abrir historial") { [weak self] in self?.dismiss(); history() }
                if let recover {
                    Button("Recuperar") { [weak self] in self?.dismiss(); recover() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(16).frame(width: 350)
         .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)))
    }

    static let progressSize = CGSize(width: 132, height: 32)

    func showProgress(at frame: NSRect, itemID: UUID) {
        present(seconds: 60, frame: frame, content: HStack(spacing: 8) {
            ProgressView().controlSize(.small).colorScheme(.dark)
            Text("Transcribiendo").font(WisprFonts.figtree(13)).foregroundStyle(.white)
        }.frame(width: frame.width, height: frame.height).background(.black, in: Capsule()))
        processingItem = itemID
        panel?.ignoresMouseEvents = true
    }

    func endProgress(itemID: UUID) {
        if processingItem == itemID { dismiss() }
    }

    static let undoSize = CGSize(width: 276, height: 44)

    func showUndo(at frame: NSRect, undo: @escaping () -> Void) {
        let duration = 5.0
        present(seconds: duration, frame: frame, content: UndoDictationView(
            duration: duration, undo: { [weak self] in self?.dismiss(); undo() },
            close: { [weak self] in self?.dismiss() }
        ))
    }

    private func present<Content: View>(seconds: Double, frame: NSRect? = nil, content: Content) {
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = frame == nil ? .popUpMenu : NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let host = IslandHostingView(rootView: content)
        panel.contentView = host
        let area = screen.visibleFrame
        panel.setFrame(frame ?? NSRect(x: area.midX - 175, y: area.minY + 68,
                              width: 350, height: host.fittingSize.height), display: true)
        self.panel = panel
        panel.orderFrontRegardless()
        let timeout = DispatchWorkItem { [weak self] in self?.dismiss() }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }
}

private struct UndoDictationView: View {
    let duration: Double
    let undo: () -> Void
    let close: () -> Void
    @State private var elapsed = false

    var body: some View {
        HStack(spacing: 10) {
            Text("Dictado cancelado")
            Button(action: undo) {
                Text("Deshacer")
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.white.opacity(0.15), in: Capsule())
                    .contentShape(Capsule())
            }.help("Recuperar el texto y pegarlo si el campo sigue disponible")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24).background(.white.opacity(0.12), in: Circle())
            }.accessibilityLabel("Cerrar")
        }
        .buttonStyle(.plain)
        .font(WisprFonts.figtree(13, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: RecoveryNotice.undoSize.width, height: RecoveryNotice.undoSize.height)
        .background(Color.black)
        .overlay(alignment: .bottom) {
            Capsule().fill(.white).frame(height: 2)
                .scaleEffect(x: elapsed ? 0 : 1, anchor: .leading)
                .padding(.horizontal, 18).padding(.bottom, 2)
        }
        .clipShape(Capsule())
        .onAppear { withAnimation(.linear(duration: duration)) { elapsed = true } }
    }
}
