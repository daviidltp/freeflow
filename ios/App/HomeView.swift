import SwiftUI

struct HomeView: View {
    @Binding var showKeyboardSetup: Bool
    @State private var history = DictationHistory.all
    @State private var keyboardReady = FlowShared.defaults.bool(forKey: KeyboardSetupView.readyKey)
    @AppStorage("setup_card_dismissed") private var setupDismissed = false
    @State private var statPage = 0
    @State private var copiedID: UUID?

    private var totalWords: Int { history.reduce(0) { $0 + $1.words } }
    private var wpm: Int {
        let seconds = history.reduce(0) { $0 + $1.seconds }
        guard seconds > 20 else { return 0 }
        return Int(Double(totalWords) / (seconds / 60))
    }
    private var activeDays: Int {
        Set(history.map { Calendar.current.startOfDay(for: $0.date) }).count
    }

    private var days: [(day: Date, items: [DictationRecord])] {
        let groups = Dictionary(grouping: history) { Calendar.current.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.date > $1.date }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !keyboardReady && !setupDismissed {
                    setupCard.padding(.bottom, 16)
                }
                if history.isEmpty {
                    emptyState
                } else {
                    stats.padding(.bottom, 8)
                    ForEach(days, id: \.day) { group in
                        sectionTitle(dayTitle(group.day))
                        VStack(spacing: 0) {
                            ForEach(group.items) { record in
                                row(record)
                                if record.id != group.items.last?.id {
                                    Divider().padding(.horizontal, 16)
                                }
                            }
                        }
                        .card()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictationHistoryChanged)) { _ in history = DictationHistory.all }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            history = DictationHistory.all
            keyboardReady = FlowShared.defaults.bool(forKey: KeyboardSetupView.readyKey)
        }
    }

    // MARK: Partes

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(Fonts.sans(14, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.leading, 4)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

    private var setupCard: some View {
        VStack(spacing: 12) {
            Text("Dicta en cualquier app")
                .font(Fonts.serif(30))
                .multilineTextAlignment(.center)
            Text("Activa el teclado de FreeFlow, cámbialo con la tecla 🌐 y pulsa **Dictar**.")
                .font(Fonts.sans(15))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.muted)
            Button("Configurar el teclado") { showKeyboardSetup = true }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 6)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background(Palette.lumen, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation { setupDismissed = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Cerrar")
            .padding(6)
        }
    }

    private var stats: some View {
        VStack(spacing: 12) {
            TabView(selection: $statPage) {
                statCard(big: "\(totalWords.formatted()) palabras", small: "dictadas hasta ahora", color: Palette.teal, background: Palette.statBlue).tag(0)
                statCard(big: activeDays == 1 ? "1 día" : "\(activeDays) días", small: "usando FreeFlow", color: Palette.orange, background: Palette.statRose).tag(1)
                statCard(big: wpm > 0 ? "\(wpm) ppm" : "— ppm", small: "es tu velocidad hablando", color: Palette.teal, background: Palette.statBlue).tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 212)

            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(index == statPage ? Palette.foreground : Palette.muted.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.2), value: statPage)
        }
    }

    private func statCard(big: String, small: String, color: Color, background: Color) -> some View {
        VStack(spacing: 6) {
            Text(big)
                .font(Fonts.serif(58))
                .foregroundStyle(color)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(small).font(Fonts.sans(15)).foregroundStyle(Palette.foreground)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 1)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Palette.muted)
                .frame(width: 64, height: 64)
                .background(Palette.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text("Aún no has dictado nada")
                .font(Fonts.sans(17, weight: .semibold))
            Text("Lo que dictes con el teclado de FreeFlow aparecerá aquí, ordenado por días.")
                .font(Fonts.sans(15))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
    }

    private func row(_ record: DictationRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.text)
                .font(Fonts.sans(15))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(copiedID == record.id ? "Copiado" : record.date.formatted(date: .omitted, time: .shortened))
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.muted)
        }
        .padding(16)
        .contentShape(Rectangle())
        .onTapGesture {
            UIPasteboard.general.string = record.text
            copiedID = record.id
        }
        .contextMenu {
            Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.text }
            Button("Borrar", systemImage: "trash", role: .destructive) { DictationHistory.delete(record.id) }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Hoy" }
        if Calendar.current.isDateInYesterday(day) { return "Ayer" }
        return day.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "es_ES")))
    }
}
