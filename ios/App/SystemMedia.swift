import AVFAudio
import MediaPlayer
import UIKit

// Recent events from the playback worker and main actor. No render callback
// writes here. The report stays in memory until the user copies it.
final class PlaybackDiagnostics {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var events: [String] = []

    func record(_ event: String) {
        lock.withLock {
            if events.count == 128 { events.removeFirst() }
            let elapsed = start.duration(to: .now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            events.append(String(format: "+%.3fs ", seconds) + event)
        }
    }

    var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let header = "Cirrus Retro \(version) (\(build)), \(ProcessInfo.processInfo.operatingSystemVersionString)"
        return lock.withLock { ([header] + events).joined(separator: "\n") }
    }
}

// Commands and AVAudioSession events run on the same worker as app actions and
// natural track completion. Media publication precedes the asynchronous UI update.
final class SystemMedia {
    enum Command {
        case play, pause, toggle, next, previous

        func enabled(in snapshot: PlayerSnapshot) -> Bool {
            guard snapshot.recording != nil, snapshot.playback.transport != .stopped else { return false }
            switch self {
            case .play: return snapshot.playback.transport == .paused
            case .pause: return snapshot.playback.transport == .playing || snapshot.resumePending
            case .toggle: return true
            case .next: return snapshot.canAdvance
            case .previous: return snapshot.canGoBack
            }
        }

        func run(on player: LibraryPlayer) -> MPRemoteCommandHandlerStatus {
            guard enabled(in: player.snapshot) else { return .noActionableNowPlayingItem }
            let success = player.perform { player in
                switch self {
                case .play: try player.play()
                case .pause: player.playback.pause()
                case .toggle:
                    if player.playback.state.transport == .playing {
                        player.playback.pause()
                    } else {
                        try player.play()
                    }
                case .next: try player.advance()
                case .previous: try player.previous()
                }
            }
            return success ? .success : .commandFailed
        }
    }

    private var targets: [(MPRemoteCommand, Any)] = []
    private var positionTarget: (id: UUID, token: Any)?
    private var observers: [NSObjectProtocol] = []

    private func installCommands(on player: LibraryPlayer) {
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, Command)] = [
            (center.playCommand, .play), (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .toggle), (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous)
        ]
        for (remote, command) in commands {
            // Advertise transport support before the nonmixable audio session
            // activates. The handler checks the actual selection on its worker.
            remote.isEnabled = command != .next && command != .previous
            let token = remote.addTarget { [weak player] _ in
                guard let player else { return .commandFailed }
                return player.playback.queue.sync { command.run(on: player) }
            }
            targets.append((remote, token))
        }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    // Bind the callback to the item that advertised scrubbing. A previously
    // dispatched event can still execute after its target has been removed.
    private func registerPosition(for id: UUID, on player: LibraryPlayer) {
        if positionTarget?.id == id { return }
        let command = MPRemoteCommandCenter.shared().changePlaybackPositionCommand
        if let positionTarget { command.removeTarget(positionTarget.token) }
        let token = command.addTarget { [weak player] event in
            guard let player, let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            return player.playback.queue.sync {
                Self.changePosition(event.positionTime, playbackID: id, on: player)
            }
        }
        positionTarget = (id, token)
        command.isEnabled = true
    }

    static func changePosition(_ time: TimeInterval, playbackID: UUID,
                               on player: LibraryPlayer) -> MPRemoteCommandHandlerStatus {
        let state = player.playback.state
        guard state.transport != .stopped, state.playbackID == playbackID else { return .noActionableNowPlayingItem }
        guard time.isFinite else { return .commandFailed }
        return player.perform { try $0.playback.seek(to: time) } ? .success : .commandFailed
    }

    private func endPresentation() {
        guard !targets.isEmpty else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        for (remote, token) in targets {
            remote.removeTarget(token)
            remote.isEnabled = false
        }
        targets.removeAll()
        if let positionTarget {
            let command = MPRemoteCommandCenter.shared().changePlaybackPositionCommand
            command.removeTarget(positionTarget.token)
            command.isEnabled = false
            self.positionTarget = nil
        }
    }

    let diagnostics = PlaybackDiagnostics()
    @MainActor private(set) var presentation: MediaPresentation?
    private let makeNativePresentation: (@MainActor (LibraryPlayer, PlaybackDiagnostics) -> any MediaPresentation)?

    init(makeNativePresentation: (@MainActor (LibraryPlayer, PlaybackDiagnostics) -> any MediaPresentation)? = nil) {
        self.makeNativePresentation = makeNativePresentation
    }

    @MainActor
    func playbackReport() -> String {
        presentation?.recordState("report copied")
        return diagnostics.report
    }

    @MainActor
    func connect(to player: LibraryPlayer) {
        player.playback.reportAudio = { [diagnostics] in diagnostics.record($0) }
        observeAudio(for: player)
        if #available(iOS 27.0, *) {
            let native = makeNativePresentation?(player, diagnostics)
                ?? NativeNowPlaying(player: player, diagnostics: diagnostics)
            presentation = native
            player.presentMedia = { snapshot in
                let date = Date()
                DispatchQueue.main.async { native.update(snapshot, at: date) }
            }
            player.presentProgress = { state, _ in
                let date = Date()
                DispatchQueue.main.async { native.progress(state, at: date) }
            }
            for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                         UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        native.recordState(name.rawValue)
                        if name == UIApplication.didBecomeActiveNotification { native.requestPrimary(playbackStarted: false) }
                    }
                })
            }
        } else {
            connectLegacyCommands(to: player)
        }
    }

    func connectLegacyCommands(to player: LibraryPlayer) {
        installCommands(on: player)
        player.playback.beforeActivation = { [weak self, weak player] in
            if let player { self?.installCommands(on: player) }
        }
        player.playback.beforeDeactivation = { [weak self] in self?.endPresentation() }
        player.presentMedia = { [weak self, weak player] snapshot in
            if snapshot.playback.transport != .stopped, let player {
                self?.registerPosition(for: snapshot.playback.playbackID, on: player)
            }
            self?.update(snapshot)
        }
        player.presentProgress = { state, recording in
            MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.info(for: state, recording: recording)
        }
    }

    private func observeAudio(for player: LibraryPlayer) {
        let notifications = NotificationCenter.default
        let audioSession = AVAudioSession.sharedInstance()
        observers.append(notifications.addObserver(forName: AVAudioSession.interruptionNotification,
                                                   object: audioSession, queue: nil) { [weak player] note in
            guard let player, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            player.playback.queue.async {
                player.perform {
                    switch type {
                    case .began: $0.playback.interruptionBegan()
                    case .ended:
                        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
                        try $0.playback.interruptionEnded(shouldResume: resume)
                    @unknown default: break
                    }
                }
            }
        })
        observers.append(notifications.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                   object: audioSession, queue: nil) { [weak player] note in
            guard let player, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            player.playback.queue.async {
                player.perform { try $0.playback.routeChanged(reason) }
            }
        })
        observers.append(notifications.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                   object: nil, queue: nil) { [weak player] note in
            guard let player, let engine = note.object as? AVAudioEngine else { return }
            player.playback.queue.async {
                guard player.playback.owns(engine) else { return }
                player.perform { try $0.playback.recoverConfiguration() }
            }
        })
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        if !targets.isEmpty { endPresentation() }
    }

    static func info(for snapshot: PlayerSnapshot) -> [String: Any]? {
        info(for: snapshot.playback, recording: snapshot.recording)
    }

    private static func info(for state: PlaybackState, recording: Recording?) -> [String: Any]? {
        guard let recording, state.transport != .stopped else { return nil }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: recording.mediaTitle(track: state.track),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: state.transport == .playing && !state.seeking ? 1.0 : 0.0
        ]
        if recording.collectionID == nil {
            if recording.metadata.trackLabel(state.track) != nil { info[MPMediaItemPropertyAlbumTitle] = recording.title }
            info[MPMediaItemPropertyAlbumTrackNumber] = state.track + 1
            info[MPMediaItemPropertyAlbumTrackCount] = state.count
        } else if let album = recording.packageAlbum {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if !state.artist.isEmpty { info[MPMediaItemPropertyArtist] = state.artist }
        info[MPMediaItemPropertyPlaybackDuration] = state.duration
        return info
    }

    func update(_ snapshot: PlayerSnapshot) {
        let center = MPRemoteCommandCenter.shared()
        center.changePlaybackPositionCommand.isEnabled = snapshot.playback.transport != .stopped
        center.nextTrackCommand.isEnabled = Command.next.enabled(in: snapshot)
        center.previousTrackCommand.isEnabled = Command.previous.enabled(in: snapshot)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.info(for: snapshot)
    }
}
