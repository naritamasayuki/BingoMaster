import Foundation
import Security

struct PastGameRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let savedAt: Date
    let drawnNumbers: [Int]
    let players: [PlayerToHostPayload]
    let bingoRanking: [String]
    let prizeSnapshot: [String]
    let bingoOrderKeys: [String]

    init(
        id: UUID = UUID(),
        savedAt: Date = Date(),
        drawnNumbers: [Int],
        players: [PlayerToHostPayload] = [],
        bingoRanking: [String] = [],
        prizeSnapshot: [String] = [],
        bingoOrderKeys: [String] = []
    ) {
        self.id = id
        self.savedAt = savedAt
        self.drawnNumbers = drawnNumbers
        self.players = players
        self.bingoRanking = bingoRanking
        self.prizeSnapshot = prizeSnapshot
        self.bingoOrderKeys = bingoOrderKeys
    }

    enum CodingKeys: String, CodingKey {
        case id
        case savedAt
        case drawnNumbers
        case players
        case bingoRanking
        case prizeSnapshot
        case bingoOrderKeys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.savedAt = try container.decode(Date.self, forKey: .savedAt)
        self.drawnNumbers = try container.decode([Int].self, forKey: .drawnNumbers)
        self.players = try container.decodeIfPresent([PlayerToHostPayload].self, forKey: .players) ?? []
        self.bingoRanking = try container.decodeIfPresent([String].self, forKey: .bingoRanking) ?? []
        self.prizeSnapshot = try container.decodeIfPresent([String].self, forKey: .prizeSnapshot) ?? []
        self.bingoOrderKeys = try container.decodeIfPresent([String].self, forKey: .bingoOrderKeys) ?? []
    }

    var formattedDate: String {
        BingoStorage.formatJapaneseDate(savedAt)
    }
}

struct PastPlayerGameRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let savedAt: Date
    let cardCells: [BingoCardCell]
    let drawnNumbers: [Int]
    let bingoLineCount: Int
    let reachLineCount: Int

    var formattedDate: String {
        BingoStorage.formatJapaneseDate(savedAt)
    }
}

/// ストレージ層を抽象化するプロトコル。
/// ユニットテスト時に実機の UserDefaults や Keychain を汚染せずインメモリで高速検証できるようにするため定義している。
protocol BingoStorageProviding {
    func saveActiveRole(_ role: String)
    func loadActiveRole() -> String?

    func saveHostDrawnNumbers(_ numbers: [Int])
    func loadHostDrawnNumbers() -> [Int]
    func saveHostPlayerStatuses(_ statuses: [String: PlayerToHostPayload])
    func loadHostPlayerStatuses() -> [String: PlayerToHostPayload]
    func saveHostRegisteredCards(_ cards: [String: [Int]])
    func loadHostRegisteredCards() -> [String: [Int]]
    func saveHostBingoOrder(_ order: [String])
    func loadHostBingoOrder() -> [String]
    func clearHostData()
    func loadOrCreateHostID() -> String
    func loadOrCreatePaperCardSeed() -> UInt64
    func loadOrCreateHostGameSessionID() -> String
    @discardableResult func regenerateHostGameSessionID() -> String
    func saveHostSpinDurationMode(_ rawValue: String)
    func loadHostSpinDurationMode() -> String?
    func archiveGameHistory(
        _ drawnNumbers: [Int],
        players: [PlayerToHostPayload],
        bingoRanking: [String],
        prizeSnapshot: [String],
        bingoOrderKeys: [String]
    )
    func loadPastGameHistory() -> [PastGameRecord]

    func loadOrCreatePlayerID() -> String
    func savePlayerCardCells(_ cells: [BingoCardCell])
    func loadPlayerCardCells() -> [BingoCardCell]?
    func savePlayerIsAutoPunch(_ isAutoPunch: Bool)
    func loadPlayerIsAutoPunch() -> Bool
    func savePlayerIsSoundEnabled(_ isEnabled: Bool)
    func loadPlayerIsSoundEnabled() -> Bool
    func savePlayerName(_ name: String)
    func loadPlayerName() -> String?
    func clearPlayerCardCells()
    func savePlayerLockedHostID(_ hostID: String)
    func loadPlayerLockedHostID() -> String?
    func clearPlayerLockedHostID()
    func savePlayerGameSessionID(_ sessionID: String)
    func loadPlayerGameSessionID() -> String?
    func savePlayerDrawnNumbers(_ numbers: [Int])
    func loadPlayerDrawnNumbers() -> [Int]
    func archivePlayerGameHistory(
        cardCells: [BingoCardCell],
        drawnNumbers: [Int],
        bingoLineCount: Int,
        reachLineCount: Int
    )
    func loadPlayerPastGameHistory() -> [PastPlayerGameRecord]
}

/// 本番環境用の永続化ストレージ実装（UserDefaults + Keychain 二重保護）。
struct DefaultBingoStorage: BingoStorageProviding {
    static let shared = DefaultBingoStorage()

    func saveActiveRole(_ role: String) { BingoStorage.saveActiveRole(role) }
    func loadActiveRole() -> String? { BingoStorage.loadActiveRole() }

    func saveHostDrawnNumbers(_ numbers: [Int]) { BingoStorage.saveHostDrawnNumbers(numbers) }
    func loadHostDrawnNumbers() -> [Int] { BingoStorage.loadHostDrawnNumbers() }
    func saveHostPlayerStatuses(_ statuses: [String: PlayerToHostPayload]) { BingoStorage.saveHostPlayerStatuses(statuses) }
    func loadHostPlayerStatuses() -> [String: PlayerToHostPayload] { BingoStorage.loadHostPlayerStatuses() }
    func saveHostRegisteredCards(_ cards: [String: [Int]]) { BingoStorage.saveHostRegisteredCards(cards) }
    func loadHostRegisteredCards() -> [String: [Int]] { BingoStorage.loadHostRegisteredCards() }
    func saveHostBingoOrder(_ order: [String]) { BingoStorage.saveHostBingoOrder(order) }
    func loadHostBingoOrder() -> [String] { BingoStorage.loadHostBingoOrder() }
    func clearHostData() { BingoStorage.clearHostData() }
    func loadOrCreateHostID() -> String { BingoStorage.loadOrCreateHostID() }
    func loadOrCreatePaperCardSeed() -> UInt64 { BingoStorage.loadOrCreatePaperCardSeed() }
    func loadOrCreateHostGameSessionID() -> String { BingoStorage.loadOrCreateHostGameSessionID() }
    @discardableResult func regenerateHostGameSessionID() -> String { BingoStorage.regenerateHostGameSessionID() }
    func saveHostSpinDurationMode(_ rawValue: String) { BingoStorage.saveHostSpinDurationMode(rawValue) }
    func loadHostSpinDurationMode() -> String? { BingoStorage.loadHostSpinDurationMode() }
    func archiveGameHistory(
        _ drawnNumbers: [Int],
        players: [PlayerToHostPayload],
        bingoRanking: [String] = [],
        prizeSnapshot: [String] = [],
        bingoOrderKeys: [String] = []
    ) {
        BingoStorage.archiveGameHistory(
            drawnNumbers,
            players: players,
            bingoRanking: bingoRanking,
            prizeSnapshot: prizeSnapshot,
            bingoOrderKeys: bingoOrderKeys
        )
    }
    func loadPastGameHistory() -> [PastGameRecord] { BingoStorage.loadPastGameHistory() }

    func loadOrCreatePlayerID() -> String { BingoStorage.loadOrCreatePlayerID() }
    func savePlayerCardCells(_ cells: [BingoCardCell]) { BingoStorage.savePlayerCardCells(cells) }
    func loadPlayerCardCells() -> [BingoCardCell]? { BingoStorage.loadPlayerCardCells() }
    func savePlayerIsAutoPunch(_ isAutoPunch: Bool) { BingoStorage.savePlayerIsAutoPunch(isAutoPunch) }
    func loadPlayerIsAutoPunch() -> Bool { BingoStorage.loadPlayerIsAutoPunch() }
    func savePlayerIsSoundEnabled(_ isEnabled: Bool) { BingoStorage.savePlayerIsSoundEnabled(isEnabled) }
    func loadPlayerIsSoundEnabled() -> Bool { BingoStorage.loadPlayerIsSoundEnabled() }
    func savePlayerName(_ name: String) { BingoStorage.savePlayerName(name) }
    func loadPlayerName() -> String? { BingoStorage.loadPlayerName() }
    func clearPlayerCardCells() { BingoStorage.clearPlayerCardCells() }
    func savePlayerLockedHostID(_ hostID: String) { BingoStorage.savePlayerLockedHostID(hostID) }
    func loadPlayerLockedHostID() -> String? { BingoStorage.loadPlayerLockedHostID() }
    func clearPlayerLockedHostID() { BingoStorage.clearPlayerLockedHostID() }
    func savePlayerGameSessionID(_ sessionID: String) { BingoStorage.savePlayerGameSessionID(sessionID) }
    func loadPlayerGameSessionID() -> String? { BingoStorage.loadPlayerGameSessionID() }
    func savePlayerDrawnNumbers(_ numbers: [Int]) { BingoStorage.savePlayerDrawnNumbers(numbers) }
    func loadPlayerDrawnNumbers() -> [Int] { BingoStorage.loadPlayerDrawnNumbers() }
    func archivePlayerGameHistory(
        cardCells: [BingoCardCell],
        drawnNumbers: [Int],
        bingoLineCount: Int,
        reachLineCount: Int
    ) {
        BingoStorage.archivePlayerGameHistory(
            cardCells: cardCells,
            drawnNumbers: drawnNumbers,
            bingoLineCount: bingoLineCount,
            reachLineCount: reachLineCount
        )
    }
    func loadPlayerPastGameHistory() -> [PastPlayerGameRecord] { BingoStorage.loadPlayerPastGameHistory() }
}

enum BingoStorage {
    static var shared: BingoStorageProviding { DefaultBingoStorage.shared }

    private static let keychainService = "com.naritamasayuki.bingomaster.anticheat"
    private static let maxHistoryCount = 20

    private static let activeRoleKey = "BingoMaster.activeRole"
    private static let hostIDKey = "BingoMaster.host.uniqueID"
    private static let hostRoomCodeKey = "BingoMaster.host.roomCode"
    private static let hostDrawnNumbersKey = "BingoMaster.host.drawnNumbers"
    private static let hostPlayerStatusesKey = "BingoMaster.host.playerStatuses"
    private static let hostRegisteredCardsKey = "BingoMaster.host.registeredCards"
    private static let hostBingoOrderKey = "BingoMaster.host.bingoOrder"
    private static let hostGameSessionIDKey = "BingoMaster.host.gameSessionID"
    private static let hostSpinDurationModeKey = "BingoMaster.host.spinDurationMode"
    private static let hostPastGameHistoryKey = "BingoMaster.host.pastGameHistory"

    private static let playerIDKey = "BingoMaster.player.uniqueID"
    private static let playerLockedHostIDKey = "BingoMaster.player.lockedHostID"
    private static let playerCardCellsKey = "BingoMaster.player.cardCells"
    private static let playerGameSessionIDKey = "BingoMaster.player.gameSessionID"
    private static let playerDrawnNumbersKey = "BingoMaster.player.drawnNumbers"
    private static let playerIsAutoPunchKey = "BingoMaster.player.isAutoPunch"
    private static let playerIsSoundEnabledKey = "BingoMaster.player.isSoundEnabled"
    private static let playerNameKey = "BingoMaster.player.playerName"
    private static let playerPastGameHistoryKey = "BingoMaster.player.pastGameHistory"
    private static let hasSeenLocalNetworkGuideKey = "BingoMaster.hasSeenLocalNetworkGuide"
    private static let lastReviewedAppVersionKey = "BingoMaster.lastReviewedAppVersion"

    /// DateFormatter の生成コストは高いため、一覧スクロール時のフレーム落ちを防ぐ目的で静的キャッシュして再利用する
    private static let japaneseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    static func formatJapaneseDate(_ date: Date) -> String {
        japaneseDateFormatter.string(from: date)
    }

    // MARK: - Generic JSON Storage Helpers (堅牢なエラーハンドリング＆ログ出力)

    private static func saveCodable<T: Encodable>(_ value: T, forKey key: String, mirrorToKeychain: Bool = false) {
        do {
            let data = try JSONEncoder().encode(value)
            UserDefaults.standard.set(data, forKey: key)
            if mirrorToKeychain {
                saveToKeychain(data: data, account: key)
            }
        } catch {
            BingoLogger.logError(
                BingoLogger.storage,
                context: "JSONエンコード保存に失敗しました (key: \(key))",
                error: error
            )
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return nil
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            BingoLogger.logError(
                BingoLogger.storage,
                context: "UserDefaultsからのJSONデコードに失敗しました (key: \(key))",
                error: error
            )
            return nil
        }
    }

    // MARK: - Active Role (アプリ強制終了時のモード自動復帰用)

    static func saveActiveRole(_ role: String) {
        UserDefaults.standard.set(role, forKey: activeRoleKey)
    }

    static func loadActiveRole() -> String? {
        UserDefaults.standard.string(forKey: activeRoleKey)
    }

    // MARK: - Keychain Helper (アプリ再インストールによる不正なカード引き直しを防ぐため Keychain にも二重保存する)

    private static func saveToKeychain(data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            BingoLogger.logWarning(
                BingoLogger.storage,
                context: "Keychain保存が非成功ステータスを返しました (account: \(account), OSStatus: \(status))"
            )
        }
    }

    private static func loadFromKeychain(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess && status != errSecItemNotFound {
            BingoLogger.logWarning(
                BingoLogger.storage,
                context: "Keychain読み出し時に予期しないステータスが発生しました (account: \(account), OSStatus: \(status))"
            )
        }
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func deleteFromKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            BingoLogger.logWarning(
                BingoLogger.storage,
                context: "Keychain削除時に予期しないステータスが発生しました (account: \(account), OSStatus: \(status))"
            )
        }
    }

    // MARK: - Host Storage

    static func saveHostDrawnNumbers(_ numbers: [Int]) {
        saveCodable(numbers, forKey: hostDrawnNumbersKey)
    }

    static func loadHostDrawnNumbers() -> [Int] {
        loadCodable([Int].self, forKey: hostDrawnNumbersKey) ?? []
    }

    static func saveHostPlayerStatuses(_ statuses: [String: PlayerToHostPayload]) {
        saveCodable(statuses, forKey: hostPlayerStatusesKey)
    }

    static func loadHostPlayerStatuses() -> [String: PlayerToHostPayload] {
        loadCodable([String: PlayerToHostPayload].self, forKey: hostPlayerStatusesKey) ?? [:]
    }

    /// 参加者がゲーム途中でアプリを再インストールして有利なカードを引き直す不正を防ぐため、司会者側でも参加者の初期カードを台帳保存する
    static func saveHostRegisteredCards(_ cards: [String: [Int]]) {
        saveCodable(cards, forKey: hostRegisteredCardsKey)
    }

    static func loadHostRegisteredCards() -> [String: [Int]] {
        loadCodable([String: [Int]].self, forKey: hostRegisteredCardsKey) ?? [:]
    }

    static func saveHostBingoOrder(_ order: [String]) {
        saveCodable(order, forKey: hostBingoOrderKey)
    }

    static func loadHostBingoOrder() -> [String] {
        loadCodable([String].self, forKey: hostBingoOrderKey) ?? []
    }

    static func loadOrCreateHostRoomCode() -> String {
        if let existing = UserDefaults.standard.string(forKey: hostRoomCodeKey),
           existing.count == 4, Int(existing) != nil {
            return existing
        }
        return regenerateHostRoomCode()
    }

    @discardableResult
    static func regenerateHostRoomCode() -> String {
        let code = String(format: "%04d", Int.random(in: 1000...9999))
        UserDefaults.standard.set(code, forKey: hostRoomCodeKey)
        return code
    }

    static func clearHostData() {
        UserDefaults.standard.removeObject(forKey: hostDrawnNumbersKey)
        UserDefaults.standard.removeObject(forKey: hostPlayerStatusesKey)
        UserDefaults.standard.removeObject(forKey: hostRegisteredCardsKey)
        UserDefaults.standard.removeObject(forKey: hostBingoOrderKey)
    }

    static func loadOrCreateHostID() -> String {
        if let keychainData = loadFromKeychain(account: hostIDKey),
           let idString = String(data: keychainData, encoding: .utf8),
           !idString.isEmpty {
            UserDefaults.standard.set(idString, forKey: hostIDKey)
            return idString
        }
        if let existing = UserDefaults.standard.string(forKey: hostIDKey), !existing.isEmpty {
            if let data = existing.data(using: .utf8) {
                saveToKeychain(data: data, account: hostIDKey)
            }
            return existing
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: hostIDKey)
        if let data = newID.data(using: .utf8) {
            saveToKeychain(data: data, account: hostIDKey)
        }
        return newID
    }

    private static let paperCardSeedKey = "bingo_host_paper_card_seed_v1"
    private static let paperCardIssuedCountKey = "bingo_host_paper_card_issued_count_v1"
    private static let paperCardIssuedMigratedKey = "bingo_host_paper_card_issued_migrated_v1"

    /// 印刷用PDFカードの通し番号検算に使うイベント固有シード値を返す（リセット後も保持し、Keychainにも保存する）
    static func loadOrCreatePaperCardSeed() -> UInt64 {
        if let keychainData = loadFromKeychain(account: paperCardSeedKey),
           let idString = String(data: keychainData, encoding: .utf8),
           let parsed = UInt64(idString), parsed != 0 {
            UserDefaults.standard.set(idString, forKey: paperCardSeedKey)
            return parsed
        }
        if let existing = UserDefaults.standard.string(forKey: paperCardSeedKey),
           let parsed = UInt64(existing), parsed != 0 {
            if let data = existing.data(using: .utf8) {
                saveToKeychain(data: data, account: paperCardSeedKey)
            }
            return parsed
        }
        var newSeed = UInt64.random(in: 1...UInt64.max)
        if newSeed == 0 { newSeed = 1 }
        let seedString = String(newSeed)
        UserDefaults.standard.set(seedString, forKey: paperCardSeedKey)
        if let data = seedString.data(using: .utf8) {
            saveToKeychain(data: data, account: paperCardSeedKey)
        }
        return newSeed
    }

    /// 印刷用PDFカードの発行済み最大通し番号を返す（Keychain優先で再インストール後も保持）
    static func loadIssuedPaperSerialCount() -> Int {
        if let keychainData = loadFromKeychain(account: paperCardIssuedCountKey),
           let raw = String(data: keychainData, encoding: .utf8),
           let parsed = Int(raw) {
            return max(0, parsed)
        }
        return max(0, UserDefaults.standard.integer(forKey: paperCardIssuedCountKey))
    }

    /// 追加発行時に重複しない続きの通し番号範囲を確保する
    static func reservePaperSerials(count: Int) -> ClosedRange<Int> {
        let safeCount = max(1, min(100, count))
        var issued = loadIssuedPaperSerialCount()
        // 1.8.0 以前に印刷済みのカードと重複しないよう、初回移行時のみ既存シードがあれば100から開始
        if issued == 0,
           !UserDefaults.standard.bool(forKey: paperCardIssuedMigratedKey),
           UserDefaults.standard.string(forKey: paperCardSeedKey) != nil {
            issued = 100
        }
        UserDefaults.standard.set(true, forKey: paperCardIssuedMigratedKey)
        let range = (issued + 1)...(issued + safeCount)
        UserDefaults.standard.set(range.upperBound, forKey: paperCardIssuedCountKey)
        if let data = String(range.upperBound).data(using: .utf8) {
            saveToKeychain(data: data, account: paperCardIssuedCountKey)
        }
        return range
    }

    /// 新しいイベント用に紙カードのシードを更新し、発行済み枚数を0へ戻す
    @discardableResult
    static func resetPaperCardSeed() -> UInt64 {
        var newSeed = UInt64.random(in: 1...UInt64.max)
        if newSeed == 0 { newSeed = 1 }
        let seedString = String(newSeed)
        UserDefaults.standard.set(seedString, forKey: paperCardSeedKey)
        UserDefaults.standard.set(0, forKey: paperCardIssuedCountKey)
        UserDefaults.standard.set(true, forKey: paperCardIssuedMigratedKey)
        if let data = seedString.data(using: .utf8) {
            saveToKeychain(data: data, account: paperCardSeedKey)
        }
        if let zeroData = "0".data(using: .utf8) {
            saveToKeychain(data: zeroData, account: paperCardIssuedCountKey)
        }
        return newSeed
    }

    static func loadOrCreateHostGameSessionID() -> String {
        if let existing = UserDefaults.standard.string(forKey: hostGameSessionIDKey), !existing.isEmpty {
            return existing
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: hostGameSessionIDKey)
        return newID
    }

    @discardableResult
    static func regenerateHostGameSessionID() -> String {
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: hostGameSessionIDKey)
        return newID
    }

    static func saveHostSpinDurationMode(_ rawValue: String) {
        UserDefaults.standard.set(rawValue, forKey: hostSpinDurationModeKey)
    }

    static func loadHostSpinDurationMode() -> String? {
        UserDefaults.standard.string(forKey: hostSpinDurationModeKey)
    }

    static func archiveGameHistory(
        _ drawnNumbers: [Int],
        players: [PlayerToHostPayload],
        bingoRanking: [String] = [],
        prizeSnapshot: [String] = [],
        bingoOrderKeys: [String] = []
    ) {
        guard !drawnNumbers.isEmpty || !players.isEmpty || !bingoRanking.isEmpty else { return }
        var history = loadPastGameHistory()
        let sortedPlayers = players.sorted { $0.playerName < $1.playerName }
        let record = PastGameRecord(
            id: UUID(),
            savedAt: Date(),
            drawnNumbers: drawnNumbers,
            players: sortedPlayers,
            bingoRanking: bingoRanking,
            prizeSnapshot: prizeSnapshot,
            bingoOrderKeys: bingoOrderKeys
        )
        history.insert(record, at: 0)
        if history.count > maxHistoryCount {
            history = Array(history.prefix(maxHistoryCount))
        }
        saveCodable(history, forKey: hostPastGameHistoryKey)
    }

    private static let pendingRoomCodeKey = "bingo_pending_join_room_code_v1"
    private static let pendingRoomCodeSavedAtKey = "bingo_pending_join_room_code_saved_at_v1"

    /// QRディープリンクで受け取った4桁ルームコードを一時保存する（12時間で自動失効）
    static func savePendingRoomCode(_ code: String) {
        let digits = code.filter(\.isNumber)
        guard digits.count == 4 else { return }
        UserDefaults.standard.set(digits, forKey: pendingRoomCodeKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: pendingRoomCodeSavedAtKey)
    }

    static func loadPendingRoomCode() -> String? {
        guard let saved = UserDefaults.standard.string(forKey: pendingRoomCodeKey), saved.count == 4 else {
            return nil
        }
        let savedAt = UserDefaults.standard.double(forKey: pendingRoomCodeSavedAtKey)
        if savedAt > 0 && Date().timeIntervalSince1970 - savedAt > 12 * 3600 {
            clearPendingRoomCode()
            return nil
        }
        return saved
    }

    static func clearPendingRoomCode() {
        UserDefaults.standard.removeObject(forKey: pendingRoomCodeKey)
        UserDefaults.standard.removeObject(forKey: pendingRoomCodeSavedAtKey)
    }

    static func loadPastGameHistory() -> [PastGameRecord] {
        loadCodable([PastGameRecord].self, forKey: hostPastGameHistoryKey) ?? []
    }

    // MARK: - Player Storage

    static func loadOrCreatePlayerID() -> String {
        if let keychainData = loadFromKeychain(account: playerIDKey),
           let idString = String(data: keychainData, encoding: .utf8),
           !idString.isEmpty {
            UserDefaults.standard.set(idString, forKey: playerIDKey)
            return idString
        }
        if let existing = UserDefaults.standard.string(forKey: playerIDKey), !existing.isEmpty {
            if let data = existing.data(using: .utf8) {
                saveToKeychain(data: data, account: playerIDKey)
            }
            return existing
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: playerIDKey)
        if let data = newID.data(using: .utf8) {
            saveToKeychain(data: data, account: playerIDKey)
        }
        return newID
    }

    static func savePlayerCardCells(_ cells: [BingoCardCell]) {
        // ゲーム進行状態は UserDefaults のみに保存（再インストール時に古いロック状態が残留しないようにし、メインスレッドの Keychain 書き込み負荷も解消）
        saveCodable(cells, forKey: playerCardCellsKey, mirrorToKeychain: false)
    }

    static func loadPlayerCardCells() -> [BingoCardCell]? {
        if let cells = loadCodable([BingoCardCell].self, forKey: playerCardCellsKey),
           cells.count == 25 {
            return cells
        }
        return nil
    }

    static func savePlayerIsAutoPunch(_ isAutoPunch: Bool) {
        UserDefaults.standard.set(isAutoPunch, forKey: playerIsAutoPunchKey)
    }

    static func loadPlayerIsAutoPunch() -> Bool {
        UserDefaults.standard.bool(forKey: playerIsAutoPunchKey)
    }

    static func savePlayerName(_ name: String) {
        UserDefaults.standard.set(name, forKey: playerNameKey)
    }

    static func loadPlayerName() -> String? {
        UserDefaults.standard.string(forKey: playerNameKey)
    }

    static func clearPlayerCardCells() {
        UserDefaults.standard.removeObject(forKey: playerCardCellsKey)
        UserDefaults.standard.removeObject(forKey: playerDrawnNumbersKey)
        UserDefaults.standard.removeObject(forKey: playerGameSessionIDKey)
        deleteFromKeychain(account: playerCardCellsKey)
        deleteFromKeychain(account: playerDrawnNumbersKey)
        deleteFromKeychain(account: playerGameSessionIDKey)
    }

    static func savePlayerLockedHostID(_ hostID: String) {
        UserDefaults.standard.set(hostID, forKey: playerLockedHostIDKey)
    }

    static func loadPlayerLockedHostID() -> String? {
        if let existing = UserDefaults.standard.string(forKey: playerLockedHostIDKey), !existing.isEmpty {
            return existing
        }
        return nil
    }

    static func clearPlayerLockedHostID() {
        UserDefaults.standard.removeObject(forKey: playerLockedHostIDKey)
        deleteFromKeychain(account: playerLockedHostIDKey)
    }

    static func savePlayerGameSessionID(_ sessionID: String) {
        UserDefaults.standard.set(sessionID, forKey: playerGameSessionIDKey)
    }

    static func loadPlayerGameSessionID() -> String? {
        if let existing = UserDefaults.standard.string(forKey: playerGameSessionIDKey), !existing.isEmpty {
            return existing
        }
        return nil
    }

    static func savePlayerDrawnNumbers(_ numbers: [Int]) {
        saveCodable(numbers, forKey: playerDrawnNumbersKey, mirrorToKeychain: false)
    }

    static func loadPlayerDrawnNumbers() -> [Int] {
        if let numbers = loadCodable([Int].self, forKey: playerDrawnNumbersKey) {
            return numbers
        }
        return []
    }

    static func archivePlayerGameHistory(
        cardCells: [BingoCardCell],
        drawnNumbers: [Int],
        bingoLineCount: Int,
        reachLineCount: Int
    ) {
        let punchedNonFreeCount = cardCells.filter { !$0.isFree && $0.isPunched }.count
        guard !drawnNumbers.isEmpty || punchedNonFreeCount > 0 else { return }

        var history = loadPlayerPastGameHistory()
        let record = PastPlayerGameRecord(
            id: UUID(),
            savedAt: Date(),
            cardCells: cardCells,
            drawnNumbers: drawnNumbers,
            bingoLineCount: bingoLineCount,
            reachLineCount: reachLineCount
        )
        history.insert(record, at: 0)
        if history.count > maxHistoryCount {
            history = Array(history.prefix(maxHistoryCount))
        }
        saveCodable(history, forKey: playerPastGameHistoryKey)
    }

    static func loadPlayerPastGameHistory() -> [PastPlayerGameRecord] {
        loadCodable([PastPlayerGameRecord].self, forKey: playerPastGameHistoryKey) ?? []
    }

    static func savePlayerIsSoundEnabled(_ isEnabled: Bool) {
        UserDefaults.standard.set(isEnabled, forKey: playerIsSoundEnabledKey)
    }

    static func loadPlayerIsSoundEnabled() -> Bool {
        if UserDefaults.standard.object(forKey: playerIsSoundEnabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: playerIsSoundEnabledKey)
    }

    // MARK: - Local Network Guide & Review Prompt Tracking

    static func hasSeenLocalNetworkGuide() -> Bool {
        UserDefaults.standard.bool(forKey: hasSeenLocalNetworkGuideKey)
    }

    static func markLocalNetworkGuideSeen() {
        UserDefaults.standard.set(true, forKey: hasSeenLocalNetworkGuideKey)
    }

    static func shouldRequestReviewForCurrentVersion() -> Bool {
        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        return UserDefaults.standard.string(forKey: lastReviewedAppVersionKey) != currentVersion
    }

    static func markReviewRequestedForCurrentVersion() {
        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        UserDefaults.standard.set(currentVersion, forKey: lastReviewedAppVersionKey)
    }
}
