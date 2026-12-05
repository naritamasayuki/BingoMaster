import Foundation
import MultipeerConnectivity
import UIKit

/// 近距離P2P通信（MultipeerConnectivity）の抽象プロトコル。
/// 実機の無線通信を介さずに HostViewModel / PlayerViewModel 間のメッセージ同期・不正防止ロジックを
/// ユニットテストで検証できるようにするため分離している。
@MainActor
protocol BingoSyncManaging: AnyObject {
    var connectedPeerNames: [String] { get }
    var isActive: Bool { get }

    var onPeerConnectedToHost: ((MCPeerID) -> Void)? { get set }
    var onPeerConnectedToPlayer: ((MCPeerID) -> Void)? { get set }
    var onReceivePlayerPayload: ((PlayerToHostPayload) -> Void)? { get set }
    var onReceiveHostPayload: ((HostToPlayerPayload) -> Void)? { get set }

    func startHosting()
    func startBrowsing()
    func stop()
    func sendHostPayload(_ payload: HostToPlayerPayload, to targetPeers: [MCPeerID]?)
    func sendPlayerPayload(_ payload: PlayerToHostPayload)
}

extension BingoSyncManaging {
    func sendHostPayload(_ payload: HostToPlayerPayload) {
        sendHostPayload(payload, to: nil)
    }
}

/// 参加者が近距離P2Pで発見した司会者（ホスト）の情報
struct DiscoveredHost: Identifiable, Equatable {
    let peerID: MCPeerID
    let displayName: String
    let roomCode: String

    var id: String { "\(peerID.displayName)-\(roomCode)" }
}

@MainActor
final class MultipeerSyncManager: NSObject, ObservableObject, BingoSyncManaging {
    static let serviceType = "bingomaster-p2p"

    /// 不正に肥大化したペイロードによるメモリ圧迫を防ぐための受信サイズ上限（64KB）
    private static let maxPayloadByteCount = 65_536

    enum Role {
        case none
        case host
        case player
    }

    @Published private(set) var currentRole: Role = .none
    @Published private(set) var connectedPeerNames: [String] = []
    @Published private(set) var isActive: Bool = false
    /// 同時接続上限（自分を含め kMCSessionMaximumNumberOfPeers 台）で断った招待の件数（司会者画面の「満員」表示用）
    @Published private(set) var rejectedInvitationCount: Int = 0
    /// 司会者モード時に発行する4桁ルームコード（複数司会者による混線防止用）
    @Published private(set) var roomCode: String = ""
    /// 参加者モード時に周囲で発見した司会者一覧
    @Published private(set) var discoveredHosts: [DiscoveredHost] = []
    /// 参加者が接続中または接続試行中の司会者のルームコード
    @Published private(set) var connectedHostRoomCode: String?
    /// ローカルネットワーク権限拒否やWi-Fi/Bluetooth無効等による開始エラー
    @Published private(set) var discoveryErrorMessage: String?
    /// 参加者が一定時間（15秒）司会者を見つけられなかった場合のトラブルシュート案内表示フラグ
    @Published private(set) var isSearchTimedOut: Bool = false

    /// 司会者が受け入れられる参加者の最大数（自分の1台を除く = 7人）
    static let maxPlayerPeers = kMCSessionMaximumNumberOfPeers - 1

    var onPeerConnectedToHost: ((MCPeerID) -> Void)?
    var onPeerConnectedToPlayer: ((MCPeerID) -> Void)?
    var onReceivePlayerPayload: ((PlayerToHostPayload) -> Void)?
    var onReceiveHostPayload: ((HostToPlayerPayload) -> Void)?

    private let myPeerID: MCPeerID
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    /// 承認済みで接続確立待ちの参加者（connectedPeers に含まれないため上限判定で別に数える）
    private var pendingInvitePeers: Set<MCPeerID> = []
    /// 参加者側で接続試行中の司会者（1台限定接続を保証するため保持）
    private var pendingHostPeer: MCPeerID?
    private var autoConnectTask: Task<Void, Never>?
    private var searchTimeoutTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?

    override init() {
        let deviceName = UIDevice.current.name
        let sanitizedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.myPeerID = MCPeerID(displayName: sanitizedName.isEmpty ? "iPhone" : sanitizedName)
        super.init()
    }

    // MARK: - Session Control

    func startHosting() {
        stop()
        currentRole = .host
        discoveryErrorMessage = nil

        let generatedCode = String(format: "%04d", Int.random(in: 1000...9999))
        roomCode = generatedCode

        // 会場内の盗聴・改ざんを防ぐため暗号化を必須にする（参加者側と必ず揃えること）
        let newSession = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .required)
        newSession.delegate = self
        self.session = newSession

        let newAdvertiser = MCNearbyServiceAdvertiser(
            peer: myPeerID,
            discoveryInfo: ["roomCode": generatedCode],
            serviceType: Self.serviceType
        )
        newAdvertiser.delegate = self
        newAdvertiser.startAdvertisingPeer()
        self.advertiser = newAdvertiser
        self.isActive = true
        BingoLogger.logInfo(BingoLogger.sync, message: "司会者（Host）としてP2Pアドバタイズを開始しました (roomCode: \(generatedCode))")
    }

    func startBrowsing() {
        stop()
        currentRole = .player
        discoveryErrorMessage = nil
        isSearchTimedOut = false

        // 会場内の盗聴・改ざんを防ぐため暗号化を必須にする（司会者側と必ず揃えること）
        let newSession = MCSession(peer: myPeerID, securityIdentity: nil, encryptionPreference: .required)
        newSession.delegate = self
        self.session = newSession

        let newBrowser = MCNearbyServiceBrowser(
            peer: myPeerID,
            serviceType: Self.serviceType
        )
        newBrowser.delegate = self
        newBrowser.startBrowsingForPeers()
        self.browser = newBrowser
        self.isActive = true
        startSearchTimeoutTimer()
        BingoLogger.logInfo(BingoLogger.sync, message: "参加者（Player）としてP2Pブラウジングを開始しました")
    }

    /// 参加者が指定した1台の司会者へ明示的に接続する（複数司会者による混線を防止）
    func connectToHost(_ host: DiscoveredHost) {
        guard currentRole == .player, let session = session, let browser = browser else { return }
        autoConnectTask?.cancel()
        autoConnectTask = nil

        if !session.connectedPeers.isEmpty {
            session.disconnect()
        }
        pendingHostPeer = host.peerID
        connectedHostRoomCode = host.roomCode.isEmpty ? nil : host.roomCode
        isSearchTimedOut = false
        let context = host.roomCode.isEmpty ? nil : host.roomCode.data(using: .utf8)
        browser.invitePeer(host.peerID, to: session, withContext: context, timeout: 10)
        BingoLogger.logInfo(BingoLogger.sync, message: "司会者へ接続招待を送信しました: \(host.displayName) (roomCode: \(host.roomCode))")
    }

    /// 4桁ルームコードに一致する周囲の司会者へ接続する（見つからない場合は false）
    @discardableResult
    func connectByRoomCode(_ code: String) -> Bool {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              let matched = discoveredHosts.first(where: { $0.roomCode == normalized }) else {
            return false
        }
        connectToHost(matched)
        return true
    }

    /// バックグラウンド復帰時や「再探索」ボタン押下時に広告・探索を再開する
    func restartDiscoveryIfNeeded() {
        guard isActive else { return }
        discoveryErrorMessage = nil
        switch currentRole {
        case .host:
            advertiser?.stopAdvertisingPeer()
            advertiser?.startAdvertisingPeer()
        case .player:
            if connectedPeerNames.isEmpty {
                isSearchTimedOut = false
                pendingHostPeer = nil
                browser?.stopBrowsingForPeers()
                browser?.startBrowsingForPeers()
                startSearchTimeoutTimer()
            }
        case .none:
            break
        }
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil

        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        browser = nil

        session?.disconnect()
        session?.delegate = nil
        session = nil

        connectedPeerNames = []
        currentRole = .none
        isActive = false
        rejectedInvitationCount = 0
        roomCode = ""
        discoveredHosts = []
        connectedHostRoomCode = nil
        discoveryErrorMessage = nil
        isSearchTimedOut = false
        pendingInvitePeers.removeAll()
        pendingHostPeer = nil
        autoConnectTask?.cancel()
        autoConnectTask = nil
        searchTimeoutTask?.cancel()
        searchTimeoutTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
    }

    /// 15秒以内に司会者と接続できない場合、ローカルネットワーク権限等のトラブルシュート案内を表示する
    private func startSearchTimeoutTimer() {
        searchTimeoutTask?.cancel()
        searchTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.currentRole == .player, self.connectedPeerNames.isEmpty {
                self.isSearchTimedOut = true
            }
        }
    }

    /// 周囲に司会者が1台だけ見つかった場合は1.5秒待って2台目が現れなければ自動接続し、2台以上なら手動選択させる
    private func scheduleAutoConnectIfSingleHost() {
        autoConnectTask?.cancel()
        guard currentRole == .player,
              let session = session,
              session.connectedPeers.isEmpty,
              pendingHostPeer == nil,
              discoveredHosts.count == 1 else {
            return
        }
        let targetHost = discoveredHosts[0]
        autoConnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.autoConnectTask = nil
            guard self.currentRole == .player,
                  let currentSession = self.session,
                  currentSession.connectedPeers.isEmpty,
                  self.pendingHostPeer == nil,
                  self.discoveredHosts.count == 1,
                  self.discoveredHosts.first?.peerID == targetHost.peerID else {
                return
            }
            self.connectToHost(targetHost)
        }
    }

    /// 司会者を見失った参加者の再探索を、1,2,4,8,16,30秒と間隔を空けて行う（拒否・タイムアウト時の招待ループ防止）
    private func scheduleRebrowse() {
        guard currentRole == .player, reconnectTask == nil else { return }
        let delaySeconds = min(30, 1 << min(reconnectAttempt, 5))
        reconnectAttempt += 1
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            guard self.currentRole == .player, self.session?.connectedPeers.isEmpty ?? false else { return }
            self.browser?.stopBrowsingForPeers()
            self.browser?.startBrowsingForPeers()
            BingoLogger.logInfo(BingoLogger.sync, message: "司会者との接続が途切れたため再探索を開始しました")
        }
    }

    // MARK: - Send Payloads

    func sendHostPayload(_ payload: HostToPlayerPayload, to targetPeers: [MCPeerID]? = nil) {
        guard let session = session else { return }
        let peers = targetPeers ?? session.connectedPeers
        guard !peers.isEmpty else { return }

        do {
            let data = try JSONEncoder().encode(payload)
            try session.send(data, toPeers: peers, with: .reliable)
        } catch {
            BingoLogger.logError(
                BingoLogger.sync,
                context: "司会者ペイロードのP2P送信に失敗しました (対象Peer数: \(peers.count), action: \(payload.action.rawValue))",
                error: error
            )
        }
    }

    func sendPlayerPayload(_ payload: PlayerToHostPayload) {
        guard let session = session, !session.connectedPeers.isEmpty else { return }

        do {
            let data = try JSONEncoder().encode(payload)
            try session.send(data, toPeers: session.connectedPeers, with: .reliable)
        } catch {
            BingoLogger.logError(
                BingoLogger.sync,
                context: "参加者ペイロードのP2P送信に失敗しました (playerName: \(payload.playerName))",
                error: error
            )
        }
    }

    private func updateConnectedPeers() {
        guard let session = session else {
            connectedPeerNames = []
            return
        }
        connectedPeerNames = session.connectedPeers.map { $0.displayName }
    }
}

// MARK: - MCSessionDelegate
extension MultipeerSyncManager: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            if state != .connecting {
                self.pendingInvitePeers.remove(peerID)
            }
            self.updateConnectedPeers()
            switch state {
            case .connected:
                self.reconnectAttempt = 0
                if self.pendingHostPeer == peerID {
                    self.pendingHostPeer = nil
                }
                self.isSearchTimedOut = false
                self.discoveryErrorMessage = nil
                BingoLogger.logInfo(BingoLogger.sync, message: "Peerと接続完了しました: \(peerID.displayName)")
                if self.currentRole == .host {
                    // 途中参加・一時切断からの復帰時に出目の取りこぼしを防ぐため、接続確立と同時に全出目を即時配信する
                    self.onPeerConnectedToHost?(peerID)
                } else if self.currentRole == .player {
                    self.onPeerConnectedToPlayer?(peerID)
                }
            case .notConnected:
                if self.pendingHostPeer == peerID {
                    self.pendingHostPeer = nil
                }
                BingoLogger.logWarning(BingoLogger.sync, context: "Peerとの接続が切断されました: \(peerID.displayName)")
                // 司会者側で空きができたら「満員」表示を解除する
                if self.currentRole == .host,
                   let currentSession = self.session,
                   currentSession.connectedPeers.count < Self.maxPlayerPeers {
                    self.rejectedInvitationCount = 0
                }
                // 古いセッションからの遅延通知は無視し、現在のセッションで司会者を失った参加者だけバックオフ付きで再探索する
                if self.currentRole == .player,
                   session === self.session,
                   session.connectedPeers.isEmpty {
                    self.connectedHostRoomCode = nil
                    self.scheduleRebrowse()
                }
            case .connecting:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count <= Self.maxPayloadByteCount else {
            BingoLogger.logWarning(
                BingoLogger.sync,
                context: "上限サイズ(\(Self.maxPayloadByteCount)B)を超える受信データを破棄しました (サイズ: \(data.count)B, from: \(peerID.displayName))"
            )
            return
        }
        Task { @MainActor in
            do {
                if self.currentRole == .player {
                    let hostPayload = try JSONDecoder().decode(HostToPlayerPayload.self, from: data)
                    self.onReceiveHostPayload?(hostPayload)
                } else if self.currentRole == .host {
                    let playerPayload = try JSONDecoder().decode(PlayerToHostPayload.self, from: data)
                    self.onReceivePlayerPayload?(playerPayload)
                }
            } catch {
                BingoLogger.logError(
                    BingoLogger.sync,
                    context: "P2P受信データのデコードに失敗しました (role: \(self.currentRole), from: \(peerID.displayName))",
                    error: error
                )
            }
        }
    }

    nonisolated func session(
        _ session: MCSession,
        didReceive stream: InputStream,
        withName streamName: String,
        fromPeer peerID: MCPeerID
    ) {}

    nonisolated func session(
        _ session: MCSession,
        didStartReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        with progress: Progress
    ) {}

    nonisolated func session(
        _ session: MCSession,
        didFinishReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        at localURL: URL?,
        withError error: Error?
    ) {
        if let error = error {
            BingoLogger.logError(
                BingoLogger.sync,
                context: "リソース受信中にエラーが発生しました (resource: \(resourceName))",
                error: error
            )
        }
    }
}

// MARK: - MCNearbyServiceAdvertiserDelegate
extension MultipeerSyncManager: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        Task { @MainActor in
            // 停止直後などでセッションがない場合は、nil セッションで承認しないよう必ず拒否する
            guard self.currentRole == .host, let session = self.session else {
                invitationHandler(false, nil)
                return
            }
            // ルームコードが付与されている招待は、自分のルームコードと一致する場合のみ受け入れる（旧バージョン互換のため nil は許容）
            if let context = context,
               let requestedCode = String(data: context, encoding: .utf8),
               !requestedCode.isEmpty,
               requestedCode != self.roomCode {
                BingoLogger.logWarning(
                    BingoLogger.sync,
                    context: "ルームコード不一致のため招待を拒否しました (要求: \(requestedCode), 自室: \(self.roomCode), peer: \(peerID.displayName))"
                )
                invitationHandler(false, nil)
                return
            }
            // 接続確立待ちの参加者も含めて上限（参加者最大 7 人）を判定する
            guard session.connectedPeers.count + self.pendingInvitePeers.count < Self.maxPlayerPeers else {
                self.rejectedInvitationCount += 1
                BingoLogger.logWarning(
                    BingoLogger.sync,
                    context: "同時接続上限(\(Self.maxPlayerPeers)人)に達したため招待を拒否しました: \(peerID.displayName)"
                )
                invitationHandler(false, nil)
                return
            }
            self.pendingInvitePeers.insert(peerID)
            invitationHandler(true, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        BingoLogger.logError(
            BingoLogger.sync,
            context: "P2Pアドバタイズ開始に失敗しました（ローカルネットワーク権限やWi-Fi/Bluetooth状態を確認してください）",
            error: error
        )
        Task { @MainActor in
            self.discoveryErrorMessage = String(localized: "近距離通信の開始に失敗しました。Wi-Fi・Bluetooth、および「設定 > プライバシーとセキュリティ > ローカルネットワーク」の許可をご確認ください。")
        }
    }
}

// MARK: - MCNearbyServiceBrowserDelegate
extension MultipeerSyncManager: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        Task { @MainActor in
            guard self.currentRole == .player, self.session != nil else { return }
            let hostCode = info?["roomCode"] ?? ""
            let discovered = DiscoveredHost(peerID: peerID, displayName: peerID.displayName, roomCode: hostCode)
            if let existingIndex = self.discoveredHosts.firstIndex(where: { $0.peerID == peerID }) {
                self.discoveredHosts[existingIndex] = discovered
            } else {
                self.discoveredHosts.append(discovered)
            }

            // すでに1台の司会者と接続中・接続試行中の場合は他の司会者へ自動招待しない（混線防止）
            if self.discoveredHosts.count >= 2 {
                self.autoConnectTask?.cancel()
                self.autoConnectTask = nil
            } else {
                self.scheduleAutoConnectIfSingleHost()
            }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        BingoLogger.logWarning(BingoLogger.sync, context: "近隣Peerを見失いました: \(peerID.displayName)")
        Task { @MainActor in
            self.discoveredHosts.removeAll { $0.peerID == peerID }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        BingoLogger.logError(
            BingoLogger.sync,
            context: "P2Pブラウジング開始に失敗しました（ローカルネットワーク権限やWi-Fi/Bluetooth状態を確認してください）",
            error: error
        )
        Task { @MainActor in
            self.discoveryErrorMessage = String(localized: "司会者の検索を開始できませんでした。Wi-Fi・Bluetooth、および「設定 > プライバシーとセキュリティ > ローカルネットワーク」の許可をご確認ください。")
        }
    }
}
