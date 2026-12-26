import SwiftUI
import AppKit

/// Graba un atajo: escucha el teclado y guarda la última combinación hasta que se confirma.
final class ShortcutCapture: ObservableObject {
    @Published private(set) var binding: ShortcutBinding?

    private var backend: LocalShortcutCaptureBackend?
    private var inputState = ShortcutInputState()
    private var completion: ((ShortcutBinding?) -> Void)?

    /// `completion` recibe el atajo confirmado, o `nil` si no se llegó a pulsar ninguno.
    func start(completion: @escaping (ShortcutBinding?) -> Void) {
        stop()
        self.completion = completion

        let backend = LocalShortcutCaptureBackend()
        backend.onInputEvent = { [weak self] inputEvent in
            guard let self else { return }
            self.inputState = ShortcutMatcher.reduce(
                state: self.inputState,
                event: inputEvent,
                configuration: .disabled
            ).state

            guard case .modifierChanged(let keyCode, _) = inputEvent else { return }
            if let binding = ShortcutBinding.fromModifierKeyCode(
                keyCode,
                pressedModifierKeyCodes: self.inputState.pressedModifierKeyCodes,
                allowBareModifier: true
            ) {
                self.binding = binding
            }
        }
        backend.onKeyDownEvent = { [weak self] event in
            guard let self else { return }
            // Con algo ya grabado, Intro y Esc lo guardan; sin nada, son teclas como las demás.
            if self.binding != nil, [36, 76, 53].contains(event.keyCode) {
                self.finish()
                return
            }
            guard !ShortcutBinding.modifierKeyCodes.contains(event.keyCode),
                  let binding = ShortcutBinding.from(
                      event: event,
                      pressedModifierKeyCodes: self.inputState.pressedModifierKeyCodes
                  ) else { return }
            self.binding = binding
        }
        backend.start()
        self.backend = backend
    }

    func finish() {
        let binding = binding, completion = completion
        stop()
        completion?(binding)
    }

    func stop() {
        backend?.stop()
        backend = nil
        inputState = ShortcutInputState()
        binding = nil
        completion = nil
    }
}

struct ShortcutRoleSection: View {
    @EnvironmentObject var appState: AppState
    let role: ShortcutRole
    let selection: ShortcutBinding
    let validationMessage: String?
    @Binding var isCapturing: Bool
    let onSelect: (ShortcutBinding) -> Void

    private var recommended: ShortcutBinding { RecommendedSettings.shortcut(for: role) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(role.title)
                .font(.subheadline.weight(.semibold))

            VStack(spacing: 6) {
                ShortcutPresetRow(
                    title: "Disabled",
                    isSelected: selection.isDisabled,
                    isRecommended: recommended.isDisabled,
                    action: { onSelect(.disabled) }
                )

                ForEach(ShortcutPreset.allCases) { preset in
                    ShortcutPresetRow(
                        title: preset.title,
                        isSelected: selection == preset.binding,
                        isRecommended: recommended == preset.binding,
                        action: { onSelect(preset.binding) }
                    )
                }

                if recommended.isCustom, recommended != appState.savedCustomShortcut(for: role) {
                    ShortcutPresetRow(
                        title: recommended.displayName,
                        isSelected: selection == recommended,
                        isRecommended: true,
                        action: { onSelect(recommended) }
                    )
                }

                ShortcutCaptureRow(
                    savedBinding: appState.savedCustomShortcut(for: role),
                    isSelected: selection.isCustom,
                    isRecommended: recommended.isCustom && recommended == appState.savedCustomShortcut(for: role),
                    isCapturing: $isCapturing,
                    onSelectSaved: onSelect,
                    onCapture: onSelect
                )
            }

            if let validationMessage, !validationMessage.isEmpty {
                Label(validationMessage, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct ShortcutPresetRow: View {
    let title: String
    let isSelected: Bool
    let isRecommended: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? .blue : .secondary)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if isRecommended { RecommendedTag() }
            }
            .padding(12)
            .background(isSelected ? Color.blue.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct ShortcutCaptureRow: View {
    let savedBinding: ShortcutBinding?
    let isSelected: Bool
    let isRecommended: Bool
    @Binding var isCapturing: Bool
    let onSelectSaved: (ShortcutBinding) -> Void
    let onCapture: (ShortcutBinding) -> Void

    @StateObject private var capture = ShortcutCapture()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    if let savedBinding {
                        onSelectSaved(savedBinding)
                    } else if !isCapturing {
                        startCapture()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : (savedBinding == nil ? "plus.circle" : "circle"))
                            .foregroundStyle(isSelected ? .blue : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayedBindingName)
                                .font(displayedBindingUsesMonospace ? .system(.body, design: .monospaced).weight(.semibold) : .body)
                                .foregroundStyle(.primary)
                            Text(displayedBindingSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()
                        if isRecommended { RecommendedTag() }
                    }
                    .padding(12)
                    .background(isSelected ? Color.blue.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isCapturing)

                Button(isCapturing ? "Done" : "Record…") {
                    if isCapturing {
                        capture.finish()
                    } else {
                        startCapture()
                    }
                }
                .buttonStyle(.bordered)

                if isCapturing {
                    Button("Cancel") {
                        cancelCapture()
                    }
                    .buttonStyle(.plain)
                }
            }

            if isCapturing {
                Label(
                    capture.binding == nil
                        ? "Press and hold the shortcut you want."
                        : "Press Esc or Enter to save.",
                    systemImage: "keyboard"
                )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
            }
        }
        .onDisappear {
            cancelCapture()
        }
    }

    private func startCapture() {
        isCapturing = true
        capture.start { binding in
            if let binding { onCapture(binding) }
            isCapturing = false
        }
    }

    private func cancelCapture() {
        capture.stop()
        isCapturing = false
    }

    private var displayedBindingName: String {
        if let binding = capture.binding {
            binding.displayName
        } else if let savedBinding {
            savedBinding.displayName
        } else {
            "Custom Shortcut"
        }
    }

    private var displayedBindingSubtitle: String {
        if isCapturing {
            return capture.binding == nil ? "Recording shortcut…" : "Recorded shortcut"
        }
        return savedBinding == nil ? "Record any key combo." : "Saved custom shortcut"
    }

    private var displayedBindingUsesMonospace: Bool {
        capture.binding != nil || savedBinding != nil
    }
}
