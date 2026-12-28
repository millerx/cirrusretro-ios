import MediaPlayer
import NowPlaying
import Observation
import OSLog
import UIKit

@MainActor
protocol MediaPresentation: AnyObject {
    var isSystemPrimary: Bool { get }
    func update(_ snapshot: PlayerSnapshot, at date: Date)
    func progress(_ state: PlaybackState, at date: Date)
    func recordState(_ event: String)
    func requestPrimary(playbackStarted: Bool)
}

@available(iOS 27.0, *)
@MainActor
protocol NowPlayingSession: AnyObject {
    var canBecomeApplicationPrimary: Bool { get }
    var isApplicationPrimary: Bool { get }
    var isSystemPrimary: Bool { get }
    func requestToBecomeApplicationPrimary() async throws
    func requestToBecomeSystemPrimary() async throws
}

@available(iOS 27.0, *)
extension MediaSession: NowPlayingSession {}

// Cancellation cannot recall a primary request already submitted to iOS. Finish
// that call before promoting the latest live session, even if Stop and replay
// have already published their respective metadata.
@MainActor
final class MediaPrimaryRequests {
    typealias Request = @MainActor (_ playbackStarted: Bool) async -> Void
    private var current: Task<Void, Never>?
    private var pending: (playbackStarted: Bool, request: Request)?

    func cancel() {
        pending = nil
        current?.cancel()
    }

    func submit(playbackStarted: Bool = false, _ request: @escaping Request) {
        if current != nil {
            pending = (playbackStarted || pending?.playbackStarted == true, request)
            return
        }
        current = Task { [weak self] in
            if !Task.isCancelled { await request(playbackStarted) }
            guard let self else { return }
            self.current = nil
            if let next = self.pending {
                self.pending = nil
                self.submit(playbackStarted: next.playbackStarted, next.request)
            }
        }
    }
}

@available(iOS 27.0, *)
@MainActor
final class NativeNowPlaying: MediaPresentation {
    @Observable
    @MainActor
    final class Model: MediaSessionRepresentable {
        let id = UUID().uuidString
        var content: (any MediaContentRepresentable)?
        var playbackSnapshot: MediaPlaybackSnapshot?
        var commands: [MediaCommand] = []
    }

    private weak var player: LibraryPlayer?
    private var model: Model?
    private var session: (any NowPlayingSession)?
    private let makeSession: @MainActor (Model) -> any NowPlayingSession
    private let primaryRequests = MediaPrimaryRequests()
    private let diagnostics: PlaybackDiagnostics
    private var lastPrimaryStatus: Bool?
    private var loggedAudioProgress = false
    private var itemGeneration: UUID?
    private var itemID: UUID?
    private var transport = PlaybackState.Transport.stopped
    var isSystemPrimary: Bool { session?.isSystemPrimary == true }

    init(player: LibraryPlayer, diagnostics: PlaybackDiagnostics,
         makeSession: @escaping @MainActor (Model) -> any NowPlayingSession = { MediaSession($0) }) {
        self.player = player
        self.diagnostics = diagnostics
        self.makeSession = makeSession
    }

    func recordState(_ event: String) {
        let identity = model.map { String($0.id.prefix(8)) } ?? "none"
        let item = itemID.map { String($0.uuidString.prefix(8)) } ?? "none"
        let ownership = session.map { "eligible=\($0.canBecomeApplicationPrimary) appPrimary=\($0.isApplicationPrimary) systemPrimary=\($0.isSystemPrimary)" } ?? ""
        diagnostics.record("\(event) transport=\(transport.rawValue) session=\(identity) item=\(item) appState=\(UIApplication.shared.applicationState.rawValue) \(ownership)")
    }

    func update(_ snapshot: PlayerSnapshot, at date: Date) {
        let state = snapshot.playback
        guard state.transport != .stopped, let recording = snapshot.recording, let duration = state.duration else {
            if session != nil { recordState("retiring session") }
            primaryRequests.cancel()
            model?.content = nil
            model?.commands = []
            model?.playbackSnapshot = nil
            lastPrimaryStatus = nil
            session = nil
            model = nil
            itemID = nil
            transport = .stopped
            return
        }
        let newItem = itemID != state.playbackID
        let beganPlaying = transport != .playing && state.transport == .playing
        let model = self.model ?? Model()
        self.model = model
        if newItem || itemGeneration != recording.generation {
            itemGeneration = recording.generation
            model.content = MusicContent(id: state.playbackID.uuidString,
                                         songTitle: snapshot.mediaTitle, artistName: state.artist,
                                         albumName: recording.packageAlbum ?? "", type: .audio,
                                         duration: .finite(duration), artwork: nil)
        }
        itemID = state.playbackID
        transport = state.transport
        if newItem || beganPlaying { loggedAudioProgress = false }
        if transport == .paused { primaryRequests.cancel() }
        progress(state, at: date)
        let id = state.playbackID
        model.commands = [
            .play { [weak self] in try await self?.run(.play, id: id) }.enabled(SystemMedia.Command.play.enabled(in: snapshot)),
            .pause { [weak self] in try await self?.run(.pause, id: id) }.enabled(SystemMedia.Command.pause.enabled(in: snapshot)),
            .togglePlayPause { [weak self] in try await self?.run(.toggle, id: id) },
            .next { [weak self] in try await self?.run(.next, id: id) }.enabled(snapshot.canAdvance),
            .previous { [weak self] in try await self?.run(.previous, id: id) }.enabled(snapshot.canGoBack),
            .seekToPosition { [weak self] time in
                try await self?.seek(to: time, id: id)
            }
        ]
        if session == nil { session = makeSession(model) }
        if newItem || beganPlaying {
            recordState("published playback")
            requestPrimary(playbackStarted: true)
        }
    }

    func progress(_ state: PlaybackState, at date: Date) {
        guard state.playbackID == itemID else { return }
        if let primary = session?.isSystemPrimary, primary != lastPrimaryStatus {
            lastPrimaryStatus = primary
            recordState("observed primary status")
        }
        if !loggedAudioProgress, state.transport == .playing, !state.seeking, state.elapsed >= 1 {
            loggedAudioProgress = true
            recordState("elapsed \(Int(state.elapsed))s")
        }
        model?.playbackSnapshot = MediaPlaybackSnapshot(
            state: state.transport == .playing && !state.seeking ? .playing(rate: 1) : .paused,
            elapsedTime: state.elapsed, timestamp: date)
    }

    func requestPrimary(playbackStarted: Bool = false) {
        guard let session, transport == .playing else { return }
        // Replay explicitly presents the new session. The framework can report
        // primary ownership before the Lock Screen has adopted that session.
        let identity = model.map { String($0.id.prefix(8)) } ?? "none"
        recordState("primary request submitted")
        primaryRequests.submit(playbackStarted: playbackStarted) { [weak self, weak session] start in
            guard let self, let session, self.session === session, self.transport == .playing,
                  start || !session.isSystemPrimary else { return }
            self.recordState("primary request began")
            var operation = "system"
            do {
                if UIApplication.shared.applicationState == .background {
                    operation = "application"
                    try await session.requestToBecomeApplicationPrimary()
                    self.recordState("application primary returned for \(identity)")
                    try Task.checkCancellation()
                    guard self.session === session, self.transport == .playing,
                          UIApplication.shared.applicationState == .active else { return }
                }
                operation = "system"
                try await session.requestToBecomeSystemPrimary()
                self.recordState("system primary returned for \(identity) cancelled=\(Task.isCancelled)")
            } catch where !Task.isCancelled {
                let failure = error as NSError
                self.recordState("\(operation) primary request failed for \(identity) \(failure.domain) \(failure.code)")
                Logger(subsystem: "org.cirrusretro.player", category: "NowPlaying")
                    .error("Could not make playback primary: \(String(describing: error), privacy: .public)")
            } catch {
                self.recordState("cancelled primary request returned for \(identity)")
            }
        }
    }

    func seek(to time: TimeInterval, id: UUID) async throws {
        try await dispatch(id: id) { SystemMedia.changePosition(time, playbackID: id, on: $0) }
    }

    func run(_ command: SystemMedia.Command, id: UUID) async throws {
        try await dispatch(id: id) { command.run(on: $0) }
    }

    private func dispatch(id: UUID, action: @escaping @Sendable (LibraryPlayer) -> MPRemoteCommandHandlerStatus) async throws {
        guard let player else { throw PlayerFailure("Playback session ended") }
        let success = await withCheckedContinuation { continuation in
            player.playback.queue.async {
                let current = player.playback.state.playbackID == id
                continuation.resume(returning: current && action(player) == .success)
            }
        }
        if !success { throw PlayerFailure("Playback command unavailable") }
    }
}
