import SwiftUI

struct HomeView: View {
    @Binding var showKeyboardSetup: Bool
    @State private var history = DictationHistory.all
    @State private var keyboardReady = FlowShared.defaults.bool(forKey: KeyboardSetupView.readyKey)
    @State private var copiedID: UUID?

    private var totalWords: Int { history.reduce(0) { $0 + $1.words } }
    private var wpm: Int {
        let seconds = history.reduce(0) { $0 + $1.seconds }
        guard seconds > 20 else { return 0 }
        return Int(Double(totalWords) / (seconds / 60))
    }

    private var days: [(day: Date, items: [DictationRecord])] {
        let groups = Dictionary(grouping: history) { Calendar.current.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.date > $1.date }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !keyboardReady { setupBanner }
                stats
                if history.isEmpty {
                    emptyState
                } else {
                    ForEach(days, id: \.day) { group in
                        Text(dayTitle(group.day))
                            .font(Fonts.sans(14, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .padding(.top, 6)
                        VStack(spacing: 0) {
                            ForEach(group.items) { record in
                                row(record)
                                if record.id != group.items.last?.id { Divider().padding(.leading, 16) }
                            }
                        }
                        .card()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictationHistoryChanged)) { _ in history = DictationHistory.all }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            history = DictationHistory.all
            keyboardReady = FlowShared.defaults.bool(forKey: KeyboardSetupView.readyKey)
        }
    }

    private var setupBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add the FreeFlow keyboard").font(Fonts.serif(26))
            Text("Dictate in any app: switch to the FreeFlow keyboard with the 🌐 key and tap Start.")
                .font(Fonts.sans(15))
                .foregroundStyle(Palette.muted)
            Button("Set it up") { showKeyboardSetup = true }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(20)
        .background(Palette.lumen, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var stats: some View {
        TabView {
            statCard(big: "\(totalWords.formatted()) words", small: "you've dictated so far.")
            statCard(big: wpm > 0 ? "\(wpm) wpm" : "— wpm", small: "This is your speaking speed.")
            statCard(big: "\(history.count)", small: history.count == 1 ? "dictation" : "dictations")
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .indexViewStyle(.page(backgroundDisplayMode: .interactive))
        .frame(height: 190)
    }

    private func statCard(big: String, small: String) -> some View {
        VStack(spacing: 8) {
            Text(big).font(Fonts.serif(46)).foregroundStyle(Palette.teal)
            Text(small).font(Fonts.sans(15)).foregroundStyle(Palette.foreground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.tertiary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.bottom, 26)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            BarsLogo(height: 34).foregroundStyle(Palette.muted)
            Text("Your dictations will show up here.")
                .font(Fonts.sans(15))
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func row(_ record: DictationRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.text).font(Fonts.sans(15)).frame(maxWidth: .infinity, alignment: .leading)
            Text(copiedID == record.id ? "Copied" : record.date.formatted(date: .omitted, time: .shortened))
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
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.text }
            Button("Delete", systemImage: "trash", role: .destructive) { DictationHistory.delete(record.id) }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.month(.abbreviated).day())
    }
}
