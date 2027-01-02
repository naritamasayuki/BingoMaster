import MultipeerConnectivity
import XCTest
@testable import BingoMaster

// MARK: - In-Memory Test Doubles (実機ストレージやスピーカーに依存しない高速ユニットテスト用モック)

final class InMemoryBingoStorage: BingoStorageProviding {
    var activeRole: String?
    var hostID: String = "test-host-id-0001"
    var hostGameSessionID: String = "session-0001"
    var hostDrawnNumbers: [Int] = []
    var hostPlayerStatuses: [String: PlayerToHostPayload] = [:]
    var hostRegisteredCards: [String: [Int]] = [:]
    var hostBingoOrder: [String] = []
    var hostSpinDurationMode: String?
    var pastGameHistory: [PastGameRecord] = []

    var playerID: String = "test-player-id-0001"
    var playerCardCells: [BingoCardCell]?
    var playerIsAutoPunch: Bool = false
    var playerIsSoundEnabled: Bool = true
    var playerName: String? = "テスト太郎"
    var playerLockedHostID: String?
    var playerGameSessionID: String?
    var playerDrawnNumbers: [Int] = []
    var playerPastGameHistory: [PastPlayerGameRecord] = []

    func saveActiveRole(_ role: String) { activeRole = role }
    func loadActiveRole() -> String? { activeRole }

    func saveHostDrawnNumbers(_ numbers: [Int]) { hostDrawnNumbers = numbers }
    func loadHostDrawnNumbers() -> [Int] { hostDrawnNumbers }
    func saveHostPlayerStatuses(_ statuses: [String: PlayerToHostPayload]) { hostPlayerStatuses = statuses }
    func loadHostPlayerStatuses() -> [String: PlayerToHostPayload] { hostPlayerStatuses }
    func saveHostRegisteredCards(_ cards: [String: [Int]]) { hostRegisteredCards = cards }
    func loadHostRegisteredCards() -> [String: [Int]] { hostRegisteredCards }
    func saveHostBingoOrder(_ order: [String]) { hostBingoOrder = order }
    func loadHostBingoOrder() -> [String] { hostBingoOrder }
    func clearHostData() {
        hostDrawnNumbers = []
        hostPlayerStatuses = [:]
        hostRegisteredCards = [:]
        hostBingoOrder = []
    }
    func loadOrCreateHostID() -> String { hostID }
    func loadOrCreateHostGameSessionID() -> String { hostGameSessionID }
    @discardableResult
    func regenerateHostGameSessionID() -> String {
        hostGameSessionID = "session-\(UUID().uuidString.prefix(8))"
        return hostGameSessionID
    }
    func saveHostSpinDurationMode(_ rawValue: String) { hostSpinDurationMode = rawValue }
    func loadHostSpinDurationMode() -> String? { hostSpinDurationMode }
    func archiveGameHistory(
        _ drawnNumbers: [Int],
        players: [PlayerToHostPayload],
        bingoRanking: [String] = [],
        prizeSnapshot: [String] = [],
        bingoOrderKeys: [String] = []
    ) {
        guard !drawnNumbers.isEmpty || !players.isEmpty || !bingoRanking.isEmpty else { return }
        pastGameHistory.insert(
            PastGameRecord(
                drawnNumbers: drawnNumbers,
                players: players,
                bingoRanking: bingoRanking,
                prizeSnapshot: prizeSnapshot,
                bingoOrderKeys: bingoOrderKeys
            ),
            at: 0
        )
    }
    func loadPastGameHistory() -> [PastGameRecord] { pastGameHistory }
    var paperCardSeed: UInt64 = 123_456_789
    func loadOrCreatePaperCardSeed() -> UInt64 { paperCardSeed }

    func loadOrCreatePlayerID() -> String { playerID }
    func savePlayerCardCells(_ cells: [BingoCardCell]) { playerCardCells = cells }
    func loadPlayerCardCells() -> [BingoCardCell]? { playerCardCells }
    func savePlayerIsAutoPunch(_ isAutoPunch: Bool) { playerIsAutoPunch = isAutoPunch }
    func loadPlayerIsAutoPunch() -> Bool { playerIsAutoPunch }
    func savePlayerIsSoundEnabled(_ isEnabled: Bool) { playerIsSoundEnabled = isEnabled }
    func loadPlayerIsSoundEnabled() -> Bool { playerIsSoundEnabled }
    func savePlayerName(_ name: String) { playerName = name }
    func loadPlayerName() -> String? { playerName }
    func clearPlayerCardCells() {
        playerCardCells = nil
        playerDrawnNumbers = []
    }
    func savePlayerLockedHostID(_ hostID: String) { playerLockedHostID = hostID }
    func loadPlayerLockedHostID() -> String? { playerLockedHostID }
    func clearPlayerLockedHostID() { playerLockedHostID = nil }
    func savePlayerGameSessionID(_ sessionID: String) { playerGameSessionID = sessionID }
    func loadPlayerGameSessionID() -> String? { playerGameSessionID }
    func savePlayerDrawnNumbers(_ numbers: [Int]) { playerDrawnNumbers = numbers }
    func loadPlayerDrawnNumbers() -> [Int] { playerDrawnNumbers }
    func archivePlayerGameHistory(
        cardCells: [BingoCardCell],
        drawnNumbers: [Int],
        bingoLineCount: Int,
        reachLineCount: Int
    ) {
        let punchedCount = cardCells.filter { !$0.isFree && $0.isPunched }.count
        guard !drawnNumbers.isEmpty || punchedCount > 0 else { return }
        playerPastGameHistory.insert(
            PastPlayerGameRecord(
                id: UUID(),
                savedAt: Date(),
                cardCells: cardCells,
                drawnNumbers: drawnNumbers,
                bingoLineCount: bingoLineCount,
                reachLineCount: reachLineCount
            ),
            at: 0
        )
    }
    func loadPlayerPastGameHistory() -> [PastPlayerGameRecord] { playerPastGameHistory }
}

@MainActor
final class MockBingoSyncManager: BingoSyncManaging {
    var connectedPeerNames: [String] = []
    var isActive: Bool = false
    var preferredHostID: String?
    var preferredRoomCode: String?
    private(set) var disconnectCurrentHostCount = 0

    var onPeerConnectedToHost: ((MCPeerID) -> Void)?
    var onPeerConnectedToPlayer: ((MCPeerID) -> Void)?
    var onReceivePlayerPayload: ((PlayerToHostPayload) -> Void)?
    var onReceiveHostPayload: ((HostToPlayerPayload) -> Void)?

    private(set) var sentHostPayloads: [HostToPlayerPayload] = []
    private(set) var sentPlayerPayloads: [PlayerToHostPayload] = []

    func startHosting() { isActive = true }
    func startBrowsing() { isActive = true }
    func stop() { isActive = false }
    func disconnectCurrentHost() { disconnectCurrentHostCount += 1 }

    func sendHostPayload(_ payload: HostToPlayerPayload, to targetPeers: [MCPeerID]?) {
        sentHostPayloads.append(payload)
    }

    func sendPlayerPayload(_ payload: PlayerToHostPayload) {
        sentPlayerPayloads.append(payload)
    }
}

@MainActor
final class MockBingoAudioPlayer: BingoAudioPlaying {
    var isSoundEnabled: Bool = true
    private(set) var lastConfiguredIsHost: Bool?
    private(set) var spinTickCount = 0
    private(set) var numberDecidedCount = 0
    private(set) var punchCellCount = 0
    private(set) var reachEffectCount = 0
    private(set) var bingoEffectCount = 0

    func configureForRole(_ isHost: Bool) { lastConfiguredIsHost = isHost }
    func playSpinTick() { spinTickCount += 1 }
    func playNumberDecided() { numberDecidedCount += 1 }
    func playPunchCell() { punchCellCount += 1 }
    func playReachEffect() { reachEffectCount += 1 }
    func playBingoEffect() { bingoEffectCount += 1 }
}

@MainActor
final class MockBingoSpeaker: BingoSpeechProviding {
    var isSpeaking: Bool = false
    private(set) var spokenNumbers: [Int] = []
    private(set) var spokenStatuses: [(String, PlayerToHostPayload.PlayerStatus)] = []

    func formattedPhrase(for number: Int) -> String {
        "\(BingoColumn.column(for: number).rawValue)の、\(number)番"
    }

    @discardableResult
    func speakDrawnNumber(_ number: Int, totalDrawnCount: Int) -> String? {
        spokenNumbers.append(number)
        return nil
    }

    func speakPlayerStatus(playerName: String, status: PlayerToHostPayload.PlayerStatus) {
        spokenStatuses.append((playerName, status))
    }

    func speakHistory(_ drawnNumbers: [Int]) {
        isSpeaking = true
    }

    func stopSpeaking() {
        isSpeaking = false
    }
}

// MARK: - Test Suite

final class BingoMasterTests: XCTestCase {

    // MARK: 1. BingoLogic Tests

    func testGenerateCardProducesValid25CellsWithCenterFree() {
        let cells = BingoLogic.generateCard()
        XCTAssertEqual(cells.count, 25)
        XCTAssertTrue(cells[12].isFree)
        XCTAssertEqual(cells[12].number, 0)
        XCTAssertTrue(cells[12].isPunched)
        XCTAssertTrue(BingoLogic.isValidCardNumbers(cells.map { $0.number }))
    }

    func testIsValidCardNumbersRejectsTamperedCards() {
        let validCard = BingoLogic.generateCard().map { $0.number }
        XCTAssertTrue(BingoLogic.isValidCardNumbers(validCard))

        // 1. 要素数不足
        XCTAssertFalse(BingoLogic.isValidCardNumbers(Array(validCard.prefix(24))))

        // 2. 中央FREEマス(index 12)が0以外に改ざんされた場合
        var nonZeroCenter = validCard
        nonZeroCenter[12] = 35
        XCTAssertFalse(BingoLogic.isValidCardNumbers(nonZeroCenter))

        // 3. B列(index 0)にO列の数字(75)が混入した場合
        var outOfColumnRange = validCard
        outOfColumnRange[0] = 75
        XCTAssertFalse(BingoLogic.isValidCardNumbers(outOfColumnRange))

        // 4. 同一列内で重複数字がある場合
        var duplicatedNumber = validCard
        duplicatedNumber[5] = duplicatedNumber[0]
        XCTAssertFalse(BingoLogic.isValidCardNumbers(duplicatedNumber))
    }

    func testReconstructVerifiedCellsBlocksUnpunchedOrUndrawnCheatClaims() {
        let card = BingoLogic.generateCard()
        let numbers = card.map { $0.number }
        let firstCellNumber = numbers[0]
        let secondCellNumber = numbers[1] // 司会者がまだ引いていない数字

        // 司会者は 0番目 の数字だけを引いたが、参加者が不正に 0, 1, 2, 3, 4（横1列全部）を開けたと申告したケース
        let verifiedCells = BingoLogic.reconstructVerifiedCells(
            cardNumbers: numbers,
            punchedIndices: [0, 1, 2, 3, 4, 12],
            hostDrawnNumbers: [firstCellNumber]
        )

        XCTAssertTrue(verifiedCells[0].isPunched, "司会者が引いた番号は穴あけ有効になること")
        XCTAssertFalse(verifiedCells[1].isPunched, "司会者が引いていない番号(\(secondCellNumber))は不正申告されても絶対に穴あけ無効になること")

        let evaluation = BingoLogic.evaluate(cells: verifiedCells)
        XCTAssertEqual(evaluation.status, .normal)
        XCTAssertEqual(evaluation.bingoLineCount, 0)
    }

    func testEvaluateDetectsReachAndBingoAcrossLines() {
        var cells = BingoLogic.generateCard()
        // 最上段 [0, 1, 2, 3, 4] のうち4マスを開けてリーチを検証
        for idx in [0, 1, 2, 3] {
            cells[idx].isDrawn = true
            cells[idx].isPunched = true
        }
        let reachEval = BingoLogic.evaluate(cells: cells)
        XCTAssertEqual(reachEval.status, .reach)
        XCTAssertEqual(reachEval.reachLineCount, 1)
        XCTAssertEqual(reachEval.bingoLineCount, 0)

        // 5マス目(index 4)を開けてビンゴ達成を検証
        cells[4].isDrawn = true
        cells[4].isPunched = true
        let bingoEval = BingoLogic.evaluate(cells: cells)
        XCTAssertEqual(bingoEval.status, .bingo)
        XCTAssertEqual(bingoEval.bingoLineCount, 1)
        XCTAssertTrue(bingoEval.bingoCellIDs.isSuperset(of: [0, 1, 2, 3, 4]))
    }

    // MARK: 2. SyncPayload Backward Compatibility Tests

    func testSyncPayloadBackwardCompatibleDecoding() throws {
        // 旧バージョンの最小限JSON（新規フィールド欠落）でもクラッシュせずデフォルト値でデコードできることを検証
        let legacyPlayerJSON = """
        {
            "playerName": "佐藤",
            "status": "reach",
            "reachLineCount": 2
        }
        """.data(using: .utf8)!

        let decodedPlayer = try JSONDecoder().decode(PlayerToHostPayload.self, from: legacyPlayerJSON)
        XCTAssertEqual(decodedPlayer.playerName, "佐藤")
        XCTAssertEqual(decodedPlayer.status, .reach)
        XCTAssertEqual(decodedPlayer.reachLineCount, 2)
        XCTAssertEqual(decodedPlayer.bingoLineCount, 0)
        XCTAssertTrue(decodedPlayer.cardNumbers.isEmpty)
        XCTAssertFalse(decodedPlayer.requestSync)
    }

    // MARK: 3. HostViewModel Anti-Cheat & Reset Flow Tests

    @MainActor
    func testHostViewModelRejectsFakeBingoClaimAndLocksPlayerCard() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let speaker = MockBingoSpeaker()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: audio, speaker: speaker)

        let originalCard = BingoLogic.generateCard().map { $0.number }

        // 司会者がまだ1球も引いていない状態で、参加者が「ビンゴ達成！」と虚偽のペイロードを送信したケース
        let fakeBingoPayload = PlayerToHostPayload(
            playerID: "player-A",
            playerName: "不正テスト選手",
            status: .bingo,
            bingoLineCount: 1,
            reachLineCount: 0,
            cardNumbers: originalCard,
            punchedIndices: [0, 1, 2, 3, 4, 12]
        )
        hostVM.handleReceivedPlayerPayload(fakeBingoPayload)

        // 司会者側で自動検算され、ステータスは .normal（ビンゴ0本）に補正されること
        let verified = hostVM.playerStatuses["player-A"]
        XCTAssertNotNil(verified)
        XCTAssertEqual(verified?.status, .normal)
        XCTAssertEqual(verified?.bingoLineCount, 0)
        XCTAssertEqual(audio.bingoEffectCount, 0)
        XCTAssertEqual(hostVM.registeredPlayerCards["player-A"], originalCard)
    }

    @MainActor
    func testHostViewModelTwoStepResetArchivesHistoryAndRegeneratesSession() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let speaker = MockBingoSpeaker()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: audio, speaker: speaker)

        let initialSessionID = hostVM.gameSessionID
        hostVM.commitNextNumberDraw(forcedNumber: 7)
        hostVM.commitNextNumberDraw(forcedNumber: 22)
        XCTAssertEqual(hostVM.drawnNumbers, [7, 22])

        // 1回目の確認リクエスト
        hostVM.requestResetGame()
        XCTAssertTrue(hostVM.showFirstResetConfirmationAlert)

        // 2回目の最終確認承認によるリセット実行
        hostVM.confirmResetGame()
        XCTAssertTrue(hostVM.drawnNumbers.isEmpty)
        XCTAssertNotEqual(hostVM.gameSessionID, initialSessionID)
        XCTAssertEqual(hostVM.pastGameHistory.count, 1)
        XCTAssertEqual(hostVM.pastGameHistory.first?.drawnNumbers, [7, 22])
        XCTAssertEqual(sync.sentHostPayloads.last?.action, .resetGame)
    }

    // MARK: 4. PlayerViewModel Late-Join Auto-Punch & Anti-Cheat Tests

    @MainActor
    func testPlayerViewModelLateJoinAutoPunchAndFakeHostProtection() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: audio)

        let cardNumbers = playerVM.cardCells.map { $0.number }
        let targetNumber1 = cardNumbers[0]
        let targetNumber2 = cardNumbers[1]

        // 1. 本物の司会者(host-real)から途中参加時の出目を受信（手動モード）
        let realHostPayload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-real",
            gameSessionID: "session-1",
            latestNumber: targetNumber2,
            drawnNumbers: [targetNumber1, targetNumber2],
            lockedPlayerCards: [playerVM.playerID: cardNumbers]
        )
        playerVM.handleReceivedHostPayload(realHostPayload)

        XCTAssertEqual(playerVM.highlightedCellCount, 2, "手動モード時は出た数字2マスがハイライト状態になること")
        XCTAssertFalse(playerVM.cardCells[0].isPunched)

        // 2. 途中から「⚡ 自動穴あけモード」をONに切り替えると、すでに出ている2マスが即座に自動で開くこと
        playerVM.isAutoPunch = true
        XCTAssertTrue(playerVM.cardCells[0].isPunched)
        XCTAssertTrue(playerVM.cardCells[1].isPunched)
        XCTAssertEqual(playerVM.highlightedCellCount, 0)

        // 3. ゲーム進行中に偽ホスト(host-spoofed)からリセット信号が送られてきても無視してカードを守ることを検証
        let spoofedResetPayload = HostToPlayerPayload(
            action: .resetGame,
            hostID: "host-spoofed",
            gameSessionID: "session-hacked",
            latestNumber: nil,
            drawnNumbers: []
        )
        playerVM.handleReceivedHostPayload(spoofedResetPayload)
        XCTAssertEqual(playerVM.drawnNumbers, [targetNumber1, targetNumber2], "偽ホストからのリセット要求は遮断されること")
        XCTAssertFalse(playerVM.showHostResetNoticeAlert)
    }

    // MARK: 5. AppConfig AdMob & Privacy Manifest Configuration Tests

    func testAppConfigAdMobIdentifiersAreConfigured() {
        XCTAssertTrue(AppConfig.isAdMobConfigured, "AdMobのアプリIDと広告ユニットIDが両方設定されていること")
        XCTAssertEqual(AppConfig.adMobAppID, "ca-app-pub-4261439423960578~7154869508")
        XCTAssertEqual(AppConfig.adMobBannerUnitID, "ca-app-pub-4261439423960578/9866673659")
    }

    func testPrivacyManifestIsBundledInMainBundle() {
        let privacyManifestURL = Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        XCTAssertNotNil(privacyManifestURL, "App Store提出必須のPrivacyInfo.xcprivacyがバンドルに含まれていること")
    }

    // MARK: 6. BugReportBuilder Tests

    func testBugReportBuilderGeneratesDiagnosticsAndValidURLs() {
        let reportText = BugReportBuilder.buildReportBody(
            category: .bug,
            userDescription: "ルーレット回転中に画面を切り替えた際のテスト報告",
            roleLabel: "司会者モード（ホスト）",
            drawnCount: 18,
            connectedPeerCount: 4,
            systemVersion: "17.5",
            deviceModel: "iPhone"
        )

        XCTAssertTrue(reportText.contains("不具合・バグの報告"))
        XCTAssertTrue(reportText.contains("ルーレット回転中に画面を切り替えた際のテスト報告"))
        XCTAssertTrue(reportText.contains("司会者モード（ホスト）"))
        XCTAssertTrue(reportText.contains("抽選済み 18 球"))
        XCTAssertTrue(reportText.contains("接続ピア数 4 台"))

        let mailURL = BugReportBuilder.makeMailtoURL(category: .bug, reportBody: reportText)
        XCTAssertNotNil(mailURL)
        XCTAssertEqual(mailURL?.scheme, "mailto")
        XCTAssertTrue(mailURL?.absoluteString.contains("doronko.narunaru@gmail.com") == true)

        let issueURL = BugReportBuilder.makeGitHubIssueURL(category: .bug, reportBody: reportText)
        XCTAssertNotNil(issueURL)
        XCTAssertEqual(issueURL?.scheme, "https")

        let webFormURL = BugReportBuilder.makeWebFormURL(
            category: .featureRequest,
            userDescription: "新機能のリクエスト",
            reportBody: reportText
        )
        XCTAssertNotNil(webFormURL)
        XCTAssertEqual(webFormURL?.scheme, "https")
        XCTAssertEqual(webFormURL?.fragment, "feedback")
        XCTAssertTrue(webFormURL?.absoluteString.contains("details=") == true)
    }

    // MARK: 7. Localization & Voice Language Tests

    func testPreferredVoiceLanguageCodeMapsSupportedLocales() {
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["ja-JP"]), "ja-JP")
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["en-US"]), "en-US")
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["zh-Hans-CN"]), "zh-CN")
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["zh-Hant-TW"]), "zh-TW")
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["zh-HK"]), "zh-TW")
        XCTAssertEqual(BingoSpeaker.preferredVoiceLanguageCode(for: ["fr-FR"]), "en-US")
    }

    func testMainBundleIncludesSupportedLocalizations() {
        let localizations = Set(Bundle.main.localizations)
        XCTAssertTrue(localizations.contains("ja"))
        XCTAssertTrue(localizations.contains("en"))
        XCTAssertTrue(localizations.contains("zh-Hans"))
        XCTAssertTrue(localizations.contains("zh-Hant"))
    }

    // MARK: 8. Amazon Affiliate Helper Tests

    func testAmazonAffiliateHelperGeneratesSafeLocalizedURLs() throws {
        let items = AmazonAffiliateHelper.recommendedItems
        XCTAssertGreaterThanOrEqual(items.count, 4)

        let jpLocale = Locale(identifier: "ja_JP")
        let usLocale = Locale(identifier: "en_US")

        for item in items {
            let jpURL = try XCTUnwrap(AmazonAffiliateHelper.makeSearchURL(for: item, locale: jpLocale))
            XCTAssertEqual(jpURL.scheme, "https")
            XCTAssertEqual(jpURL.host, "www.amazon.co.jp")
            XCTAssertEqual(jpURL.path, "/s")
            let jpComponents = try XCTUnwrap(URLComponents(url: jpURL, resolvingAgainstBaseURL: false))
            let jpTag = jpComponents.queryItems?.first(where: { $0.name == "tag" })?.value
            let jpKeyword = jpComponents.queryItems?.first(where: { $0.name == "k" })?.value
            XCTAssertEqual(jpTag, "shirokumacamp-22")
            XCTAssertEqual(jpKeyword, item.searchKeywordJP)

            let usURL = try XCTUnwrap(AmazonAffiliateHelper.makeSearchURL(for: item, locale: usLocale))
            XCTAssertEqual(usURL.scheme, "https")
            XCTAssertEqual(usURL.host, "www.amazon.com")
            XCTAssertEqual(usURL.path, "/s")
            let usComponents = try XCTUnwrap(URLComponents(url: usURL, resolvingAgainstBaseURL: false))
            XCTAssertNil(usComponents.queryItems?.first(where: { $0.name == "tag" }))
            XCTAssertEqual(usComponents.queryItems?.first(where: { $0.name == "k" })?.value, item.searchKeywordGlobal)
        }
    }

    // MARK: 9. Host Auto-Draw & Voice Mute Tests

    @MainActor
    func testHostViewModelVoiceMutePreventsSpeechAndAutoDrawStopsOnReset() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let speaker = MockBingoSpeaker()
        let vm = HostViewModel(syncManager: sync, storage: storage, audioPlayer: audio, speaker: speaker)

        // 音声ミュート時は抽選しても読み上げが呼ばれないこと
        vm.isVoiceAnnouncementEnabled = false
        _ = vm.commitNextNumberDraw(forcedNumber: 12)
        XCTAssertTrue(speaker.spokenNumbers.isEmpty)

        // 音声オン時は読み上げが呼ばれること
        vm.isVoiceAnnouncementEnabled = true
        _ = vm.commitNextNumberDraw(forcedNumber: 24)
        XCTAssertEqual(speaker.spokenNumbers, [24])

        // 自動抽選開始後、ゲームリセットで安全に停止すること
        vm.startAutoDraw()
        XCTAssertTrue(vm.isAutoDrawActive)
        vm.confirmResetGame()
        XCTAssertFalse(vm.isAutoDrawActive)
        XCTAssertEqual(vm.autoDrawCountdown, 0)
    }

    // MARK: 10. Audit Regression Tests (Ver 1.2 Build 2)

    @MainActor
    func testPlayerLeaveCurrentGameClearsLockAndArchivesHistory() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let vm = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: audio)
        vm.isAutoPunch = true

        let hostPayload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: "HOST-A",
            gameSessionID: "SESSION-1",
            latestNumber: 41,
            drawnNumbers: [5, 22, 41],
            lockedPlayerCards: [:]
        )
        vm.handleReceivedHostPayload(hostPayload)
        XCTAssertTrue(vm.isGameInProgress)
        XCTAssertEqual(vm.lockedHostID, "HOST-A")

        // 退出操作によりロック・出目が解除され、過去履歴へ保存されること
        vm.leaveCurrentGame()
        XCTAssertFalse(vm.isGameInProgress)
        XCTAssertNil(vm.lockedHostID)
        XCTAssertNil(vm.currentGameSessionID)
        XCTAssertTrue(vm.drawnNumbers.isEmpty)
        XCTAssertEqual(vm.pastGameHistory.count, 1)
    }

    @MainActor
    func testPlayerSessionChangeWithDrawnNumbersResetsOldPunchesAndPreventsFalseBingo() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let vm = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: audio)
        vm.isAutoPunch = true

        // セッション1で1行目の4マスをすべて当ててビンゴにする
        let firstRowNumbers = (0..<5).compactMap { index -> Int? in
            let cell = vm.cardCells[index]
            return cell.isFree ? nil : cell.number
        }
        let session1Payload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: "HOST-A",
            gameSessionID: "SESSION-1",
            latestNumber: firstRowNumbers.last,
            drawnNumbers: firstRowNumbers,
            lockedPlayerCards: [:]
        )
        vm.handleReceivedHostPayload(session1Payload)
        XCTAssertEqual(vm.evaluation.status, .bingo)

        // リセット通知を取りこぼした状態で、セッション2の1球目を受信したとき旧ゲームの穴が残らず偽ビンゴにならないこと
        let session2Payload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: "HOST-A",
            gameSessionID: "SESSION-2",
            latestNumber: 1,
            drawnNumbers: [1],
            lockedPlayerCards: [:]
        )
        vm.handleReceivedHostPayload(session2Payload)
        XCTAssertEqual(vm.currentGameSessionID, "SESSION-2")
        XCTAssertTrue(vm.showHostResetNoticeAlert, "カード配り直しを参加者に知らせること")
        XCTAssertEqual(vm.pastGameHistory.count, 1, "前のゲームのカードが履歴に保存されること")
        XCTAssertEqual(vm.evaluation.status, .normal)
        XCTAssertNil(vm.celebrationBannerText)
        let invalidPunched = vm.cardCells.filter { !$0.isFree && !$0.isDrawn && $0.isPunched }
        XCTAssertTrue(invalidPunched.isEmpty)
    }

    @MainActor
    func testMultipeerMaxPlayerPeersIsSeven() {
        XCTAssertEqual(MultipeerSyncManager.maxPlayerPeers, 7)
    }

    @MainActor
    func testPlayerClearsStalePunchesWhenHostDrawnNumbersShrink() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        let cardNumbers = playerVM.cardCells.map { $0.number }
        // 中央行（10, 11, [12=FREE], 13, 14）を開けてビンゴにする
        let rowNumbers = [cardNumbers[10], cardNumbers[11], cardNumbers[13], cardNumbers[14]]

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-real",
            gameSessionID: "session-1",
            latestNumber: rowNumbers.last,
            drawnNumbers: rowNumbers,
            lockedPlayerCards: [playerVM.playerID: cardNumbers]
        ))
        [10, 11, 13, 14].forEach { playerVM.tapCell(at: $0) }
        XCTAssertEqual(playerVM.evaluation.status, .bingo)

        // 同じセッションで司会者が過去履歴を復元し、出目が1球だけに戻った
        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-real",
            gameSessionID: "session-1",
            latestNumber: rowNumbers[0],
            drawnNumbers: [rowNumbers[0]],
            lockedPlayerCards: [playerVM.playerID: cardNumbers]
        ))

        XCTAssertTrue(playerVM.cardCells[10].isPunched, "出目に残っている番号は開いたままであること")
        XCTAssertFalse(playerVM.cardCells[11].isPunched, "出目から消えた番号は閉じること")
        XCTAssertFalse(playerVM.cardCells[13].isPunched)
        XCTAssertFalse(playerVM.cardCells[14].isPunched)
        XCTAssertNotEqual(playerVM.evaluation.status, .bingo, "偽ビンゴが残らないこと")
    }

    @MainActor
    func testHostRestoreFromPastRecordArchivesCurrentGameFirst() {
        let storage = InMemoryBingoStorage()
        storage.hostDrawnNumbers = [5, 18, 33]
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(
            syncManager: sync,
            storage: storage,
            audioPlayer: MockBingoAudioPlayer(),
            speaker: MockBingoSpeaker()
        )
        let pastRecord = PastGameRecord(drawnNumbers: [1, 2], players: [])

        hostVM.restoreFromPastRecord(pastRecord)

        XCTAssertEqual(hostVM.drawnNumbers, [1, 2], "選択した過去履歴の出目が復元されること")
        XCTAssertEqual(hostVM.pastGameHistory.count, 1, "上書き前に進行中ゲームが履歴へ自動退避されること")
        XCTAssertEqual(hostVM.pastGameHistory.first?.drawnNumbers, [5, 18, 33])
    }

    @MainActor
    func testHostDuplicatePlayerNamesUseSequentialSuffixAndSpeakerStripsIt() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(
            syncManager: sync,
            storage: storage,
            audioPlayer: MockBingoAudioPlayer(),
            speaker: MockBingoSpeaker()
        )
        let card1 = BingoLogic.generateCard().map { $0.number }
        let card2 = BingoLogic.generateCard().map { $0.number }

        hostVM.handleReceivedPlayerPayload(PlayerToHostPayload(
            playerID: "p-1",
            playerName: "たろう",
            status: .normal,
            bingoLineCount: 0,
            reachLineCount: 0,
            cardNumbers: card1,
            punchedIndices: [12],
            requestSync: false
        ))
        hostVM.handleReceivedPlayerPayload(PlayerToHostPayload(
            playerID: "p-2",
            playerName: "たろう",
            status: .normal,
            bingoLineCount: 0,
            reachLineCount: 0,
            cardNumbers: card2,
            punchedIndices: [12],
            requestSync: false
        ))

        XCTAssertEqual(hostVM.playerStatuses["p-1"]?.playerName, "たろう")
        XCTAssertEqual(hostVM.playerStatuses["p-2"]?.playerName, "たろう(2)", "重複名は連番(2)が付与されること")
        XCTAssertEqual(BingoSpeaker.sanitizedSpokenName(from: "たろう(2)"), "たろう", "読み上げ時は連番接尾辞が除去されること")
        XCTAssertEqual(BingoSpeaker.sanitizedSpokenName(from: "iPhone(3F2A)"), "iPhone")
    }

    @MainActor
    func testPlayerInitialNicknamePromptAndSoundSettingPersistence() {
        let storage = InMemoryBingoStorage()
        storage.playerName = nil
        let sync = MockBingoSyncManager()
        let audio = MockBingoAudioPlayer()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: audio)

        XCTAssertTrue(playerVM.needsInitialNicknameSetup, "名前未設定時は初回ニックネーム設定が促されること")
        XCTAssertTrue(playerVM.isSoundEnabled)
        XCTAssertTrue(audio.isSoundEnabled)

        playerVM.updatePlayerName("はなこ")
        XCTAssertFalse(playerVM.needsInitialNicknameSetup)
        XCTAssertEqual(playerVM.playerName, "はなこ")

        playerVM.isSoundEnabled = false
        XCTAssertFalse(storage.playerIsSoundEnabled)
        XCTAssertFalse(audio.isSoundEnabled)
    }

    @MainActor
    func testHostGeneratesFourDigitRoomCodeOnStartHosting() {
        let manager = MultipeerSyncManager()
        manager.startHosting()
        XCTAssertEqual(manager.roomCode.count, 4, "4桁のルームコードが生成されること")
        XCTAssertNotNil(Int(manager.roomCode), "ルームコードは4桁の数字であること")
        manager.stop()
        XCTAssertTrue(manager.roomCode.isEmpty, "stop() でルームコードがクリアされること")
    }

    func testBingoCardPDFGeneratorProducesValidPDFData() {
        let pdfData = BingoCardPDFGenerator.generatePDFData(cardCount: 4)
        XCTAssertGreaterThan(pdfData.count, 500, "印刷用PDFデータが生成されること")
        let header = String(data: pdfData.prefix(5), encoding: .ascii)
        XCTAssertEqual(header, "%PDF-", "有効なPDFヘッダーを持つこと")

        let tempURL = BingoCardPDFGenerator.writeTemporaryPDF(cardCount: 2)
        XCTAssertNotNil(tempURL)
        if let url = tempURL {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            try? FileManager.default.removeItem(at: url)
        }
    }

    @MainActor
    func testHostRecordsBingoRankOrderAndClearsOnReset() {
        let storage = InMemoryBingoStorage()
        let cardA = BingoLogic.generateCard().map { $0.number }
        let cardB = BingoLogic.generateCard().map { $0.number }
        let rowA = [cardA[10], cardA[11], cardA[13], cardA[14]]
        let rowB = [cardB[10], cardB[11], cardB[13], cardB[14]]
        storage.hostDrawnNumbers = Array(Set(rowA + rowB))

        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(
            syncManager: sync,
            storage: storage,
            audioPlayer: MockBingoAudioPlayer(),
            speaker: MockBingoSpeaker()
        )

        // 先に B、次に A がビンゴ達成
        hostVM.handleReceivedPlayerPayload(PlayerToHostPayload(
            playerID: "player-B",
            playerName: "はなこ",
            status: .bingo,
            bingoLineCount: 1,
            reachLineCount: 0,
            cardNumbers: cardB,
            punchedIndices: [10, 11, 12, 13, 14],
            requestSync: false
        ))
        hostVM.handleReceivedPlayerPayload(PlayerToHostPayload(
            playerID: "player-A",
            playerName: "たろう",
            status: .bingo,
            bingoLineCount: 1,
            reachLineCount: 0,
            cardNumbers: cardA,
            punchedIndices: [10, 11, 12, 13, 14],
            requestSync: false
        ))

        XCTAssertEqual(hostVM.bingoRank(for: "player-B"), 1, "先着1位が記録されること")
        XCTAssertEqual(hostVM.bingoRank(for: "player-A"), 2, "先着2位が記録されること")
        XCTAssertEqual(storage.hostBingoOrder, ["player-B", "player-A"])

        hostVM.confirmResetGame()
        XCTAssertNil(hostVM.bingoRank(for: "player-B"))
        XCTAssertTrue(hostVM.bingoOrder.isEmpty)
    }

    @MainActor
    func testPlayerDisconnectsWhenLockedHostMismatchesAndDefersReviewUntilResetDismiss() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        let cardNumbers = playerVM.cardCells.map { $0.number }
        let rowNumbers = [cardNumbers[10], cardNumbers[11], cardNumbers[13], cardNumbers[14]]

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-A",
            gameSessionID: "session-1",
            latestNumber: rowNumbers.last,
            drawnNumbers: rowNumbers,
            lockedPlayerCards: [playerVM.playerID: cardNumbers]
        ))
        XCTAssertEqual(sync.preferredHostID, "host-A")

        // ビンゴ達成時点ではゲーム途中なのでまだレビュー依頼フラグを立てない
        [10, 11, 13, 14].forEach { playerVM.tapCell(at: $0) }
        XCTAssertEqual(playerVM.evaluation.status, .bingo)
        XCTAssertFalse(playerVM.shouldRequestReview, "ビンゴ直後のゲーム途中ではレビュー依頼を出さないこと")

        // 別の司会者から届いたら切断＆通知されること
        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-B",
            gameSessionID: "session-other",
            latestNumber: 1,
            drawnNumbers: [1],
            lockedPlayerCards: [:]
        ))
        XCTAssertEqual(sync.disconnectCurrentHostCount, 1)
        XCTAssertNotNil(playerVM.antiCheatAlertMessage)

        // リセット通知のアラートを閉じた後に初めてレビュー依頼フラグが立つこと
        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .resetGame,
            hostID: "host-A",
            gameSessionID: "session-2",
            latestNumber: nil,
            drawnNumbers: [],
            lockedPlayerCards: [:]
        ))
        XCTAssertFalse(playerVM.shouldRequestReview)
        playerVM.requestReviewIfBingoAchievedInLastGame()
        XCTAssertTrue(playerVM.shouldRequestReview)
    }

    func testMultipeerHostTagIsStableSixteenHexCharsAndAppStoreURLIsValid() {
        let tag1 = MultipeerSyncManager.hostTag(for: "host-uuid-1234")
        let tag2 = MultipeerSyncManager.hostTag(for: "host-uuid-1234")
        let tagOther = MultipeerSyncManager.hostTag(for: "host-uuid-9999")
        XCTAssertEqual(tag1, tag2)
        XCTAssertEqual(tag1.count, 16)
        XCTAssertNotEqual(tag1, tagOther)
        XCTAssertEqual(AppConfig.appStoreURL.absoluteString, "https://apps.apple.com/app/id6837661914")
    }

    @MainActor
    func testHostUpgradeStoreEntitlementsTemporaryPerkAndPrizes() {
        let suiteName = "BingoMasterTests.HostUpgradeStore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostUpgradeStore(defaults: defaults, startListening: false)
        let baseDate = Date(timeIntervalSince1970: 1_765_500_000)

        XCTAssertFalse(store.isAdFree(at: baseDate))
        XCTAssertFalse(store.hasActiveEventPerks(at: baseDate))

        // リワード広告による12時間体験：広告非表示は false のまま、イベント演出のみ有効
        store.grantTemporaryEventPerk(hours: 12, now: baseDate)
        XCTAssertFalse(store.isAdFree(at: baseDate.addingTimeInterval(3600)))
        XCTAssertTrue(store.hasActiveEventPerks(at: baseDate.addingTimeInterval(3600)))
        XCTAssertFalse(store.hasActiveEventPerks(at: baseDate.addingTimeInterval(13 * 3600)))

        // 72時間イベントパス：有効期限内は広告非表示＋演出有効、期限切れ後は無効
        store.applyEntitlementStateForTesting(
            hasPro: false,
            eventPassExpiresAt: baseDate.addingTimeInterval(HostUpgradeStore.eventPassDuration)
        )
        XCTAssertTrue(store.isAdFree(at: baseDate.addingTimeInterval(71 * 3600)))
        XCTAssertFalse(store.isAdFree(at: baseDate.addingTimeInterval(73 * 3600)))

        // 景品リストのパースと順位割当
        store.applyEntitlementStateForTesting(hasPro: true, eventPassExpiresAt: nil)
        store.prizeListText = "和牛ギフト\n\nワイヤレスイヤホン\nカフェチケット"
        XCTAssertEqual(store.prize(forRank: 1), "和牛ギフト")
        XCTAssertEqual(store.prize(forRank: 2), "ワイヤレスイヤホン")
        XCTAssertEqual(store.prize(forRank: 3), "カフェチケット")
        XCTAssertNil(store.prize(forRank: 4))
    }

    func testAmazonAffiliateSeasonalSortingAndHeadlines() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!

        let decDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let janDate = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10))!
        let marDate = calendar.date(from: DateComponents(year: 2027, month: 3, day: 20))!
        let augDate = calendar.date(from: DateComponents(year: 2027, month: 8, day: 5))!

        XCTAssertEqual(AmazonAffiliateHelper.seasonalSortedItems(now: decDate, calendar: calendar).first?.id, "prizes")
        XCTAssertEqual(AmazonAffiliateHelper.seasonalSortedItems(now: janDate, calendar: calendar).first?.id, "prizes")
        XCTAssertEqual(AmazonAffiliateHelper.seasonalSortedItems(now: marDate, calendar: calendar).first?.id, "party-goods")
        XCTAssertEqual(AmazonAffiliateHelper.seasonalSortedItems(now: augDate, calendar: calendar).first?.id, "paper-cards")

        XCTAssertFalse(AmazonAffiliateHelper.seasonalHeadline(now: decDate, calendar: calendar).isEmpty)
        XCTAssertFalse(AmazonAffiliateHelper.seasonalHeadline(now: janDate, calendar: calendar).isEmpty)
        XCTAssertFalse(AmazonAffiliateHelper.seasonalHeadline(now: marDate, calendar: calendar).isEmpty)
    }

    func testPDFGeneratorSupportsCustomEventTitleHundredCardsAndFooterToggle() {
        let data = BingoCardPDFGenerator.generatePDFData(
            cardCount: 100,
            eventTitle: "2026 忘年会ビンゴ大会",
            showsAppFooter: false
        )
        XCTAssertGreaterThan(data.count, 5_000)
        XCTAssertEqual(String(data: data.prefix(5), encoding: .ascii), "%PDF-")
    }

    @MainActor
    func testPlayerViewModelTracksPreviousGameDrawCountOnHostReset() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        let drawn = Array(1...12)

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "host-A",
            gameSessionID: "session-1",
            latestNumber: 12,
            drawnNumbers: drawn,
            lockedPlayerCards: [:]
        ))
        XCTAssertEqual(playerVM.drawnNumbers.count, 12)

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .resetGame,
            hostID: "host-A",
            gameSessionID: "session-2",
            latestNumber: nil,
            drawnNumbers: [],
            lockedPlayerCards: [:]
        ))
        XCTAssertEqual(playerVM.previousGameDrawCount, 12)
        XCTAssertTrue(playerVM.drawnNumbers.isEmpty)
    }

    func testBugReportBuilderFormSubmitURLPayloadAndMockSubmission() async throws {
        let endpointURL = BugReportBuilder.makeFormSubmitURL(endpoint: "doronko.narunaru@gmail.com")
        XCTAssertEqual(endpointURL?.absoluteString, "https://formsubmit.co/ajax/doronko.narunaru@gmail.com")
        XCTAssertNil(BugReportBuilder.makeFormSubmitURL(endpoint: "   "))

        let payloadData = try XCTUnwrap(
            BugReportBuilder.makeFormSubmitPayload(category: .featureRequest, reportBody: "匿名送信テスト本文")
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: String])
        XCTAssertEqual(json["_captcha"], "false")
        XCTAssertEqual(json["_template"], "table")
        XCTAssertEqual(json["message"], "匿名送信テスト本文")
        XCTAssertTrue((json["_subject"] ?? "").contains("ビンゴマスター"))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockFormSubmitURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockFormSubmitURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let body = Data(#"{"success":"true","message":"The form was submitted successfully."}"#.utf8)
            return (response, body)
        }

        try await BugReportBuilder.submitAnonymously(
            category: .bug,
            reportBody: "テスト送信",
            session: mockSession
        )

        MockFormSubmitURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        do {
            try await BugReportBuilder.submitAnonymously(
                category: .bug,
                reportBody: "失敗テスト",
                session: mockSession
            )
            XCTFail("HTTP 500 時はエラーを throw すること")
        } catch {
            // 期待通りのエラーハンドリング
        }
    }

    @MainActor
    func testHostUpgradeStoreStackedEventPassExpiryAndClockRollbackGuard() {
        let suiteName = "BingoMasterTests.StackedPass.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = Date(timeIntervalSince1970: 1_766_000_000)
        // 24時間後に2本目を購入すると、残り48時間を失わず144時間後まで延長されること
        let secondPurchase = base.addingTimeInterval(24 * 3600)
        let stackedExpiry = HostUpgradeStore.stackedPassExpiry(purchaseDates: [base, secondPurchase])
        XCTAssertEqual(stackedExpiry, base.addingTimeInterval(144 * 3600))

        // 時計を過去（購入時刻より前）に巻き戻しても有効扱いにならないこと
        let store = HostUpgradeStore(defaults: defaults, startListening: false)
        store.applyEntitlementStateForTesting(
            hasPro: false,
            eventPassExpiresAt: base.addingTimeInterval(72 * 3600),
            eventPassPurchasedAt: base
        )
        XCTAssertFalse(store.isAdFree(at: base.addingTimeInterval(-600)), "時計巻き戻し（5分超）時は無効とすること")
        XCTAssertTrue(store.isAdFree(at: base.addingTimeInterval(-120)), "サーバーとの時計ズレ（5分以内）は許容すること")
        XCTAssertTrue(store.isAdFree(at: base.addingTimeInterval(3600)))
        XCTAssertFalse(store.isAdFree(at: base.addingTimeInterval(72 * 3600)))
    }

    @MainActor
    func testHostIgnoresPayloadFromPlayerLockedToAnotherHost() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage)
        let playerCard = BingoLogic.generateCard().map { $0.number }

        let otherHostTag = MultipeerSyncManager.hostTag(for: "host-A-other")
        hostVM.handleReceivedPlayerPayload(PlayerToHostPayload(
            playerID: "player-locked-to-A",
            playerName: "たろう",
            status: .normal,
            reachLineCount: 0,
            cardNumbers: playerCard,
            punchedIndices: [12],
            requestSync: true,
            expectedHostTag: otherHostTag
        ))

        XCTAssertTrue(hostVM.registeredPlayerCards.isEmpty, "別の司会者にロック中の参加者を台帳へ登録しないこと")
        XCTAssertTrue(hostVM.playerStatuses.isEmpty, "別の司会者にロック中の参加者を名簿へ追加しないこと")
    }

    @MainActor
    func testCurrentPassBlockStartAndClockSkewGrace() {
        let day0 = Date(timeIntervalSince1970: 1_800_000_000)
        let day330 = day0.addingTimeInterval(330 * 24 * 3600)
        let blockStart = HostUpgradeStore.currentPassBlockStart(purchaseDates: [day0, day330])
        XCTAssertEqual(blockStart, day0.addingTimeInterval(330 * 24 * 3600), "離れた購入では最新購入ブロックの開始時刻を返すこと")

        let stackedEnd = HostUpgradeStore.stackedPassExpiry(purchaseDates: [day0, day330])
        XCTAssertEqual(stackedEnd, day330.addingTimeInterval(HostUpgradeStore.eventPassDuration))

        // 5分以内の時計ズレ（購入直後の端末時計遅れ）は許容し、10分前の巻き戻しはブロックする
        let suiteName = "BingoMasterTests.ClockSkewGrace.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("UserDefaults の作成に失敗")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostUpgradeStore(defaults: defaults, startListening: false)
        store.applyEntitlementStateForTesting(
            hasPro: false,
            eventPassExpiresAt: day330.addingTimeInterval(HostUpgradeStore.eventPassDuration),
            eventPassPurchasedAt: blockStart
        )
        XCTAssertTrue(store.isAdFree(at: day330.addingTimeInterval(-120)), "2分程度のサーバー時計ズレは許容すること")
        XCTAssertFalse(store.isAdFree(at: day330.addingTimeInterval(-600)), "10分以上の巻き戻しは拒否すること")
        XCTAssertFalse(store.isAdFree(at: day0.addingTimeInterval(100 * 24 * 3600)), "過去購入より後・今回購入ブロックより前への巻き戻しは拒否すること")
    }

    func testFormSubmitPayloadIncludesHoneypot() throws {
        let data = try XCTUnwrap(
            BugReportBuilder.makeFormSubmitPayload(category: .featureRequest, reportBody: "テスト")
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(json["_honey"], "")
    }

    @MainActor
    func testPaperCardVerificationDeterministicSeedAndRankRegistration() {
        let storage = InMemoryBingoStorage()
        storage.paperCardSeed = 987_654_321
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isVoiceAnnouncementEnabled = false
        hostVM.isBigScreenPresented = true

        let cardA = BingoLogic.paperCardNumbers(eventSeed: storage.paperCardSeed, serial: 23)
        let cardB = BingoLogic.paperCardNumbers(eventSeed: storage.paperCardSeed, serial: 23)
        XCTAssertEqual(cardA, cardB, "同じシードと通し番号からは常に同じカードが再現されること")
        XCTAssertTrue(BingoLogic.isValidCardNumbers(cardA))

        // 中央行（10, 11, [12=FREE], 13, 14）をすべて抽選する
        for num in [cardA[10], cardA[11], cardA[13], cardA[14]] {
            hostVM.commitNextNumberDraw(forcedNumber: num)
        }
        let result = hostVM.verifyPaperCard(serial: 23)
        XCTAssertEqual(result.evaluation.status, .bingo)
        XCTAssertEqual(result.rank, 1)
        XCTAssertEqual(hostVM.bingoOrder, ["paper-23"])
        XCTAssertNotNil(hostVM.activeCelebration)
    }

    @MainActor
    func testDrumRollWAVGenerationProducesValidRIFFHeader() {
        let wav = BingoSoundPlayer.makeDrumRollWAV(duration: 0.5)
        XCTAssertGreaterThan(wav.count, 44)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
    }

    @MainActor
    func testRehearsalModePopulatesThreePlayersAndClearsWithoutArchiving() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isVoiceAnnouncementEnabled = false

        hostVM.startRehearsal()
        XCTAssertTrue(hostVM.isRehearsal)
        XCTAssertEqual(hostVM.playerStatuses.count, 3)

        hostVM.commitNextNumberDraw()
        XCTAssertEqual(hostVM.drawnNumbers.count, 1)

        hostVM.endRehearsal()
        XCTAssertFalse(hostVM.isRehearsal)
        XCTAssertTrue(hostVM.drawnNumbers.isEmpty)
        XCTAssertTrue(hostVM.playerStatuses.isEmpty)
        XCTAssertTrue(hostVM.pastGameHistory.isEmpty, "リハーサル終了時は履歴に保存しないこと")
    }

    @MainActor
    func testSpinStartedAndConfirmedBingoRankSync() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let playerVM = PlayerViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .spinStarted,
            hostID: "HOST-1",
            gameSessionID: "S-1",
            latestNumber: nil,
            drawnNumbers: [],
            lockedPlayerCards: [:]
        ))
        XCTAssertTrue(playerVM.isHostSpinning)

        playerVM.handleReceivedHostPayload(HostToPlayerPayload(
            action: .drawNumber,
            hostID: "HOST-1",
            gameSessionID: "S-1",
            latestNumber: 7,
            drawnNumbers: [7],
            lockedPlayerCards: [:],
            confirmedBingoRanks: [playerVM.playerID: 2]
        ))
        XCTAssertFalse(playerVM.isHostSpinning)
        XCTAssertEqual(playerVM.hostConfirmedRank, 2)
    }

    @MainActor
    func testSpeakerContextualInterjectionRespectsInterval() {
        let speaker = BingoSpeaker.shared
        let first = speaker.interjection(for: AnnounceContext(reachCount: 3, bingoCount: 0), drawn: 10)
        XCTAssertNotNil(first)
        // 間隔8球未満では連続して発話しないこと
        let tooSoon = speaker.interjection(for: AnnounceContext(reachCount: 4, bingoCount: 0), drawn: 15)
        XCTAssertNil(tooSoon)
        // 8球以上空けば状況に応じた合いの手を返すこと
        let next = speaker.interjection(for: AnnounceContext(reachCount: 2, bingoCount: 1), drawn: 20)
        XCTAssertNotNil(next)
    }

    @MainActor
    func testEventPassRemainingReturnsExpectedDuration() {
        let suiteName = "BingoMasterTests.PassRemaining.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("UserDefaults の作成に失敗")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let store = HostUpgradeStore(defaults: defaults, startListening: false)
        store.applyEntitlementStateForTesting(
            hasPro: false,
            eventPassExpiresAt: base.addingTimeInterval(5 * 3600),
            eventPassPurchasedAt: base.addingTimeInterval(-67 * 3600)
        )
        let remaining = store.eventPassRemaining(at: base)
        XCTAssertEqual(remaining, 5 * 3600)
        XCTAssertNil(store.eventPassRemaining(at: base.addingTimeInterval(6 * 3600)))
    }

    @MainActor
    func testRehearsalBlockedDuringActiveGameAndDoesNotDestroyHostData() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isVoiceAnnouncementEnabled = false

        hostVM.commitNextNumberDraw(forcedNumber: 12)
        XCTAssertFalse(hostVM.canStartRehearsal)
        hostVM.startRehearsal()
        XCTAssertFalse(hostVM.isRehearsal, "本番進行中はリハーサルを開始しないこと")
        XCTAssertEqual(hostVM.drawnNumbers, [12], "本番の出目が維持されること")
    }

    @MainActor
    func testCelebrationQueuePreservesSimultaneousWinners() {
        let storage = InMemoryBingoStorage()
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isBigScreenPresented = true

        hostVM.enqueueCelebration(.init(name: "あきら", rank: 1, prize: "特賞"))
        hostVM.enqueueCelebration(.init(name: "ゆき", rank: 2, prize: "1等"))
        XCTAssertEqual(hostVM.activeCelebration?.name, "あきら")
        hostVM.dismissCurrentCelebration()
        XCTAssertEqual(hostVM.activeCelebration?.name, "ゆき")
        hostVM.clearCelebrationQueue()
        XCTAssertNil(hostVM.activeCelebration)
    }

    @MainActor
    func testArchiveGameHistoryPreservesBingoOrderAndPaperWinners() {
        let storage = InMemoryBingoStorage()
        storage.paperCardSeed = 42_424_242
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isVoiceAnnouncementEnabled = false

        let card = BingoLogic.paperCardNumbers(eventSeed: storage.paperCardSeed, serial: 7)
        for num in [card[10], card[11], card[13], card[14]] {
            hostVM.commitNextNumberDraw(forcedNumber: num)
        }
        hostVM.verifyPaperCard(serial: 7, registerIfBingo: true)
        hostVM.confirmResetGame()

        let record = storage.pastGameHistory.first
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.bingoRanking.count, 1)
        XCTAssertTrue(record?.bingoRanking.first?.contains("7") == true)
    }

    @MainActor
    func testCelebrationQueueIgnoredWhenBigScreenClosedAndRestoresOrderKeys() {
        let storage = InMemoryBingoStorage()
        storage.paperCardSeed = 11_223_344
        let sync = MockBingoSyncManager()
        let hostVM = HostViewModel(syncManager: sync, storage: storage, audioPlayer: MockBingoAudioPlayer())
        hostVM.isVoiceAnnouncementEnabled = false

        // 大画面が閉じている間はお祝いキューに溜めないこと
        hostVM.isBigScreenPresented = false
        hostVM.enqueueCelebration(.init(name: "テスト", rank: 1, prize: nil))
        XCTAssertNil(hostVM.activeCelebration)

        hostVM.isBigScreenPresented = true
        hostVM.enqueueCelebration(.init(name: "テスト", rank: 1, prize: nil))
        XCTAssertEqual(hostVM.activeCelebration?.name, "テスト")

        // 紙カード当選 → リセット → 履歴復元で bingoOrderKeys が維持されること
        let card = BingoLogic.paperCardNumbers(eventSeed: storage.paperCardSeed, serial: 3)
        for num in [card[10], card[11], card[13], card[14]] {
            hostVM.commitNextNumberDraw(forcedNumber: num)
        }
        let reg = hostVM.verifyPaperCard(serial: 3, registerIfBingo: true)
        XCTAssertEqual(reg.rank, 1)
        let previewRegistered = hostVM.verifyPaperCard(serial: 3, registerIfBingo: false)
        XCTAssertEqual(previewRegistered.rank, 1, "登録済み紙カードは1段目検算でも既存順位を返すこと")

        hostVM.confirmResetGame()
        XCTAssertTrue(hostVM.bingoOrder.isEmpty)
        if let saved = storage.pastGameHistory.first {
            hostVM.restoreFromPastRecord(saved)
            XCTAssertEqual(hostVM.bingoOrder, ["paper-3"])
        } else {
            XCTFail("履歴が保存されていること")
        }
    }
}

private final class MockFormSubmitURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
