import Foundation

enum DictionarySyncTests {
    static func run() {
        testNewWordsAndRulesAreRecorded()
        testDeletionTravelsToOtherDevice()
        testNewestEditWins()
        testFullSyncRoundTripBetweenTwoDevices()
        testUnreadableRemoteIsNotOverwritten()
    }

    private static let t0 = Date(timeIntervalSince1970: 1_000)
    private static let t1 = Date(timeIntervalSince1970: 2_000)
    private static let t2 = Date(timeIntervalSince1970: 3_000)

    private static func testNewWordsAndRulesAreRecorded() {
        let doc = DictionarySync.recordLocalChanges(
            vocabulary: "Cutmax\nBudky, cutmax",
            rules: "btw => by the way\nnot a rule",
            snapshot: .init(),
            now: t0
        )
        TestSupport.expectEqual(doc.entries.count, 3)
        let strings = DictionarySync.storageStrings(from: doc)
        TestSupport.expectEqual(strings.vocabulary, "Cutmax\nBudky")
        TestSupport.expectEqual(strings.rules, "btw => by the way")
    }

    private static func testDeletionTravelsToOtherDevice() {
        let shared = DictionarySync.recordLocalChanges(vocabulary: "Cutmax\nBudky", rules: "", snapshot: .init(), now: t0)
        // El iPhone borra Budky más tarde.
        let phone = DictionarySync.recordLocalChanges(vocabulary: "Cutmax", rules: "", snapshot: shared, now: t1)
        // El Mac no ha tocado nada desde la última sincronización.
        let mac = DictionarySync.recordLocalChanges(vocabulary: "Cutmax\nBudky", rules: "", snapshot: shared, now: t2)
        let merged = DictionarySync.merge(local: mac, remote: phone)
        TestSupport.expectEqual(DictionarySync.storageStrings(from: merged).vocabulary, "Cutmax")
    }

    private static func testNewestEditWins() {
        let shared = DictionarySync.recordLocalChanges(vocabulary: "", rules: "btw => by the way", snapshot: .init(), now: t0)
        let phone = DictionarySync.recordLocalChanges(vocabulary: "", rules: "btw => bytheway", snapshot: shared, now: t1)
        let mac = DictionarySync.recordLocalChanges(vocabulary: "", rules: "btw => by the way!", snapshot: shared, now: t2)
        TestSupport.expectEqual(DictionarySync.storageStrings(from: DictionarySync.merge(local: phone, remote: mac)).rules, "btw => by the way!")
        TestSupport.expectEqual(DictionarySync.storageStrings(from: DictionarySync.merge(local: mac, remote: phone)).rules, "btw => by the way!")
    }

    private static func testFullSyncRoundTripBetweenTwoDevices() {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionarySyncTests-\(UUID().uuidString)/Documents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let file = folder.appendingPathComponent(DictionarySync.fileName)

        let macSuite = "DictionarySyncTests-mac-\(UUID().uuidString)"
        let phoneSuite = "DictionarySyncTests-phone-\(UUID().uuidString)"
        let mac = UserDefaults(suiteName: macSuite)!
        let phone = UserDefaults(suiteName: phoneSuite)!
        defer {
            mac.removePersistentDomain(forName: macSuite)
            phone.removePersistentDomain(forName: phoneSuite)
        }

        // Sin carpeta, el Mac no crea nada.
        TestSupport.expectEqual(DictionarySync.sync(defaults: mac, fileURL: file, createFolderIfMissing: false, now: t0), .unavailable)

        phone.set("Cutmax", forKey: DictionarySync.vocabularyStorageKey)
        DictionarySync.sync(defaults: phone, fileURL: file, createFolderIfMissing: true, now: t0)

        mac.set("Claude", forKey: DictionarySync.vocabularyStorageKey)
        mac.set("btw => by the way", forKey: DictionarySync.replacementsStorageKey)
        TestSupport.expectEqual(DictionarySync.sync(defaults: mac, fileURL: file, createFolderIfMissing: false, now: t1), .synced(changedLocally: true))
        TestSupport.expectEqual(mac.string(forKey: DictionarySync.vocabularyStorageKey), "Claude\nCutmax")

        DictionarySync.sync(defaults: phone, fileURL: file, createFolderIfMissing: true, now: t1)
        TestSupport.expectEqual(phone.string(forKey: DictionarySync.vocabularyStorageKey), "Cutmax\nClaude")
        TestSupport.expectEqual(phone.string(forKey: DictionarySync.replacementsStorageKey), "btw => by the way")

        // El iPhone borra Claude; el Mac lo pierde en la siguiente vuelta.
        phone.set("Cutmax", forKey: DictionarySync.vocabularyStorageKey)
        DictionarySync.sync(defaults: phone, fileURL: file, createFolderIfMissing: true, now: t2)
        DictionarySync.sync(defaults: mac, fileURL: file, createFolderIfMissing: false, now: t2.addingTimeInterval(1))
        TestSupport.expectEqual(mac.string(forKey: DictionarySync.vocabularyStorageKey), "Cutmax")
    }

    private static func testUnreadableRemoteIsNotOverwritten() {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionarySyncTests-\(UUID().uuidString)/Documents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let file = folder.appendingPathComponent(DictionarySync.fileName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unreadable = Data("not json".utf8)
        try? unreadable.write(to: file)

        let suite = "DictionarySyncTests-mac-\(UUID().uuidString)"
        let mac = UserDefaults(suiteName: suite)!
        defer { mac.removePersistentDomain(forName: suite) }
        mac.set("Claude", forKey: DictionarySync.vocabularyStorageKey)

        TestSupport.expectEqual(DictionarySync.sync(defaults: mac, fileURL: file, createFolderIfMissing: false, now: t0), .unavailable)
        TestSupport.expectEqual(try? Data(contentsOf: file), unreadable)
    }
}
