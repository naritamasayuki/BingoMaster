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
            let consentUpdateSucceeded = await self.gatherConsentIfNeeded()
            let canRequestAds = ConsentInformation.shared.canRequestAds
            let isConsentRequiredInRegion = ConsentInformation.shared.privacyOptionsRequirementStatus == .required

            // EEA/UK など同意必須地域で UMP 更新が成功し、かつ同意未取得の場合のみ初期化を保留する。
            // 日本・米国等の同意不要地域や UMP 一時エラー時は AdMob 初期化を止めず広告配信を継続する。
            if consentUpdateSucceeded && isConsentRequiredInRegion && !canRequestAds {
                BingoLogger.logWarning(BingoLogger.game, context: "同意必須地域で広告同意が得られていないため AdMob 初期化を保留しました")
                return
            }

            if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
                let status = await ATTrackingManager.requestTrackingAuthorization()
                BingoLogger.logInfo(BingoLogger.game, message: "ATTトラッキング許可ステータス: \(status.rawValue)")
            }
            self.initializeSDKIfNeeded()
        }
    }

    /// UMP の同意情報を更新し、必要な地域・ユーザーにだけ同意フォームを表示する（成功時 true）
    private func gatherConsentIfNeeded() async -> Bool {
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters())
            let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let rootViewController = windowScenes
                .flatMap { $0.windows }
                .first { $0.isKeyWindow && $0.rootViewController != nil }?
                .rootViewController
                ?? windowScenes.flatMap { $0.windows }.first { $0.rootViewController != nil }?.rootViewController
            try await ConsentForm.loadAndPresentIfRequired(from: rootViewController)
            return true
        } catch {
            BingoLogger.logError(BingoLogger.game, context: "UMP 広告同意の取得に失敗しました（非EEA地域ではそのまま初期化を継続します）", error: error)
            return false
        }
    }

    private func initializeSDKIfNeeded() {
        guard !isInitialized else { return }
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
    @ObservedObject private var adManager = AdMobManager.shared
    @State private var isAdLoaded = false
    @State private var bannerHeight: CGFloat = 54

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            ZStack {
                #if canImport(GoogleMobileAds)
                if adManager.isInitialized, let unitID = adManager.effectiveBannerUnitID {
                    AdMobBannerRepresentableView(
                        adUnitID: unitID,
                        reloadGeneration: adManager.reloadGeneration,
                        isAdLoaded: $isAdLoaded,
                        bannerHeight: $bannerHeight
                    )
                    .frame(width: 320, height: 50)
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
        .onAppear {
            adManager.startAdFlowAfterActive()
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
    let reloadGeneration: Int
    @Binding var isAdLoaded: Bool
    @Binding var bannerHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(isAdLoaded: $isAdLoaded, bannerHeight: $bannerHeight)
    }

    func makeUIView(context: Context) -> BannerView {
        let adaptiveSize = Self.resolvedAdSize()
        let banner = BannerView(adSize: adaptiveSize)
        banner.adUnitID = adUnitID
        banner.delegate = context.coordinator
        context.coordinator.bannerView = banner
        context.coordinator.lastReloadGeneration = reloadGeneration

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

    private static func resolvedAdSize() -> AdSize {
        AdSizeBanner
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
