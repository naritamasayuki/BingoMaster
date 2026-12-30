import StoreKit
import SwiftUI

/// 司会者向けアップグレード（ビンゴマスター プロ／72時間イベントパス）およびイベント演出設定シート
struct HostUpgradeSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var upgradeStore = HostUpgradeStore.shared
    @ObservedObject private var rewardedAd = EventPerkRewardedAd.shared

    /// 抽選前かつ非投影時のみ、リワード広告による12時間無料体験ボタンを表示する
    let canOfferRewardedTrial: Bool

    @State private var previewTheme: BigScreenTheme = HostUpgradeStore.shared.selectedTheme

    var body: some View {
        NavigationStack {
            List {
                // 当日の大画面・ビンゴ演出プレビュー（無料ユーザーでもテーマを切り替えて体験可能）
                previewSection

                // 現在のステータス表示
                statusSection

                // イベント演出カスタマイズ（イベント名・大画面テーマ・景品リスト・PDFフッター）
                eventCustomizationSection

                // 未課金ユーザー向けの購入プラン
                if !upgradeStore.hasPro {
                    purchasePlansSection
                }

                // 準備中（0球・非投影）＆未課金時のみ：リワード広告による12時間体験
                if canOfferRewardedTrial,
                   !upgradeStore.isAdFree,
                   !AdMobManager.isProjectingOrMirroring(),
                   rewardedAd.isUnitConfigured {
                    rewardedTrialSection
                }

                // 購入の復元・ご注意事項（App Review 3.1.1 / 3.1.2 準拠）
                restoreAndNotesSection
            }
            .navigationTitle("プロ機能・イベント設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
            .task {
                await upgradeStore.load()
                if canOfferRewardedTrial && !upgradeStore.isAdFree {
                    rewardedAd.loadIfNeeded()
                }
            }
        }
    }

    // MARK: - セクション構成

    private var previewSection: some View {
        Section {
            ZStack {
                LinearGradient(
                    colors: previewTheme.backgroundColors,
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack(spacing: 8) {
                    Text(
                        upgradeStore.customEventName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? String(localized: "○○株式会社 2027 新年会")
                            : upgradeStore.customEventName
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)

                    Text("BINGO!")
                        .font(.system(size: 38, weight: .black, design: .rounded))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.yellow, .orange, .pink],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    Text(String(localized: "1位 たろうさん"))
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(.white)

                    Label(String(localized: "和牛カタログギフト"), systemImage: "gift.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.15))
                        .clipShape(Capsule())
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12))

            Picker("テーマ", selection: $previewTheme) {
                ForEach(BigScreenTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("当日のスクリーンはこう見えます")
        }
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: upgradeStore.hasActiveEventPerks ? "crown.fill" : "sparkles")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(upgradeStore.hasActiveEventPerks ? .yellow : .blue)
                    .frame(width: 44, height: 44)
                    .background((upgradeStore.hasActiveEventPerks ? Color.orange : Color.blue).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    if upgradeStore.hasPro {
                        Text("ビンゴマスター プロ 有効")
                            .font(.headline.weight(.bold))
                        Text("この端末の広告非表示・全イベント演出機能が永続でご利用いただけます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !upgradeStore.hasPro, upgradeStore.isAdFree, let expiry = upgradeStore.eventPassExpiresAt {
                        Text("イベントパス（72時間）有効中")
                            .font(.headline.weight(.bold))
                        Text("有効期限: \(expiry.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let tempExpiry = upgradeStore.temporaryEventPerkUntil, tempExpiry > Date() {
                        Text("イベント演出 体験中（12時間）")
                            .font(.headline.weight(.bold))
                        Text("有効期限: \(tempExpiry.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("無料プランでご利用中")
                            .font(.headline.weight(.bold))
                        Text("抽選・音声読み上げ・P2P同期・大画面表示・PDF 50枚まではすべて無料です。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)

            if let message = upgradeStore.statusMessage {
                Text(message)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
            }
        }
    }

    private var eventCustomizationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("イベント名（大画面ヘッダー＆印刷PDFに印字）")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                TextField("例: ○○株式会社 2026 忘年会", text: $upgradeStore.customEventName)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!upgradeStore.hasActiveEventPerks)
            }
            .padding(.vertical, 2)

            Picker("大画面プロジェクター配色テーマ", selection: $upgradeStore.selectedTheme) {
                ForEach(BigScreenTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .disabled(!upgradeStore.hasActiveEventPerks)

            VStack(alignment: .leading, spacing: 6) {
                Text("先着ビンゴ景品リスト（1行につき1位から順に割当）")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $upgradeStore.prizeListText)
                    .frame(minHeight: 72)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(uiColor: .separator), lineWidth: 1)
                    )
                    .disabled(!upgradeStore.hasActiveEventPerks)
                Text("例: 1行目に「和牛カタログギフト」、2行目に「ワイヤレスイヤホン」と入力すると、ビンゴ先着順位の横に表示されます。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Toggle("印刷PDFフッターのアプリ案内を非表示にする", isOn: $upgradeStore.hidePDFFooterBranding)
                .disabled(!upgradeStore.hasActiveEventPerks)
        } header: {
            Text("司会者イベント演出設定")
        } footer: {
            if !upgradeStore.hasActiveEventPerks {
                Text("上記カスタマイズと印刷PDF 100枚作成は、プロ購入・72時間イベントパス・または動画広告での12時間体験で解放されます。")
                    .font(.caption2)
            }
        }
    }

    private var purchasePlansSection: some View {
        Section {
            if upgradeStore.isLoadingProducts && upgradeStore.products.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("プラン情報を読み込み中...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                // 1. 買い切りプロ
                planCardRow(
                    badge: String(localized: "おすすめ・買い切り"),
                    badgeColor: .orange,
                    title: String(localized: "ビンゴマスター プロ"),
                    subtitle: String(localized: "この端末の広告を永続非表示＋イベント名・テーマ・景品リスト・100枚PDF作成をすべて解放"),
                    priceText: upgradeStore.proProduct?.displayPrice ?? String(localized: "準備中"),
                    isEnabled: upgradeStore.proProduct != nil && !upgradeStore.isPurchasing
                ) {
                    if let product = upgradeStore.proProduct {
                        Task { await upgradeStore.purchase(product) }
                    }
                }

                // 2. 72時間イベントパス（非更新サブスクリプション）
                planCardRow(
                    badge: String(localized: "72時間・自動更新なし"),
                    badgeColor: .indigo,
                    title: (upgradeStore.isAdFree && !upgradeStore.hasPro)
                        ? String(localized: "イベントパスを72時間延長")
                        : String(localized: "イベントパス（72時間）"),
                    subtitle: String(localized: "今回のイベントだけ使いたい幹事向け。購入から72時間、プロと同じ全機能が使えます（自動更新されません）。"),
                    priceText: upgradeStore.eventPassProduct?.displayPrice ?? String(localized: "準備中"),
                    isEnabled: upgradeStore.eventPassProduct != nil && !upgradeStore.isPurchasing
                ) {
                    if let product = upgradeStore.eventPassProduct {
                        Task { await upgradeStore.purchase(product) }
                    }
                }
            }
        } header: {
            Text("司会者向けアップグレード")
        }
    }

    private var rewardedTrialSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("動画広告を見て12時間だけ無料体験", systemImage: "play.rectangle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.teal)

                Text("短い動画広告を1本視聴すると、12時間だけ「イベント名印字・大画面テーマ・景品リスト・100枚PDF作成」をご利用いただけます（オンラインの準備時にご利用ください）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    rewardedAd.showIfReady(isProjecting: AdMobManager.isProjectingOrMirroring())
                } label: {
                    HStack {
                        if rewardedAd.isLoading {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(rewardedAd.isReady ? String(localized: "動画広告を見て12時間解放する") : String(localized: "動画広告を準備中..."))
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(rewardedAd.isReady ? Color.teal : Color.gray)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!rewardedAd.isReady)

                if let msg = rewardedAd.feedbackMessage {
                    Text(msg)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.teal)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("まずは1回試してみる")
        }
    }

    private var restoreAndNotesSection: some View {
        Section {
            Button {
                Task { await upgradeStore.restorePurchases() }
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise.circle.fill")
                    Text("以前の購入を復元する")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .disabled(upgradeStore.isPurchasing)

            Text("・購入は Apple Account に請求されます。「ビンゴマスター プロ」は1回限りの買い切り、「イベントパス（72時間）」は購入から72時間有効な非更新型パスで、自動更新はされません。\n・広告非表示はこの端末（購入者ご本人の端末）のみ対象です。参加者の端末には引き続き広告が表示されます。\n・既存の無料機能（抽選・音声読み上げ・P2P同期・大画面表示・PDF 50枚作成）は購入しなくても引き続き無料でご利用いただけます。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        } header: {
            Text("購入の復元・ご注意")
        }
    }

    private func planCardRow(
        badge: String,
        badgeColor: Color,
        title: String,
        subtitle: String,
        priceText: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(badge)
                    .font(.caption2.weight(.black))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.16))
                    .foregroundStyle(badgeColor)
                    .clipShape(Capsule())
                Spacer()
                Text(priceText)
                    .font(.headline.weight(.black))
                    .foregroundStyle(.primary)
            }

            Text(title)
                .font(.subheadline.weight(.bold))

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(2)

            Button(action: action) {
                Text(isEnabled ? String(localized: "このプランを購入する（\(priceText)）") : String(localized: "ストア反映準備中"))
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(isEnabled ? badgeColor : Color.gray.opacity(0.4))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
        }
        .padding(.vertical, 4)
    }
}
