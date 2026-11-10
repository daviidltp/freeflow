import SwiftUI

struct StyleScreen: View {
    @State private var style = KeyboardStyle.current
    @State private var choosing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                (Text("Your ").foregroundColor(Palette.foreground) + Text("default style").foregroundColor(Palette.accent))
                    .font(Fonts.serif(34))
                    .padding(.top, 20)
                Text("FreeFlow will use this style for all your dictations. You can change it anytime from the keyboard.")
                    .font(Fonts.sans(15))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 10)
                Button { choosing = true } label: {
                    StyleCard(style: style, selected: false, showsChevron: true)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 110)
        }
        .sheet(isPresented: $choosing) {
            StylePicker(current: style) { picked in
                style = picked
                KeyboardStyle.current = picked
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            style = KeyboardStyle.current
        }
    }
}

extension KeyboardStyle {
    var summary: String {
        switch self {
        case .formal: return "Caps + Punctuation"
        case .casual: return "Caps + Less punctuation"
        case .veryCasual: return "no caps, no punctuation"
        case .excited: return "Caps + Punctuation"
        }
    }

    var example: String {
        switch self {
        case .formal: return "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you."
        case .casual: return "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you"
        case .veryCasual: return "hey are you free for lunch tomorrow? let's do 12 if that works for you"
        case .excited: return "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you!"
        }
    }
}

struct StyleCard: View {
    let style: KeyboardStyle
    let selected: Bool
    var showsChevron = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title).font(Fonts.sans(17, weight: .medium))
                    Text(style.summary).font(Fonts.sans(14)).foregroundStyle(Palette.muted)
                }
                Spacer()
                if showsChevron {
                    Image(systemName: "chevron.right").foregroundStyle(Palette.foreground)
                } else {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected ? Palette.accent : Palette.border)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Text("D")
                    .font(Fonts.sans(12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Palette.accent, in: Circle())
                Text(style.example).font(Fonts.sans(13))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accentSoft.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
        .card()
        .foregroundStyle(Palette.foreground)
    }
}

struct StylePicker: View {
    let current: KeyboardStyle
    let onSave: (KeyboardStyle) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: KeyboardStyle

    init(current: KeyboardStyle, onSave: @escaping (KeyboardStyle) -> Void) {
        self.current = current
        self.onSave = onSave
        _picked = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(KeyboardStyle.allCases, id: \.self) { style in
                        Button { picked = style } label: {
                            StyleCard(style: style, selected: picked == style)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
            .background(Palette.background)
            .navigationTitle("Default Style")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(picked); dismiss() }.disabled(picked == current)
                }
            }
        }
    }
}
