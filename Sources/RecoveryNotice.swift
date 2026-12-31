import AppKit
import SwiftUI

/// Non-activating so dismissing the notice never changes the insertion target.
final class RecoveryNotice {
    private var panel: NSPanel?
    private var timeout: DispatchWorkItem?

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(_ title: String, recover: (() -> Void)? = nil, history: @escaping () -> Void) {
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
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
        panel.contentView = host
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.midX - 175, y: area.minY + 68,
                              width: 350, height: host.fittingSize.height), display: true)
        self.panel = panel
        panel.orderFrontRegardless()
        let timeout = DispatchWorkItem { [weak self] in self?.dismiss() }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (recover == nil ? 5 : 12), execute: timeout)
    }
}
