import AVFoundation
import Foundation

/// 多言語音声読み上げ機能の抽象プロトコル。
/// テスト実行時に AVSpeechSynthesizer を起動せず読み上げ呼び出し履歴を検証できるようにするため定義している。
struct AnnounceContext: Equatable, Sendable {
    let reachCount: Int
    let bingoCount: Int
}

@MainActor
protocol BingoSpeechProviding: AnyObject {
    var isSpeaking: Bool { get }
    func formattedPhrase(for number: Int) -> String
    @discardableResult func speakDrawnNumber(_ number: Int, totalDrawnCount: Int) -> String?
    @discardableResult func speakDrawnNumber(_ number: Int, totalDrawnCount: Int, context: AnnounceContext?) -> String?
    func speakPlayerStatus(playerName: String, status: PlayerToHostPayload.PlayerStatus)
    func speakHistory(_ drawnNumbers: [Int])
    func stopSpeaking()
    func speakCelebration(name: String, rank: Int?, prize: String?)
}

extension BingoSpeechProviding {
    @discardableResult
    func speakDrawnNumber(_ number: Int, totalDrawnCount: Int, context: AnnounceContext?) -> String? {
        speakDrawnNumber(number, totalDrawnCount: totalDrawnCount)
    }

    func speakCelebration(name: String, rank: Int?, prize: String?) {
        speakPlayerStatus(playerName: name, status: .bingo)
    }
}

@MainActor
final class BingoSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, BingoSpeechProviding {
    static let shared = BingoSpeaker()

    @Published private(set) var isSpeaking: Bool = false

    private let synthesizer = AVSpeechSynthesizer()

    /// 司会者が1人で進行する際も会場が盛り上がるよう、中盤以降にランダムで挿入する合いの手フレーズ
    private var interjectionPhrases: [String] {
        [
            String(localized: "リーチの人、いますか〜？"),
            String(localized: "ビンゴの人、おりますか〜？"),
            String(localized: "そろそろ穴が空いてきましたか〜？"),
            String(localized: "お手元のカード、よく確認してくださいね〜！"),
            String(localized: "まだまだチャンスはありますよ〜！")
        ]
    }

    /// アプリの表示言語（Bundle.main.preferredLocalizations）に応じた AVSpeechSynthesisVoice の言語コードを返す
    nonisolated static func preferredVoiceLanguageCode(
        for preferredLanguages: [String] = Bundle.main.preferredLocalizations + Locale.preferredLanguages
    ) -> String {
        guard let firstLanguage = preferredLanguages.first?.lowercased() else {
            return "ja-JP"
        }
        if firstLanguage.hasPrefix("ja") {
            return "ja-JP"
        }
        if firstLanguage.hasPrefix("zh-hans") || firstLanguage.hasPrefix("zh-cn") || firstLanguage.hasPrefix("zh-sg") {
            return "zh-CN"
        }
        if firstLanguage.hasPrefix("zh-hant") || firstLanguage.hasPrefix("zh-tw") || firstLanguage.hasPrefix("zh-hk") || firstLanguage.hasPrefix("zh-mo") {
            return "zh-TW"
        }
        if firstLanguage.hasPrefix("zh") {
            return "zh-CN"
        }
        return "en-US"
    }

    override private init() {
        super.init()
        synthesizer.delegate = self
        configureAudioSession()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            BingoLogger.logError(
                BingoLogger.speech,
                context: "音声合成用AVAudioSessionの設定に失敗しました",
                error: error
            )
        }
    }

    func formattedPhrase(for number: Int) -> String {
        let column = BingoColumn.column(for: number)
        return String(localized: "\(column.rawValue)の、\(number)番")
    }

    private var lastInterjectionAt: Int = 0

    /// 会場状況（リーチ・ビンゴ人数）に応じた合いの手を、最低8球以上の間隔を空けて返す
    func interjection(for context: AnnounceContext?, drawn: Int) -> String? {
        // 新しいゲームまたはリハーサル切替時に間隔カウントをリセットする
        if drawn < lastInterjectionAt {
            lastInterjectionAt = 0
        }
        guard drawn >= 5, drawn - lastInterjectionAt >= 8 else { return nil }
        guard let ctx = context else { return nil }
        let line: String?
        switch (ctx.reachCount, ctx.bingoCount) {
        case (let r, 0) where r >= 3:
            line = String(localized: "リーチが\(r)人！そろそろ最初のビンゴが出そうです！")
        case (_, let b) where b > 0:
            line = String(localized: "\(b + 1)人目のビンゴは誰でしょう？")
        case (0, 0) where drawn >= 12:
            line = String(localized: "まだリーチの人はいません。ここからです！")
        default:
            line = nil
        }
        if line != nil {
            lastInterjectionAt = drawn
        }
        return line
    }

    @discardableResult
    func speakDrawnNumber(_ number: Int, totalDrawnCount: Int) -> String? {
        speakDrawnNumber(number, totalDrawnCount: totalDrawnCount, context: nil)
    }

    @discardableResult
    func speakDrawnNumber(_ number: Int, totalDrawnCount: Int, context: AnnounceContext?) -> String? {
        guard (1...75).contains(number) else {
            BingoLogger.logWarning(BingoLogger.speech, context: "範囲外の抽選番号(\(number))の読み上げ要求を無視しました")
            return nil
        }
        stopSpeaking()

        let phrase = formattedPhrase(for: number)

        // 決定チャイム音と重なって聞き取りづらくなるのを防ぐため preUtteranceDelay を設け、聞き逃し防止のため2回繰り返す
        let firstUtterance = makeUtterance(text: "\(phrase)！", rate: 0.50, postDelay: 0.35)
        firstUtterance.preUtteranceDelay = 0.35
        let secondUtterance = makeUtterance(text: "\(phrase)！", rate: 0.48, postDelay: 0.40)

        synthesizer.speak(firstUtterance)
        synthesizer.speak(secondUtterance)

        if let interjection = interjection(for: context, drawn: totalDrawnCount) {
            let assistUtterance = makeUtterance(text: interjection, rate: 0.50, pitch: 1.08, postDelay: 0.2)
            synthesizer.speak(assistUtterance)
            return interjection
        }

        return nil
    }

    /// 重複回避用の連番・ID接尾辞（例: "太郎(2)", "iPhone(3F2A)"）を音声読み上げ時のみ取り除く
    nonisolated static func sanitizedSpokenName(from displayName: String) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"\s*\([0-9A-Za-z]{1,6}\)$"#, options: .regularExpression) else {
            return trimmed
        }
        let stripped = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    func speakPlayerStatus(playerName: String, status: PlayerToHostPayload.PlayerStatus) {
        let spokenName = Self.sanitizedSpokenName(from: playerName)
        let announcement: String
        switch status {
        case .reach:
            announcement = String(localized: "おっと、\(spokenName)さんがリーチになりました〜！")
        case .bingo:
            announcement = String(localized: "おめでとうございます！\(spokenName)さん、ビンゴ達成です！")
        case .normal:
            return
        }

        let utterance = makeUtterance(text: announcement, rate: 0.50, pitch: 1.12, postDelay: 0.25)
        synthesizer.speak(utterance)
    }

    /// ビンゴ達成時の大画面お祝いアナウンス（順位・名前・景品）を読み上げる
    func speakCelebration(name: String, rank: Int?, prize: String?) {
        let spokenName = Self.sanitizedSpokenName(from: name)
        var parts: [String] = []
        if let rank {
            parts.append(String(localized: "\(rank)位、"))
        }
        parts.append(String(localized: "\(spokenName)さん、ビンゴです！"))
        if let prize, !prize.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(String(localized: "景品は、\(prize)！"))
        }
        let utterance = makeUtterance(text: parts.joined(), rate: 0.49, pitch: 1.14, postDelay: 0.25)
        synthesizer.speak(utterance)
    }

    /// 途中参加者や聞き逃した参加者が手元のカードを探しやすいよう、通常より低い rate (0.32) と十分な間隔 (1.3秒) で読み上げる
    func speakHistory(_ drawnNumbers: [Int]) {
        guard !drawnNumbers.isEmpty else { return }
        stopSpeaking()

        let introText = String(localized: "これまでの出目履歴を、ゆっくり読み上げます。全部で、\(drawnNumbers.count)個です。")
        let introUtterance = makeUtterance(text: introText, rate: 0.35, postDelay: 1.0)
        synthesizer.speak(introUtterance)

        for number in drawnNumbers {
            let column = BingoColumn.column(for: number)
            let text = String(localized: "\(column.rawValue)の、、\(number)番。")
            let itemUtterance = makeUtterance(text: text, rate: 0.32, postDelay: 1.3)
            synthesizer.speak(itemUtterance)
        }

        let outroUtterance = makeUtterance(text: String(localized: "以上、\(drawnNumbers.count)個でした。"), rate: 0.35, postDelay: 0.2)
        synthesizer.speak(outroUtterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    private func makeUtterance(
        text: String,
        rate: Float,
        pitch: Float = 1.0,
        postDelay: TimeInterval = 0.2
    ) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Self.preferredVoiceLanguageCode())
        utterance.rate = rate
        utterance.pitchMultiplier = pitch
        utterance.postUtteranceDelay = postDelay
        return utterance
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = true
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let stillSpeaking = synthesizer.isSpeaking
        Task { @MainActor in
            if !stillSpeaking {
                self.isSpeaking = false
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}
