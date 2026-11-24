import Foundation

struct DictationRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var text: String
    var seconds: Double

    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// Últimos dictados y totales, guardados solo en el iPhone (App Group, para que el
/// teclado pueda enseñar las estadísticas).
enum DictationHistory {
    private static let key = "dictation_history"
    private static let totalWordsKey = "stats_total_words"
    private static let totalSecondsKey = "stats_total_seconds"
    private static let daysKey = "stats_days"
    private static let limit = 300

    static var all: [DictationRecord] {
        guard let data = FlowShared.defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([DictationRecord].self, from: data)
        else { return [] }
        return list
    }

    static func add(text: String, seconds: Double, date: Date) {
        let defaults = FlowShared.defaults
        var list = all
        let record = DictationRecord(date: date, text: text, seconds: seconds)
        list.insert(record, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }

        // Los totales no bajan al borrar del historial, como en Wispr Flow.
        defaults.set(defaults.integer(forKey: totalWordsKey) + record.words, forKey: totalWordsKey)
        defaults.set(defaults.double(forKey: totalSecondsKey) + seconds, forKey: totalSecondsKey)
        var days = Set(defaults.stringArray(forKey: daysKey) ?? [])
        days.insert(dayString(date))
        defaults.set(Array(days.sorted().suffix(800)), forKey: daysKey)

        NotificationCenter.default.post(name: .dictationHistoryChanged, object: nil)
    }

    static func delete(_ id: UUID) {
        let list = all.filter { $0.id != id }
        if let data = try? JSONEncoder().encode(list) {
            FlowShared.defaults.set(data, forKey: key)
        }
        NotificationCenter.default.post(name: .dictationHistoryChanged, object: nil)
    }

    // MARK: Estadísticas

    struct Stats {
        var totalWords: Int
        var streakDays: Int
        var wordsPerMinute: Int
    }

    static var stats: Stats {
        let defaults = FlowShared.defaults
        var words = defaults.integer(forKey: totalWordsKey)
        var seconds = defaults.double(forKey: totalSecondsKey)
        var days = Set(defaults.stringArray(forKey: daysKey) ?? [])
        // Historial anterior a los totales: se cuenta una vez.
        if words == 0 {
            let list = all
            words = list.reduce(0) { $0 + $1.words }
            seconds = list.reduce(0) { $0 + $1.seconds }
            days = Set(list.map { dayString($0.date) })
        }
        let wpm = seconds > 20 ? Int(Double(words) / (seconds / 60)) : 0
        return Stats(totalWords: words, streakDays: streak(days: days), wordsPerMinute: wpm)
    }

    /// Días seguidos dictando, contando hoy o, si hoy aún no, desde ayer.
    static func streak(days: Set<String>, today: Date = Date()) -> Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: today)
        if !days.contains(dayString(day)) {
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        var count = 0
        while days.contains(dayString(day)) {
            count += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return count
    }

    private static func dayString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

extension Notification.Name {
    static let dictationHistoryChanged = Notification.Name("dictationHistoryChanged")
}

/// Textos de las tres tarjetas de estadísticas (app y teclado).
enum StatCards {
    static func items(_ stats: DictationHistory.Stats) -> [(big: String, small: String, orange: Bool)] {
        [
            ("\(stats.totalWords.formatted()) palabras", "dictadas hasta ahora", false),
            (stats.streakDays == 1 ? "1 día" : "\(stats.streakDays) días",
             stats.streakDays <= 1 ? "Día uno: empieza la racha" : "seguidos dictando", true),
            (stats.wordsPerMinute > 0 ? "\(stats.wordsPerMinute) ppm" : "— ppm", "es tu velocidad hablando", false),
        ]
    }
}
