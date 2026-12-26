import SwiftUI

/// A reusable dropdown for selecting a model from predefined options,
/// or providing a custom model string if "Custom..." is chosen.
struct ModelDropdownView: View {
    let title: String
    let subtitle: String?
    let predefinedModels: [String]
    let recommendedModel: String
    let defaultModel: String
    
    @Binding var textDraft: String
    let onCommit: () -> Void
    let onReset: () -> Void
    
    @State private var isCustom: Bool = false
    @FocusState private var isEditingCustom: Bool
    
    private var effectiveSelection: Binding<String> {
        Binding(
            get: {
                if predefinedModels.contains(textDraft) && !isCustom {
                    return textDraft
                } else {
                    return "Custom..."
                }
            },
            set: { newValue in
                if newValue == "Custom..." {
                    isCustom = true
                    if predefinedModels.contains(textDraft) {
                        textDraft = ""
                    }
                } else {
                    isCustom = false
                    textDraft = newValue
                    onCommit()
                }
            }
        )
    }
    
    private func option(_ model: String) -> DropdownOption {
        DropdownOption(
            title: model,
            isSelected: effectiveSelection.wrappedValue == model,
            isRecommended: model == recommendedModel
        ) { effectiveSelection.wrappedValue = model }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
            
            HStack(spacing: 8) {
                Dropdown(title, value: effectiveSelection.wrappedValue, style: .field, sections: [
                    DropdownSection(options: predefinedModels.map(option)),
                    DropdownSection(options: [option("Custom...")]),
                ])
                
                if effectiveSelection.wrappedValue == "Custom..." {
                    TextField(defaultModel, text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isEditingCustom)
                        .onSubmit {
                            onCommit()
                        }
                        .onChange(of: isEditingCustom) { isEditing in
                            if !isEditing {
                                onCommit()
                            }
                        }
                }
                
                Button("Reset to Default") {
                    isCustom = false
                    onReset()
                }
                .font(.caption)
            }
            
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if !predefinedModels.contains(textDraft) && !textDraft.isEmpty {
                isCustom = true
            }
        }
        .onChange(of: textDraft) { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                isCustom = !predefinedModels.contains(trimmed)
            }
        }
    }
}
