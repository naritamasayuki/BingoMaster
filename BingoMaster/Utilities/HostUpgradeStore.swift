import StoreKit
import SwiftUI

/// 大画面プロジェクター表示で選べる演出カラーテーマ（Pro / イベントパス / 一時体験で解放）
enum BigScreenTheme: String, CaseIterable, Identifiable, Sendable {
    case classic
    case yearEndGold
    case christmas
    case newYear
    case wedding

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return String(localized: "クラシック（ネイビー）")
        case .yearEndGold: return String(localized: "忘年会ゴールド")
        case .christmas: return String(localized: "クリスマス")
        case .newYear: return String(localized: "新年会（紅白）")
        case .wedding: return String(localized: "ウェディング")
        }
    }

    var backgroundColors: [Color] {
        switch self {
        case .classic:
            return [Color(red: 0.06, green: 0.09, blue: 0.18), Color.black]
        case .yearEndGold:
            return [Color(red: 0.24, green: 0.16, blue: 0.04), Color(red: 0.07, green: 0.05, blue: 0.02)]
        case .christmas:
            return [Color(red: 0.05, green: 0.22, blue: 0.12), Color(red: 0.22, green: 0.04, blue: 0.06)]
        case .newYear:
            return [Color(red: 0.30, green: 0.05, blue: 0.08), Color(red: 0.10, green: 0.03, blue: 0.05)]
        case .wedding:
            return [Color(red: 0.22, green: 0.12, blue: 0.24), Color(red: 0.08, green: 0.06, blue: 0.14)]
        }
    }

    var accentColor: Color {
        switch self {
        case .classic: return .indigo
        case .yearEndGold: return .yellow
        case .christmas: return .red
        case .newYear: return .orange
        case .wedding: return .pink
        }
    }
}

/// 司会者向け「ビンゴマスター プロ（買い切り）」・72時間「イベントパス」・リワード広告による12時間イベント演出体験を管理する StoreKit 2 ストア
@MainActor
final class HostUpgradeStore: ObservableObject {
    static let shared = HostUpgradeStore()

    /// 非消耗型（買い切り）商品 ID
    static let proID = "com.naritamasayuki.bingomaster.host.pro"
    /// 非更新サブスクリプション（72時間有効）商品 ID
    static let eventPassID = "com.naritamasayuki.bingomaster.eventpass72h"
    /// イベントパスの有効期間（72時間）
    nonisolated static let eventPassDuration: TimeInterval = 72 * 3600

    private static let customEventNameKey = "bingo_host_custom_event_name_v1"
    private static let bigScreenThemeKey = "bingo_host_big_screen_theme_v1"
    private static let prizeListTextKey = "bingo_host_prize_list_text_v1"
    private static let hidePDFFooterKey = "bingo_host_hide_pdf_footer_v1"
    private static let temporaryPerkUntilKey = "bingo_host_temp_perk_until_v1"

    @Published private(set) var products: [Product] = []
    @Published private(set) var hasPro: Bool = false
    @Published private(set) var eventPassPurchasedAt: Date?
    @Published private(set) var eventPassExpiresAt: Date?
    @Published private(set) var temporaryEventPerkUntil: Date?
    @Published private(set) var isLoadingProducts: Bool = false
    @Published private(set) var isPurchasing: Bool = false
    @Published var statusMessage: String?

    /// 大画面・PDF に表示するカスタムイベント名（例: ○○株式会社 2026 忘年会）
    @Published var customEventName: String {
        didSet { defaults.set(customEventName, forKey: Self.customEventNameKey) }
    }

    /// 大画面プロジェクター表示のテーマ
    @Published var selectedTheme: BigScreenTheme {
        didSet { defaults.set(selectedTheme.rawValue, forKey: Self.bigScreenThemeKey) }
    }

    /// ビンゴ順位ごとの景品リスト（1行につき1位から順に割当）
    @Published var prizeListText: String {
        didSet { defaults.set(prizeListText, forKey: Self.prizeListTextKey) }
    }

    /// Pro / イベントパス時に印刷 PDF フッターのアプリ案内 QR を非表示にするか
    @Published var hidePDFFooterBranding: Bool {
        didSet { defaults.set(hidePDFFooterBranding, forKey: Self.hidePDFFooterKey) }
    }

    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, startListening: Bool = true) {
        self.defaults = defaults
        self.customEventName = defaults.string(forKey: Self.customEventNameKey) ?? ""
        if let rawTheme = defaults.string(forKey: Self.bigScreenThemeKey),
           let theme = BigScreenTheme(rawValue: rawTheme) {
            self.selectedTheme = theme
        } else {
            self.selectedTheme = .classic
        }
        self.prizeListText = defaults.string(forKey: Self.prizeListTextKey) ?? ""
        self.hidePDFFooterBranding = defaults.bool(forKey: Self.hidePDFFooterKey)
        let savedPerkTimestamp = defaults.double(forKey: Self.temporaryPerkUntilKey)
        if savedPerkTimestamp > 0 {
            self.temporaryEventPerkUntil = Date(timeIntervalSince1970: savedPerkTimestamp)
        }

        if startListening {
            updatesTask = Task { [weak self] in
                for await result in Transaction.updates {
                    if case .verified(let transaction) = result {
                        await transaction.finish()
                    }
                    await self?.refreshEntitlements()
                }
            }
        }
    }

    deinit {
        updatesTask?.cancel()
        expiryTask?.cancel()
    }

    /// この端末の広告を完全に非表示にできるか（有料購入者のみ：Pro または 有効な72時間イベントパス）
    var isAdFree: Bool {
        isAdFree(at: Date())
    }

    func isAdFree(at now: Date) -> Bool {
        if hasPro { return true }
        guard let expiresAt = eventPassExpiresAt else { return false }
        if let purchasedAt = eventPassPurchasedAt, now < purchasedAt.addingTimeInterval(-300) {
            // 端末時計の巻き戻しによる不当延長を防ぐ（サーバーとの時計ズレは5分まで許容）
            return false
        }
        return now < expiresAt
    }

    /// 72時間イベントパスの残り秒数（Pro購入済み・期限切れ・未購入時は nil）
    var eventPassRemaining: TimeInterval? {
        eventPassRemaining(at: Date())
    }

    func eventPassRemaining(at now: Date) -> TimeInterval? {
        guard !hasPro, isAdFree(at: now), let expiresAt = eventPassExpiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    /// 司会者イベント演出機能（イベント名・大画面テーマ・100枚PDF・景品割当）が利用可能か
    var hasActiveEventPerks: Bool {
        hasActiveEventPerks(at: Date())
    }

    func hasActiveEventPerks(at now: Date) -> Bool {
        if isAdFree(at: now) { return true }
        if let tempUntil = temporaryEventPerkUntil, tempUntil > now {
            return true
        }
        return false
    }

    /// 非消費型プロ商品
    var proProduct: Product? {
        products.first { $0.id == Self.proID }
    }

    /// 72時間イベントパス商品
    var eventPassProduct: Product? {
        products.first { $0.id == Self.eventPassID }
    }

    /// トリム済みのカスタムイベント名（特典無効または空なら nil）
    var effectiveEventTitle: String? {
        guard hasActiveEventPerks else { return nil }
        let trimmed = customEventName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 大画面表示に適用する有効なテーマ（特典無効時はクラシック固定）
    var effectiveBigScreenTheme: BigScreenTheme {
        hasActiveEventPerks ? selectedTheme : .classic
    }

    /// 景品リストを行単位の配列として返す（空行除外）
    var parsedPrizes: [String] {
        Self.parsePrizes(from: prizeListText)
    }

    /// ビンゴ先着順位（1始まり）に対応する景品名を返す（特典有効かつ設定済みの場合のみ）
    func prize(forRank rank: Int) -> String? {
        guard hasActiveEventPerks, rank >= 1 else { return nil }
        let prizes = parsedPrizes
        guard rank <= prizes.count else { return nil }
        return prizes[rank - 1]
    }

    /// 景品テキストを行単位でパースする純粋関数
    static func parsePrizes(from text: String) -> [String] {
        text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// リワード広告視聴完了時に、指定時間（既定12時間）だけイベント演出特典を付与する
    func grantTemporaryEventPerk(hours: Double = 12, now: Date = Date()) {
        let expiry = now.addingTimeInterval(hours * 3600)
        temporaryEventPerkUntil = expiry
        defaults.set(expiry.timeIntervalSince1970, forKey: Self.temporaryPerkUntilKey)
        BingoLogger.logInfo(BingoLogger.game, message: "リワード特典によりイベント演出機能を \(Int(hours)) 時間解放しました")
    }

    /// テスト・内部検証用：権利状態を直接反映する
    func applyEntitlementStateForTesting(
        hasPro: Bool,
        eventPassExpiresAt: Date?,
        eventPassPurchasedAt: Date? = nil
    ) {
        self.hasPro = hasPro
        self.eventPassExpiresAt = eventPassExpiresAt
        self.eventPassPurchasedAt = eventPassPurchasedAt
    }

    /// 複数の非更新イベントパス購入履歴を積み上げて失効日時を算出する（重複期間の消失防止）
    nonisolated static func stackedPassExpiry(
        purchaseDates: [Date],
        duration: TimeInterval = eventPassDuration
    ) -> Date? {
        var expiry: Date?
        for date in purchaseDates.sorted() {
            let start = max(date, expiry ?? date)
            expiry = start.addingTimeInterval(duration)
        }
        return expiry
    }

    /// 現在の有効期限につながる連続購入ブロックの開始時刻を返す（時計巻き戻し判定の基準用）
    nonisolated static func currentPassBlockStart(
        purchaseDates: [Date],
        duration: TimeInterval = eventPassDuration
    ) -> Date? {
        var blockStart: Date?
        var expiry: Date?
        for date in purchaseDates.sorted() {
            if let currentExpiry = expiry, date < currentExpiry {
                expiry = currentExpiry.addingTimeInterval(duration)
            } else {
                blockStart = date
                expiry = date.addingTimeInterval(duration)
            }
        }
        return blockStart
    }

    /// App Store から商品一覧と最新の購入権利を読み込む
    func load() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let fetched = try await Product.products(for: [Self.proID, Self.eventPassID])
            products = fetched.sorted { lhs, _ in lhs.id == Self.proID }
        } catch {
            BingoLogger.logError(BingoLogger.game, context: "App Store 商品情報の取得に失敗しました", error: error)
        }
        await refreshEntitlements()
    }

    /// StoreKit 2 のトランザクション履歴からプロおよび72時間イベントパスの有効性を判定する
    func refreshEntitlements() async {
        var foundPro = false
        var passPurchaseDates: [Date] = []

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil else {
                continue
            }
            if transaction.productID == Self.proID {
                foundPro = true
            }
        }

        // 非更新サブスクリプションの連続購入・延長を正しく積み上げるため Transaction.all を走査する
        for await result in Transaction.all {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.eventPassID,
                  transaction.revocationDate == nil else {
                continue
            }
            passPurchaseDates.append(transaction.purchaseDate)
        }

        hasPro = foundPro
        eventPassPurchasedAt = Self.currentPassBlockStart(purchaseDates: passPurchaseDates)
        eventPassExpiresAt = Self.stackedPassExpiry(purchaseDates: passPurchaseDates)
        scheduleExpiryRefreshIfNeeded()
    }

    /// イベントパス期限到達時にアプリを再描画して広告・機能状態を即時更新する
    private func scheduleExpiryRefreshIfNeeded() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let expiry = eventPassExpiresAt, expiry > Date() else { return }
        let remaining = expiry.timeIntervalSinceNow
        // 念のため数秒以上先ならタイマー待機（最大値オーバーフロー防止）
        guard remaining > 0, remaining < 30 * 24 * 3600 else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.refreshEntitlements()
            self?.objectWillChange.send()
        }
    }

    /// 商品を購入し、検証済みトランザクションを完了して権利を反映する
    func purchase(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    await refreshEntitlements()
                    statusMessage = String(localized: "購入が完了しました！ありがとうございます。")
                    BingoLogger.logInfo(BingoLogger.game, message: "課金購入完了: \(product.id)")
                case .unverified(_, let error):
                    statusMessage = String(localized: "購入の検証に失敗しました。しばらくしてから再度お試しください。")
                    BingoLogger.logError(BingoLogger.game, context: "トランザクション検証失敗", error: error)
                }
            case .userCancelled:
                break
            case .pending:
                statusMessage = String(localized: "購入が承認待ちです。承認後に自動で反映されます。")
            @unknown default:
                break
            }
        } catch {
            statusMessage = String(localized: "購入処理に失敗しました。通信状況をご確認のうえ再度お試しください。")
            BingoLogger.logError(BingoLogger.game, context: "課金購入処理エラー: \(product.id)", error: error)
        }
    }

    /// 以前の購入を復元する（App Review 3.1.1 必須）
    func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if isAdFree {
                statusMessage = String(localized: "購入履歴を復元しました。")
            } else {
                statusMessage = String(localized: "復元可能な有効な購入が見つかりませんでした。")
            }
        } catch {
            statusMessage = String(localized: "購入の復元に失敗しました。しばらくしてから再度お試しください。")
            BingoLogger.logError(BingoLogger.game, context: "購入復元エラー", error: error)
        }
    }
}
