import AVFAudio
import Foundation

struct PlaybackEmulationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func check(_ error: UnsafePointer<CChar>?) throws {
    if let error { throw PlaybackEmulationFailure(message: String(cString: error)) }
}

struct PlaybackState {
    enum Transport: String { case stopped = "Stopped", playing = "Playing", paused = "Paused" }
    var title = "", artist = "", copyright = ""
    var track = 0, count = 0
    var transport = Transport.stopped
    var playbackID = UUID()
    var seeking = false
    var duration: TimeInterval?
    var elapsed: TimeInterval = 0
    var error: String?
}

// Accessed exclusively on the player's serial queue, including timer events
// and shutdown. GCD can move that queue between physical threads.
final class Playback {
    let queue = DispatchQueue(label: "CirrusRetro.playback", qos: .userInitiated)
    private var transportState = PlaybackState()
    var state: PlaybackState {
        var snapshot = transportState
        snapshot.seeking = seekTarget != nil
        if let output {
            snapshot.elapsed = Double(baseFrame + Int(output.consumedFrames)) / Double(CR_MUSIC_RATE)
        }
        return snapshot
    }
    private var handle: OpaquePointer?
    private var output: CRAudioOutput?
    private let makeOutput: () -> CRAudioOutput
    private var playedThroughExternalOutput = false
    private var sessionActive = false
    private(set) var resumeAfterInterruption = false
    private var engineStoppedSince: DispatchTime?
    private var timer: DispatchSourceTimer?
    private var pcm = [Int16](repeating: 0, count: Int(CR_BLOCK_FRAMES * CR_MUSIC_CHANNELS))
    private var decoderLimit: UInt32 = 0
    private var plan = cr_playback_plan()
    private var baseFrame = 0
    private var seekTarget: UInt32?
    private var seekWorkScheduled = false
    var reportAudio: ((String) -> Void)?
    var beforeActivation: (() -> Void)?
    var beforeDeactivation: (() -> Void)?
    private var publishedSecond = 0
    var progress: ((PlaybackState) -> Void)?
    private(set) var remaining = 0
    var notify: ((PlaybackState) -> Void)?

    init(makeOutput: @escaping () -> CRAudioOutput = { CRAudioOutput() }) {
        self.makeOutput = makeOutput
    }

    private static func open(_ data: Data) throws -> OpaquePointer {
        var candidate: OpaquePointer?
        try data.withUnsafeBytes {
            try check(cr_music_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &candidate))
        }
        guard let candidate else { throw PlayerFailure("Music could not be opened") }
        return candidate
    }

    static func inspect(_ data: Data) throws -> MusicMetadata {
        try MusicMetadata.inspect(data, selectDefault: true)
    }

    private func playbackPlan(_ handle: OpaquePointer, track: Int, limit: UInt32) throws -> cr_playback_plan {
        var timing = cr_track_timing()
        try check(cr_music_get_timing(handle, UInt32(track), &timing))
        return cr_resolve_playback(nil, timing, limit)
    }

    // Preserve the current selection/output if a replacement fails validation or saving.
    func load(_ data: Data, saveTo url: URL? = nil, track: Int? = nil,
              continuingSession: Bool = false, packageTiming: cr_track_timing? = nil,
              requireNonzeroDuration: Bool = false) throws {
        let candidate = try Self.open(data)
        var adopted = false
        defer { if !adopted { cr_music_close(candidate) } }
        var info = cr_music_info()
        try check(cr_music_get_info(candidate, &info))
        let metadata = try MusicMetadata(info, handle: candidate)
        let selectedTrack = track ?? metadata.defaultTrack
        guard (0..<metadata.trackCount).contains(selectedTrack) else { throw PlayerFailure("Invalid track") }
        try check(cr_music_select(candidate, UInt32(selectedTrack)))
        let selectionPlan: cr_playback_plan
        if var packageTiming {
            selectionPlan = cr_resolve_playback(&packageTiming, cr_track_timing(), info.frame_limit)
        } else {
            selectionPlan = try playbackPlan(candidate, track: selectedTrack, limit: info.frame_limit)
        }
        if requireNonzeroDuration, selectionPlan.total_frames == 0 {
            throw PlayerFailure("This track has an authored duration of zero.")
        }
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        releaseOutput(deactivate: !continuingSession)
        cr_music_close(handle)
        plan = selectionPlan
        decoderLimit = info.frame_limit
        handle = candidate
        adopted = true
        transportState = PlaybackState(title: metadata.title, artist: metadata.artist,
                              copyright: metadata.copyright, track: selectedTrack,
                              count: metadata.trackCount,
                              duration: Double(plan.total_frames) / Double(CR_MUSIC_RATE))
    }

    func matchesPlan(_ timing: cr_track_timing?) -> Bool {
        // SPC/VGM retain native timing for the same payload.
        guard var timing else { return true }
        let next = cr_resolve_playback(&timing, cr_track_timing(), decoderLimit)
        return next.total_frames == plan.total_frames && next.fade_frames == plan.fade_frames
    }

    private func deactivateIfIdle() {
        guard output == nil else { return }
        beforeDeactivation?()
        guard sessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            reportAudio?("audio deactivated")
        } catch {
            let error = error as NSError
            reportAudio?("audio deactivation failed \(error.domain) \(error.code)")
        }
        sessionActive = false
    }

    private func releaseOutput(deactivate: Bool = true) {
        seekTarget = nil
        baseFrame = 0
        transportState.playbackID = UUID()
        resumeAfterInterruption = false
        engineStoppedSince = nil
        timer?.cancel()
        timer = nil
        if let output {
            output.engine.stop()
            self.output = nil
        }
        if deactivate { deactivateIfIdle() }
        transportState.transport = .stopped
        transportState.elapsed = 0
    }

    func stop() { releaseOutput() }

    func shutdown() {
        releaseOutput()
        cr_music_close(handle)
        handle = nil
        transportState = PlaybackState()
    }

    func interruptionBegan() {
        reportAudio?("audio interruption began")
        if transportState.transport == .playing {
            pause()
            resumeAfterInterruption = true
        }
        sessionActive = false
    }

    func interruptionEnded(shouldResume: Bool) throws {
        reportAudio?("audio interruption ended shouldResume=\(shouldResume)")
        let resume = shouldResume && resumeAfterInterruption
        resumeAfterInterruption = false
        if resume { try play() }
    }

    // AVAudioEngine retains the source-to-mixer format across hardware changes.
    // Restart the current graph only if the system stopped this exact output.
    func owns(_ engine: AVAudioEngine) -> Bool { output?.engine === engine }

    private var externalOutput: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType != .builtInSpeaker && $0.portType != .builtInReceiver
        }
    }

    func routeChanged(_ reason: AVAudioSession.RouteChangeReason) throws {
        reportAudio?("audio route change \(reason.rawValue)")
        switch reason {
        case .oldDeviceUnavailable, .noSuitableRouteForCategory: pause()
        case .newDeviceAvailable, .routeConfigurationChange, .override: try recoverConfiguration()
        default: break
        }
    }

    func recoverConfiguration() throws {
        guard transportState.transport == .playing, let output else { return }
        // A configuration notification can precede the route-loss notification.
        // Do not restart the graph on the speaker after headphones disappear.
        let external = externalOutput
        if playedThroughExternalOutput && !external {
            pause()
            return
        }
        playedThroughExternalOutput = external
        guard !output.engine.isRunning else { return }
        // A pending interruption may prevent restart. Its notification or the
        // stopped-engine timeout will pause the producer and publish the result.
        try output.engine.start()
        engineStoppedSince = nil
    }

    func pause() {
        resumeAfterInterruption = false
        engineStoppedSince = nil
        guard transportState.transport == .playing else { return }
        timer?.cancel()
        timer = nil
        output?.engine.pause()
        transportState.transport = .paused
    }

    func select(_ track: Int) throws {
        guard let handle, (0..<state.count).contains(track) else { throw PlayerFailure("Invalid track") }
        let selectionPlan = try playbackPlan(handle, track: track, limit: decoderLimit)
        let restart = transportState.transport == .playing
        releaseOutput(deactivate: !restart)
        plan = selectionPlan
        transportState.duration = Double(plan.total_frames) / Double(CR_MUSIC_RATE)
        transportState.track = track
        if restart { try play() }
    }

    private func produce(into output: CRAudioOutput) throws {
        // Timer deliveries can coalesce while the display sleeps. Replace the
        // consumed audio in one wake. Snapshot once so a simultaneous consumer
        // cannot extend this turn beyond one ring on the serial playback queue.
        var budget = min(Int(output.freeFrames), remaining)
        while budget > 0 {
            let frames = min(Int(CR_BLOCK_FRAMES), budget)
            try check(cr_music_render(handle, &pcm, frames))
            cr_apply_playback_fade(plan, plan.total_frames - UInt32(remaining), &pcm, UInt32(frames))
            pcm.withUnsafeBufferPointer { output.write($0.baseAddress!, frames: UInt32(frames)) }
            remaining -= frames
            budget -= frames
        }
    }

    func play() throws {
        guard handle != nil else { throw PlayerFailure("Import an NSF, NSFe, SPC or VGM first") }
        guard transportState.transport != .playing else { return }
        resumeAfterInterruption = false
        transportState.error = nil
        do {
            beforeActivation?()
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            sessionActive = true
            reportAudio?("audio activated \(session.category.rawValue) \(session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","))")
            let audio: CRAudioOutput
            if let output {
                audio = output // Resume with buffered frames and guest position intact.
            } else {
                try check(cr_music_select(handle, UInt32(state.track)))
                remaining = Int(plan.total_frames)
                publishedSecond = 0
                audio = makeOutput()
                output = audio
                try produce(into: audio)
            }
            try start(audio)
        } catch {
            let failure = error as NSError
            reportAudio?("audio startup failed \(failure.domain) \(failure.code)")
            if transportState.transport != .paused { stop() }
            throw error
        }
    }

    private func start(_ audio: CRAudioOutput) throws {
        try audio.engine.start()
        reportAudio?("engine started item \(transportState.playbackID.uuidString.prefix(8))")
        playedThroughExternalOutput = externalOutput
        transportState.transport = .playing
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        clock.setEventHandler { [weak self, weak audio] in
            guard let self, let audio, self.output === audio else { return }
            self.tick()
        }
        timer = clock
        clock.resume()
    }

    // Each seek owns a fresh empty PCM ring. While positioning, a running
    // graph can serve silence in the background without advancing its clock.
    func seek(to seconds: TimeInterval) throws {
        guard seconds.isFinite, transportState.transport != .stopped else {
            throw PlayerFailure("No active playback position")
        }
        let rate = Double(CR_MUSIC_RATE)
        let bounded = min(max(seconds, 0), Double(plan.total_frames) / rate)
        let target = UInt32((bounded * rate).rounded())
        if seekTarget == nil {
            timer?.cancel()
            timer = nil
            output?.engine.stop()
            let audio = makeOutput()
            output = audio
            engineStoppedSince = nil
            if transportState.transport == .playing {
                do { try start(audio) } catch { stop(); throw error }
            }
        }
        baseFrame = Int(target)
        seekTarget = target
        scheduleSeekWork()
    }

    private func scheduleSeekWork() {
        guard !seekWorkScheduled else { return }
        seekWorkScheduled = true
        queue.async { [weak self] in self?.continueSeek() }
    }

    private func continueSeek() {
        seekWorkScheduled = false
        guard let target = seekTarget, let output else { return }
        do {
            // At the endpoint there is no subsequent PCM to reconstruct.
            // A later rewind can start from the decoder's actual position.
            if target < plan.total_frames {
                let deadline = DispatchTime.now() + .milliseconds(4)
                var position: UInt32 = 0
                repeat {
                    try check(cr_music_seek_step(handle, target, &position))
                } while position != target && DispatchTime.now() < deadline
                guard position == target else {
                    scheduleSeekWork()
                    return
                }
            }
            remaining = Int(plan.total_frames - target)
            try produce(into: output)
            seekTarget = nil
            publishedSecond = Int(state.elapsed)
            progress?(state)
        } catch {
            stop()
            transportState.error = error.localizedDescription
            notify?(state)
        }
    }

    func tick() {
        guard transportState.transport == .playing, let output else { return }
        do {
            if !output.engine.isRunning {
                // Route/configuration and interruption notifications arrive asynchronously.
                // Give them time to identify the cause before reporting a stalled engine.
                let now = DispatchTime.now()
                if engineStoppedSince == nil { engineStoppedSince = now }
                guard let since = engineStoppedSince, now >= since + .seconds(1) else { return }
                pause()
                transportState.error = "Audio output paused. Press Play to resume."
            } else if seekTarget != nil {
                return
            } else if remaining == 0 && baseFrame + Int(output.consumedFrames) == Int(plan.total_frames) {
                releaseOutput(deactivate: false)
                transportState.elapsed = transportState.duration ?? 0
            } else {
                engineStoppedSince = nil
                try produce(into: output)
                let second = (baseFrame + Int(output.consumedFrames)) / Int(CR_MUSIC_RATE)
                if second != publishedSecond {
                    publishedSecond = second
                    progress?(state)
                }
                return
            }
        } catch {
            stop()
            transportState.error = error.localizedDescription
        }
        notify?(state)
        deactivateIfIdle()
    }
}
