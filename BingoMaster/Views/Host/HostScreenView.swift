import CoreImage.CIFilterBuiltins
import StoreKit
import SwiftUI
import UIKit

struct HostScreenView: View {
    @Environment(\.requestReview) private var requestReview
    @ObservedObject var viewModel: HostViewModel
    @ObservedObject var syncManager: MultipeerSyncManager
    @ObservedObject private var speaker = BingoSpeaker.shared
    @ObservedObject private var upgradeStore = HostUpgradeStore.shared
    let onExitRole: () -> Void

    @State private var showPastHistorySheet: Bool = false
    @State private var showBugReportSheet: Bool = false
    @State private var showPartyGoodsSheet: Bool = false
    @State private var showUpgradeSheet: Bool = false
    @State private var showBigScreenMode: Bool = false
    @State private var showInviteQRSheet: Bool = false
    @State private var showPrintCardSheet: Bool = false
    @State private var showPaperCardVerifySheet: Bool = false
    @State private var paperSerialInput: String = ""
    @State private var paperSerialWarning: String?
    @State private var verifiedPaperResult: HostViewModel.PaperCardVerificationResult?
    @State private var inspectingPlayer: PlayerToHostPayload?
    @State private var pendingRestoreRecord: PastGameRecord?
    @State private var showExitConfirmationAlert: Bool = false
    @State private var showPrepTools: Bool = true

    var body: some View {
        attachHostSheets(to: hostBaseContent)
            // イベント進行中に画面が自動スリープしないように制御（fullScreenCover 開閉時の onDisappear で解除されないよう解除処理は行わない）
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = true
            }
    }

    private var hostBaseContent: some View {
        ZStack(alignment: .top) {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView {
                mainScrollContent
            }

            // 画面上部のトーストバナー（司会アシスト合いの手 / 参加者リーチ・ビンゴ通知）
            if let message = viewModel.toastMessage {
                toastBannerView(message: message, isCelebration: viewModel.toastIsCelebration)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .safeAreaInset(edge: .bottom) {
            AdBannerView(hideWhenMirroring: true)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: viewModel.toastMessage)
        .navigationTitle("司会者モード")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("モード選択へ") {
                    if !viewModel.drawnNumbers.isEmpty || !syncManager.connectedPeerNames.isEmpty {
                        showExitConfirmationAlert = true
                    } else {
                        onExitRole()
                    }
                }
                .font(.subheadline)
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    viewModel.isVoiceAnnouncementEnabled.toggle()
                } label: {
                    Image(systemName: viewModel.isVoiceAnnouncementEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .foregroundStyle(viewModel.isVoiceAnnouncementEnabled ? Color.blue : Color.secondary)
                }
                .accessibilityLabel(viewModel.isVoiceAnnouncementEnabled ? String(localized: "音声読み上げオン") : String(localized: "音声読み上げオフ"))

                Button {
                    showUpgradeSheet = true
                } label: {
                    Image(systemName: upgradeStore.hasActiveEventPerks ? "crown.fill" : "crown")
                        .foregroundStyle(upgradeStore.hasActiveEventPerks ? Color.orange : Color.secondary)
                }
                .accessibilityLabel(String(localized: "プロ機能・イベント設定"))

                Button {
                    showBigScreenMode = true
                } label: {
                    Image(systemName: "tv")
                }
                .accessibilityLabel(String(localized: "大画面プロジェクター表示"))

                Button(role: .destructive) {
                    viewModel.requestResetGame()
                } label: {
                    Label("リセット", systemImage: "arrow.counterclockwise")
                }
                .disabled(viewModel.isSpinning || viewModel.drawnNumbers.isEmpty)
            }
        }
        // 1回目のリセット確認アラート（初期値＝「いいえ」）
        .alert("ゲームをリセットしますか？（確認 1/2）", isPresented: $viewModel.showFirstResetConfirmationAlert) {
            Button("いいえ", role: .cancel) {}
            Button("はい（最終確認へ）", role: .destructive) {
                viewModel.proceedToSecondResetConfirmation()
            }
        } message: {
            Text("現在のゲームを終了して出目をクリアします。よろしいですか？")
        }
        // 2回目の最終リセット確認アラート（初期値＝「いいえ」）
        .alert("【最終確認】本当にリセットしますか？（確認 2/2）", isPresented: $viewModel.showSecondResetConfirmationAlert) {
            Button("いいえ", role: .cancel) {}
            Button("はい、リセットする", role: .destructive) {
                viewModel.confirmResetGame()
            }
        } message: {
            Text("接続中の参加者全員のカードもリセットされます。（※今回の出目履歴は「過去のゲーム履歴」へ自動保存されます）")
        }
        // 司会者モード離脱前の誤操作防止確認アラート
        .alert("モード選択に戻りますか？", isPresented: $showExitConfirmationAlert) {
            Button("いいえ", role: .cancel) {}
            Button("モード選択へ戻る", role: .destructive) {
                onExitRole()
            }
        } message: {
            Text("現在の参加者とのP2P接続が一時的に切断されます。出目履歴とルームコードは保存されているため、司会者モードに戻れば続きから再開できます。")
        }
        // リセット完了通知アラート（ゲーム区切りの自然なタイミングでフィードバック導線＆レビュー依頼）
        .alert("リセット完了", isPresented: $viewModel.showResetCompletedAlert) {
            Button("ご要望・不具合を送る") {
                viewModel.shouldRequestReview = false
                showBugReportSheet = true
            }
            Button("OK", role: .cancel) {
                if viewModel.shouldRequestReview {
                    viewModel.shouldRequestReview = false
                    let isProjecting = AdMobManager.isProjectingOrMirroring()
                    if !isProjecting && BingoStorage.shouldRequestReviewForCurrentVersion() {
                        BingoStorage.markReviewRequestedForCurrentVersion()
                        requestReview()
                    }
                }
            }
        } message: {
            Text("今回の履歴を自動保存し、新しいゲームの準備が整いました。")
        }
    }

    private func attachHostSheets<V: View>(to content: V) -> some View {
        content
        // 過去の自動保存されたゲーム履歴シート
        .sheet(isPresented: $showPastHistorySheet) {
            pastGameHistorySheetView
        }
        // 参加者の5×5カード検算・答え合わせシート
        .sheet(item: $inspectingPlayer) { player in
            playerInspectionSheetView(for: player)
        }
        // 不具合・ご要望の報告シート
        .sheet(isPresented: $showBugReportSheet) {
            BugReportSheetView(
                roleLabel: String(localized: "司会者モード（ホスト）"),
                drawnCount: viewModel.drawnNumbers.count,
                connectedPeerCount: syncManager.connectedPeerNames.count
            )
        }
        // ビンゴ関連グッズ案内シート（PR）
        .sheet(isPresented: $showPartyGoodsSheet) {
            PartyGoodsSheetView()
        }
        // 参加者招待QRコードシート
        .sheet(isPresented: $showInviteQRSheet) {
            HostInviteQRSheetView(roomCode: syncManager.roomCode)
        }
        // 印刷用ビンゴカードPDF作成シート
        .sheet(isPresented: $showPrintCardSheet) {
            HostPrintCardSheetView(isGameInProgress: !viewModel.drawnNumbers.isEmpty)
        }
        // 紙カード通し番号の検算シート
        .sheet(isPresented: $showPaperCardVerifySheet) {
            paperCardVerifySheetView
        }
        // 全景品払い出し完了アラート
        .alert("景品はすべて出ました", isPresented: $viewModel.showAllPrizesGivenAlert) {
            Button("リセットして次のゲームへ") {
                viewModel.requestResetGame()
            }
            Button("このまま続ける", role: .cancel) {}
        } message: {
            Text("登録済みの景品数とビンゴ達成者数が同じになりました。")
        }
        // プロ機能・イベント演出設定シート
        .sheet(isPresented: $showUpgradeSheet) {
            HostUpgradeSheetView(canOfferRewardedTrial: viewModel.drawnNumbers.isEmpty)
        }
        // 大画面プロジェクター表示モード（AirPlay / HDMI投影向け）
        .fullScreenCover(isPresented: $showBigScreenMode) {
            HostBigScreenView(viewModel: viewModel, roomCode: syncManager.roomCode) {
                showBigScreenMode = false
            }
        }
    }

    // MARK: - サブビュー構成

    private var mainScrollContent: some View {
        VStack(spacing: 16) {
            // 準備中（0球・非投影）かつイベントパス残り6時間未満の時だけ延長案内を表示
            if viewModel.drawnNumbers.isEmpty,
               !AdMobManager.isProjectingOrMirroring(),
               let remaining = upgradeStore.eventPassRemaining,
               remaining < 6 * 3600 {
                Button {
                    showUpgradeSheet = true
                } label: {
                    Label(
                        String(localized: "イベントパスの残りは\(Int(remaining / 3600) + 1)時間です。延長する"),
                        systemImage: "clock.badge.exclamationmark"
                    )
                    .font(.footnote.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.15))
                    .foregroundStyle(.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // 1. 主役の特大ルーレットボール＆抽選コントロールを最上部へ配置
            ballAndControlsSection

            // 2. 接続ステータス＆参加者リーチ・ビンゴ集計バー
            connectionAndStatusBar

            // 3. 準備用ツール（0球時は展開、1球目以降は自動で折りたたむ）
            DisclosureGroup(
                String(localized: "準備（景品・PR案内）"),
                isExpanded: $showPrepTools
            ) {
                if viewModel.drawnNumbers.isEmpty && !AdMobManager.isProjectingOrMirroring() {
                    PartyGoodsBannerCard {
                        showPartyGoodsSheet = true
                    }
                    .padding(.top, 8)
                } else {
                    Button {
                        showPartyGoodsSheet = true
                    } label: {
                        Label("ビンゴ景品・パーティーグッズを探す（PR）", systemImage: "gift.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                }
            }
            .font(.subheadline.weight(.bold))
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // 4. 直近の出目履歴（横スクロール・自動保存表示）＆ゆっくり読み上げボタン
            recentHistorySection

            // 5. 1〜75 マスターボード（B・I・N・G・O 列カラー対応）
            masterBoardSection

            // 6. リセット＆過去ゲーム履歴ボタン
            footerActionsSection
        }
        .padding(.horizontal, 16)
        .padding(.top, viewModel.toastMessage != nil ? 68 : 12)
        .padding(.bottom, 20)
        .onChange(of: viewModel.drawnNumbers.count) { count in
            if count == 1 {
                showPrepTools = false
            } else if count == 0 {
                showPrepTools = true
            }
        }
    }

    private var connectionAndStatusBar: some View {
        let peerCount = syncManager.connectedPeerNames.count
        let savedPlayerCount = viewModel.playerStatuses.count
        let bingoPlayers = viewModel.playerStatuses.values
            .filter { $0.status == .bingo }
            .sorted {
                ((viewModel.bingoRank(for: $0.id) ?? .max), $0.playerName)
                    < ((viewModel.bingoRank(for: $1.id) ?? .max), $1.playerName)
            }
        let reachPlayers = viewModel.playerStatuses.values
            .filter { $0.status == .reach }
            .sorted { $0.playerName < $1.playerName }
        let normalPlayers = viewModel.playerStatuses.values
            .filter { $0.status == .normal }
            .sorted { $0.playerName < $1.playerName }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    peerCount > 0
                        ? String(localized: "接続中: \(peerCount)人（保存済み参加者: \(savedPlayerCount)人）")
                        : (savedPlayerCount > 0 ? String(localized: "保存済み参加者: \(savedPlayerCount)人（再接続待機中）") : String(localized: "参加者の接続を待機中...")),
                    systemImage: peerCount > 0 ? "antenna.radiowaves.left.and.right" : "person.2.fill"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(peerCount > 0 ? Color.green : Color.secondary)

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "externaldrive.fill.badge.checkmark")
                        .font(.caption2)
                        .foregroundStyle(.green)
                    Text("自動保存中・残り \(viewModel.remainingNumbers.count)/75 球")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }

            if !syncManager.roomCode.isEmpty {
                HStack(spacing: 8) {
                    Label("ルームコード", systemImage: "number.square.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.indigo)
                    Text(syncManager.roomCode)
                        .font(.subheadline.weight(.black).monospacedDigit())
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Spacer()
                    Text("複数の司会者がいる時はこの番号を案内")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let errorMessage = syncManager.discoveryErrorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(errorMessage, systemImage: "wifi.exclamationmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                    HStack(spacing: 8) {
                        Button("設定アプリを開く") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.caption2.weight(.bold))
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)

                        Button("再試行") {
                            syncManager.restartDiscoveryIfNeeded()
                        }
                        .font(.caption2.weight(.bold))
                        .buttonStyle(.bordered)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if syncManager.rejectedInvitationCount > 0 || peerCount >= MultipeerSyncManager.maxPlayerPeers {
                Label(
                    String(localized: "同時接続の上限（最大\(MultipeerSyncManager.maxPlayerPeers)人）に達しています"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
            }

            Button {
                showInviteQRSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode")
                    Text("参加者を招待（QRコード・アプリ共有）")
                        .font(.caption.weight(.bold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.blue.opacity(0.10))
                .foregroundStyle(.blue)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                showPrintCardSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "printer.fill")
                    Text("印刷用ビンゴカードPDFを作る（紙カード配布）")
                        .font(.caption.weight(.bold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.teal.opacity(0.10))
                .foregroundStyle(.teal)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Button {
                    verifiedPaperResult = nil
                    paperSerialInput = ""
                    paperSerialWarning = nil
                    showPaperCardVerifySheet = true
                } label: {
                    Label("紙カード検算", systemImage: "checkmark.shield.fill")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.purple.opacity(0.10))
                        .foregroundStyle(.purple)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    if viewModel.isRehearsal {
                        viewModel.endRehearsal()
                    } else {
                        viewModel.startRehearsal()
                    }
                } label: {
                    Label(
                        viewModel.isRehearsal ? String(localized: "リハーサル終了") : String(localized: "1人リハーサル"),
                        systemImage: viewModel.isRehearsal ? "stop.circle.fill" : "play.tv.fill"
                    )
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background((viewModel.isRehearsal ? Color.red : Color.orange).opacity(0.12))
                    .foregroundStyle(viewModel.isRehearsal ? Color.red : Color.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .opacity((!viewModel.isRehearsal && !viewModel.canStartRehearsal) ? 0.45 : 1.0)
            }

            if let remainingPrizes = viewModel.remainingPrizeCount {
                Label(
                    String(localized: "残りの景品 \(remainingPrizes)個"),
                    systemImage: "gift.fill"
                )
                .font(.caption.weight(.bold))
                .foregroundStyle(remainingPrizes == 0 ? Color.red : Color.pink)
            }

            if !viewModel.playerStatuses.isEmpty {
                Text("💡 参加者名をタップすると5×5カードの答え合わせ（不正検算）ができます")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(bingoPlayers) { item in
                            Button {
                                inspectingPlayer = item
                            } label: {
                                let rank = viewModel.bingoRank(for: item.id)
                                let rankPrefix = rank.map { String(localized: "\($0)位 ") } ?? ""
                                let prizeSuffix = rank.flatMap { upgradeStore.prize(forRank: $0) }.map { " 🎁\($0)" } ?? ""
                                Text("🎊 \(rankPrefix)\(item.playerName) (\(item.bingoLineCount)ライン)\(prizeSuffix)")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.pink.opacity(0.18))
                                    .foregroundStyle(Color.pink)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(reachPlayers) { item in
                            Button {
                                inspectingPlayer = item
                            } label: {
                                let extraNote = item.theoreticalStatus == .bingo ? String(localized: "・未タップでビンゴ到達!") : (item.untappedDrawnCount > 0 ? String(localized: "・未タップ\(item.untappedDrawnCount)") : "")
                                Text("🔥 リーチ: \(item.playerName) (\(item.reachLineCount)\(extraNote))")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.orange.opacity(0.18))
                                    .foregroundStyle(Color.orange)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(normalPlayers) { item in
                            Button {
                                inspectingPlayer = item
                            } label: {
                                let extraNote: String = {
                                    if item.theoreticalStatus == .bingo {
                                        return String(localized: " (⚠️未タップでビンゴ到達)")
                                    } else if item.theoreticalStatus == .reach {
                                        return String(localized: " (⚠️未タップでリーチ到達)")
                                    } else if item.untappedDrawnCount > 0 {
                                        return String(localized: " (未タップ\(item.untappedDrawnCount))")
                                    }
                                    return ""
                                }()
                                Text("👤 参加中: \(item.playerName)\(extraNote)")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.12))
                                    .foregroundStyle(Color.blue)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var ballAndControlsSection: some View {
        let currentNumber = viewModel.displayNumber
        let column = currentNumber.map { BingoColumn.column(for: $0) }
        let ballColor = column?.color ?? Color.gray.opacity(0.4)

        return VStack(spacing: 16) {
            // 特大ビンゴボール表示
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                ballColor.opacity(0.85),
                                ballColor
                            ],
                            center: .topLeading,
                            startRadius: 12,
                            endRadius: 130
                        )
                    )
                    .frame(width: 176, height: 176)
                    .shadow(color: ballColor.opacity(0.45), radius: 14, x: 0, y: 8)

                Circle()
                    .strokeBorder(Color.white.opacity(0.65), lineWidth: 5)
                    .frame(width: 164, height: 164)

                if let number = currentNumber, let col = column {
                    VStack(spacing: 2) {
                        Text("\(col.rawValue)列")
                            .font(.title3.weight(.heavy))
                            .foregroundStyle(.white.opacity(0.92))

                        Text("\(number)")
                            .font(.system(size: 72, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                        Text("抽選前")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .scaleEffect(viewModel.isSpinning ? 1.05 : 1.0)
            .animation(.easeInOut(duration: 0.15), value: viewModel.displayNumber)

            // ルーレット演出の長さ（短め / 普通 / 長い）3段階選択
            VStack(spacing: 6) {
                HStack {
                    Label("ルーレットの長さ", systemImage: "timer")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(viewModel.spinDurationMode.descriptionText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                }

                Picker("ルーレットの長さ", selection: $viewModel.spinDurationMode) {
                    ForEach(SpinDurationMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isSpinning)
            }
            .padding(.horizontal, 4)

            // 抽選ボタン
            Button {
                viewModel.drawNextNumber()
            } label: {
                HStack(spacing: 10) {
                    if viewModel.isSpinning {
                        ProgressView()
                            .tint(.white)
                        Text("ルーレット抽選中...")
                            .font(.title3.weight(.bold))
                    } else if viewModel.remainingNumbers.isEmpty {
                        Image(systemName: "checkmark.seal.fill")
                        Text("すべての数字を引き終えました")
                            .font(.headline.weight(.bold))
                    } else {
                        Image(systemName: "dice.fill")
                            .font(.title3)
                        Text("次の数字を引く")
                            .font(.title3.weight(.bold))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    viewModel.canDrawNext
                        ? LinearGradient(
                            colors: [Color.blue, Color.indigo],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        : LinearGradient(
                            colors: [Color.gray, Color.gray.opacity(0.8)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                )
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: viewModel.canDrawNext ? Color.blue.opacity(0.3) : .clear, radius: 8, y: 4)
            }
            .disabled(!viewModel.canDrawNext)

            // 自動抽選タイマー（Auto-Caller）コントロール
            HStack(spacing: 10) {
                Button {
                    viewModel.toggleAutoDraw()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.isAutoDrawActive ? "pause.circle.fill" : "play.circle.fill")
                        if viewModel.isAutoDrawActive {
                            if viewModel.autoDrawCountdown > 0 {
                                Text("自動抽選中（あと\(viewModel.autoDrawCountdown)秒）")
                            } else {
                                Text("自動抽選を停止")
                            }
                        } else {
                            Text("自動抽選を開始")
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(viewModel.isAutoDrawActive ? Color.orange.opacity(0.18) : Color.green.opacity(0.15))
                    .foregroundStyle(viewModel.isAutoDrawActive ? Color.orange : Color.green)
                    .clipShape(Capsule())
                }
                .disabled(viewModel.remainingNumbers.isEmpty)

                Spacer()

                Picker("間隔", selection: $viewModel.autoDrawInterval) {
                    ForEach(AutoDrawInterval.allCases) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                .pickerStyle(.menu)
                .font(.caption.weight(.semibold))
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("出目履歴（全 \(viewModel.drawnNumbers.count) 個）")
                        .font(.subheadline.weight(.bold))
                    Text("1球ごとに自動保存されています")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if speaker.isSpeaking {
                    Button {
                        viewModel.stopReadingHistory()
                    } label: {
                        Text("⏹ 停止")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.15))
                            .foregroundStyle(Color.red)
                            .clipShape(Capsule())
                    }
                } else {
                    Button {
                        viewModel.startReadingHistory()
                    } label: {
                        Text("🔊 履歴をゆっくり読み上げ")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(Color.blue)
                            .clipShape(Capsule())
                    }
                    .disabled(viewModel.drawnNumbers.isEmpty || viewModel.isSpinning)
                }
            }

            if viewModel.drawnNumbers.isEmpty {
                Text("まだ数字が引かれていません。「次の数字を引く」を押してゲームを開始してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(viewModel.drawnNumbers.reversed().enumerated()), id: \.offset) { index, number in
                            let col = BingoColumn.column(for: number)
                            HStack(spacing: 4) {
                                Text(col.rawValue)
                                    .font(.caption2.weight(.heavy))
                                Text("\(number)")
                                    .font(.callout.weight(.black))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(index == 0 ? col.color : col.color.opacity(0.18))
                            .foregroundStyle(index == 0 ? Color.white : col.color)
                            .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var masterBoardSection: some View {
        let drawnSet = Set(viewModel.drawnNumbers)

        return VStack(alignment: .leading, spacing: 10) {
            Text("1〜75 出目一覧ボード")
                .font(.subheadline.weight(.bold))

            ForEach(BingoColumn.allCases) { column in
                HStack(spacing: 6) {
                    // 列ヘッダー（B/I/N/G/O）
                    Text(column.rawValue)
                        .font(.headline.weight(.black))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 56)
                        .background(column.color)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    // 各列15個の数字を8列×2段のグリッドでコンパクトに表示
                    let numbers = Array(column.numberRange)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8),
                        spacing: 4
                    ) {
                        ForEach(numbers, id: \.self) { num in
                            let isDrawn = drawnSet.contains(num)
                            let isLatest = viewModel.drawnNumbers.last == num
                            Text("\(num)")
                                .font(.caption.weight(isDrawn ? .black : .medium))
                                .underline(isDrawn)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background(
                                    isDrawn ? column.color : Color(uiColor: .tertiarySystemFill)
                                )
                                .foregroundStyle(isDrawn ? Color.white : Color.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(
                                            isLatest ? Color.yellow : Color.clear,
                                            lineWidth: 2
                                        )
                                )
                                .accessibilityLabel(String(localized: "\(column.rawValue)列 \(num)"))
                                .accessibilityValue(isDrawn ? String(localized: "出ました") : String(localized: "まだ出ていません"))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var footerActionsSection: some View {
        VStack(spacing: 10) {
            if !viewModel.pastGameHistory.isEmpty {
                Button {
                    showPastHistorySheet = true
                } label: {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("自動保存された過去のゲーム履歴（\(viewModel.pastGameHistory.count)件）")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue.opacity(0.12))
                    .foregroundStyle(Color.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            Button(role: .destructive) {
                viewModel.requestResetGame()
            } label: {
                HStack {
                    Image(systemName: "trash.fill")
                    Text("ゲームをリセットする")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.red.opacity(0.12))
                .foregroundStyle(Color.red)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .disabled(viewModel.isSpinning || viewModel.drawnNumbers.isEmpty)

            Button {
                showUpgradeSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "crown.fill")
                        .foregroundStyle(.orange)
                    Text(upgradeStore.hasActiveEventPerks ? String(localized: "イベント演出設定（イベント名・テーマ・景品）") : String(localized: "社名入りスクリーン・景品発表・広告なし（プロ）"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color.orange.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            // ゲーム進行中（非投影）は PR カードを下部に表示
            if !viewModel.drawnNumbers.isEmpty && !AdMobManager.isProjectingOrMirroring() {
                PartyGoodsBannerCard {
                    showPartyGoodsSheet = true
                }
            }

            Button {
                showBugReportSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "ladybug.fill")
                        .foregroundStyle(.orange)
                    Text("不具合・ご要望を報告する")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var pastGameHistorySheetView: some View {
        NavigationStack {
            List {
                ForEach(viewModel.pastGameHistory) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(record.formattedDate)
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Text("計 \(record.drawnNumbers.count) 球・参加者 \(record.players.count) 人")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }

                        if !record.players.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(record.players, id: \.playerName) { p in
                                        let labelText: String = {
                                            switch p.status {
                                            case .bingo: return String(localized: "🎊 \(p.playerName)(ビンゴ)")
                                            case .reach: return String(localized: "🔥 \(p.playerName)(リーチ\(p.reachLineCount))")
                                            case .normal: return "👤 \(p.playerName)"
                                            }
                                        }()
                                        Text(labelText)
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color(uiColor: .tertiarySystemFill))
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }

                        if !record.drawnNumbers.isEmpty {
                            Text(
                                record.drawnNumbers
                                    .map { "\(BingoColumn.column(for: $0).rawValue)-\($0)" }
                                    .joined(separator: ", ")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                pendingRestoreRecord = record
                            } label: {
                                Label("このゲーム状態（出目・参加者）を復元する", systemImage: "arrow.uturn.backward.circle.fill")
                                    .font(.caption.weight(.bold))
                            }
                            .buttonStyle(.borderedProminent)

                            if let resultImage = renderResultCardImage(for: record) {
                                ShareLink(
                                    item: Image(uiImage: resultImage),
                                    preview: SharePreview(String(localized: "ビンゴ結果"), image: Image(uiImage: resultImage))
                                ) {
                                    Label("結果を共有", systemImage: "square.and.arrow.up")
                                        .font(.caption.weight(.bold))
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("過去のゲーム履歴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        showPastHistorySheet = false
                    }
                }
            }
            .alert(
                "この履歴を復元しますか？",
                isPresented: Binding(
                    get: { pendingRestoreRecord != nil },
                    set: { if !$0 { pendingRestoreRecord = nil } }
                )
            ) {
                Button("いいえ", role: .cancel) {
                    pendingRestoreRecord = nil
                }
                Button("復元する") {
                    if let record = pendingRestoreRecord {
                        viewModel.restoreFromPastRecord(record)
                        pendingRestoreRecord = nil
                        showPastHistorySheet = false
                    }
                }
            } message: {
                Text("現在進行中のゲームがある場合は自動的に履歴へ保存したうえで、選択した履歴の出目と参加者状態を復元します。")
            }
        }
    }

    // MARK: - 結果カード画像生成（LINE / SNS 共有用）

    @MainActor
    private func renderResultCardImage(for record: PastGameRecord) -> UIImage? {
        let title = upgradeStore.effectiveEventTitle ?? String(localized: "ビンゴマスター 結果発表")
        let winnerNames: [String]
        if !record.bingoRanking.isEmpty {
            winnerNames = record.bingoRanking
        } else {
            winnerNames = record.players.filter { $0.status == .bingo }.map(\.playerName)
        }
        let card = VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.weight(.black))
            Text(String(localized: "\(record.formattedDate) ・ \(record.drawnNumbers.count)球"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !winnerNames.isEmpty {
                Divider()
                ForEach(Array(winnerNames.enumerated()), id: \.offset) { idx, name in
                    let rawPrize = idx < record.prizeSnapshot.count ? record.prizeSnapshot[idx] : ""
                    let prizeSuffix = rawPrize.isEmpty ? "" : "  🎁\(rawPrize)"
                    Text(String(localized: "\(idx + 1)位  \(name)") + prizeSuffix)
                        .font(.headline.weight(.bold))
                }
            }
            if !upgradeStore.hasActiveEventPerks {
                Text("ビンゴマスター")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .background(Color.white)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2.0
        return renderer.uiImage
    }

    // MARK: - 紙カード通し番号の検算シート

    private var paperCardVerifySheetView: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("印刷用PDFカード（この端末で発行）の通し番号（No.）を入力すると、現在の出目で5×5カードを再現・検算し、ビンゴ達成時は自動で順位へ登録します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    TextField("通し番号（例: 23）", text: $paperSerialInput)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)

                    Button("検算する") {
                        let digits = paperSerialInput.filter(\.isNumber)
                        if let serial = Int(digits), serial >= 1 {
                            let issued = BingoStorage.loadIssuedPaperSerialCount()
                            if issued > 0 && serial > issued {
                                paperSerialWarning = String(localized: "この端末で発行済みの番号（No.1〜\(issued)）を超えています")
                                verifiedPaperResult = nil
                            } else {
                                paperSerialWarning = nil
                                // まず登録せずに再現カードを表示し、紙のカードと目視確認後に登録する
                                verifiedPaperResult = viewModel.verifyPaperCard(serial: serial, registerIfBingo: false)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(paperSerialInput.filter(\.isNumber).isEmpty)
                }

                if let warning = paperSerialWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let result = verifiedPaperResult {
                    VStack(spacing: 10) {
                        HStack {
                            Text(String(localized: "紙カード No.\(result.serial)"))
                                .font(.headline.weight(.black))
                            Spacer()
                            switch result.evaluation.status {
                            case .bingo:
                                let rankText = result.rank.map { String(localized: "BINGO（\($0)位登録済）") } ?? String(localized: "BINGO")
                                Text(rankText)
                                    .font(.caption.weight(.black))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.pink)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            case .reach:
                                Text(String(localized: "リーチ（\(result.evaluation.reachLineCount)ライン）"))
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.orange)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            case .normal:
                                Text("まだビンゴではありません")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if result.evaluation.status == .bingo, result.rank == nil {
                            Button {
                                verifiedPaperResult = viewModel.verifyPaperCard(serial: result.serial, registerIfBingo: true)
                            } label: {
                                Label("紙のカードと一致したので登録", systemImage: "checkmark.seal.fill")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.pink)
                        }

                        if let prize = result.prize {
                            Label(prize, systemImage: "gift.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.pink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5),
                            spacing: 6
                        ) {
                            ForEach(result.cells) { cell in
                                let isHit = cell.isFree || cell.isDrawn
                                Text(cell.isFree ? "FREE" : "\(cell.number)")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background(isHit ? Color.purple : Color(uiColor: .tertiarySystemFill))
                                    .foregroundStyle(isHit ? Color.white : Color.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Spacer()
            }
            .padding(16)
            .navigationTitle("紙カード検算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") {
                        showPaperCardVerifySheet = false
                    }
                }
            }
        }
    }

    private func playerInspectionSheetView(for player: PlayerToHostPayload) -> some View {
        let latestPlayer = viewModel.playerStatuses[player.id] ?? player
        let cardNums = viewModel.registeredPlayerCards[latestPlayer.id] ?? latestPlayer.cardNumbers
        let verifiedCells = BingoLogic.reconstructVerifiedCells(
            cardNumbers: cardNums,
            punchedIndices: Set(latestPlayer.punchedIndices),
            hostDrawnNumbers: viewModel.drawnNumbers
        )
        let eval = BingoLogic.evaluate(cells: verifiedCells)

        return NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 参加者サマリー＆検算結果
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("👤 \(latestPlayer.playerName)")
                                .font(.title3.weight(.black))
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.shield.fill")
                                    .foregroundStyle(.green)
                                Text("司会者側で自動検算済み")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.green)
                            }
                        }

                        HStack(spacing: 12) {
                            Text("確定ビンゴ: \(eval.bingoLineCount)ライン")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.pink.opacity(0.16))
                                .foregroundStyle(.pink)
                                .clipShape(Capsule())

                            Text("確定リーチ: \(eval.reachLineCount)ライン")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.16))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())

                            if latestPlayer.untappedDrawnCount > 0 {
                                Text("手動未タップ: \(latestPlayer.untappedDrawnCount)マス")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.yellow.opacity(0.25))
                                    .foregroundStyle(.primary)
                                    .clipShape(Capsule())
                            }
                        }

                        Text("※この5×5カードは参加開始時に司会者台帳へロック登録されており、途中で変更することはできません。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // 5×5 カードの答え合わせ表示
                    if verifiedCells.count == 25 {
                        VStack(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(BingoColumn.allCases) { col in
                                    Text(col.rawValue)
                                        .font(.headline.weight(.black))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(col.color)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }

                            let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
                            LazyVGrid(columns: cols, spacing: 6) {
                                ForEach(verifiedCells) { cell in
                                    let col = BingoColumn.allCases[cell.id % 5]
                                    let isBingoCell = eval.bingoCellIDs.contains(cell.id)
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(
                                                cell.isPunched
                                                    ? (isBingoCell ? Color.pink : col.color)
                                                    : (cell.shouldHighlight ? Color.yellow.opacity(0.28) : Color(uiColor: .tertiarySystemGroupedBackground))
                                            )

                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(
                                                cell.shouldHighlight ? Color.orange : (isBingoCell ? Color.yellow : Color.clear),
                                                lineWidth: 2.5
                                            )

                                        VStack(spacing: 2) {
                                            if cell.isFree {
                                                Text("FREE")
                                                    .font(.caption.weight(.black))
                                                    .foregroundStyle(.white)
                                            } else {
                                                Text("\(cell.number)")
                                                    .font(.title3.weight(.black))
                                                    .foregroundStyle(cell.isPunched ? .white : .primary)

                                                if cell.shouldHighlight {
                                                    Text("未タップ")
                                                        .font(.system(size: 9, weight: .bold))
                                                        .foregroundStyle(.orange)
                                                } else if cell.isPunched {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(.white)
                                                }
                                            }
                                        }
                                    }
                                    .aspectRatio(1.0, contentMode: .fit)
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        Text("参加者のカードデータを同期中です...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .navigationTitle("カードの答え合わせ・検算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        inspectingPlayer = nil
                    }
                }
            }
        }
    }

    private func toastBannerView(message: String, isCelebration: Bool) -> some View {
        HStack(spacing: 10) {
            Text(message)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)

            Button {
                viewModel.toastMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            isCelebration
                ? LinearGradient(colors: [Color.pink, Color.orange], startPoint: .leading, endPoint: .trailing)
                : LinearGradient(colors: [Color.orange, Color(red: 1.0, green: 0.45, blue: 0.0)], startPoint: .leading, endPoint: .trailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(0.2), radius: 8, y: 4)
    }
}

// MARK: - 大画面プロジェクター／TV投影向けフルスクリーン表示モード
private struct HostBigScreenView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: HostViewModel
    @ObservedObject private var upgradeStore = HostUpgradeStore.shared
    let roomCode: String
    let onClose: () -> Void
    @State private var flash: Bool = false

    var body: some View {
        let currentNumber = viewModel.displayNumber
        let column = currentNumber.map { BingoColumn.column(for: $0) }
        let ballColor = column?.color ?? Color.gray
        let drawnSet = Set(viewModel.drawnNumbers)
        let theme = upgradeStore.effectiveBigScreenTheme
        let headerTitle = upgradeStore.effectiveEventTitle ?? String(localized: "ビンゴマスター")

        ZStack(alignment: .top) {
            LinearGradient(
                colors: theme.backgroundColors,
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            GeometryReader { geo in
                let scale = max(0.85, min(geo.size.width / 390, geo.size.height / 720, 1.85))
                let ballDiameter = min(210 * scale, geo.size.height * 0.34, geo.size.width * 0.56)
                let boardFontSize = max(11, min(20, 11 * scale * 1.4))
                let boardCellHeight = max(28, min(46, 28 * scale))

                VStack(spacing: 12 * min(scale, 1.3)) {
                // 上部操作バー
                HStack {
                    Text(headerTitle)
                        .font(.headline.weight(.black))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)

                    if !roomCode.isEmpty {
                        Text("コード \(roomCode)")
                            .font(.caption.weight(.black).monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(theme.accentColor.opacity(0.65))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }

                    Text("残り \(viewModel.remainingNumbers.count)/75")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.14))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())

                    Spacer()

                    Button {
                        viewModel.isVoiceAnnouncementEnabled.toggle()
                    } label: {
                        Image(systemName: viewModel.isVoiceAnnouncementEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.title3)
                            .foregroundStyle(viewModel.isVoiceAnnouncementEnabled ? .cyan : .gray)
                            .padding(8)
                    }

                    Button {
                        onClose()
                    } label: {
                        Label("閉じる", systemImage: "xmark.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.18))
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                // 特大ビンゴボール
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [ballColor.opacity(0.85), ballColor],
                                center: .topLeading,
                                startRadius: 16,
                                endRadius: 160
                            )
                        )
                        .frame(width: ballDiameter, height: ballDiameter)
                        .shadow(color: ballColor.opacity(0.6), radius: 22)

                    Circle()
                        .strokeBorder(Color.white.opacity(0.8), lineWidth: max(4, 6 * min(scale, 1.3)))
                        .frame(width: max(0, ballDiameter - 14), height: max(0, ballDiameter - 14))

                    if let number = currentNumber, let col = column {
                        VStack(spacing: 0) {
                            Text(col.rawValue)
                                .font(.system(size: max(20, ballDiameter * 0.16), weight: .black, design: .rounded))
                                .foregroundStyle(.white.opacity(0.95))
                            Text("\(number)")
                                .font(.system(size: max(48, ballDiameter * 0.42), weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                        }
                    } else {
                        Text("抽選前")
                            .font(.title2.weight(.black))
                            .foregroundStyle(.white)
                    }
                }
                .scaleEffect(viewModel.isSpinning ? 1.06 : 1.0)
                .animation(.easeInOut(duration: 0.15), value: viewModel.displayNumber)

                // 最近の出目（直近6球）
                if !viewModel.drawnNumbers.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(viewModel.drawnNumbers.reversed().prefix(6).enumerated()), id: \.offset) { idx, num in
                            let col = BingoColumn.column(for: num)
                            Text("\(col.rawValue)-\(num)")
                                .font(.subheadline.weight(.black))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(idx == 0 ? col.color : Color.white.opacity(0.14))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                }

                // 1〜75 ボード（高コントラスト）
                VStack(spacing: 5) {
                    ForEach(BingoColumn.allCases) { col in
                        HStack(spacing: 5) {
                            Text(col.rawValue)
                                .font(.system(size: boardFontSize, weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: max(28, 28 * scale), height: boardCellHeight)
                                .background(col.color)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            ForEach(Array(col.numberRange), id: \.self) { num in
                                let isDrawn = drawnSet.contains(num)
                                let isLatest = viewModel.drawnNumbers.last == num
                                Text("\(num)")
                                    .font(.system(size: boardFontSize, weight: isDrawn ? .black : .bold, design: .rounded))
                                    .underline(isDrawn)
                                    .minimumScaleFactor(0.5)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: boardCellHeight)
                                    .background(isDrawn ? col.color : Color.white.opacity(0.10))
                                    .foregroundStyle(isDrawn ? .white : .white.opacity(0.55))
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(isLatest ? Color.yellow : Color.clear, lineWidth: 2)
                                    )
                                    .accessibilityLabel(String(localized: "\(col.rawValue)列 \(num)"))
                                    .accessibilityValue(isDrawn ? String(localized: "出ました") : String(localized: "まだ出ていません"))
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)

                Spacer(minLength: 4)

                // 下部操作ボタン（手動抽選 & 自動抽選）
                HStack(spacing: 12) {
                    Button {
                        viewModel.drawNextNumber()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "dice.fill")
                            Text(viewModel.isSpinning ? String(localized: "ルーレット抽選中...") : String(localized: "次の数字を引く"))
                        }
                        .font(.headline.weight(.black))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(viewModel.canDrawNext ? Color.blue : Color.gray)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(!viewModel.canDrawNext)

                    Button {
                        viewModel.toggleAutoDraw()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: viewModel.isAutoDrawActive ? "pause.fill" : "play.fill")
                            Text(viewModel.isAutoDrawActive ? String(localized: "停止") : String(localized: "自動"))
                        }
                        .font(.headline.weight(.bold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(viewModel.isAutoDrawActive ? Color.orange : Color.green)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(viewModel.remainingNumbers.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 大画面表示中でもリーチ・ビンゴ達成トーストを見逃さないよう上部へ重ねて表示
            if let message = viewModel.toastMessage {
                HStack(spacing: 10) {
                    Text(message)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Button {
                        viewModel.toastMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    viewModel.toastIsCelebration
                        ? LinearGradient(colors: [Color.pink, Color.orange], startPoint: .leading, endPoint: .trailing)
                        : LinearGradient(colors: [Color.orange, Color(red: 1.0, green: 0.45, blue: 0.0)], startPoint: .leading, endPoint: .trailing)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 20)
                .padding(.top, 56)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 番号確定時の列色フラッシュ演出（視差効果を減らす設定を尊重）
            if let lastNumber = viewModel.drawnNumbers.last {
                BingoColumn.column(for: lastNumber).color
                    .opacity(flash ? 0.50 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // ビンゴ達成時の全画面お祝いオーバーレイ（「次へ」を押すまで表示を維持）
            if let celebration = viewModel.activeCelebration {
                ZStack {
                    Color.black.opacity(0.78)
                        .ignoresSafeArea()
                    if !reduceMotion {
                        ConfettiOverlayView()
                            .allowsHitTesting(false)
                            .ignoresSafeArea()
                    }
                    VStack(spacing: 16) {
                        Text("BINGO!")
                            .font(.system(size: 96, weight: .black, design: .rounded))
                            .minimumScaleFactor(0.35)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.yellow, .orange, .pink],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                        if let rank = celebration.rank {
                            Text(String(localized: "\(rank)位"))
                                .font(.largeTitle.weight(.black))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 6)
                                .background(Color.yellow.opacity(0.25))
                                .clipShape(Capsule())
                        }
                        Text(String(localized: "\(celebration.name)さん"))
                            .font(.system(size: 56, weight: .heavy, design: .rounded))
                            .minimumScaleFactor(0.35)
                            .multilineTextAlignment(.center)
                        if let prize = celebration.prize {
                            Label(prize, systemImage: "gift.fill")
                                .font(.title.weight(.bold))
                                .foregroundStyle(.yellow)
                        }
                        Button {
                            viewModel.dismissCurrentCelebration()
                        } label: {
                            Text("次へ")
                                .font(.headline.weight(.bold))
                                .padding(.horizontal, 36)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.pink)
                        .padding(.top, 8)
                    }
                    .foregroundStyle(.white)
                    .padding(28)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .onChange(of: viewModel.drawnNumbers.count) { _ in
            guard !reduceMotion, !viewModel.drawnNumbers.isEmpty else { return }
            flash = true
            withAnimation(.easeOut(duration: 0.35)) {
                flash = false
            }
        }
        .onAppear {
            viewModel.clearCelebrationQueue()
            viewModel.isBigScreenPresented = true
        }
        .onDisappear {
            viewModel.isBigScreenPresented = false
            viewModel.clearCelebrationQueue()
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: viewModel.toastMessage)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: viewModel.activeCelebration)
    }
}

// MARK: - 参加者招待 QR コード＆アプリ共有シート
private struct HostInviteQRSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let roomCode: String

    private let appStoreURL = AppConfig.appStoreURL
    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()

    private var qrTargetURL: String {
        if roomCode.count == 4, roomCode.allSatisfy(\.isNumber) {
            return "https://naritamasayuki.github.io/BingoMaster/join/?room=\(roomCode)"
        }
        return appStoreURL.absoluteString
    }

    private var qrImage: UIImage? {
        filter.message = Data(qrTargetURL.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if !roomCode.isEmpty {
                        VStack(spacing: 4) {
                            Text("この会場のルームコード")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            Text(roomCode)
                                .font(.system(size: 34, weight: .black, design: .rounded).monospacedDigit())
                                .foregroundStyle(.indigo)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Color.indigo.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Text("参加者の iPhone でこの QR コードを読み取ると、App Store から「ビンゴマスター」をすぐダウンロードできます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)

                    if let image = qrImage {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                            .padding(14)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
                    }

                    // 参加者向けの3ステップ案内
                    VStack(alignment: .leading, spacing: 6) {
                        Text("参加者の手順（かんたん3ステップ）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("① QRコードからアプリをインストール\n②「参加者（プレイヤー）ではじめる」をタップ\n③ ニックネームを入力して待つ（複数司会者がいる場合はルームコードを選択）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 20)

                    ShareLink(
                        item: appStoreURL,
                        subject: Text("ビンゴマスター"),
                        message: Text("ビンゴ大会に参加しよう！こちらからアプリをダウンロードしてください。")
                    ) {
                        Label("LINE・AirDrop等でリンクを共有", systemImage: "square.and.arrow.up")
                            .font(.headline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.blue)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
            .navigationTitle("参加者を招待")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 印刷用ビンゴカード PDF 作成シート（アプリ未導入・Android参加者向け）
private struct HostPrintCardSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var upgradeStore = HostUpgradeStore.shared
    let isGameInProgress: Bool
    @State private var selectedCardCount: Int = 10
    @State private var generatedPDFURL: URL?
    @State private var isGenerating: Bool = false
    @State private var showResetSerialConfirm: Bool = false

    private var countOptions: [Int] {
        upgradeStore.hasActiveEventPerks ? [4, 10, 20, 30, 50, 100] : [4, 10, 20, 30, 50]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("紙のビンゴカードをまとめて作成", systemImage: "doc.richtext.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.teal)

                    Text("アプリを持っていない方や Android 端末の参加者向けに、通し番号（No.001〜）付きの A4 印刷用ビンゴカード PDF（1ページ2枚・切り取り線付き）を作成できます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Text("作成する枚数を選択")
                        .font(.subheadline.weight(.bold))

                    Picker("作成枚数", selection: $selectedCardCount) {
                        ForEach(countOptions, id: \.self) { count in
                            Text("\(count)枚").tag(count)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isGenerating)
                    .onChange(of: selectedCardCount) { _ in
                        generatedPDFURL = nil
                    }

                    Text("A4用紙 \((selectedCardCount + 1) / 2) ページ分（すべて異なる番号配置で自動生成）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                if let pdfURL = generatedPDFURL {
                    ShareLink(
                        item: pdfURL,
                        subject: Text("印刷用ビンゴカード（\(selectedCardCount)枚）"),
                        message: Text("ビンゴマスターで作成した印刷用ビンゴカードPDFです。")
                    ) {
                        Label("PDFを印刷・共有する（\(selectedCardCount)枚）", systemImage: "square.and.arrow.up")
                            .font(.headline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.teal)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                } else {
                    Button {
                        isGenerating = true
                        let count = selectedCardCount
                        let customTitle = upgradeStore.effectiveEventTitle
                        let showsFooter = !(upgradeStore.hasActiveEventPerks && upgradeStore.hidePDFFooterBranding)
                        let seed = BingoStorage.loadOrCreatePaperCardSeed()
                        let serialRange = BingoStorage.reservePaperSerials(count: count)
                        Task.detached(priority: .userInitiated) {
                            let url = BingoCardPDFGenerator.writeTemporaryPDF(
                                cardCount: count,
                                eventTitle: customTitle,
                                showsAppFooter: showsFooter,
                                eventSeed: seed,
                                serialRange: serialRange
                            )
                            await MainActor.run {
                                if count == selectedCardCount {
                                    generatedPDFURL = url
                                }
                                isGenerating = false
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if isGenerating {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "printer.fill")
                            }
                            Text(isGenerating ? String(localized: "PDFを作成中...") : String(localized: "印刷用PDFを作成する（\(selectedCardCount)枚）"))
                                .font(.headline.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.blue)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(isGenerating)
                }

                Button {
                    showResetSerialConfirm = true
                } label: {
                    Label("新しいイベント用にカード番号をリセット", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isGameInProgress ? Color.secondary.opacity(0.5) : Color.secondary)
                }
                .disabled(isGameInProgress)
                .padding(.top, 4)
                .alert("カード番号をリセットしますか？", isPresented: $showResetSerialConfirm) {
                    Button("リセットする", role: .destructive) {
                        BingoStorage.resetPaperCardSeed()
                        generatedPDFURL = nil
                    }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("すでに印刷・配布したカードは、検算で正しく判定できなくなります。新しいイベントの準備の時だけ使ってください。")
                }

                Spacer()
            }
            .padding(20)
            .navigationTitle("印刷用カードPDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
        }
    }
}
