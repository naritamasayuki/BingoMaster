import AudioToolbox
import AVFoundation
import UIKit

/// 効果音・触覚フィードバック（Haptics）再生の抽象プロトコル。
/// ユニットテスト実行時に実機スピーカーやバイブレーションを鳴らさずに検証できるよう分離している。
@MainActor
protocol BingoAudioPlaying: AnyObject {
    var isSoundEnabled: Bool { get set }
    func configureForRole(_ isHost: Bool)
    func playSpinTick()
    func playNumberDecided()
    func playPunchCell()
    func playReachEffect()
    func playBingoEffect()
    func playDrumRoll(duration: Double)
    func stopDrumRoll()
}

extension BingoAudioPlaying {
    func playDrumRoll(duration: Double) {}
    func stopDrumRoll() {}
}

@MainActor
final class BingoSoundPlayer: BingoAudioPlaying {
    static let shared = BingoSoundPlayer()

    var isSoundEnabled: Bool = true
    private var isHostAudioMode: Bool = true
    private var interruptionObserver: NSObjectProtocol?

    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let notificationGenerator = UINotificationFeedbackGenerator()

    /// 0.04秒間隔の高速ルーレット回転中でも前の音が途切れないよう、複数のプレイヤーを循環プールして再生する
    private var tickPlayers: [AVAudioPlayer] = []
    private var currentTickPlayerIndex: Int = 0

    private var decidedPlayer: AVAudioPlayer?
    private var punchPlayer: AVAudioPlayer?
    private var reachPlayer: AVAudioPlayer?
    private var bingoPlayer: AVAudioPlayer?
    private var drumRollPlayers: [Int: AVAudioPlayer] = [:]

    private init() {
        lightImpact.prepare()
        mediumImpact.prepare()
        heavyImpact.prepare()
        notificationGenerator.prepare()

        configureAudioSession(isHost: true)
        observeAudioInterruptions()
        prepareSynthesizedSounds()
    }

    /// 司会者はマナーモードでも会場全体に鳴る .playback、参加者は周囲への配慮で消音スイッチに従う .ambient を使用する
    func configureForRole(_ isHost: Bool) {
        isHostAudioMode = isHost
        configureAudioSession(isHost: isHost)
        if isHost {
            preloadDrumRolls(durations: SpinDurationMode.allCases.filter { $0 != .short }.map(\.totalDuration))
        }
    }

    /// 長めのドラムロール WAV をバックグラウンドで事前生成し、初回抽選ボタン押下時の引っかかりを防ぐ
    private func preloadDrumRolls(durations: [Double]) {
        for rawDuration in durations {
            let safeDuration = max(0.3, min(10.0, rawDuration))
            let key = Int((safeDuration * 10.0).rounded())
            guard drumRollPlayers[key] == nil else { continue }
            Task.detached(priority: .utility) {
                let wav = BingoSoundPlayer.makeDrumRollWAV(duration: safeDuration)
                await MainActor.run { [weak self] in
                    guard let self, self.drumRollPlayers[key] == nil else { return }
                    self.drumRollPlayers[key] = self.makeConfiguredPlayer(from: wav, volume: 0.9, label: "ドラムロール音(\(key))")
                }
            }
        }
    }

    private func configureAudioSession(isHost: Bool) {
        do {
            let session = AVAudioSession.sharedInstance()
            let category: AVAudioSession.Category = isHost ? .playback : .ambient
            try session.setCategory(category, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            BingoLogger.logError(
                BingoLogger.audio,
                context: "AVAudioSessionの初期化に失敗しました（システムサウンドへフォールバックします）",
                error: error
            )
        }
    }

    /// 電話着信やアラーム等の割り込み終了後にオーディオセッションを自動復帰させる
    private func observeAudioInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue),
                  type == .ended else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.configureAudioSession(isHost: self.isHostAudioMode)
            }
        }
    }

    /// 外部音源ファイルのアセット管理コストやライセンス問題を避けるため、標準フレームワークのみでPCM波形を合成する
    private func prepareSynthesizedSounds() {
        let tickWavData = Self.makeRouletteTickWAV()
        for index in 0..<8 {
            do {
                let player = try AVAudioPlayer(data: tickWavData)
                player.volume = 0.85
                player.prepareToPlay()
                tickPlayers.append(player)
            } catch {
                BingoLogger.logError(
                    BingoLogger.audio,
                    context: "ルーレット回転音プレイヤー(\(index))の生成に失敗しました",
                    error: error
                )
            }
        }

        let decidedWavData = Self.makeChordArpeggioWAV(
            notes: [
                (freq: 523.25, start: 0.00, duration: 0.12), // C5
                (freq: 659.25, start: 0.06, duration: 0.12), // E5
                (freq: 783.99, start: 0.12, duration: 0.15), // G5
                (freq: 1046.50, start: 0.18, duration: 0.45) // C6
            ],
            totalDuration: 0.65
        )
        decidedPlayer = makeConfiguredPlayer(from: decidedWavData, volume: 1.0, label: "番号確定チャイム")

        let punchWavData = Self.makeChordArpeggioWAV(
            notes: [
                (freq: 440.0, start: 0.00, duration: 0.06),
                (freq: 880.0, start: 0.04, duration: 0.14)
            ],
            totalDuration: 0.20
        )
        punchPlayer = makeConfiguredPlayer(from: punchWavData, volume: 0.9, label: "マス穴あけスタンプ音")

        let reachWavData = Self.makeChordArpeggioWAV(
            notes: [
                (freq: 587.33, start: 0.00, duration: 0.10), // D5
                (freq: 659.25, start: 0.09, duration: 0.10), // E5
                (freq: 783.99, start: 0.18, duration: 0.10), // G5
                (freq: 1174.66, start: 0.27, duration: 0.38) // D6
            ],
            totalDuration: 0.68
        )
        reachPlayer = makeConfiguredPlayer(from: reachWavData, volume: 1.0, label: "リーチ効果音")

        let bingoWavData = Self.makeChordArpeggioWAV(
            notes: [
                (freq: 523.25, start: 0.00, duration: 0.12), // C5
                (freq: 523.25, start: 0.13, duration: 0.12), // C5
                (freq: 523.25, start: 0.26, duration: 0.12), // C5
                (freq: 659.25, start: 0.40, duration: 0.22), // E5
                (freq: 783.99, start: 0.62, duration: 0.22), // G5
                (freq: 1046.50, start: 0.85, duration: 0.60) // C6
            ],
            totalDuration: 1.50
        )
        bingoPlayer = makeConfiguredPlayer(from: bingoWavData, volume: 1.0, label: "ビンゴファンファーレ音")

        let defaultDurationKey = 22
        let drumRollWavData = Self.makeDrumRollWAV(duration: 2.2)
        drumRollPlayers[defaultDurationKey] = makeConfiguredPlayer(from: drumRollWavData, volume: 0.9, label: "ドラムロール音")
    }

    private func makeConfiguredPlayer(from data: Data, volume: Float, label: String) -> AVAudioPlayer? {
        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = volume
            player.prepareToPlay()
            return player
        } catch {
            BingoLogger.logError(
                BingoLogger.audio,
                context: "\(label)のAVAudioPlayer初期化に失敗しました",
                error: error
            )
            return nil
        }
    }

    func playSpinTick() {
        if isSoundEnabled {
            if !tickPlayers.isEmpty {
                let player = tickPlayers[currentTickPlayerIndex]
                currentTickPlayerIndex = (currentTickPlayerIndex + 1) % tickPlayers.count
                player.currentTime = 0
                player.play()
            } else {
                AudioServicesPlaySystemSound(1104)
            }
        }
        lightImpact.impactOccurred()
        lightImpact.prepare()
    }

    func playNumberDecided() {
        if isSoundEnabled {
            if let player = decidedPlayer {
                player.currentTime = 0
                player.play()
            } else {
                AudioServicesPlaySystemSound(1025)
            }
        }
        mediumImpact.impactOccurred()
        mediumImpact.prepare()
    }

    func playPunchCell() {
        if isSoundEnabled {
            if let player = punchPlayer {
                player.currentTime = 0
                player.play()
            } else {
                AudioServicesPlaySystemSound(1105)
            }
        }
        heavyImpact.impactOccurred()
        heavyImpact.prepare()
    }

    func playReachEffect() {
        if isSoundEnabled {
            if let player = reachPlayer {
                player.currentTime = 0
                player.play()
            } else {
                AudioServicesPlaySystemSound(1009)
            }
        }
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }

    func playBingoEffect() {
        stopDrumRoll()
        if isSoundEnabled {
            if let player = bingoPlayer {
                player.currentTime = 0
                player.play()
            } else {
                AudioServicesPlaySystemSound(1026)
            }
        }
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    func playDrumRoll(duration: Double = 2.2) {
        guard isSoundEnabled else { return }
        stopDrumRoll()
        let safeDuration = max(0.3, min(10.0, duration))
        let key = Int((safeDuration * 10.0).rounded())
        if drumRollPlayers[key] == nil {
            let wav = Self.makeDrumRollWAV(duration: safeDuration)
            drumRollPlayers[key] = makeConfiguredPlayer(from: wav, volume: 0.9, label: "ドラムロール音(\(key))")
        }
        drumRollPlayers[key]?.currentTime = 0
        drumRollPlayers[key]?.play()
    }

    func stopDrumRoll() {
        drumRollPlayers.values.forEach { $0.stop() }
    }

    // MARK: - PCM WAV Generator (強制アンラップを排除した安全なバイト列生成)

    /// ホワイトノイズの打撃間隔を縮めながら音量を上げ、最後にクラッシュシンバルを重ねるドラムロール音源
    nonisolated static func makeDrumRollWAV(duration: Double = 2.2) -> Data {
        let sampleRate = 44100
        let safeDuration = max(0.3, min(10.0, duration))
        let totalSamples = Int(Double(sampleRate) * (safeDuration + 0.5))
        var samples = [Int16](repeating: 0, count: totalSamples)
        var t = 0.0
        var hitInterval = 0.09
        var rng = BingoLogic.SeededGenerator(seed: 0xB160_D204)

        while t < safeDuration {
            let start = Int(t * Double(sampleRate))
            let gain = 0.25 + 0.60 * (t / safeDuration)
            let hitLength = min(2200, totalSamples - start)
            if hitLength > 0 {
                for i in 0..<hitLength {
                    let noise = (Double(rng.next() & 0xFFFF) / 32767.5) - 1.0
                    let env = exp(-Double(i) / 400.0)
                    let value = noise * env * gain * 11000.0
                    samples[start + i] = Int16(clamping: Int(Double(samples[start + i]) + value))
                }
            }
            t += hitInterval
            hitInterval = max(0.025, hitInterval * 0.93)
        }

        let crashStart = min(totalSamples, Int(safeDuration * Double(sampleRate)))
        for i in crashStart..<totalSamples {
            let offset = Double(i - crashStart)
            let noise = (Double(rng.next() & 0xFFFF) / 32767.5) - 1.0
            let env = exp(-offset / 8500.0)
            let value = noise * env * 18000.0
            samples[i] = Int16(clamping: Int(Double(samples[i]) + value))
        }

        return encodePCM16ToWAV(samples: samples, sampleRate: sampleRate)
    }

    static func makeRouletteTickWAV() -> Data {
        let sampleRate = 44100
        let duration = 0.045
        let numSamples = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: numSamples)

        for i in 0..<numSamples {
            let t = Double(i) / Double(sampleRate)
            let envelope = exp(-t * 65.0)
            let wave = 0.7 * sin(2.0 * .pi * 880.0 * t) + 0.3 * sin(2.0 * .pi * 1760.0 * t)
            let value = max(-1.0, min(1.0, wave * envelope * 0.65))
            samples[i] = Int16(value * Double(Int16.max))
        }

        return encodePCM16ToWAV(samples: samples, sampleRate: sampleRate)
    }

    static func makeChordArpeggioWAV(
        notes: [(freq: Double, start: Double, duration: Double)],
        totalDuration: Double
    ) -> Data {
        let sampleRate = 44100
        let numSamples = max(1, Int(Double(sampleRate) * max(0.01, totalDuration)))
        var samples = [Int16](repeating: 0, count: numSamples)

        for i in 0..<numSamples {
            let t = Double(i) / Double(sampleRate)
            var mixed = 0.0

            for note in notes where note.duration > 0 {
                if t >= note.start && t <= (note.start + note.duration) {
                    let localT = t - note.start
                    let attack = min(1.0, localT / 0.008)
                    let decay = exp(-localT * (4.5 / note.duration))
                    let env = attack * decay
                    let fundamental = sin(2.0 * .pi * note.freq * localT)
                    let harmonic = 0.35 * sin(2.0 * .pi * (note.freq * 2.0) * localT)
                    mixed += (fundamental + harmonic) * env * 0.40
                }
            }

            let clamped = max(-1.0, min(1.0, mixed))
            samples[i] = Int16(clamped * Double(Int16.max))
        }

        return encodePCM16ToWAV(samples: samples, sampleRate: sampleRate)
    }

    nonisolated private static func encodePCM16ToWAV(samples: [Int16], sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate * Int(numChannels) * Int(bitsPerSample / 8))
        let blockAlign = UInt16(numChannels * (bitsPerSample / 8))
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        data.append(withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        let subchunk1Size: UInt32 = 16
        let audioFormat: UInt16 = 1
        let sampleRate32 = UInt32(sampleRate)
        data.append(withUnsafeBytes(of: subchunk1Size.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: audioFormat.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: numChannels.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: sampleRate32.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: byteRate.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: blockAlign.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: bitsPerSample.littleEndian) { Data($0) })

        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        data.append(withUnsafeBytes(of: dataSize.littleEndian) { Data($0) })
        samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            data.append(
                UnsafeBufferPointer(
                    start: UnsafeRawPointer(baseAddress).assumingMemoryBound(to: UInt8.self),
                    count: Int(dataSize)
                )
            )
        }

        return data
    }
}
