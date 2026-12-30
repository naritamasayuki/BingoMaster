import StoreKit
import SwiftUI

struct PlayerScreenView: View {
    @Environment(\.requestReview) private var requestReview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var syncManager: MultipeerSyncManager
    let onExitRole: () -> Void

    @State private var isEditingName: Bool = false
    @State private var draftName: String = ""
    @State private var roomCodeInput: String = ""
    @State private var roomCodeNotFoundMessage: Bool = false
    @State private var pulseAnimation: Bool = false
    @State private var showPastHistorySheet: Bool = false
    @State private var showBugReportSheet: Bool = false
    @State private var showLeaveGameAlert: Bool = false
    @State private var savedBrightness: CGFloat = UIScreen.main.brightness
    @FocusState private var isRoomCodeFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    // 1. 接続ステータス＆司会者の最新出目バー
                    connectionAndLatestNumberHeader

                    // 1b. 複数司会者または満員の司会者が見つかった場合の選択・案内カード
                    if syncManager.connectedPeerNames.isEmpty && (syncManager.discoveredHosts.count >= 2 || syncManager.discoveredHosts.contains { $0.isFull }) {
                        discoveredHostsSelectionCard
                    }

                    // 1c. 通信エラーまたは15秒未接続時のトラブルシュート案内
                    if syncManager.connectedPeerNames.isEmpty && (syncManager.discoveryErrorMessage != nil || syncManager.isSearchTimedOut) {
                        connectionTroubleshootCard
                    }

                    // 2. 手動モード時の「🎯 タップして開ける！」通知バナー
                    if !viewModel.isAutoPunch && viewModel.highlightedCellCount > 0 {
                        manualTapPromptBanner
                    }

                    // 4. リーチ / ビンゴ達成バナー
                    if let bannerText = viewModel.celebrationBannerText {
                        celebrationBanner(text: bannerText, isBingo: viewModel.evaluation.status == .bingo)
                    }

                    if viewModel.isHostSpinning {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                            Text("司会者が抽選中…ドキドキ！")
                                .font(.subheadline.weight(.black))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(
                                colors: [.orange, .pink],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(.scale.combined(with: .opacity))
                    }

                    // 5. 5×5 デジタルビンゴカード
                    bingoCardGridSection

                    // 6. 出目履歴（横スクロール）＆カード交換ボタン
                    playerFooterSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)

            // ビンゴ達成時の紙吹雪エフェクト
            if viewModel.showConfetti && !reduceMotion {
                ConfettiOverlayView()
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        }
        .safeAreaInset(edge: .bottom) {
            AdBannerView()
        }
        .navigationTitle("参加者モード")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    if viewModel.isGameInProgress {
                        showLeaveGameAlert = true
                    } else {
                        onExitRole()
                    }
                } label: {
                    Text("モード選択へ")
                        .font(.subheadline)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Toggle(String(localized: "自動で穴をあける"), isOn: $viewModel.isAutoPunch)
                    Toggle(String(localized: "効果音"), isOn: $viewModel.isSoundEnabled)
                    Divider()
                    Button {
                        if viewModel.isGameInProgress {
                            viewModel.antiCheatAlertMessage = String(localized: "ゲーム進行中はニックネームを変更できません（次のゲームから変更できます）。")
                        } else {
                            draftName = viewModel.playerName
                            isEditingName = true
                        }
                    } label: {
                        Label(
                            viewModel.isGameInProgress ? String(localized: "名前固定中") : String(localized: "名前変更"),
                            systemImage: viewModel.isGameInProgress ? "lock.circle" : "person.crop.circle"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel(String(localized: "設定メニュー"))
                }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    pulseAnimation = true
                }
            }
            if viewModel.needsInitialNicknameSetup && !viewModel.isGameInProgress {
                draftName = ""
                isEditingName = true
            }
        }
        .onChange(of: viewModel.shouldRequestReview) { shouldRequest in
            guard shouldRequest else { return }
            viewModel.shouldRequestReview = false
            if BingoStorage.shouldRequestReviewForCurrentVersion() {
                BingoStorage.markReviewRequestedForCurrentVersion()
                requestReview()
            }
        }
        .alert("ゲームから退出しますか？", isPresented: $showLeaveGameAlert) {
            Button("いいえ", role: .cancel) {}
            Button("退出してモード選択へ", role: .destructive) {
                viewModel.leaveCurrentGame()
                onExitRole()
            }
        } message: {
            Text("現在のカードを履歴に保存し、接続ロックを解除してモード選択へ戻ります。別の司会者のゲームへ参加したい場合や終了後にお使いください。")
        }
        .alert(
            "ゲーム進行中のご案内",
            isPresented: Binding(
                get: { viewModel.antiCheatAlertMessage != nil },
                set: { if !$0 { viewModel.antiCheatAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.antiCheatAlertMessage = nil
            }
        } message: {
            Text(viewModel.antiCheatAlertMessage ?? "")
        }
        .alert("ニックネーム設定", isPresented: $isEditingName) {
            TextField("表示名を入力（例: たろう）", text: $draftName)
            Button("キャンセル", role: .cancel) {
                viewModel.needsInitialNicknameSetup = false
            }
            Button("保存") {
                viewModel.updatePlayerName(draftName)
            }
        } message: {
            Text("リーチやビンゴになった際、司会者の画面に表示・アナウンスされる名前です。")
        }
        .alert("ゲームがリセットされました", isPresented: $viewModel.showHostResetNoticeAlert) {
            Button("OK", role: .cancel) {
                if viewModel.hasPendingReviewRequest {
                    viewModel.requestReviewIfBingoAchievedInLastGame()
                } else {
                    BetweenGamesInterstitial.shared.showIfAppropriate(
                        previousGameDrawCount: viewModel.previousGameDrawCount,
                        currentDrawCount: viewModel.drawnNumbers.count
                    )
                }
            }
        } message: {
            Text("司会者がゲームをリセットしたため、これまでのカード履歴を自動保存し、新しいビンゴカードが配られました。次回はあなたが司会者として進行してみるのもおすすめです！（※次のゲームの準備ができるまで広告が表示されることがあります）")
        }
        .sheet(isPresented: $showPastHistorySheet) {
            playerPastHistorySheetView
        }
        .sheet(isPresented: $showBugReportSheet) {
            BugReportSheetView(
                roleLabel: String(localized: "参加者モード（プレイヤー）"),
                drawnCount: viewModel.drawnNumbers.count,
                connectedPeerCount: syncManager.connectedPeerNames.count
            )
        }
        .fullScreenCover(isPresented: $viewModel.showBingoShowcase) {
            bingoShowcaseCoverView
        }
    }

    private var bingoShowcaseCoverView: some View {
        ZStack {
            LinearGradient(
                colors: [.pink, .purple, .orange],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if !reduceMotion {
                ConfettiOverlayView()
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }

            VStack(spacing: 20) {
                Text("BINGO!")
                    .font(.system(size: 84, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.4)

                Text(viewModel.playerName)
                    .font(.system(size: 42, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.4)
                    .multilineTextAlignment(.center)

                Label(
                    viewModel.hostConfirmedRank.map { String(localized: "司会者が確認しました（\($0)位）") }
                        ?? String(localized: "司会者の確認待ち…"),
                    systemImage: viewModel.hostConfirmedRank == nil ? "hourglass" : "checkmark.seal.fill"
                )
                .font(.title3.weight(.bold))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(viewModel.hostConfirmedRank == nil ? Color.white.opacity(0.18) : Color.green.opacity(0.85))
                .clipShape(Capsule())

                if let renderedImage = renderBingoCardShareImage() {
                    ShareLink(
                        item: Image(uiImage: renderedImage),
                        preview: SharePreview("BINGO!", image: Image(uiImage: renderedImage))
                    ) {
                        Label("カード画像をシェア", systemImage: "square.and.arrow.up")
                            .font(.headline.weight(.bold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.white)
                            .foregroundStyle(Color.pink)
                            .clipShape(Capsule())
                    }
                }

                Button {
                    viewModel.showBingoShowcase = false
                } label: {
                    Text("カードに戻る")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.22))
                        .clipShape(Capsule())
                }
                .padding(.top, 6)
            }
            .foregroundStyle(.white)
            .padding(24)
        }
        .onAppear {
            savedBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1.0
        }
        .onDisappear {
            UIScreen.main.brightness = savedBrightness
        }
    }

    @MainActor
    private func renderBingoCardShareImage() -> UIImage? {
        let shareCard = VStack(spacing: 12) {
            Text("BINGO! - \(viewModel.playerName)")
                .font(.title2.weight(.black))
                .foregroundStyle(.pink)
            bingoCardGridSection
            Text("ビンゴマスター")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 360)
        .background(Color.white)
        let renderer = ImageRenderer(content: shareCard)
        renderer.scale = 2.0
        return renderer.uiImage
    }

    // MARK: - サブビュー構成

    private var connectionAndLatestNumberHeader: some View {
        let isConnected = !syncManager.connectedPeerNames.isEmpty
        let latestNum = viewModel.latestDrawnNumber
        let latestColumn = latestNum.map { BingoColumn.column(for: $0) }

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isConnected ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(isConnected ? String(localized: "司会者と接続中") : String(localized: "司会者を探しています..."))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isConnected ? Color.primary : Color.secondary)

                    HStack(spacing: 3) {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text("自動保存中")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 4)
                }

                HStack(spacing: 6) {
                    Text("参加者名: \(viewModel.playerName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let roomCode = syncManager.connectedHostRoomCode, !roomCode.isEmpty {
                        Text("ルーム \(roomCode)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.indigo)
                    }
                }

                HStack(spacing: 8) {
                    statusBadge(
                        title: String(localized: "ビンゴ"),
                        count: viewModel.evaluation.bingoLineCount,
                        color: .pink
                    )
                    statusBadge(
                        title: String(localized: "リーチ"),
                        count: viewModel.evaluation.reachLineCount,
                        color: .orange
                    )
                }
                .padding(.top, 2)
            }

            Spacer()

            // 直近に出た番号バッジ
            VStack(spacing: 2) {
                Text("最新の出目")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let num = latestNum, let col = latestColumn {
                    HStack(spacing: 4) {
                        Text(col.rawValue)
                            .font(.subheadline.weight(.heavy))
                        Text("\(num)")
                            .font(.title2.weight(.black))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(col.color)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Text("待機中")
                        .font(.footnote.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .tertiarySystemFill))
                        .foregroundStyle(.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func statusBadge(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption2.weight(.bold))
            Text("\(count)")
                .font(.caption.weight(.black))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(count > 0 ? color.opacity(0.18) : Color(uiColor: .tertiarySystemFill))
        .foregroundStyle(count > 0 ? color : Color.secondary)
        .clipShape(Capsule())
    }

    private var discoveredHostsSelectionCard: some View {
        let allFull = !syncManager.discoveredHosts.isEmpty && syncManager.discoveredHosts.allSatisfy { $0.isFull }
        return VStack(alignment: .leading, spacing: 10) {
            Label(
                allFull ? String(localized: "司会者が満員（最大7人）です") : String(localized: "複数の司会者が見つかりました"),
                systemImage: allFull ? "person.2.slash.fill" : "person.2.wave.2.fill"
            )
            .font(.subheadline.weight(.bold))
            .foregroundStyle(allFull ? .orange : .indigo)

            Text(
                allFull
                    ? String(localized: "アプリ同士の同時接続は最大7人までです。満員の場合は司会者の印刷用カードPDFをご利用ください。")
                    : String(localized: "参加したい会場の司会者を選ぶか、司会者画面の4桁ルームコードを入力してください。")
            )
            .font(.caption2)
            .foregroundStyle(.secondary)

            if !allFull {
                HStack(spacing: 8) {
                    TextField("4桁ルームコード", text: $roomCodeInput)
                        .keyboardType(.numberPad)
                        .focused($isRoomCodeFocused)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline.monospacedDigit())
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("完了") {
                                    isRoomCodeFocused = false
                                }
                            }
                        }
                    Button("接続") {
                        isRoomCodeFocused = false
                        let matched = syncManager.connectByRoomCode(roomCodeInput)
                        roomCodeNotFoundMessage = !matched
                        if matched {
                            roomCodeInput = ""
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(roomCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if roomCodeNotFoundMessage {
                Text("入力されたルームコードの司会者が見つかりませんでした。")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            ForEach(syncManager.discoveredHosts) { host in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.displayName)
                            .font(.caption.weight(.bold))
                        if !host.roomCode.isEmpty {
                            Text("ルームコード: \(host.roomCode)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.indigo)
                        }
                    }
                    Spacer()
                    if host.isFull {
                        Text("満員（最大7人）")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.16))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    } else {
                        Button("この司会者に参加") {
                            isRoomCodeFocused = false
                            roomCodeNotFoundMessage = false
                            syncManager.connectToHost(host)
                        }
                        .font(.caption.weight(.bold))
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var connectionTroubleshootCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("司会者につながらない時は", systemImage: "wifi.exclamationmark")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.orange)

            if let errorMessage = syncManager.discoveryErrorMessage {
                Text(errorMessage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
            }

            Text("・Wi-Fi と Bluetooth を「オン」にしてください（会場の Wi-Fi につなぐ必要はありません。つながらない時は、会場の Wi-Fi から外してお試しください）。\n・「設定 > プライバシーとセキュリティ > ローカルネットワーク > ビンゴマスター」がオンになっているかご確認ください。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineSpacing(2)

            HStack(spacing: 10) {
                Button("設定アプリを開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)

                Button("再探索する") {
                    syncManager.restartDiscoveryIfNeeded()
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var autoPunchToggleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $viewModel.isAutoPunch) {
                HStack(spacing: 6) {
                    Text("⚡ 自動穴あけモード")
                        .font(.subheadline.weight(.bold))
                    Text(viewModel.isAutoPunch ? String(localized: "（自動オープン）") : String(localized: "（手動タップ）"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(viewModel.isAutoPunch ? Color.blue : Color.orange)
                }
            }
            .tint(.blue)

            Text(
                viewModel.isAutoPunch
                    ? String(localized: "司会者が引いた数字のマスを自動的に開けます（途中参加でもそれまでの番号がすべて自動で開きます）。")
                    : String(localized: "出た数字のマスが金色に光ります。自分でタップして穴を開けましょう！（自動に切り替えるとこれまでの番号も一括で開きます）")
            )
            .font(.caption2)
            .foregroundStyle(.secondary)

            Divider()

            Toggle(isOn: $viewModel.isSoundEnabled) {
                Label(
                    viewModel.isSoundEnabled ? String(localized: "効果音オン（マナーモード時は自動消音）") : String(localized: "効果音オフ（バイブのみ）"),
                    systemImage: viewModel.isSoundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            }
            .tint(.green)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var manualTapPromptBanner: some View {
        HStack(spacing: 8) {
            Text("🎯 タップして開ける！")
                .font(.subheadline.weight(.heavy))
            Spacer()
            Text("光っているマスが \(viewModel.highlightedCellCount) 個あります")
                .font(.caption.weight(.bold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 1.0, green: 0.76, blue: 0.03),
                    Color.orange
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .foregroundStyle(Color.black.opacity(0.88))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.yellow.opacity(0.45), radius: 6, y: 2)
    }

    private func celebrationBanner(text: String, isBingo: Bool) -> some View {
        VStack(spacing: 8) {
            HStack {
                Spacer()
                Text(text)
                    .font(.headline.weight(.black))
                    .foregroundStyle(.white)
                    .padding(.vertical, 12)
                Spacer()
            }
            .background(
                isBingo
                    ? LinearGradient(colors: [Color.pink, Color.purple, Color.orange], startPoint: .leading, endPoint: .trailing)
                    : LinearGradient(colors: [Color.orange, Color.red], startPoint: .leading, endPoint: .trailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: (isBingo ? Color.pink : Color.orange).opacity(0.4), radius: 8, y: 4)

            if isBingo {
                ShareLink(
                    item: AppConfig.appStoreURL,
                    subject: Text("ビンゴマスター"),
                    message: Text("🎊 ビンゴ達成！（\(viewModel.evaluation.bingoLineCount)ライン） #ビンゴマスター")
                ) {
                    Label("ビンゴ達成をシェアする", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.pink.opacity(0.14))
                        .foregroundStyle(.pink)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    private var bingoCardGridSection: some View {
        VStack(spacing: 6) {
            // B・I・N・G・O 列ヘッダー
            HStack(spacing: 6) {
                ForEach(BingoColumn.allCases) { column in
                    Text(column.rawValue)
                        .font(.title3.weight(.black))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(column.color)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            // 5×5 マス目
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
            LazyVGrid(columns: gridColumns, spacing: 6) {
                ForEach(viewModel.cardCells) { cell in
                    let colIndex = cell.id % 5
                    let column = BingoColumn.allCases[colIndex]
                    let isBingoLine = viewModel.evaluation.bingoCellIDs.contains(cell.id)
                    let isReachLine = viewModel.evaluation.reachCellIDs.contains(cell.id)

                    BingoCellButtonView(
                        cell: cell,
                        column: column,
                        isBingoLine: isBingoLine,
                        isReachLine: isReachLine,
                        pulseAnimation: pulseAnimation
                    ) {
                        viewModel.tapCell(at: cell.id)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.05), radius: 6, y: 3)
    }

    private var playerFooterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !viewModel.drawnNumbers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("これまでの出目履歴（\(viewModel.drawnNumbers.count)球）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(viewModel.drawnNumbers.reversed().enumerated()), id: \.offset) { index, num in
                                let col = BingoColumn.column(for: num)
                                Text("\(col.rawValue)-\(num)")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(index == 0 ? col.color : col.color.opacity(0.18))
                                    .foregroundStyle(index == 0 ? Color.white : col.color)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Text("端末内に自動保存中：アプリを閉じてもカードや穴あけ状態はそのまま復元されます（司会者がリセットすると新しいカードが配られます）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if !viewModel.pastGameHistory.isEmpty {
                Button {
                    showPastHistorySheet = true
                } label: {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("自動保存された過去のカード履歴（\(viewModel.pastGameHistory.count)件）")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue.opacity(0.12))
                    .foregroundStyle(Color.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    private var playerPastHistorySheetView: some View {
        NavigationStack {
            List {
                ForEach(viewModel.pastGameHistory) { record in
                    let punchedCount = record.cardCells.filter { $0.isPunched }.count
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(record.formattedDate)
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Text("ビンゴ \(record.bingoLineCount) / リーチ \(record.reachLineCount)（開封 \(punchedCount)/25 マス）")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }

                        if !record.drawnNumbers.isEmpty {
                            Text(
                                String(localized: "出目(\(record.drawnNumbers.count)球): ") +
                                record.drawnNumbers
                                    .map { "\(BingoColumn.column(for: $0).rawValue)-\($0)" }
                                    .joined(separator: ", ")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("過去のカード履歴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        showPastHistorySheet = false
                    }
                }
            }
        }
    }
}

// MARK: - 1マスのセル描画コンポーネント
private struct BingoCellButtonView: View {
    let cell: BingoCardCell
    let column: BingoColumn
    let isBingoLine: Bool
    let isReachLine: Bool
    let pulseAnimation: Bool
    let onTap: () -> Void

    private let goldColor = Color(red: 1.0, green: 0.78, blue: 0.0)

    var body: some View {
        Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(cellBackgroundColor)

                // ゴールド太枠（手動モードの未開封ハイライト時）またはビンゴ/リーチ枠
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)

                VStack(spacing: 2) {
                    if cell.isFree {
                        Image(systemName: "star.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("フリー")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(cell.number)")
                            .font(.system(.title2, design: .rounded).weight(.black))
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                            .foregroundStyle(numberTextColor)

                        if cell.shouldHighlight {
                            Text("タップ!")
                                .font(.caption2.weight(.heavy))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(goldColor)
                                .foregroundStyle(Color.black)
                                .clipShape(Capsule())
                        } else if cell.isPunched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                }
                .padding(4)
            }
            .aspectRatio(1.0, contentMode: .fit)
            // 手動タップ対象（shouldHighlight）の場合はパルス拡大縮小アニメーション
            .scaleEffect(cell.shouldHighlight ? (pulseAnimation ? 1.06 : 0.95) : 1.0)
            .shadow(
                color: cell.shouldHighlight ? goldColor.opacity(pulseAnimation ? 0.75 : 0.25) : .clear,
                radius: cell.shouldHighlight ? 8 : 0
            )
        }
        .buttonStyle(.plain)
        // まだ出ていない数字や既に開けたマスはタップ無効化（不正防止ロック）
        .disabled(!cell.shouldHighlight)
        .accessibilityLabel(cellAccessibilityLabel)
        .accessibilityValue(cellAccessibilityValue)
    }

    private var cellAccessibilityLabel: String {
        if cell.isFree {
            return String(localized: "中央 フリーマス")
        }
        return String(localized: "\(column.rawValue)列 \(cell.number)番")
    }

    private var cellAccessibilityValue: String {
        if cell.isPunched {
            if isBingoLine {
                return String(localized: "開封済み・ビンゴライン")
            }
            return String(localized: "開封済み")
        } else if cell.shouldHighlight {
            return String(localized: "タップして開けられます")
        } else {
            return String(localized: "未抽選")
        }
    }

    private var cellBackgroundColor: Color {
        if cell.isPunched {
            if isBingoLine {
                return Color.pink
            }
            return column.color
        } else if cell.shouldHighlight {
            return Color.yellow.opacity(pulseAnimation ? 0.32 : 0.15)
        } else {
            return Color(uiColor: .tertiarySystemGroupedBackground)
        }
    }

    private var numberTextColor: Color {
        if cell.isPunched {
            return .white
        } else if cell.shouldHighlight {
            return .primary
        } else {
            return .primary.opacity(0.85)
        }
    }

    private var borderColor: Color {
        if cell.shouldHighlight {
            return goldColor
        } else if isBingoLine {
            return Color.yellow
        } else if isReachLine && cell.isPunched {
            return Color.orange
        } else {
            return column.color.opacity(0.25)
        }
    }

    private var borderWidth: CGFloat {
        if cell.shouldHighlight {
            return 3.5
        } else if isBingoLine {
            return 3.0
        } else if isReachLine && cell.isPunched {
            return 2.0
        } else {
            return 1.0
        }
    }
}

// MARK: - 紙吹雪エフェクト（標準SwiftUIのみで実装）
struct ConfettiOverlayView: View {
    @State private var animate = false

    private let colors: [Color] = [.pink, .yellow, .blue, .green, .orange, .purple]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(0..<28, id: \.self) { index in
                    let xRatio = CGFloat((index * 37) % 100) / 100.0
                    let delay = Double(index % 7) * 0.12
                    let size = CGFloat(8 + (index % 5) * 3)

                    Circle()
                        .fill(colors[index % colors.count])
                        .frame(width: size, height: size)
                        .position(
                            x: geo.size.width * xRatio,
                            y: animate ? geo.size.height + 40 : -30
                        )
                        .opacity(animate ? 0.0 : 0.9)
                        .animation(
                            .easeIn(duration: 2.2)
                                .delay(delay)
                                .repeatCount(3, autoreverses: false),
                            value: animate
                        )
                }
            }
            .onAppear {
                animate = true
            }
        }
    }
}
