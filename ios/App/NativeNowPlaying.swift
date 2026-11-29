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
    private var activation: Task<Void, Never>?
    private var activationID: UUID?
    private var retryAfterProgress = false
    private var itemID: UUID?
    private var transport = PlaybackState.Transport.stopped
    var isSystemPrimary: Bool { session?.isSystemPrimary == true }

    init(player: LibraryPlayer) { self.player = player }

    func update(_ snapshot: PlayerSnapshot, at date: Date) {
        let state = snapshot.playback
        guard state.transport != .stopped, let recording = snapshot.recording, let duration = state.duration else {
            cancelActivation()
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
        if transport == .paused { cancelActivation() }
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
        if newItem || beganPlaying {
            cancelActivation()
            retryAfterProgress = true
            requestPrimary()
        }
    }

    func progress(_ state: PlaybackState, at date: Date) {
        guard state.playbackID == itemID else { return }
        model?.playbackSnapshot = MediaPlaybackSnapshot(
            state: state.transport == .playing && !state.seeking ? .playing(rate: 1) : .paused,
            elapsedTime: state.elapsed, timestamp: date)
        if retryAfterProgress, state.elapsed > 0, activation == nil, UIApplication.shared.applicationState != .background {
            retryAfterProgress = false
            requestPrimary()
        }
    }

    func requestPrimary() {
        guard let session, transport == .playing, !session.isSystemPrimary, activation == nil else { return }
        let id = UUID()
        activationID = id
        activation = Task { [weak self] in
            defer {
                if self?.activationID == id {
                    self?.activation = nil
                    self?.activationID = nil
                }
            }
            var operation = "application"
            do {
                try Task.checkCancellation()
                if !session.isApplicationPrimary {
                    try await session.requestToBecomeApplicationPrimary()
                }
                try Task.checkCancellation()
                guard self?.activationID == id, self?.transport == .playing,
                      UIApplication.shared.applicationState != .background, !session.isSystemPrimary else { return }
                operation = "system"
                try await session.requestToBecomeSystemPrimary()
            } catch where !Task.isCancelled {
                Logger(subsystem: "org.cirrusretro.player", category: "NowPlaying")
                    .error("Could not make playback primary (\(operation, privacy: .public), app state \(UIApplication.shared.applicationState.rawValue), eligible \(session.canBecomeApplicationPrimary), app primary \(session.isApplicationPrimary), system primary \(session.isSystemPrimary)): \(String(describing: error), privacy: .public)")
            } catch {}
        }
    }

    private func cancelActivation() {
        retryAfterProgress = false
        activation?.cancel()
        activation = nil
        activationID = nil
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
