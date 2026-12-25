import SwiftUI
import UIKit
import VLCKitSPM

// MARK: - Fermeture des lecteurs VLC

/// VLC s'arrête en différé, et le libérer avant la fin de son arrêt fait planter l'appli.
/// Chaque lecteur fermé est donc gardé ici jusqu'à ce qu'il soit vraiment arrêté.
@MainActor
enum VLCReaper {
    /// File commune : les ordres envoyés à VLC ne bloquent jamais l'écran
    static let queue = DispatchQueue(label: "falken.vlc")
    private static var closing: [ObjectIdentifier: VLCMediaPlayer] = [:]
    /// Lecteurs qui n'ont jamais confirmé leur arrêt : gardés, les libérer ferait planter l'appli
    private static var stuck: [VLCMediaPlayer] = []

    static var busy: Bool { !closing.isEmpty }

    static func close(_ player: VLCMediaPlayer) {
        let id = ObjectIdentifier(player)
        guard closing[id] == nil else { return }
        closing[id] = player
        queue.async { player.stop() }
        Task { @MainActor in
            var calm = 0
            for i in 1...60 {
                try? await Task.sleep(for: .milliseconds(250))
                if player.state == .stopped && !player.isPlaying {
                    calm += 1
                    if calm >= 3 { break }
                } else {
                    calm = 0
                    // Un lancement a pu arriver juste après l'arrêt : on redemande
                    if i % 8 == 0 { queue.async { player.stop() } }
                }
            }
            if calm < 3 {
                stuck.append(player)
                Journal.log("VLC : arrêt non confirmé")
            }
            closing[id] = nil
        }
    }
}

// MARK: - Pilotage du lecteur VLC (MKV, AVI, TS…)

struct MediaTrack: Identifiable, Hashable {
    let id: Int32
    let name: String
}

@MainActor
final class VLCController: ObservableObject {
    let player = VLCMediaPlayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var buffering = true
    @Published private(set) var failed = false
    @Published private(set) var ended = false
    @Published private(set) var position: Double = 0
    @Published private(set) var timeText = "0:00"
    @Published private(set) var lengthText = ""
    @Published private(set) var hasLength = false
    @Published private(set) var audioTracks: [MediaTrack] = []
    @Published private(set) var subtitles: [MediaTrack] = []
    @Published private(set) var currentAudio: Int32 = -1
    @Published private(set) var currentSubtitle: Int32 = -1

    private var poll: Task<Void, Never>?
    private let resumeKey: String?
    private let item: PlayItem?
    private var pendingStart: Double?
    private var ticks = 0
    private var wantsMuted = false
    /// Pause demandée par l'utilisateur (sinon on relance tout seul)
    private var userPaused = false
    private var reconnects = 0
    private var everPlayed = false
    private var startedAt = Date()
    private var startRetried = false
    private var launched = false
    private var closed = false
    private var restarting = false
    private var lastReconnect = Date.distantPast
    private var playingSince: Date?
    /// Image figée : dernier avancement constaté de la lecture
    private var lastTime: Int32 = 0
    private var lastMove = Date()
    private var moves = 0
    private var stallRestarts: [Date] = []

    init(url: URL, resumeKey: String? = nil, startAt: Double? = nil, muted: Bool = false, item: PlayItem? = nil) {
        self.resumeKey = resumeKey
        self.item = item
        self.pendingStart = startAt
        let media = VLCMedia(url: url)
        // Réserve plus petite pour le direct : la chaîne démarre plus vite
        let isLive = resumeKey == nil && !(item?.autoNext ?? false)
        media.addOption(isLive ? ":network-caching=1200" : ":network-caching=2000")
        media.addOption(":live-caching=1200")
        media.addOption(":http-user-agent=\(Net.userAgent)")
        media.addOption(":http-reconnect")
        player.media = media
        wantsMuted = muted
    }

    func setMuted(_ muted: Bool) {
        wantsMuted = muted
        player.audio?.volume = muted ? 0 : 100
    }

    func saveProgress() {
        guard let key = resumeKey else { return }
        let length = Double(player.media?.length.intValue ?? 0) / 1000
        let time = Double(player.time.intValue) / 1000
        if let item {
            WatchProgress.save(item: item, position: time, duration: length)
        } else {
            WatchProgress.save(key: key, position: time, duration: length)
        }
    }

    func attach(_ view: UIView) {
        player.drawable = view
    }

    func start() {
        startedAt = Date()
        // Zapping : on laisse l'ancienne chaîne se fermer, et seule celle où l'on s'arrête est ouverte
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            // La chaîne précédente doit être vraiment arrêtée (3 s au plus)
            var waits = 0
            while VLCReaper.busy, waits < 30 {
                waits += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, !self.closed else { return }
            let player = self.player
            Journal.log("VLC ouvre \(self.item?.title ?? "une vidéo")")
            VLCReaper.queue.async { player.play() }
            self.startedAt = Date()
            self.launched = true
        }
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func shutdown() {
        guard !closed else { return }
        saveProgress()
        poll?.cancel()
        poll = nil
        closed = true
        Journal.log("VLC ferme \(item?.title ?? "une vidéo")")
        VLCReaper.close(player)
    }

    func togglePlay() {
        if player.isPlaying {
            userPaused = true
            player.pause()
        } else {
            userPaused = false
            lastMove = Date()
            player.play()
        }
        refresh()
    }

    func seek(to value: Double) {
        player.position = Float(min(max(value, 0), 1))
    }

    func jump(seconds: Int32) {
        if seconds > 0 { player.jumpForward(seconds) } else { player.jumpBackward(-seconds) }
    }

    func selectAudio(_ id: Int32) {
        player.currentAudioTrackIndex = id
        currentAudio = id
    }

    func selectSubtitle(_ id: Int32) {
        player.currentVideoSubTitleIndex = id
        currentSubtitle = id
    }

    /// Ferme et rouvre le flux sans bloquer l'écran
    private func restart() {
        guard !restarting, !closed else { return }
        restarting = true
        moves = 0
        playingSince = nil
        let player = self.player
        Journal.log("VLC relance le flux")
        VLCReaper.queue.async { player.stop() }
        Task { [weak self] in
            // L'arrêt est différé : relancer trop tôt ne ferait rien, ou ouvrirait deux connexions
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if player.state == .stopped { break }
            }
            guard let self, !self.closed else { return }
            VLCReaper.queue.async { player.play() }
            try? await Task.sleep(for: .seconds(1))
            self.lastMove = Date()
            self.restarting = false
        }
    }

    /// Direct dont l'image est figée alors que VLC se croit en lecture : on relance le flux.
    /// Relances espacées et limitées, pour ne pas saturer les connexions de l'abonnement.
    private func checkStall() {
        let now = Date()
        let time = player.time.intValue
        if time != lastTime {
            lastTime = time
            lastMove = now
            moves += 1
            return
        }
        guard moves >= 4 || !stallRestarts.isEmpty, !userPaused, now.timeIntervalSince(lastMove) > 10 else { return }
        stallRestarts.removeAll { now.timeIntervalSince($0) > 600 }
        guard stallRestarts.count < 3, now.timeIntervalSince(stallRestarts.last ?? .distantPast) > 45 else { return }
        stallRestarts.append(now)
        Journal.log("Image figée")
        restart()
    }

    /// Ne prévient l'écran que si la valeur change : sinon tout était redessiné deux fois par seconde
    private func put<T: Equatable>(_ path: ReferenceWritableKeyPath<VLCController, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func refresh() {
        guard launched, !closed else { return }
        if restarting {
            put(\.buffering, true)
            return
        }
        put(\.isPlaying, player.isPlaying)

        // Reprise : on se place au bon endroit dès que la lecture a démarré
        if let start = pendingStart, player.isPlaying {
            player.time = VLCTime(int: Int32(start * 1000))
            pendingStart = nil
        }
        ticks += 1
        if ticks % 10 == 0 { saveProgress() }
        if ticks % 120 == 0 { Journal.log("Lecture en cours") }
        // Le son n'est réglable qu'une fois la lecture lancée : on réapplique le choix
        if wantsMuted, let audio = player.audio, audio.volume != 0 { audio.volume = 0 }

        let isLive = (player.media?.length.intValue ?? 0) <= 0
        if player.isPlaying {
            everPlayed = true
            if playingSince == nil { playingSince = Date() }
            // Essais remis à zéro seulement après une minute sans coupure
            if let since = playingSince, Date().timeIntervalSince(since) > 60 { reconnects = 0 }
        } else {
            playingSince = nil
        }
        if isLive && everPlayed { checkStall() }
        if restarting { return }
        let dropped = player.state == .error || player.state == .ended || (player.state == .stopped && everPlayed)

        if isLive && dropped && !userPaused && reconnects < (everPlayed ? 5 : 1) {
            // Direct coupé : on se reconnecte tout seul (5 essais)
            // De plus en plus espacés : 3 s, 8 s, 13 s…
            if Date().timeIntervalSince(lastReconnect) > 3 + Double(reconnects) * 5 {
                reconnects += 1
                lastReconnect = Date()
                restart()
            }
            put(\.buffering, true)
            return
        }

        // Toutes les reconnexions ont échoué : message clair, ou autre format de la chaîne
        if isLive && dropped && !userPaused && everPlayed {
            put(\.failed, true)
            put(\.buffering, false)
            return
        }

        // Démarrage qui n'aboutit pas : un nouvel essai à 12 s, puis un message clair à 25 s
        // (au lieu d'un rond qui tourne sans fin)
        if !everPlayed && !userPaused {
            let waited = Date().timeIntervalSince(startedAt)
            // Direct : on abandonne plus vite pour essayer l'autre format de la chaîne
            let (retryAt, giveUpAt): (TimeInterval, TimeInterval) = isLive ? (7, 14) : (12, 25)
            if waited > giveUpAt {
                if !failed { Journal.log("Ne démarre pas") }
                put(\.failed, true)
                put(\.buffering, false)
                return
            }
            if waited > retryAt && !startRetried {
                startRetried = true
                restart()
            }
        }

        switch player.state {
        case .paused where isLive && !userPaused:
            player.play()
        case .error:
            put(\.failed, true)
            put(\.buffering, false)
        case .ended:
            put(\.ended, true)
            put(\.buffering, false)
        case .opening, .buffering:
            put(\.buffering, !player.isPlaying)
        default:
            put(\.buffering, false)
        }

        let length = player.media?.length.intValue ?? 0
        put(\.hasLength, length > 0)
        if hasLength {
            put(\.position, Double(player.position))
            put(\.lengthText, Self.format(length))
            put(\.timeText, Self.format(player.time.intValue))
        }

        // Langues et sous-titres : toutes les 2 secondes suffisent
        guard ticks % 4 == 1 else { return }
        put(\.audioTracks, Self.tracks(names: player.audioTrackNames, ids: player.audioTrackIndexes))
        put(\.subtitles, Self.tracks(names: player.videoSubTitlesNames, ids: player.videoSubTitlesIndexes))
        put(\.currentAudio, player.currentAudioTrackIndex)
        put(\.currentSubtitle, player.currentVideoSubTitleIndex)
    }

    private static func tracks(names: [Any]?, ids: [Any]?) -> [MediaTrack] {
        let n = (names as? [String]) ?? []
        let i = ((ids as? [NSNumber]) ?? []).map(\.int32Value)
        return zip(i, n).map { MediaTrack(id: $0, name: $1) }
    }

    private static func format(_ milliseconds: Int32) -> String {
        let total = max(Int(milliseconds) / 1000, 0)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Surface vidéo sur laquelle VLC dessine l'image
struct VLCVideoSurface: UIViewRepresentable {
    let controller: VLCController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        // Les touchers passent à l'interface au lieu d'être captés par la vidéo
        view.isUserInteractionEnabled = false
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Écran de lecture VLC (MKV, AVI, TS…), avec les commandes communes

struct VLCPlayerView: View {
    let item: PlayItem
    var onEnded: (() -> Void)? = nil
    /// Échec de lecture (le lecteur peut alors essayer l'autre format de la chaîne)
    var onFailure: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: VLCController

    init(item: PlayItem, onEnded: (() -> Void)? = nil, onFailure: (() -> Void)? = nil) {
        self.item = item
        self.onEnded = onEnded
        self.onFailure = onFailure
        _controller = StateObject(wrappedValue: VLCController(url: item.url, resumeKey: item.resumeKey, startAt: item.startAt, item: item))
    }

    var body: some View {
        ControlledPlayer(
            title: item.title,
            controller: controller,
            surface: VLCVideoSurface(controller: controller).ignoresSafeArea(),
            showFailure: true,
            onClose: { dismiss() }
        )
        .onAppear { controller.start() }
        .onDisappear { controller.shutdown() }
        .onChange(of: controller.failed) {
            if controller.failed { onFailure?() }
        }
        .onChange(of: controller.ended) {
            guard controller.ended else { return }
            if let onEnded { onEnded() } else { dismiss() }
        }
    }
}
