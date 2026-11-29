# Player 0.5.4 · Media and seeking

## Physical iPhone acceptance

Update from the Owner group in TestFlight. Match the build number on the PR. Download the linked original tones to Files and import them with **+**. Record the build, iPhone, iOS version, audio route and any discrepancy.

1. Play Pulse pair, open the Lock Screen or Control Center and confirm its title and controls. Return to the app, Stop, and check that its card disappears. Press Play and check that audio **and** controls return. Repeat three times, including once with the screen locked immediately after Play. [Pulse pair NSF](../ios/Tests/Timing/unknown.nsf?raw=true)
2. For each row below, scrub forward while playing, pause and scrub backward to the beginning, then resume. Try a midpoint and just before the end. Check sound, elapsed / total and transport in the app, on the Lock Screen and in Control Center. Release several scrubs quickly and confirm the final position wins. Check that Pause holds the position while the screen is off.
3. Queue the one-second PSG behind the two-note loop with Repeat off. Seek into the low intro, the repeated phrase and the five-second fade. Lock the screen near the end. Check one transition, the new title, and Stop at exhaustion. Repeat with Repeat One and check that the queued item stays pending. Try a packaged subsong from Favorites with Shuffle on. [One-second PSG](../ios/Tests/Timing/finite.vgm?raw=true)
4. During a seek or fade, replace the track and confirm it keeps playing. Interrupt playback with Siri and check the permitted resume. Repeat while paused, then disconnect headphones while playing. Verify the paused position and controls survive. Report any audible stale phrase, unexplained silence, or delay that makes scrubbing impractical before accepting.

| Profile and download | Listen for |
| --- | --- |
| [NSF · NES APU](../ios/Tests/Timing/unknown.nsf?raw=true) | Choose the lower pitch, track 1. It stays selected. Total 3:05, fade at 3:00. |
| [SPC · SPC700, DSP and resampler](../ios/Tests/Timing/brr.spc?raw=true) | BRR pulse, total 0:12. Seek across the authored fade at 0:10 and back to full level. |
| [VGM · Sega SN76489](../ios/Tests/Timing/loop-cue.vgm?raw=true) | One-second low intro, higher two-note loop, fade at 0:03, end at 0:08. |
| [VGM · Game Gear stereo](../ios/Tests/Timing/stereo.vgm?raw=true) | With stereo headphones, the PSG changes side at 0:06. |
| [VGM · YM2612 GENS FM](../ios/Tests/Timing/fm-cue.vgm?raw=true) | FM pitch changes at 0:06. |
| [VGM · YM2612 DAC](../ios/Tests/Timing/dac-loop.vgm?raw=true) | A steady sample-bank pulse loops through a roughly five-second fade. |
| [VGM · PSG and FM together](../ios/Tests/Timing/mixed.vgm?raw=true) | Listen for the FM note with the panned PSG on both sides of 0:06. |

## Engineering and regression evidence

Stop previously stopped the engine and deactivated AVAudioSession on the playback queue. Clearing Now Playing depended on a later main-queue SwiftUI update. Replay reused the process-lifetime command registrations and activated the new session after constructing its source graph. In particular a delayed metadata clear could run during the next active session. Source inspection establishes the ordering defect. System arbitration and lock-screen visibility require the physical reproduction above.

Media publication now runs with transport changes on the serial playback queue. An idle session clears Now Playing and releases its command targets before deactivation. Play installs the targets before activating the playback session, starts audio, then publishes fresh metadata before dispatching the view update. Pause, interruptions and uninterrupted queue transitions retain their command targets. The source-node callback continues to consume only the bounded PCM ring.

The pinned GME offers millisecond, scaled-time and interleaved-sample seek entry points. Its generic long skip temporarily mutes voices. The SPC skip uses APU skip, clears filter history and adds 64 resampler samples. The portable API therefore steps through normal PCM rendering in blocks of at most 4,096 stereo frames, restarting the selected subsong for a rewind. The worker yields after approximately four milliseconds or one decoder block, whichever is longer. One pending target and one scheduled continuation bound seek work. A new graph starts with an empty ring. Underrun silence adds zero elapsed frames. Fade and completion use the absolute target plus consumed frames. An exact-end request skips decoder replay and can advance on the next producer tick. Position command targets are scoped to the current playback identity, including replay of the same track.

The portable tests compare stereo windows byte-for-byte with an independent sequential decoder for each fixture. They cover non-default NSF selection, rewinds, retargeting, loop and fade boundaries, and the planned endpoint. App-hosted tests exercise the same profiles while playing and paused, coalesced seeks, remote positions, endpoint advancement, media publication, and Stop followed by replay. Run both Linux configurations and the hosted archive and iPhone tests for each release. Every additional enabled core or profile requires independent evidence. See the [component and format inventory](milestone-3a.md) and [timing policies](milestone-5c.md).

On this Linux Release build the slowest of nine measured seeks per fixture took approximately 10 ms for the NSF, 32 ms for tagged SPC, under 1 ms each for PSG, stereo and DAC, and 7–8 ms for FM and mixed playback. Timing depends on track content and distance. A second run using the untagged SPC with a 185-second effective duration took about 511 ms for the slowest seek. An independent reviewer measured 2.22 seconds of CPU for a near-end jump on a synthetic one-hour FM stream. Long snapshots or streams can take longer before audio resumes. Verify this on the owner's device. Replay uses one decoder, a fixed 16 KiB discard buffer and an 8,192-frame audio ring regardless of duration. The original generators grant permission to reproduce and redistribute the signals and rendered audio. Regenerate the downloads with the [fixture generator](../tests/timing_fixtures.py).
