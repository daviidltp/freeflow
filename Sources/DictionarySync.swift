import Foundation

/// Sincroniza el diccionario (palabras y correcciones fijas) entre el Mac y el iPhone
/// a través de un archivo JSON en el contenedor de iCloud Drive de FreeFlow para iOS.
///
/// Cada entrada lleva la fecha de su último cambio y una marca de borrado, así que
/// al juntar dos copias gana el cambio más reciente de cada palabra y los borrados
/// también viajan. Solo usa Foundation para compilar en las dos apps.
enum DictionarySync {
    static let containerIdentifier = "iCloud.com.davidlopez.freeflow"
    static let fileName = "dictionary.json"
    /// Copia de la última sincronización, para saber qué se ha añadido o borrado desde entonces.
    static let snapshotStorageKey = "dictionary_sync_snapshot"
    static let vocabularyStorageKey = "custom_vocabulary"
    static let replacementsStorageKey = "vocabulary_replacements"

    struct Entry: Codable, Equatable {
        enum Kind: String, Codable { case word, replacement }

        var kind: Kind
        /// La palabra, o la parte "mal" de una corrección.
        var text: String
        /// La parte "bien" de una corrección; nil en palabras.
        var replacement: String?
        var updatedAt: Date
        var deleted: Bool

        var key: String { Self.key(kind: kind, text: text) }

        static func key(kind: Kind, text: String) -> String {
            (kind == .word ? "w:" : "r:") + text.lowercased()
        }
    }

    struct Document: Codable, Equatable {
        var version = 1
        var entries: [Entry] = []

        var liveEntries: [Entry] { entries.filter { !$0.deleted } }
    }

    // MARK: - Lógica pura (con tests)

    static func words(from vocabulary: String) -> [String] {
        var seen = Set<String>()
        return vocabulary
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func replacements(from rules: String) -> [(wrong: String, right: String)] {
        var seen = Set<String>()
        return rules.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { return nil }
            let wrong = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !right.isEmpty, seen.insert(wrong.lowercased()).inserted else { return nil }
            return (wrong, right)
        }
    }

    /// Apunta en `snapshot` lo que ha cambiado en local desde la última sincronización:
    /// lo nuevo o editado con fecha `now`, y lo que ya no está como borrado.
    static func recordLocalChanges(
        vocabulary: String,
        rules: String,
        snapshot: Document,
        now: Date
    ) -> Document {
        var current: [String: Entry] = [:]
        for word in words(from: vocabulary) {
            let entry = Entry(kind: .word, text: word, replacement: nil, updatedAt: now, deleted: false)
            current[entry.key] = entry
        }
        for rule in replacements(from: rules) {
            let entry = Entry(kind: .replacement, text: rule.wrong, replacement: rule.right, updatedAt: now, deleted: false)
            current[entry.key] = entry
        }

        var result = snapshot
        var indexByKey: [String: Int] = [:]
        for (index, entry) in result.entries.enumerated() { indexByKey[entry.key] = index }

        for (index, old) in result.entries.enumerated() {
            if let now = current[old.key] {
                if old.deleted || old.text != now.text || old.replacement != now.replacement {
                    result.entries[index] = now
                }
            } else if !old.deleted {
                result.entries[index].deleted = true
                result.entries[index].updatedAt = now
            }
        }
        // Las nuevas, en el orden en que aparecen en local.
        let orderedKeys = words(from: vocabulary).map { Entry.key(kind: .word, text: $0) }
            + replacements(from: rules).map { Entry.key(kind: .replacement, text: $0.wrong) }
        for key in orderedKeys where indexByKey[key] == nil {
            if let entry = current[key] { result.entries.append(entry) }
        }
        return result
    }

    /// Junta dos copias: de cada palabra gana la versión cambiada más tarde.
    /// Conserva el orden de `local` y añade al final lo que solo está en `remote`.
    static func merge(local: Document, remote: Document) -> Document {
        var remoteByKey: [String: Entry] = [:]
        for entry in remote.entries { remoteByKey[entry.key] = entry }

        var merged = Document()
        var used = Set<String>()
        for entry in local.entries where !used.contains(entry.key) {
            used.insert(entry.key)
            if let other = remoteByKey[entry.key], other.updatedAt > entry.updatedAt {
                merged.entries.append(other)
            } else {
                merged.entries.append(entry)
            }
        }
        for entry in remote.entries where !used.contains(entry.key) {
            used.insert(entry.key)
            merged.entries.append(entry)
        }
        return merged
    }

    /// Los textos que guardan las apps a partir del documento ya juntado.
    static func storageStrings(from document: Document) -> (vocabulary: String, rules: String) {
        let live = document.liveEntries
        let vocabulary = live.filter { $0.kind == .word }.map(\.text).joined(separator: "\n")
        let rules = live.filter { $0.kind == .replacement }
            .compactMap { entry in entry.replacement.map { "\(entry.text) => \($0)" } }
            .joined(separator: "\n")
        return (vocabulary, rules)
    }

    // MARK: - Archivo compartido

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    #if os(macOS)
    /// Carpeta del archivo vista desde el Mac. iCloud Drive la crea cuando la app del
    /// iPhone guarda el diccionario por primera vez.
    static var macFolderURL: URL {
        let folder = "iCloud~" + containerIdentifier.dropFirst("iCloud.".count).replacingOccurrences(of: ".", with: "~")
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("Documents", isDirectory: true)
    }
    #endif

    static func readRemote(at url: URL) -> Document? {
        var result: Document?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            guard let data = try? Data(contentsOf: readURL) else { return }
            result = try? decoder.decode(Document.self, from: data)
        }
        return result
    }

    static func writeRemote(_ document: Document, to url: URL) throws {
        let data = try encoder.encode(document)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writeURL in
            do {
                try FileManager.default.createDirectory(
                    at: writeURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: writeURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    enum Outcome: Equatable {
        /// No hay carpeta de iCloud todavía (la app del iPhone aún no ha guardado nada).
        case unavailable
        case synced(changedLocally: Bool)
    }

    /// Un ciclo completo: apunta cambios locales, lee el archivo, junta, escribe y
    /// devuelve los textos nuevos si han cambiado.
    @discardableResult
    static func sync(
        defaults: UserDefaults,
        fileURL: URL,
        createFolderIfMissing: Bool,
        now: Date = Date()
    ) -> Outcome {
        let folder = fileURL.deletingLastPathComponent()
        let containerRoot = folder.deletingLastPathComponent()
        if !createFolderIfMissing && !FileManager.default.fileExists(atPath: containerRoot.path) {
            return .unavailable
        }
        // Si iCloud ha quitado la copia local para ahorrar espacio, pide que la baje.
        let placeholder = folder.appendingPathComponent("." + fileName + ".icloud")
        if FileManager.default.fileExists(atPath: placeholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
            return .unavailable
        }

        let vocabulary = defaults.string(forKey: vocabularyStorageKey) ?? ""
        let rules = defaults.string(forKey: replacementsStorageKey) ?? ""
        let snapshot = defaults.data(forKey: snapshotStorageKey)
            .flatMap { try? decoder.decode(Document.self, from: $0) } ?? Document()

        let local = recordLocalChanges(vocabulary: vocabulary, rules: rules, snapshot: snapshot, now: now)
        // Si el archivo existe pero no se puede leer, no lo pisa: lo intenta en la próxima vuelta.
        let remoteExists = FileManager.default.fileExists(atPath: fileURL.path)
        guard let remote = remoteExists ? readRemote(at: fileURL) : Document() else { return .unavailable }
        let merged = merge(local: local, remote: remote)

        if merged != remote || !remoteExists {
            do { try writeRemote(merged, to: fileURL) } catch { return .unavailable }
        }
        if let data = try? encoder.encode(merged) {
            defaults.set(data, forKey: snapshotStorageKey)
        }

        let strings = storageStrings(from: merged)
        var changed = false
        if strings.vocabulary != vocabulary {
            defaults.set(strings.vocabulary, forKey: vocabularyStorageKey)
            changed = true
        }
        if strings.rules != rules {
            defaults.set(strings.rules, forKey: replacementsStorageKey)
            changed = true
        }
        return .synced(changedLocally: changed)
    }
}
