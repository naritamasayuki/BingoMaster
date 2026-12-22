import AppTrackingTransparency
import SwiftUI
import UIKit
#if canImport(GoogleMobileAds)
import GoogleMobileAds
#endif
import UserMessagingPlatform

/// Google Mobile Ads SDK の初期化と、UMP（広告同意）→ ATT の許可リクエストを安全に管理するマネージャ
@MainActor
final class AdMobManager: ObservableObject {
    static let shared = AdMobManager()

    /// Google 公式 iOS テスト用バナー広告ユニット ID（Debug ビルド時の無効クリック防止用）
    private static let testBannerUnitID = "ca-app-pub-3940256099942544/2435281174"

    @Published private(set) var isInitialized = false
    /// EEA/UK 等でプライバシー設定変更フォームの表示が必要か
    @Published private(set) var isPrivacyOptionsRequired = false
    /// フォアグラウンド復帰時などに未読み込みバナーへ再リクエストを促すトリガー
    @Published private(set) var reloadGeneration: Int = 0
    /// 同意取得〜初期化の流れが実行中か（多重起動防止。完了後は次回の active で再試行できる）
    private var isFlowRunning = false

    private init() {}

    /// 現在のビルド構成に応じたバナー広告ユニット ID を返す（Debug は公式テスト ID、Release は本番 ID）
    var effectiveBannerUnitID: String? {
        #if DEBUG
        return Self.testBannerUnitID
        #else
        return AppConfig.adMobBannerUnitID
        #endif
    }

    /// アプリが前面化した後に UMP 同意 → ATT → SDK 初期化の順で実行する
    func startAdFlowAfterActive() {
        if isInitialized {
            // 初期化済みでも未読み込みバナーがあれば再取得の機会を与える
            reloadGeneration += 1
            return
        }
        guard !isFlowRunning else { return }
        isFlowRunning = true

        Task { @MainActor in
            defer { self.isFlowRunning = false }
            // ウィンドウが完全に前面表示されてからダイアログを出すための短い待機
            try? await Task.sleep(nanoseconds: 600_000_000)

            // EEA/UK 等で必要な広告同意（UMP）を ATT・SDK 初期化より先に取得する
            await self.gatherConsentIfNeeded()
            self.isPrivacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
            guard ConsentInformation.shared.canRequestAds else {
                BingoLogger.logWarning(BingoLogger.game, context: "広告同意が得られていないため AdMob 初期化を保留しました（次回の前面化で再試行します）")
                return
            }

            if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
                let status = await ATTrackingManager.requestTrackingAuthorization()
                BingoLogger.logInfo(BingoLogger.game, message: "ATTトラッキング許可ステータス: \(status.rawValue)")
            }
            self.initializeSDKIfNeeded()
        }
    }

    /// EEA/UK ユーザーが規約・プライバシー画面から広告同意設定を変更・撤回するためのフォームを表示する
    func presentPrivacyOptionsForm() async {
        do {
            try await ConsentForm.presentPrivacyOptionsForm(from: Self.topViewController())
            isPrivacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
            if ConsentInformation.shared.canRequestAds {
                initializeSDKIfNeeded()
            }
        } catch {
            BingoLogger.logError(BingoLogger.game, context: "UMP プライバシー設定フォームの表示に失敗しました", error: error)
        }
    }

    /// UMP の同意情報を更新し、必要な地域・ユーザーにだけ同意フォームを表示する
    private func gatherConsentIfNeeded() async {
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters())
            try await ConsentForm.loadAndPresentIfRequired(from: Self.topViewController())
        } catch {
            BingoLogger.logError(BingoLogger.game, context: "UMP 広告同意の取得に失敗しました（次回の前面化で再試行します）", error: error)
        }
    }

    /// シート表示中も含め、現在最前面の UIViewController を返す
    static func topViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var current = windowScenes
            .flatMap { $0.windows }
            .first { $0.isKeyWindow && $0.rootViewController != nil }?
            .rootViewController
            ?? windowScenes.flatMap { $0.windows }.first { $0.rootViewController != nil }?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    /// 画面ミラーリング（AirPlay / 画面収録）または外部ディスプレイ投影中かを判定する（iOS 16+ 準拠・非推奨API不使用）
    static func isProjectingOrMirroring() -> Bool {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return windowScenes.contains { scene in
            scene.screen.isCaptured || scene.session.role != .windowApplication
        }
    }

    private func initializeSDKIfNeeded() {
        guard !isInitialized else { return }
        guard ConsentInformation.shared.canRequestAds else { return }
        guard AppConfig.isAdMobConfigured else {
            BingoLogger.logWarning(BingoLogger.game, context: "AdMob アプリIDが未設定のため SDK 初期化をスキップしました")
            return
        }
        #if canImport(GoogleMobileAds)
        MobileAds.shared.start { status in
            let adapterCount = status.adapterStatusesByClassName.count
            BingoLogger.logInfo(BingoLogger.game, message: "Google Mobile Ads SDK 初期化完了 (アダプタ数: \(adapterCount))")
            Task { @MainActor in
                self.isInitialized = true
                self.reloadGeneration += 1
            }
        }
        #else
        isInitialized = true
        #endif
    }
}

/// 画面下部に固定表示する広告バナー枠コンポーネント（アダプティブバナー / 標準 320×50 相当）。
/// オンラインで AdMob 広告が読み込まれた際は実バナーを表示し、オフラインや未配信時はステータスバーへ安全にフォールバックする。
struct AdBannerView: View {
    /// true の場合、AirPlay / HDMI 投影や画面ミラーリング中は会場スクリーンに広告が映らないよう非表示にする
    var hideWhenMirroring: Bool = false

    @ObservedObject private var adManager = AdMobManager.shared
    @ObservedObject private var upgradeStore = HostUpgradeStore.shared
    @State private var isAdLoaded = false
    @State private var bannerHeight: CGFloat = 54
    @State private var isScreenMirrored = AdMobManager.isProjectingOrMirroring()

    var body: some View {
        Group {
            if upgradeStore.isAdFree || (hideWhenMirroring && isScreenMirrored) {
                EmptyView()
            } else {
                VStack(spacing: 0) {
                    Divider()

                    ZStack {
                        #if canImport(GoogleMobileAds)
                        if adManager.isInitialized, let unitID = adManager.effectiveBannerUnitID {
                            GeometryReader { proxy in
                                AdMobBannerRepresentableView(
                                    adUnitID: unitID,
                                    width: max(320, proxy.size.width),
                                    reloadGeneration: adManager.reloadGeneration,
                                    isAdLoaded: $isAdLoaded,
                                    bannerHeight: $bannerHeight
                                )
                                .frame(width: max(320, proxy.size.width), height: bannerHeight)
                            }
                            .frame(height: bannerHeight)
                        }
                        #endif

                        fallbackBannerContent
                            .opacity(isAdLoaded ? 0.0 : 1.0)
                            .allowsHitTesting(!isAdLoaded)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: bannerHeight)
                    .background(Color(uiColor: .secondarySystemBackground))
                }
            }
        }
        .onAppear {
            isScreenMirrored = AdMobManager.isProjectingOrMirroring()
            adManager.startAdFlowAfterActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            isScreenMirrored = AdMobManager.isProjectingOrMirroring()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            isScreenMirrored = AdMobManager.isProjectingOrMirroring()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in
            isScreenMirrored = AdMobManager.isProjectingOrMirroring()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isAdLoaded ? String(localized: "広告バナー") : String(localized: "ビンゴマスター ステータスバー"))
    }

    private var fallbackBannerContent: some View {
        HStack(spacing: 10) {
            Text("INFO")
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.15))
                .foregroundStyle(.blue)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("ビンゴマスター ｜ イベント・パーティー進行アシスタント")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("近距離P2P自動同期・音声アナウンス・自動保存対応")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "sparkles")
                .font(.subheadline)
                .foregroundStyle(.blue.opacity(0.75))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: bannerHeight)
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

#if canImport(GoogleMobileAds)
private struct AdMobBannerRepresentableView: UIViewRepresentable {
    let adUnitID: String
    let width: CGFloat
    let reloadGeneration: Int
    @Binding var isAdLoaded: Bool
    @Binding var bannerHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(isAdLoaded: $isAdLoaded, bannerHeight: $bannerHeight)
    }

    func makeUIView(context: Context) -> BannerView {
        let adaptiveSize = Self.resolvedAdSize(forWidth: width)
        let banner = BannerView(adSize: adaptiveSize)
        banner.adUnitID = adUnitID
        banner.delegate = context.coordinator
        context.coordinator.bannerView = banner
        context.coordinator.lastReloadGeneration = reloadGeneration
        context.coordinator.lastAppliedWidth = width

        let targetHeight = max(50, adaptiveSize.size.height)
        Task { @MainActor in
            if abs(self.bannerHeight - targetHeight) > 1 {
                self.bannerHeight = targetHeight
            }
        }

        if let rootVC = Self.activeRootViewController() {
            banner.rootViewController = rootVC
            context.coordinator.requestAdLoad(on: banner)
        }
        return banner
    }

    func updateUIView(_ uiView: BannerView, context: Context) {
        context.coordinator.bannerView = uiView
        if uiView.rootViewController == nil, let rootVC = Self.activeRootViewController() {
            uiView.rootViewController = rootVC
        }
        if abs(context.coordinator.lastAppliedWidth - width) > 24 {
            context.coordinator.lastAppliedWidth = width
            let newSize = Self.resolvedAdSize(forWidth: width)
            uiView.adSize = newSize
            let targetHeight = max(50, newSize.size.height)
            Task { @MainActor in
                if abs(self.bannerHeight - targetHeight) > 1 {
                    self.bannerHeight = targetHeight
                }
            }
            if uiView.rootViewController != nil {
                context.coordinator.requestAdLoad(on: uiView)
                return
            }
        }
        if !context.coordinator.hasLoadedInitialRequest, uiView.rootViewController != nil {
            context.coordinator.requestAdLoad(on: uiView)
            return
        }
        // フォアグラウンド復帰等で reloadGeneration が進んだ際に未表示なら再読み込みを試行する
        if context.coordinator.lastReloadGeneration != reloadGeneration {
            context.coordinator.lastReloadGeneration = reloadGeneration
            if !context.coordinator.didReceiveAd && uiView.rootViewController != nil {
                context.coordinator.retryAttempt = 0
                context.coordinator.requestAdLoad(on: uiView)
            }
        }
    }

    private static func resolvedAdSize(forWidth width: CGFloat) -> AdSize {
        largeAnchoredAdaptiveBanner(width: max(320, width))
    }

    private static func activeRootViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyRoot = windowScenes
            .flatMap { $0.windows }
            .first { $0.isKeyWindow && $0.rootViewController != nil }?
            .rootViewController
        if let keyRoot {
            return keyRoot
        }
        return windowScenes
            .flatMap { $0.windows }
            .first { $0.rootViewController != nil }?
            .rootViewController
    }

    final class Coordinator: NSObject, BannerViewDelegate {
        @Binding var isAdLoaded: Bool
        @Binding var bannerHeight: CGFloat
        weak var bannerView: BannerView?
        var hasLoadedInitialRequest = false
        var didReceiveAd = false
        var lastReloadGeneration = 0
        var lastAppliedWidth: CGFloat = 320
        var retryAttempt = 0
        private var retryTask: Task<Void, Never>?

        private static let maxRetryCount = 6

        init(isAdLoaded: Binding<Bool>, bannerHeight: Binding<CGFloat>) {
            _isAdLoaded = isAdLoaded
            _bannerHeight = bannerHeight
        }

        deinit {
            retryTask?.cancel()
        }

        @MainActor
        func requestAdLoad(on banner: BannerView) {
            retryTask?.cancel()
            retryTask = nil
            hasLoadedInitialRequest = true
            banner.load(Request())
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            BingoLogger.logInfo(BingoLogger.game, message: "AdMob バナー広告を受信しました")
            Task { @MainActor in
                self.didReceiveAd = true
                self.retryAttempt = 0
                self.retryTask?.cancel()
                self.retryTask = nil
                let receivedHeight = max(50, bannerView.adSize.size.height)
                if abs(self.bannerHeight - receivedHeight) > 1 {
                    self.bannerHeight = receivedHeight
                }
                self.isAdLoaded = true
            }
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            BingoLogger.logWarning(
                BingoLogger.game,
                context: "AdMob バナー広告の取得に失敗しました（再試行 \(retryAttempt + 1)/\(Self.maxRetryCount)）: \(error.localizedDescription)"
            )
            Task { @MainActor in
                self.didReceiveAd = false
                self.isAdLoaded = false
                self.scheduleRetryIfNeeded()
            }
        }

        @MainActor
        private func scheduleRetryIfNeeded() {
            guard retryAttempt < Self.maxRetryCount, retryTask == nil else { return }
            let delaySeconds = min(60, 10 * (1 << min(retryAttempt, 3)))
            retryAttempt += 1
            retryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.retryTask = nil
                guard !self.didReceiveAd, let banner = self.bannerView, banner.rootViewController != nil else {
                    return
                }
                BingoLogger.logInfo(BingoLogger.game, message: "AdMob バナー広告の再読み込みを実行します (試行 \(self.retryAttempt))")
                banner.load(Request())
            }
        }
    }
}
#endif

// MARK: - 参加者向け：ゲーム区切りインタースティシャル広告

/// 参加者の端末でのみ、司会者がゲームをリセットした区切り（10球以上プレイ済み・15分クールダウン・未課金）に1回だけ表示するインタースティシャル広告
@MainActor
final class BetweenGamesInterstitial {
    static let shared = BetweenGamesInterstitial()

    private static let testInterstitialUnitID = "ca-app-pub-3940256099942544/4411468910"
    private static let cooldownSeconds: TimeInterval = 15 * 60

    private var lastShownAt: Date?
    private var isLoading = false
    #if canImport(GoogleMobileAds)
    private var ad: InterstitialAd?
    #endif

    private init() {}

    private var effectiveUnitID: String? {
        #if DEBUG
        return Self.testInterstitialUnitID
        #else
        return AppConfig.adMobInterstitialUnitID
        #endif
    }

    /// 30球目前後など、ゲーム終盤に先読みする
    func preloadIfNeeded() {
        #if canImport(GoogleMobileAds)
        guard ad == nil,
              !isLoading,
              !HostUpgradeStore.shared.isAdFree,
              AdMobManager.shared.isInitialized,
              ConsentInformation.shared.canRequestAds,
              let unitID = effectiveUnitID else {
            return
        }
        isLoading = true
        InterstitialAd.load(with: unitID, request: Request()) { [weak self] loadedAd, error in
            nonisolated(unsafe) let loadedAd = loadedAd
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                if let error {
                    BingoLogger.logWarning(BingoLogger.game, context: "インタースティシャル広告の先読みに失敗しました: \(error.localizedDescription)")
                    return
                }
                self.ad = loadedAd
                BingoLogger.logInfo(BingoLogger.game, message: "インタースティシャル広告を先読みしました")
            }
        }
        #endif
    }

    /// 参加者が「ゲームがリセットされました」アラートの OK を押した時だけ呼ぶ
    func showIfAppropriate(previousGameDrawCount: Int, currentDrawCount: Int) {
        #if canImport(GoogleMobileAds)
        guard !HostUpgradeStore.shared.isAdFree,
              previousGameDrawCount >= 10,
              currentDrawCount == 0,
              ConsentInformation.shared.canRequestAds,
              lastShownAt.map({ Date().timeIntervalSince($0) >= Self.cooldownSeconds }) ?? true,
              let ad,
              let root = AdMobManager.topViewController() else {
            return
        }
        ad.present(from: root)
        lastShownAt = Date()
        self.ad = nil
        BingoLogger.logInfo(BingoLogger.game, message: "ゲーム区切りインタースティシャル広告を表示しました")
        #endif
    }
}

// MARK: - 司会者向け：イベント演出1回体験リワード広告

/// 司会者が準備中（0球・非投影・未課金）にボタンを押した時だけ再生し、12時間イベント演出（イベント名・テーマ・100枚PDF・景品割当）を解放するリワード広告
@MainActor
final class EventPerkRewardedAd: ObservableObject {
    static let shared = EventPerkRewardedAd()

    private static let testRewardedUnitID = "ca-app-pub-3940256099942544/1712485313"

    @Published private(set) var isReady = false
    @Published private(set) var isLoading = false
    @Published var feedbackMessage: String?

    #if canImport(GoogleMobileAds)
    private var ad: RewardedAd?
    #endif

    private init() {}

    var isUnitConfigured: Bool {
        effectiveUnitID != nil
    }

    private var effectiveUnitID: String? {
        #if DEBUG
        return Self.testRewardedUnitID
        #else
        return AppConfig.adMobRewardedUnitID
        #endif
    }

    func loadIfNeeded() {
        #if canImport(GoogleMobileAds)
        guard ad == nil,
              !isLoading,
              !HostUpgradeStore.shared.isAdFree,
              AdMobManager.shared.isInitialized,
              ConsentInformation.shared.canRequestAds,
              let unitID = effectiveUnitID else {
            return
        }
        isLoading = true
        RewardedAd.load(with: unitID, request: Request()) { [weak self] loadedAd, error in
            nonisolated(unsafe) let loadedAd = loadedAd
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                if let error {
                    self.isReady = false
                    BingoLogger.logWarning(BingoLogger.game, context: "リワード広告の読み込みに失敗しました: \(error.localizedDescription)")
                    return
                }
                self.ad = loadedAd
                self.isReady = loadedAd != nil
            }
        }
        #endif
    }

    func showIfReady(isProjecting: Bool) {
        feedbackMessage = nil
        guard !isProjecting else {
            feedbackMessage = String(localized: "外部スクリーン投影中は動画広告を表示できません。")
            return
        }
        #if canImport(GoogleMobileAds)
        guard let ad, let root = AdMobManager.topViewController() else {
            feedbackMessage = String(localized: "現在表示できる動画広告がありません。通信状況をご確認のうえ、しばらくしてからお試しください。")
            loadIfNeeded()
            return
        }
        self.ad = nil
        self.isReady = false
        ad.present(from: root) {
            Task { @MainActor in
                HostUpgradeStore.shared.grantTemporaryEventPerk(hours: 12)
                self.feedbackMessage = String(localized: "イベント演出機能（12時間）を解放しました！")
            }
        }
        #else
        feedbackMessage = String(localized: "現在この環境では動画広告を利用できません。")
        #endif
    }
}
