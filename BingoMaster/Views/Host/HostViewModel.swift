import Combine
import Foundation
import MultipeerConnectivity

enum AutoDrawInterval: Int, CaseIterable, Identifiable {
    case five = 5
    case eight = 8
    case twelve = 12
    case fifteen = 15

    var id: Int { rawValue }

    var label: String {
        String(localized: "\(rawValue)秒")
    }
}

enum SpinDurationMode: String, CaseIterable, Identifiable {
    case short = "short"
    case normal = "normal"
    case long = "long"

    var id: String { rawValue }

    /// モードごとのルーレット総演出時間（ドラムロール再生長と同期させる）
    var totalDuration: TimeInterval {
        intervals.reduce(0, +)
    }

    var title: String {
        switch self {
        case .short: return String(localized: "短め")
        case .normal: return String(localized: "普通")
        case .long: return String(localized: "長い")
        }
    }

    var descriptionText: String {
        switch self {
        case .short: return String(localized: "約2.2秒（サクサク進行）")
        case .normal: return String(localized: "約4.0秒（標準の減速演出）")
        case .long: return String(localized: "約6.5秒（ドキドキじらし演出）")
        }
    }

    /// モードごとのルーレット減速インターバル配列
    var intervals: [TimeInterval] {
        switch self {
        case .short:
            return [
                0.04, 0.04, 0.05, 0.05, 0.05, 0.06, 0.06, 0.07,
                0.08, 0.09, 0.10, 0.11, 0.12, 0.14, 0.16, 0.18,
                0.20, 0.24, 0.28
            ]
        case .normal:
            return [
                0.04, 0.04, 0.04, 0.05, 0.05, 0.05, 0.05, 0.06,
                0.06, 0.06, 0.07, 0.07, 0.08, 0.08, 0.09, 0.10,
                0.11, 0.12, 0.13, 0.15, 0.17, 0.19, 0.22, 0.25,
                0.28, 0.32, 0.36, 0.42
            ]
        case .long:
            return [
                0.04, 0.04, 0.04, 0.04, 0.05, 0.05, 0.05, 0.05,
                0.06, 0.06, 0.06, 0.06, 0.07, 0.07, 0.08, 0.08,
                0.09, 0.09, 0.10, 0.11, 0.12, 0.13, 0.14, 0.16,
                0.18, 0.20, 0.22, 0.25, 0.28, 0.32, 0.36, 0.40,
                0.45, 0.50, 0.55, 0.65
            ]
        }
    }
}

@MainActor
final class HostViewModel: ObservableObject {
    @Published private(set) var drawnNumbers: [Int] = [] {
        didSet {
            if !isRehearsal {
                storage.saveHostDrawnNumbers(drawnNumbers)
            }
        }
    }
    @Published private(set) var displayNumber: Int?
    @Published private(set) var isSpinning: Bool = false
    @Published var spinDurationMode: SpinDurationMode = .normal {
        didSet {
            storage.saveHostSpinDurationMode(spinDurationMode.rawValue)
        }
    }

    /// 音声読み上げのオン／オフ設定（静かな会場や司会者の生声進行時にミュート可能）
    @Published var isVoiceAnnouncementEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isVoiceAnnouncementEnabled, forKey: Self.voiceEnabledKey)
            if !isVoiceAnnouncementEnabled {
                speaker.stopSpeaking()
            }
        }
    }

    /// 自動抽選タイマー（Auto-Caller）の状態と設定
    @Published private(set) var isAutoDrawActive: Bool = false
    @Published var autoDrawInterval: AutoDrawInterval = .eight
    @Published private(set) var autoDrawCountdown: Int = 0

    /// 偽司会者によるなりすましリセットや不正配信を防ぐための本物の司会者端末固有ID
    let hostID: String

    /// ゲーム回ごとの固有ID（参加者の不正なカード引き直し防止用）
    @Published private(set) var gameSessionID: String

    /// 自動保存された過去のゲーム履歴一覧
    @Published private(set) var pastGameHistory: [PastGameRecord] = []

    /// 画面上部に表示するトーストバナーメッセージ（合いの手・リーチ/ビンゴ通知）
    @Published var toastMessage: String?
    @Published var toastIsCelebration: Bool = false

    /// 大画面プロジェクター等で全画面表示するビンゴお祝いデータ
    struct BingoCelebration: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rank: Int?
        let prize: String?

        init(id: UUID = UUID(), name: String, rank: Int?, prize: String?) {
            self.id = id
            self.name = name
            self.rank = rank
            self.prize = prize
        }
    }
    /// 大画面プロジェクター等で全画面表示するビンゴお祝い表示キュー（同時ビンゴの上書きを防止）
    @Published private(set) var celebrationQueue: [BingoCelebration] = []
    /// 大画面表示が開かれている時だけお祝いキューへ積むためのフラグ
    @Published var isBigScreenPresented: Bool = false

    var activeCelebration: BingoCelebration? {
        get { celebrationQueue.first }
        set {
            if let value = newValue {
                celebrationQueue = [value]
            } else {
                dismissCurrentCelebration()
            }
        }
    }

    func enqueueCelebration(_ celebration: BingoCelebration) {
        guard isBigScreenPresented else { return }
        celebrationQueue.append(celebration)
    }

    func dismissCurrentCelebration() {
        if !celebrationQueue.isEmpty {
            celebrationQueue.removeFirst()
        }
    }

    func clearCelebrationQueue() {
        celebrationQueue.removeAll()
    }

    /// 景品をすべて払い出した時の終了案内アラート表示フラグ
    @Published var showAllPrizesGivenAlert: Bool = false

    /// 前日に1人で演出・流れをテストするリハーサルモード（終了時は履歴に残さず破棄）
    @Published private(set) var isRehearsal: Bool = false
    private var rehearsalCards: [String: [Int]] = [:]

    /// 登録済み景品リストのうち、まだビンゴ当選者に割り当てられていない残数（未設定時は nil）
    var remainingPrizeCount: Int? {
        let prizes = HostUpgradeStore.shared.prizeListText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !prizes.isEmpty else { return nil }
        return max(0, prizes.count - bingoOrder.count)
    }

    /// 印刷用PDFカードの通し番号検算用シード値（リセット後も保持）
    var paperCardSeed: UInt64 {
        storage.loadOrCreatePaperCardSeed()
    }

    /// 参加者ごとの最新ステータス一覧（変化があるたびに自動保存）
    @Published private(set) var playerStatuses: [String: PlayerToHostPayload] = [:] {
        didSet {
            if !isRehearsal {
                storage.saveHostPlayerStatuses(playerStatuses)
            }
        }
    }

    /// 司会者側でロック保存する「参加者ごとの5×5カード数字配列（アプリ再インストール等による不正カード変更防止台帳）」
    @Published private(set) var registeredPlayerCards: [String: [Int]] = [:] {
        didSet {
            if !isRehearsal {
                storage.saveHostRegisteredCards(registeredPlayerCards)
            }
        }
    }

    /// 誤操作によるゲーム消失を防ぐための2段階確認アラートフラグ（初期選択はいずれも「いいえ」）
    @Published var showFirstResetConfirmationAlert: Bool = false
    @Published var showSecondResetConfirmationAlert: Bool = false
    @Published var showResetCompletedAlert: Bool = false
    /// 10球以上進行したゲームをリセットした後に App Store レビュー依頼を1回だけ促すフラグ
    @Published var shouldRequestReview: Bool = false

    let syncManager: BingoSyncManaging
    let speaker: BingoSpeechProviding
    private let storage: BingoStorageProviding
    private let audioPlayer: BingoAudioPlaying

    private static let voiceEnabledKey = "BingoMaster.host.voiceAnnouncementEnabled"

    private var toastDismissTask: Task<Void, Never>?
    private var spinTask: Task<Void, Never>?
    private var autoDrawTask: Task<Void, Never>?

    var remainingNumbers: [Int] {
        let drawnSet = Set(drawnNumbers)
        return (1...75).filter { !drawnSet.contains($0) }
    }

    var canDrawNext: Bool {
        !isSpinning && !remainingNumbers.isEmpty
    }

    /// 司会者側で検算・確定したビンゴ順位マップ（参加者画面の確認OK表示用）
    private var confirmedBingoRanksMap: [String: Int]? {
        guard !bingoOrder.isEmpty else { return nil }
        var map: [String: Int] = [:]
        for (idx, id) in bingoOrder.enumerated() {
            map[id] = idx + 1
        }
        return map
    }

    /// ビンゴ達成順（先着順に playerKey を記録し、景品の 1位・2位・3位 判定に使う）
    @Published private(set) var bingoOrder: [String] = [] {
        didSet {
            if !isRehearsal {
                storage.saveHostBingoOrder(bingoOrder)
            }
        }
    }

    /// 該当参加者のビンゴ先着順位（1始まり、未達成は nil）
    func bingoRank(for playerKey: String) -> Int? {
        bingoOrder.firstIndex(of: playerKey).map { $0 + 1 }
    }

    init(
        syncManager: BingoSyncManaging,
        storage: BingoStorageProviding = BingoStorage.shared,
        audioPlayer: BingoAudioPlaying? = nil,
        speaker: BingoSpeechProviding? = nil
    ) {
        self.syncManager = syncManager
        self.storage = storage
        self.audioPlayer = audioPlayer ?? BingoSoundPlayer.shared
        self.speaker = speaker ?? BingoSpeaker.shared

        self.hostID = storage.loadOrCreateHostID()
        self.gameSessionID = storage.loadOrCreateHostGameSessionID()
        let saved = storage.loadHostDrawnNumbers()
        self.drawnNumbers = saved
        self.displayNumber = saved.last
        self.playerStatuses = storage.loadHostPlayerStatuses()
        self.registeredPlayerCards = storage.loadHostRegisteredCards()
        self.bingoOrder = storage.loadHostBingoOrder()
        self.pastGameHistory = storage.loadPastGameHistory()

        if let savedModeRaw = storage.loadHostSpinDurationMode(),
           let savedMode = SpinDurationMode(rawValue: savedModeRaw) {
            self.spinDurationMode = savedMode
        }

        if UserDefaults.standard.object(forKey: Self.voiceEnabledKey) != nil {
            self.isVoiceAnnouncementEnabled = UserDefaults.standard.bool(forKey: Self.voiceEnabledKey)
        }

        setupSyncCallbacks()
        reverifyAllPlayersForCurrentDrawnNumbers()
    }

    private func setupSyncCallbacks() {
        // 新規または再接続した参加者に現在の全出目リストとロック済みカード台帳を即時送信
        syncManager.onPeerConnectedToHost = { [weak self] peerID in
            guard let self = self else { return }
            let payload = HostToPlayerPayload(
                action: .drawNumber,
                hostID: self.hostID,
                gameSessionID: self.gameSessionID,
                latestNumber: self.drawnNumbers.last,
                drawnNumbers: self.drawnNumbers,
                lockedPlayerCards: self.registeredPlayerCards,
                confirmedBingoRanks: self.confirmedBingoRanksMap
            )
            self.syncManager.sendHostPayload(payload, to: [peerID])
        }

        // 参加者からのリーチ・ビンゴ通知または途中参加時の全出目リクエスト・カード登録を受信
        syncManager.onReceivePlayerPayload = { [weak self] payload in
            guard let self = self else { return }
            self.handleReceivedPlayerPayload(payload)
        }
    }

    /// 参加者から受信したペイロードの検証・台帳ロック・リーチ/ビンゴ検算を実行する
    func handleReceivedPlayerPayload(_ payload: PlayerToHostPayload) {
        if !payload.expectedHostTag.isEmpty,
           payload.expectedHostTag != MultipeerSyncManager.hostTag(for: hostID) {
            BingoLogger.logWarning(
                BingoLogger.sync,
                context: "別の司会者にロック中の参加者(\(payload.playerName))からの通知を無視しました"
            )
            return
        }

        let playerKey = payload.playerID.isEmpty ? payload.playerName : payload.playerID
        var didDetectCardMismatch = false

        // 1. 参加者の5×5カード（25マス）を司会者側でも検証＆ロック保存（改ざん・引き直し防止）
        let lockedCardNumbers: [Int]
        if let existingLockedCard = registeredPlayerCards[playerKey] {
            lockedCardNumbers = existingLockedCard
            if payload.cardNumbers.count == 25 && existingLockedCard != payload.cardNumbers {
                BingoLogger.logWarning(
                    BingoLogger.game,
                    context: "参加者(\(payload.playerName))のカード不一致を検出したため、司会者台帳のロック済みカードで強制復元します"
                )
                didDetectCardMismatch = true
            }
        } else if BingoLogic.isValidCardNumbers(payload.cardNumbers) {
            registeredPlayerCards[playerKey] = payload.cardNumbers
            lockedCardNumbers = payload.cardNumbers
        } else {
            if !payload.cardNumbers.isEmpty {
                BingoLogger.logWarning(
                    BingoLogger.game,
                    context: "参加者(\(payload.playerName))から不正な形式のカード配列(要素数:\(payload.cardNumbers.count))を受信したため台帳登録を拒否しました"
                )
            }
            lockedCardNumbers = []
        }

        // 2. 途中参加・再接続した参加者から出目同期リクエストがあった場合、またはカード不一致時は即座に全出目とロック済みカードを送る
        if payload.requestSync || didDetectCardMismatch {
            let syncPayload = HostToPlayerPayload(
                action: .drawNumber,
                hostID: hostID,
                gameSessionID: gameSessionID,
                latestNumber: drawnNumbers.last,
                drawnNumbers: drawnNumbers,
                lockedPlayerCards: registeredPlayerCards,
                confirmedBingoRanks: confirmedBingoRanksMap
            )
            syncManager.sendHostPayload(syncPayload)
        }

        // 3. ゲーム進行中の名前変更ロック＆同名なりすまし防止
        let existingPlayer = playerStatuses[playerKey]
        let effectiveName = resolveEffectivePlayerName(
            incomingName: payload.playerName,
            playerKey: playerKey,
            existingPlayer: existingPlayer
        )

        // 4. 司会者側での「ビンゴ・リーチ真偽の自動検算」（不正ビンゴ申告の完全無効化）
        let previousStatus = existingPlayer?.status
        // カード不一致時は、参加者の穴位置が別カードのものなので検算に使わない（誤ったリーチ/ビンゴ通知を防止）
        var trustedPayload = payload
        if didDetectCardMismatch {
            trustedPayload.punchedIndices = []
        }
        let verifiedPayload = buildVerifiedPlayerPayload(
            from: trustedPayload,
            effectiveName: effectiveName,
            lockedCardNumbers: lockedCardNumbers
        )

        playerStatuses[playerKey] = verifiedPayload

        guard previousStatus != verifiedPayload.status else { return }

        switch verifiedPayload.status {
        case .bingo:
            if !bingoOrder.contains(playerKey) {
                bingoOrder.append(playerKey)
            }
            let rank = bingoRank(for: playerKey)
            let rankPrefix = rank.map { String(localized: "\($0)位 ") } ?? ""
            let prize = rank.flatMap { HostUpgradeStore.shared.prize(forRank: $0) }
            audioPlayer.playBingoEffect()
            if isAutoDrawActive {
                stopAutoDraw()
            }
            enqueueCelebration(BingoCelebration(
                name: verifiedPayload.playerName,
                rank: rank,
                prize: prize
            ))
            showToast(String(localized: "🎊 \(rankPrefix)\(verifiedPayload.playerName)さんがビンゴ達成です！（司会者検算OK）"), isCelebration: true)
            // 参加者の「見せる画面」へ確定順位を即座に配信する
            syncManager.sendHostPayload(HostToPlayerPayload(
                action: .drawNumber,
                hostID: hostID,
                gameSessionID: gameSessionID,
                latestNumber: drawnNumbers.last,
                drawnNumbers: drawnNumbers,
                lockedPlayerCards: registeredPlayerCards,
                confirmedBingoRanks: confirmedBingoRanksMap
            ))
            if isVoiceAnnouncementEnabled {
                speaker.speakCelebration(name: verifiedPayload.playerName, rank: rank, prize: prize)
            }
            if remainingPrizeCount == 0 {
                showAllPrizesGivenAlert = true
            }
        case .reach:
            audioPlayer.playReachEffect()
            showToast(String(localized: "🔥 おっと、\(verifiedPayload.playerName)さんがリーチになりました〜！（\(verifiedPayload.reachLineCount)ライン）"), isCelebration: false)
            if isVoiceAnnouncementEnabled {
                speaker.speakPlayerStatus(playerName: verifiedPayload.playerName, status: .reach)
            }
        case .normal:
            break
        }
    }

    private func resolveEffectivePlayerName(
        incomingName: String,
        playerKey: String,
        existingPlayer: PlayerToHostPayload?
    ) -> String {
        let sanitizedIncoming = incomingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = sanitizedIncoming.isEmpty ? String(localized: "参加者") : sanitizedIncoming

        if let existing = existingPlayer, !drawnNumbers.isEmpty {
            // 1球目抽選開始後は登録済みの名前で固定し、途中での名前変更によるなりすましを防止する
            return existing.playerName
        }

        let otherNames = Set(
            playerStatuses
                .filter { $0.key != playerKey }
                .map { $0.value.playerName }
        )
        if otherNames.contains(fallbackName) {
            var suffixNumber = 2
            while otherNames.contains("\(fallbackName)(\(suffixNumber))") {
                suffixNumber += 1
            }
            return "\(fallbackName)(\(suffixNumber))"
        }
        return fallbackName
    }

    /// 司会者が実際に引いた番号集合と照合し、参加者の自己申告ステータスではなく司会者検算済みの確定ペイロードを構築する
    private func buildVerifiedPlayerPayload(
        from payload: PlayerToHostPayload,
        effectiveName: String,
        lockedCardNumbers: [Int]
    ) -> PlayerToHostPayload {
        var verifiedPayload = payload
        verifiedPayload.playerName = effectiveName
        verifiedPayload.cardNumbers = lockedCardNumbers

        guard lockedCardNumbers.count == 25 else {
            // 有効な25マスカードが未登録の間は、虚偽のビンゴ・リーチ申告が通らないよう強制的に .normal にリセットする
            verifiedPayload.status = .normal
            verifiedPayload.bingoLineCount = 0
            verifiedPayload.reachLineCount = 0
            verifiedPayload.untappedDrawnCount = 0
            verifiedPayload.theoreticalStatus = .normal
            return verifiedPayload
        }

        let verifiedCells = BingoLogic.reconstructVerifiedCells(
            cardNumbers: lockedCardNumbers,
            punchedIndices: Set(payload.punchedIndices),
            hostDrawnNumbers: drawnNumbers
        )
        let verifiedEval = BingoLogic.evaluate(cells: verifiedCells)

        let theoreticalCells = BingoLogic.reconstructTheoreticalCells(
            cardNumbers: lockedCardNumbers,
            hostDrawnNumbers: drawnNumbers
        )
        let theoreticalEval = BingoLogic.evaluate(cells: theoreticalCells)

        verifiedPayload.status = verifiedEval.status
        verifiedPayload.bingoLineCount = verifiedEval.bingoLineCount
        verifiedPayload.reachLineCount = verifiedEval.reachLineCount
        verifiedPayload.untappedDrawnCount = verifiedCells.filter { $0.shouldHighlight }.count
        verifiedPayload.theoreticalStatus = theoreticalEval.status
        return verifiedPayload
    }

    /// 抽選番号が増えた際、登録済み全参加者の理論ステータス・未タップ数を司会者側で即時再計算する
    private func reverifyAllPlayersForCurrentDrawnNumbers() {
        guard !playerStatuses.isEmpty else { return }
        var updated: [String: PlayerToHostPayload] = [:]
        for (key, player) in playerStatuses {
            let cardNums = registeredPlayerCards[key] ?? player.cardNumbers
            updated[key] = buildVerifiedPlayerPayload(
                from: player,
                effectiveName: player.playerName,
                lockedCardNumbers: cardNums
            )
        }
        playerStatuses = updated
    }

    /// 次の数字を抽選する（選択した長さのルーレット減速演出つき）
    func drawNextNumber() {
        let candidates = remainingNumbers
        guard !isSpinning, !candidates.isEmpty else { return }

        // 自動抽選中に手動で引いた場合も、次の自動抽選までの間隔が短縮されないようカウントダウンをリセットする
        if isAutoDrawActive {
            autoDrawCountdown = 0
            autoDrawShouldDrawNext = false
        }

        isSpinning = true
        speaker.stopSpeaking()

        let intervals = spinDurationMode.intervals

        spinTask?.cancel()
        spinTask = Task { @MainActor in
            if spinDurationMode != .short {
                self.audioPlayer.playDrumRoll(duration: self.spinDurationMode.totalDuration)
            }
            // 参加者端末にも「抽選中…」演出を同期配信（旧版は未知アクションを無視）
            self.syncManager.sendHostPayload(
                HostToPlayerPayload(
                    action: .spinStarted,
                    hostID: self.hostID,
                    gameSessionID: self.gameSessionID,
                    latestNumber: nil,
                    drawnNumbers: self.drawnNumbers,
                    lockedPlayerCards: [:],
                    confirmedBingoRanks: self.confirmedBingoRanksMap
                )
            )
            for interval in intervals {
                if Task.isCancelled {
                    self.audioPlayer.stopDrumRoll()
                    return
                }
                if let randomCandidate = candidates.randomElement() {
                    self.displayNumber = randomCandidate
                    if self.spinDurationMode == .short {
                        self.audioPlayer.playSpinTick()
                    }
                }
                let nanoseconds = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }

            if Task.isCancelled {
                self.audioPlayer.stopDrumRoll()
                return
            }

            commitNextNumberDraw(from: candidates)
        }
    }

    /// ルーレット演出完了後（またはテスト時の即時抽選）に当選番号を確定し、全参加者へ配信する
    @discardableResult
    func commitNextNumberDraw(from candidates: [Int]? = nil, forcedNumber: Int? = nil) -> Int? {
        let pool = candidates ?? remainingNumbers
        let chosen: Int?
        if let forced = forcedNumber, pool.contains(forced) {
            chosen = forced
        } else {
            chosen = pool.randomElement()
        }

        guard let finalNumber = chosen else {
            isSpinning = false
            return nil
        }

        displayNumber = finalNumber
        drawnNumbers.append(finalNumber)
        isSpinning = false
        reverifyAllPlayersForCurrentDrawnNumbers()

        audioPlayer.stopDrumRoll()
        audioPlayer.playNumberDecided()

        let payload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: hostID,
            gameSessionID: gameSessionID,
            latestNumber: finalNumber,
            drawnNumbers: drawnNumbers,
            lockedPlayerCards: registeredPlayerCards,
            confirmedBingoRanks: confirmedBingoRanksMap
        )
        syncManager.sendHostPayload(payload)

        if isRehearsal {
            updateRehearsalPlayers()
        }

        let reachCount = playerStatuses.values.filter { $0.status == .reach }.count
        let context = AnnounceContext(reachCount: reachCount, bingoCount: bingoOrder.count)
        if isVoiceAnnouncementEnabled,
           let assistMessage = speaker.speakDrawnNumber(
               finalNumber,
               totalDrawnCount: drawnNumbers.count,
               context: context
           ) {
            showToast("🎤 \(assistMessage)", isCelebration: false)
        }

        return finalNumber
    }

    // MARK: - 自動抽選タイマー（Auto-Caller）

    func toggleAutoDraw() {
        if isAutoDrawActive {
            stopAutoDraw()
        } else {
            startAutoDraw()
        }
    }

    /// 自動抽選で次のステップで抽選を行うか（false の間は演出完了待ち・カウントダウン中）
    private var autoDrawShouldDrawNext = true

    func startAutoDraw() {
        guard !remainingNumbers.isEmpty else { return }
        stopAutoDraw()
        isAutoDrawActive = true
        autoDrawShouldDrawNext = true

        autoDrawTask = Task { [weak self] in
            // 待機中は self を強参照せず、同期処理の advanceAutoDraw() 実行中のみ保持する
            while !Task.isCancelled {
                guard let nanoseconds = self?.advanceAutoDraw() else { break }
                if nanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: nanoseconds)
                }
            }
        }
    }

    /// 自動抽選を1ステップ進め、次のステップまでの待機時間（ナノ秒）を返す（nil で終了）
    private func advanceAutoDraw() -> UInt64? {
        guard isAutoDrawActive, !Task.isCancelled else { return nil }
        if isSpinning { return 200_000_000 }
        if remainingNumbers.isEmpty {
            isAutoDrawActive = false
            autoDrawCountdown = 0
            return nil
        }
        if autoDrawShouldDrawNext {
            // 番号やリーチの読み上げ中に次の抽選で音声が途切れないよう、発話終了を待ってから抽選する
            if speaker.isSpeaking { return 300_000_000 }
            autoDrawShouldDrawNext = false
            drawNextNumber()
            return 200_000_000
        }
        if autoDrawCountdown == 0 {
            autoDrawCountdown = autoDrawInterval.rawValue
            return 1_000_000_000
        }
        autoDrawCountdown -= 1
        if autoDrawCountdown == 0 {
            autoDrawShouldDrawNext = true
            return 0
        }
        return 1_000_000_000
    }

    func stopAutoDraw() {
        autoDrawTask?.cancel()
        autoDrawTask = nil
        isAutoDrawActive = false
        autoDrawCountdown = 0
    }

    func startReadingHistory() {
        guard !drawnNumbers.isEmpty else { return }
        speaker.speakHistory(drawnNumbers)
    }

    func stopReadingHistory() {
        speaker.stopSpeaking()
    }

    func requestResetGame() {
        showFirstResetConfirmationAlert = true
    }

    func proceedToSecondResetConfirmation() {
        showFirstResetConfirmationAlert = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            self.showSecondResetConfirmationAlert = true
        }
    }

    /// 現在のゲーム状態（出目・参加者・確定ビンゴ順位・景品スナップショット）を履歴へ退避する
    private func archiveCurrentGameHistory() {
        let rankingNames = bingoOrder.map { key -> String in
            if key.hasPrefix("paper-"), let serial = Int(key.dropFirst(6)) {
                return String(localized: "紙カード No.\(serial)")
            }
            return playerStatuses[key]?.playerName ?? key
        }
        let prizes = rankingNames.indices.map { index -> String in
            HostUpgradeStore.shared.prize(forRank: index + 1) ?? ""
        }
        storage.archiveGameHistory(
            drawnNumbers,
            players: Array(playerStatuses.values),
            bingoRanking: rankingNames,
            prizeSnapshot: prizes,
            bingoOrderKeys: bingoOrder
        )
        pastGameHistory = storage.loadPastGameHistory()
    }

    /// 2回目の最終確認で承認された後にリセットを実行（現在の履歴は過去ゲーム履歴へ自動保存）
    func confirmResetGame() {
        if isRehearsal {
            endRehearsal()
            return
        }
        stopAutoDraw()
        spinTask?.cancel()
        audioPlayer.stopDrumRoll()
        isSpinning = false
        showFirstResetConfirmationAlert = false
        showSecondResetConfirmationAlert = false
        speaker.stopSpeaking()

        let previousDrawnCount = drawnNumbers.count
        if !drawnNumbers.isEmpty || !playerStatuses.isEmpty || !bingoOrder.isEmpty {
            archiveCurrentGameHistory()
        }

        drawnNumbers.removeAll()
        displayNumber = nil
        playerStatuses.removeAll()
        registeredPlayerCards.removeAll()
        bingoOrder.removeAll()
        toastMessage = nil
        clearCelebrationQueue()
        showAllPrizesGivenAlert = false
        isRehearsal = false
        rehearsalCards.removeAll()

        storage.clearHostData()
        gameSessionID = storage.regenerateHostGameSessionID()

        let resetPayload = HostToPlayerPayload(
            action: .resetGame,
            hostID: hostID,
            gameSessionID: gameSessionID,
            latestNumber: nil,
            drawnNumbers: [],
            lockedPlayerCards: [:]
        )
        syncManager.sendHostPayload(resetPayload)

        if previousDrawnCount >= 10 {
            shouldRequestReview = true
        }
        showResetCompletedAlert = true
        BingoLogger.logInfo(BingoLogger.game, message: "司会者がゲームをリセットし、新しいセッション(\(gameSessionID))を開始しました")
    }

    /// 過去の自動保存されたゲーム履歴（出目・参加者状態）から状態を復元する
    func restoreFromPastRecord(_ record: PastGameRecord) {
        guard !isSpinning else { return }
        stopAutoDraw()
        speaker.stopSpeaking()

        // 進行中のゲームがある場合は上書き前に必ず履歴へ退避し、データ消失を防ぐ
        if !drawnNumbers.isEmpty || !playerStatuses.isEmpty || !bingoOrder.isEmpty {
            archiveCurrentGameHistory()
        }

        drawnNumbers = record.drawnNumbers
        displayNumber = record.drawnNumbers.last

        var restoredPlayers: [String: PlayerToHostPayload] = [:]
        var restoredCards: [String: [Int]] = [:]
        for player in record.players {
            let key = player.playerID.isEmpty ? player.playerName : player.playerID
            restoredPlayers[key] = player
            if BingoLogic.isValidCardNumbers(player.cardNumbers) {
                restoredCards[key] = player.cardNumbers
            }
        }
        playerStatuses = restoredPlayers
        registeredPlayerCards = restoredCards
        bingoOrder = record.bingoOrderKeys.filter { key in
            key.hasPrefix("paper-") || restoredPlayers[key]?.status == .bingo
        }
        reverifyAllPlayersForCurrentDrawnNumbers()

        let payload = HostToPlayerPayload(
            action: .drawNumber,
            hostID: hostID,
            gameSessionID: gameSessionID,
            latestNumber: drawnNumbers.last,
            drawnNumbers: drawnNumbers,
            lockedPlayerCards: registeredPlayerCards,
            confirmedBingoRanks: confirmedBingoRanksMap
        )
        syncManager.sendHostPayload(payload)
        showToast(String(localized: "📂 \(record.formattedDate) のゲーム履歴（\(record.drawnNumbers.count)球・参加者\(record.players.count)人）を復元しました"), isCelebration: false)
    }

    // MARK: - 紙カードの通し番号検算＆順位登録

    struct PaperCardVerificationResult: Identifiable {
        let id = UUID()
        let serial: Int
        let cells: [BingoCardCell]
        let evaluation: BingoEvaluationResult
        let rank: Int?
        let prize: String?
    }

    /// 通し番号（No.1〜）から印刷用PDFのカードを再現して現在の出目で検算し、ビンゴ達成時は順位・景品へ登録する
    @discardableResult
    func verifyPaperCard(serial: Int, registerIfBingo: Bool = true) -> PaperCardVerificationResult {
        let safeSerial = max(1, min(9999, serial))
        let nums = BingoLogic.paperCardNumbers(eventSeed: paperCardSeed, serial: safeSerial)
        let drawnSet = Set(drawnNumbers)
        let punched = Set(nums.indices.filter { nums[$0] == 0 || drawnSet.contains(nums[$0]) })
        let cells = BingoLogic.reconstructVerifiedCells(
            cardNumbers: nums,
            punchedIndices: punched,
            hostDrawnNumbers: drawnNumbers
        )
        let evaluation = BingoLogic.evaluate(cells: cells)
        let key = "paper-\(safeSerial)"
        var rank: Int? = bingoOrder.contains(key) ? bingoRank(for: key) : nil
        var prize: String? = rank.flatMap { HostUpgradeStore.shared.prize(forRank: $0) }
        if evaluation.status == .bingo, registerIfBingo {
            let isNew = !bingoOrder.contains(key)
            if isNew {
                bingoOrder.append(key)
            }
            rank = bingoRank(for: key)
            prize = rank.flatMap { HostUpgradeStore.shared.prize(forRank: $0) }
            if isNew {
                let displayName = String(localized: "紙カード No.\(safeSerial)")
                audioPlayer.playBingoEffect()
                if isAutoDrawActive { stopAutoDraw() }
                enqueueCelebration(BingoCelebration(name: displayName, rank: rank, prize: prize))
                if isVoiceAnnouncementEnabled {
                    speaker.speakCelebration(name: displayName, rank: rank, prize: prize)
                }
                syncManager.sendHostPayload(HostToPlayerPayload(
                    action: .drawNumber,
                    hostID: hostID,
                    gameSessionID: gameSessionID,
                    latestNumber: drawnNumbers.last,
                    drawnNumbers: drawnNumbers,
                    lockedPlayerCards: registeredPlayerCards,
                    confirmedBingoRanks: confirmedBingoRanksMap
                ))
                if remainingPrizeCount == 0 {
                    showAllPrizesGivenAlert = true
                }
            }
        }
        return PaperCardVerificationResult(
            serial: safeSerial,
            cells: cells,
            evaluation: evaluation,
            rank: rank,
            prize: prize
        )
    }

    // MARK: - 1人リハーサルモード（仮想参加者3人）

    /// 司会者モード離脱時に進行中の抽選とドラムロールを安全に停止する
    func cancelSpinForExit() {
        stopAutoDraw()
        spinTask?.cancel()
        audioPlayer.stopDrumRoll()
        isSpinning = false
    }

    /// 参加者がおらず0球目のときのみリハーサルを開始できる（本番データ誤消去防止）
    var canStartRehearsal: Bool {
        !isRehearsal && drawnNumbers.isEmpty && playerStatuses.isEmpty && syncManager.connectedPeerNames.isEmpty
    }

    func startRehearsal() {
        guard canStartRehearsal else {
            showToast(String(localized: "リハーサルは参加者がいない0球目の時だけ始められます"), isCelebration: false)
            return
        }
        stopAutoDraw()
        spinTask?.cancel()
        audioPlayer.stopDrumRoll()
        isSpinning = false
        storage.clearHostData()
        isRehearsal = true
        rehearsalCards = Dictionary(uniqueKeysWithValues: (1...3).map { index in
            ("rehearsal-\(index)", BingoLogic.generateCard().map(\.number))
        })
        updateRehearsalPlayers()
        showToast(String(localized: "リハーサルを開始しました（仮想参加者3人）"), isCelebration: false)
    }

    /// リハーサルを終了し、履歴に残さず状態をクリアする
    func endRehearsal() {
        guard isRehearsal else { return }
        stopAutoDraw()
        spinTask?.cancel()
        audioPlayer.stopDrumRoll()
        isSpinning = false
        speaker.stopSpeaking()
        isRehearsal = false
        rehearsalCards.removeAll()
        drawnNumbers.removeAll()
        displayNumber = nil
        playerStatuses.removeAll()
        registeredPlayerCards.removeAll()
        bingoOrder.removeAll()
        clearCelebrationQueue()
        showAllPrizesGivenAlert = false
        toastMessage = nil
        storage.clearHostData()
        gameSessionID = storage.regenerateHostGameSessionID()
        syncManager.sendHostPayload(
            HostToPlayerPayload(
                action: .resetGame,
                hostID: hostID,
                gameSessionID: gameSessionID,
                latestNumber: nil,
                drawnNumbers: [],
                lockedPlayerCards: [:]
            )
        )
        showToast(String(localized: "リハーサルを終了しました"), isCelebration: false)
    }

    private func updateRehearsalPlayers() {
        let drawnSet = Set(drawnNumbers)
        for (id, nums) in rehearsalCards.sorted(by: { $0.key < $1.key }) {
            let numberSuffix = id.components(separatedBy: "-").last ?? "1"
            let punched = Set(nums.indices.filter { nums[$0] == 0 || drawnSet.contains(nums[$0]) })
            let cells = BingoLogic.reconstructVerifiedCells(
                cardNumbers: nums,
                punchedIndices: punched,
                hostDrawnNumbers: drawnNumbers
            )
            let eval = BingoLogic.evaluate(cells: cells)
            let payload = PlayerToHostPayload(
                playerID: id,
                playerName: String(localized: "練習\(numberSuffix)"),
                status: eval.status,
                reachLineCount: eval.reachLineCount,
                cardNumbers: nums,
                punchedIndices: Array(punched),
                requestSync: false,
                expectedHostTag: MultipeerSyncManager.hostTag(for: hostID)
            )
            handleReceivedPlayerPayload(payload)
        }
    }

    private func showToast(_ text: String, isCelebration: Bool) {
        toastDismissTask?.cancel()
        toastIsCelebration = isCelebration
        toastMessage = text

        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled {
                self.toastMessage = nil
            }
        }
    }
}
