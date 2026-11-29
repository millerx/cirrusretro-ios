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
}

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
    fileprivate final class Model: MediaSessionRepresentable {
        let id = UUID().uuidString
        var content: (any MediaContentRepresentable)?
        var playbackSnapshot: MediaPlaybackSnapshot?
        var commands: [MediaCommand] = []
    }

    private weak var player: LibraryPlayer?
    private var model: Model?
    private var session: MediaSession<Model>?
    private let primaryRequests = MediaPrimaryRequests()
    private var itemID: UUID?
    private var transport = PlaybackState.Transport.stopped
    var isSystemPrimary: Bool { session?.isSystemPrimary == true }

    init(player: LibraryPlayer) { self.player = player }

    func update(_ snapshot: PlayerSnapshot, at date: Date) {
        let state = snapshot.playback
        guard state.transport != .stopped, let recording = snapshot.recording, let duration = state.duration else {
            primaryRequests.cancel()
            model?.content = nil
            model?.commands = []
            model?.playbackSnapshot = nil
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
        if newItem {
            model.content = MusicContent(id: state.playbackID.uuidString,
                                         songTitle: snapshot.mediaTitle, artistName: state.artist,
                                         albumName: recording.packageAlbum ?? "", type: .audio,
                                         duration: .finite(duration), artwork: nil)
        }
        itemID = state.playbackID
        transport = state.transport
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
        if session == nil { session = MediaSession(model) }
        if newItem || beganPlaying { requestPrimary(playbackStarted: true) }
    }

    func progress(_ state: PlaybackState, at date: Date) {
        guard state.playbackID == itemID else { return }
        model?.playbackSnapshot = MediaPlaybackSnapshot(
            state: state.transport == .playing && !state.seeking ? .playing(rate: 1) : .paused,
            elapsedTime: state.elapsed, timestamp: date)
    }

    func requestPrimary(playbackStarted: Bool = false) {
        guard let session, transport == .playing else { return }
        // Replay explicitly presents the new session. The framework can report
        // primary ownership before the Lock Screen has adopted that session.
        primaryRequests.submit(playbackStarted: playbackStarted) { [weak self, weak session] start in
            guard let self, let session, self.session === session, self.transport == .playing,
                  start || !session.isSystemPrimary else { return }
            do {
                if UIApplication.shared.applicationState == .background {
                    try await session.requestToBecomeApplicationPrimary()
                    try Task.checkCancellation()
                    guard self.session === session, self.transport == .playing,
                          UIApplication.shared.applicationState == .active else { return }
                }
                try await session.requestToBecomeSystemPrimary()
            } catch where !Task.isCancelled {
                Logger(subsystem: "org.cirrusretro.player", category: "NowPlaying")
                    .error("Could not make playback primary: \(String(describing: error), privacy: .public)")
            } catch {}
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
