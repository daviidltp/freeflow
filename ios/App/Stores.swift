import Foundation
import Security

// MARK: - Cuenta de Groq

/// La clave de Groq se guarda en el llavero del iPhone, nunca en archivos ni en iCloud.
enum GroqAccount {
    private static let service = "com.davidlopez.freeflow.groq"
    private static let account = "api-key"
    static let keysURL = URL(string: "https://console.groq.com/keys")!

    static var apiKey: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static var isLoggedIn: Bool { apiKey != nil }

    static func save(_ key: String) {
        logOut()
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(key.utf8),
        ]
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func logOut() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func masked(_ key: String) -> String {
        guard key.count > 10 else { return "••••" }
        return String(key.prefix(4)) + "••••" + String(key.suffix(4))
    }
}

// MARK: - Ajustes

enum AppSettings {
    static let languageKey = "transcription_language"
    static let disableAfterKey = "disable_flow_after_minutes"

    /// Código de idioma para Whisper; vacío es detección automática.
    static var languageCode: String {
        get { FlowShared.defaults.string(forKey: languageKey) ?? "es" }
        set { FlowShared.defaults.set(newValue, forKey: languageKey) }
    }

    /// Minutos sin dictar tras los que se apaga el micrófono. 0 es nunca.
    static var disableAfterMinutes: Int {
        get { (FlowShared.defaults.object(forKey: disableAfterKey) as? Int) ?? 5 }
        set { FlowShared.defaults.set(newValue, forKey: disableAfterKey) }
    }

    static let languages: [(code: String, name: String)] = [
        ("es", "Spanish (Español)"),
        ("", "Auto-detect"),
        ("en", "English"),
        ("ca", "Catalan (Català)"),
        ("fr", "French (Français)"),
        ("it", "Italian (Italiano)"),
        ("pt", "Portuguese (Português)"),
        ("de", "German (Deutsch)"),
    ]

    static let disableOptions: [(minutes: Int, label: String)] = [
        (5, "After 5 minutes"), (15, "After 15 minutes"), (60, "After 1 hour"), (0, "Never"),
    ]

    /// Nombre en inglés que espera el prompt de limpieza del Mac.
    static func languageName(for code: String) -> String {
        guard !code.isEmpty else { return "" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? ""
    }
}

// MARK: - Historial

struct DictationRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var text: String
    var seconds: Double

    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// Últimos dictados, guardados solo en el iPhone.
enum DictationHistory {
    private static let key = "dictation_history"
    private static let limit = 300

    static var all: [DictationRecord] {
        guard let data = FlowShared.defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([DictationRecord].self, from: data)
        else { return [] }
        return list
    }

    static func add(text: String, seconds: Double, date: Date) {
        var list = all
        list.insert(DictationRecord(date: date, text: text, seconds: seconds), at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        if let data = try? JSONEncoder().encode(list) {
            FlowShared.defaults.set(data, forKey: key)
        }
        NotificationCenter.default.post(name: .dictationHistoryChanged, object: nil)
    }

    static func delete(_ id: UUID) {
        let list = all.filter { $0.id != id }
        if let data = try? JSONEncoder().encode(list) {
            FlowShared.defaults.set(data, forKey: key)
        }
        NotificationCenter.default.post(name: .dictationHistoryChanged, object: nil)
    }
}

extension Notification.Name {
    static let dictationHistoryChanged = Notification.Name("dictationHistoryChanged")
}

// MARK: - Diccionario

/// El diccionario del iPhone. Usa los mismos textos que el Mac (`custom_vocabulary`
/// y `vocabulary_replacements`) y los sincroniza por iCloud Drive.
@MainActor
final class DictionaryStore: ObservableObject {
    static let shared = DictionaryStore()

    struct Item: Identifiable, Equatable {
        var word: String
        var replacement: String?
        var id: String { (replacement == nil ? "w:" : "r:") + word.lowercased() }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var syncStatus = "Not synced yet"

    private var syncing = false
    private var timer: Timer?

    private init() { reload() }

    func reload() {
        let defaults = FlowShared.defaults
        let words = DictionarySync.words(from: defaults.string(forKey: DictionarySync.vocabularyStorageKey) ?? "")
            .map { Item(word: $0, replacement: nil) }
        let rules = DictionarySync.replacements(from: defaults.string(forKey: DictionarySync.replacementsStorageKey) ?? "")
            .map { Item(word: $0.wrong, replacement: $0.right) }
        items = words + rules
    }

    func add(word: String, replacement: String?) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = replacement?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        let item = Item(word: word, replacement: (replacement?.isEmpty ?? true) ? nil : replacement)
        items.removeAll { $0.id == item.id }
        items.append(item)
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    private func save() {
        let defaults = FlowShared.defaults
        defaults.set(items.filter { $0.replacement == nil }.map(\.word).joined(separator: "\n"),
                     forKey: DictionarySync.vocabularyStorageKey)
        defaults.set(items.compactMap { item in item.replacement.map { "\(item.word) => \($0)" } }.joined(separator: "\n"),
                     forKey: DictionarySync.replacementsStorageKey)
        sync()
    }

    func startAutoSync() {
        sync()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
    }

    func stopAutoSync() {
        timer?.invalidate()
        timer = nil
    }

    func sync() {
        guard !syncing else { return }
        syncing = true
        Task.detached(priority: .utility) {
            let container = FileManager.default.url(forUbiquityContainerIdentifier: DictionarySync.containerIdentifier)
            var status: String
            if let container {
                let file = container.appendingPathComponent("Documents", isDirectory: true)
                    .appendingPathComponent(DictionarySync.fileName)
                switch DictionarySync.sync(defaults: FlowShared.defaults, fileURL: file, createFolderIfMissing: true) {
                case .synced:
                    status = "Synced with your Mac · " + Date().formatted(date: .omitted, time: .shortened)
                case .unavailable:
                    status = "Couldn't reach iCloud Drive"
                }
            } else {
                status = "Turn on iCloud Drive to sync with your Mac"
            }
            await MainActor.run {
                self.syncing = false
                self.syncStatus = status
                self.reload()
            }
        }
    }
}
